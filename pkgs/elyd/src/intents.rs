//! `org.elyos.Ely.Intents`: the owner's intents and their task graph in `intents.sqlite`, the one being worked on, and the intents elyd draws from conversations, terminal commands and calendar events (docs/elyd.md section 3, docs/ely-data.md section 6).

use crate::bus::{Caller, Elyd, Error, now_ms};
use crate::chat::PATH;
use crate::memory::Recall;
use crate::store::INTENTS;
use chrono::{Local, NaiveDateTime, TimeZone};
use icalendar::{CalendarDateTime, Component, DatePerhapsTime};
use log::{info, warn};
use reqwest::header::CONTENT_TYPE;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params, params_from_iter};
use serde::Deserialize;
use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::Ordering;
use tokio::sync::mpsc;
use zbus::interface;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::Value;

/// The statuses `schema/intents/1.sql` checks.
pub const STATUSES: [&str; 4] = ["open", "doing", "done", "dropped"];

/// How many drawing jobs wait at most; a job past them is logged and dropped.
const WAITING: usize = 64;

/// What the model is asked to answer; not shown to the owner.
const PROMPT: &str = "Read the owner's activity below and list the tasks they are working on or have committed to. Answer only JSON: {\"intents\": [{\"title\": short task name, \"detail\": one sentence or \"\", \"due\": deadline in milliseconds since 1970 UTC or 0}]}. Answer {\"intents\": []} when there is none.";

/// `(id, title, status, detail, due, created_at)`, `due` 0 when there is none.
pub type Row = (u64, String, String, String, i64, i64);

/// An intent's title, detail and due time.
#[derive(Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Draft {
    pub title: String,
    #[serde(default)]
    pub detail: String,
    #[serde(default)]
    pub due: i64,
}

fn sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("intents.sqlite: {e}"))
}

fn id(raw: i64) -> u64 {
    u64::try_from(raw).expect("SQLite row IDs elyd writes are positive")
}

/// `id` as SQLite keeps it; an ID over 2^63 − 1 is no intent.
fn key(id: u64) -> Result<i64, Error> {
    i64::try_from(id).map_err(|_| Error::NotFound(format!("no intent {id}")))
}

/// Why `draft` cannot be kept, or `None` when it can.
pub fn invalid(draft: &Draft) -> Option<String> {
    if draft.title.trim().is_empty() {
        return Some("the title is empty".to_owned());
    }
    // A D-Bus string holds no NUL.
    if draft.title.contains('\0') || draft.detail.contains('\0') {
        return Some("the title or detail holds NUL".to_owned());
    }
    (draft.due < 0).then(|| "the due time is before 1970".to_owned())
}

pub fn open(elyd: &Elyd) -> Result<Connection, Error> {
    INTENTS
        .path(&elyd.root, now_ms())
        .and_then(|path| INTENTS.open(&path))
        .map_err(Error::failed)
}

/// The intents with one of `statuses`, all when it is empty, by ID.
pub fn list(conn: &Connection, statuses: &[String]) -> Result<Vec<Row>, Error> {
    if let Some(unknown) = statuses.iter().find(|s| !STATUSES.contains(&s.as_str())) {
        return Err(Error::Invalid(format!("no intent status {unknown}")));
    }
    let filter = if statuses.is_empty() {
        String::new()
    } else {
        format!(
            " WHERE status IN ({})",
            vec!["?"; statuses.len()].join(", ")
        )
    };
    let mut statement = conn
        .prepare(&format!(
            "SELECT id, title, status, detail, coalesce(due, 0), created_at FROM intents{filter} ORDER BY id"
        ))
        .map_err(sql)?;
    statement
        .query_map(params_from_iter(statuses), |row| {
            Ok((
                id(row.get(0)?),
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get(5)?,
            ))
        })
        .and_then(Iterator::collect)
        .map_err(sql)
}

/// The intent being worked on, 0 when there is none.
pub fn current(conn: &Connection) -> Result<u64, Error> {
    conn.query_row("SELECT intent FROM current WHERE only = 1", [], |row| {
        row.get::<_, Option<i64>>(0)
    })
    .optional()
    .map(|found| found.flatten().map_or(0, id))
    .map_err(sql)
}

fn set_current(conn: &Connection, intent: Option<i64>) -> Result<(), Error> {
    conn.execute(
        "INSERT INTO current (only, intent) VALUES (1, ?1) ON CONFLICT (only) DO UPDATE SET intent = excluded.intent",
        [intent],
    )
    .map(drop)
    .map_err(sql)
}

fn exists(conn: &Connection, intent: i64) -> Result<bool, Error> {
    conn.query_row("SELECT 1 FROM intents WHERE id = ?1", [intent], |_| Ok(()))
        .optional()
        .map(|found| found.is_some())
        .map_err(sql)
}

fn due(draft: &Draft) -> Option<i64> {
    (draft.due != 0).then_some(draft.due)
}

fn insert(
    conn: &Connection,
    draft: &Draft,
    status: &str,
    (kind, reference): (&str, &str),
    now: i64,
) -> Result<i64, Error> {
    conn.execute(
        "INSERT INTO intents (title, detail, status, due, source_kind, source_ref, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7)",
        params![draft.title.trim(), draft.detail, status, due(draft), kind, reference, now],
    )
    .map_err(sql)?;
    Ok(conn.last_insert_rowid())
}

/// Keeps `draft` as an open intent the owner added, under `parent` unless it is 0; `audit` gets its ID before the commit.
pub fn add(
    conn: &mut Connection,
    draft: &Draft,
    parent: u64,
    now: i64,
    audit: impl FnOnce(u64) -> Result<(), Error>,
) -> Result<u64, Error> {
    if let Some(reason) = invalid(draft) {
        return Err(Error::Invalid(reason));
    }
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let parent = match parent {
        0 => None,
        parent => Some(key(parent).and_then(|at| {
            exists(&tx, at)?
                .then_some(at)
                .ok_or_else(|| Error::NotFound(format!("no intent {parent}")))
        })?),
    };
    let child = insert(&tx, draft, "open", ("user", ""), now)?;
    // A new intent has no children, so an edge to it closes no cycle.
    if let Some(parent) = parent {
        tx.execute(
            "INSERT INTO edges (parent, child) VALUES (?1, ?2)",
            [parent, child],
        )
        .map_err(sql)?;
    }
    audit(id(child))?;
    tx.commit().map_err(sql)?;
    Ok(id(child))
}

/// Rewrites the title, detail and due time of intent `intent`; returns whether it is the current intent.
pub fn update(
    conn: &mut Connection,
    intent: u64,
    draft: &Draft,
    now: i64,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<bool, Error> {
    if let Some(reason) = invalid(draft) {
        return Err(Error::Invalid(reason));
    }
    let at = key(intent)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let changed = tx
        .execute(
            "UPDATE intents SET title = ?1, detail = ?2, due = ?3, updated_at = ?4 WHERE id = ?5",
            params![draft.title.trim(), draft.detail, due(draft), now, at],
        )
        .map_err(sql)?;
    if changed == 0 {
        return Err(Error::NotFound(format!("no intent {intent}")));
    }
    let is_current = current(&tx)? == intent;
    audit()?;
    tx.commit().map_err(sql)?;
    Ok(is_current)
}

/// Gives `at` the status `status` and makes it the current intent when it is `doing`; the current intent that leaves `doing` leaves no current intent. Returns the current intent when it changed.
fn status(conn: &Connection, at: i64, status: &str, now: i64) -> Result<Option<u64>, Error> {
    conn.execute(
        "UPDATE intents SET status = ?1, updated_at = ?2 WHERE id = ?3",
        params![status, now, at],
    )
    .map_err(sql)?;
    let before = current(conn)?;
    let after = if status == "doing" {
        id(at)
    } else if before == id(at) {
        0
    } else {
        before
    };
    if after == before {
        return Ok(None);
    }
    set_current(conn, (after != 0).then_some(at))?;
    Ok(Some(after))
}

/// Gives intent `intent` the status `to`; returns the current intent when it changed.
pub fn set_status(
    conn: &mut Connection,
    intent: u64,
    to: &str,
    now: i64,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<Option<u64>, Error> {
    if !STATUSES.contains(&to) {
        return Err(Error::Invalid(format!("no intent status {to}")));
    }
    let at = key(intent)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    if !exists(&tx, at)? {
        return Err(Error::NotFound(format!("no intent {intent}")));
    }
    let changed = status(&tx, at, to, now)?;
    audit()?;
    tx.commit().map_err(sql)?;
    Ok(changed)
}

/// Keeps what the model drew from `source` as intents being worked on, an open or doing one with the same title taken again, the last one current. Returns their IDs and the current intent when it changed.
pub fn note(
    conn: &mut Connection,
    drafts: &[Draft],
    source: (&str, &str),
    now: i64,
) -> Result<(Vec<u64>, Option<u64>), Error> {
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let mut kept = Vec::with_capacity(drafts.len());
    let mut changed = None;
    for draft in drafts {
        let same: Option<i64> = tx
            .query_row(
                "SELECT id FROM intents WHERE title = ?1 AND status IN ('open', 'doing') ORDER BY id DESC LIMIT 1",
                [draft.title.trim()],
                |row| row.get(0),
            )
            .optional()
            .map_err(sql)?;
        let at = match same {
            Some(at) => at,
            None => insert(&tx, draft, "doing", source, now)?,
        };
        changed = status(&tx, at, "doing", now)?.or(changed);
        kept.push(id(at));
    }
    tx.commit().map_err(sql)?;
    Ok((kept, changed))
}

/// Milliseconds since 1970 of an event's start; a date or a floating time is the local time of elyd.
fn start(when: &DatePerhapsTime) -> Result<i64, Error> {
    let local = |naive: &NaiveDateTime| {
        Local
            .from_local_datetime(naive)
            .earliest()
            .map(|at| at.timestamp_millis())
            .ok_or_else(|| Error::Invalid("the start is not a local time".to_owned()))
    };
    match when {
        DatePerhapsTime::Date(date) => local(&date.and_time(chrono::NaiveTime::MIN)),
        DatePerhapsTime::DateTime(CalendarDateTime::Floating(naive)) => local(naive),
        DatePerhapsTime::DateTime(at) => at
            .try_into_utc()
            .map(|utc| utc.timestamp_millis())
            .ok_or_else(|| Error::Invalid("the start's time zone is unknown".to_owned())),
    }
}

/// The intent of event `uid` in `ics`: its summary, description and start.
pub fn event(ics: &str, uid: &str) -> Result<Draft, Error> {
    let calendar: icalendar::Calendar = ics
        .parse()
        .map_err(|_: String| Error::Invalid("the event does not parse".to_owned()))?;
    let event = calendar
        .events()
        .find(|event| {
            event.get_uid() == Some(uid) && event.property_value("RECURRENCE-ID").is_none()
        })
        .ok_or_else(|| Error::Invalid("no event with this UID".to_owned()))?;
    let draft = Draft {
        title: event.get_summary().unwrap_or_default().to_owned(),
        detail: event.get_description().unwrap_or_default().to_owned(),
        due: match (event.property_value("DTSTART"), event.get_start()) {
            (None, _) => 0,
            (Some(_), None) => return Err(Error::Invalid("the start does not parse".to_owned())),
            (Some(_), Some(at)) => start(&at)?,
        },
    };
    match invalid(&draft) {
        Some(reason) => Err(Error::Invalid(reason)),
        None => Ok(draft),
    }
}

/// The `source_ref` of event `uid` of the file at `path`: the JSON array `[path, uid]`, which no two events share.
fn calendar_ref(path: &str, uid: &str) -> String {
    serde_json::json!([path, uid]).to_string()
}

/// Keeps event `uid` of the file at `path` and its open intent; an unchanged event changes nothing. Returns the intent's ID, or `None` when unchanged, which `audit` gets before the commit, and whether that intent is the current one.
pub fn calendar_put(
    conn: &mut Connection,
    (path, uid): (&str, &str),
    ics: &str,
    now: i64,
    audit: impl FnOnce(Option<u64>) -> Result<(), Error>,
) -> Result<(Option<u64>, bool), Error> {
    if !path.starts_with('/') || uid.is_empty() {
        return Err(Error::Invalid(
            "the path is not absolute or the UID is empty".to_owned(),
        ));
    }
    let draft = event(ics, uid)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let kept: Option<String> = tx
        .query_row(
            "SELECT ics FROM calendar WHERE path = ?1 AND uid = ?2",
            [path, uid],
            |row| row.get(0),
        )
        .optional()
        .map_err(sql)?;
    if kept.as_deref() == Some(ics) {
        return audit(None).map(|()| (None, false));
    }
    tx.execute(
        "INSERT INTO calendar (path, uid, ics) VALUES (?1, ?2, ?3) ON CONFLICT (path, uid) DO UPDATE SET ics = excluded.ics",
        [path, uid, ics],
    )
    .map_err(sql)?;
    let reference = calendar_ref(path, uid);
    let at = match tx
        .query_row(
            "SELECT id FROM intents WHERE source_kind = 'calendar' AND source_ref = ?1",
            [&reference],
            |row| row.get::<_, i64>(0),
        )
        .optional()
        .map_err(sql)?
    {
        Some(at) => {
            tx.execute(
                "UPDATE intents SET title = ?1, detail = ?2, due = ?3, updated_at = ?4 WHERE id = ?5",
                params![draft.title.trim(), draft.detail, due(&draft), now, at],
            )
            .map_err(sql)?;
            at
        }
        None => insert(&tx, &draft, "open", ("calendar", &reference), now)?,
    };
    let is_current = current(&tx)? == id(at);
    audit(Some(id(at)))?;
    tx.commit().map_err(sql)?;
    Ok((Some(id(at)), is_current))
}

/// Forgets event `uid` of the file at `path` and drops its intent. Returns the intent's ID and the current intent when it changed.
pub fn calendar_remove(
    conn: &mut Connection,
    (path, uid): (&str, &str),
    now: i64,
    audit: impl FnOnce(u64) -> Result<(), Error>,
) -> Result<(u64, Option<u64>), Error> {
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let removed = tx
        .execute(
            "DELETE FROM calendar WHERE path = ?1 AND uid = ?2",
            [path, uid],
        )
        .map_err(sql)?;
    if removed == 0 {
        return Err(Error::NotFound("the event is not kept".to_owned()));
    }
    let at: i64 = tx
        .query_row(
            "SELECT id FROM intents WHERE source_kind = 'calendar' AND source_ref = ?1",
            [calendar_ref(path, uid)],
            |row| row.get(0),
        )
        .map_err(sql)?;
    let changed = status(&tx, at, "dropped", now)?;
    audit(id(at))?;
    tx.commit().map_err(sql)?;
    Ok((id(at), changed))
}

/// Every kept event as `(path, uid)`, by path and UID.
pub fn calendar_list(conn: &Connection) -> Result<Vec<(String, String)>, Error> {
    let mut statement = conn
        .prepare("SELECT path, uid FROM calendar ORDER BY path, uid")
        .map_err(sql)?;
    statement
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .and_then(Iterator::collect)
        .map_err(sql)
}

/// Held while one announcement reads the store and sends, so the last one sent carries the last value committed.
static ANNOUNCING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Tells every listener the current intent as the store holds it now.
pub async fn announce(elyd: &Elyd, connection: &zbus::Connection) -> Result<(), Error> {
    let _one = ANNOUNCING.lock().await;
    let intent = open(elyd).and_then(|conn| current(&conn))?;
    let emitter = SignalEmitter::new(connection, PATH)
        .map_err(|e| Error::failed(format!("the intents signals: {e}")))?;
    zbus::fdo::Properties::properties_changed(
        &emitter,
        zbus::names::InterfaceName::from_static_str_unchecked("org.elyos.Ely.Intents"),
        HashMap::from([("Current", Value::U64(intent))]),
        Cow::Borrowed(&[]),
    )
    .await
    .map_err(|e| Error::failed(format!("announcing the current intent: {e}")))
}

/// A failed announcement as the error of a call whose change is committed.
pub fn stands(e: Error) -> Error {
    Error::Failed(format!("the change is made, but {e}"))
}

/// Announces after `action` committed; a failed announcement fails the call with an `allowed` row saying the change is made.
pub async fn announce_settled(
    recall: &Recall,
    caller: &Caller,
    at: (&str, &str),
    connection: &zbus::Connection,
) -> Result<(), Error> {
    let announced = announce(&recall.elyd, connection).await.map_err(stands);
    recall.settle(caller, at, announced)
}

/// Where JSON failed, without the text it quotes.
fn shape(e: &serde_json::Error) -> String {
    format!(
        "{:?} at line {} column {}",
        e.classify(),
        e.line(),
        e.column()
    )
}

/// What the model answers, validated: an object whose `intents` are objects (serde would also take arrays).
pub fn drafts(answer: &str) -> Result<Vec<Draft>, String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Answer {
        intents: Vec<Draft>,
    }
    let value: serde_json::Value = serde_json::from_str(answer)
        .map_err(|e| format!("the model's answer is not JSON ({})", shape(&e)))?;
    let objects = value
        .get("intents")
        .and_then(serde_json::Value::as_array)
        .is_some_and(|all| all.iter().all(serde_json::Value::is_object));
    if !objects {
        return Err("the model's answer has no list of intent objects".to_owned());
    }
    let answer: Answer = serde_json::from_value(value)
        .map_err(|e| format!("the model's answer is not the intents form ({})", shape(&e)))?;
    match answer.intents.iter().find_map(invalid) {
        Some(reason) => Err(format!("an intent the model drew: {reason}")),
        None => Ok(answer.intents),
    }
}

/// Asks the local chat model which intents `text` shows.
async fn ask(client: &reqwest::Client, model: &str, text: &str) -> Result<Vec<Draft>, String> {
    #[derive(Deserialize)]
    struct Message {
        content: String,
    }
    #[derive(Deserialize)]
    struct Choice {
        message: Message,
    }
    #[derive(Deserialize)]
    struct Completion {
        choices: Vec<Choice>,
    }
    let body = serde_json::json!({
        "model": model,
        "messages": [{"role": "system", "content": PROMPT}, {"role": "user", "content": text}],
        "response_format": {"type": "json_object"},
        "stream": false,
    })
    .to_string();
    let response = client
        .post("http://localhost/v1/chat/completions")
        .header(CONTENT_TYPE, "application/json")
        .body(body)
        .send()
        .await
        .map_err(|e| format!("asking the inference service: {e}"))?;
    let status = response.status();
    if !status.is_success() {
        return Err(format!("the inference service answered with {status}"));
    }
    let bytes = response
        .bytes()
        .await
        .map_err(|e| format!("the inference service's answer: {e}"))?;
    let completion: Completion = serde_json::from_slice(&bytes)
        .map_err(|e| format!("the inference service's answer ({})", shape(&e)))?;
    let first = completion
        .choices
        .into_iter()
        .next()
        .ok_or("the inference service answered no choice")?;
    drafts(&first.message.content)
}

/// Something to draw intents from: the source kind and reference, the application it came from, its text, `Elyd::wiped` when it was written, and the bus connection that announces the current intent.
pub struct Job {
    pub source: (&'static str, String),
    pub app: String,
    pub text: String,
    pub wiped: i64,
    pub connection: zbus::Connection,
}

/// Hands jobs to the one task that draws intents with the local chat model.
#[derive(Clone)]
pub struct Drawing(mpsc::Sender<Job>);

impl Drawing {
    pub fn start(recall: &Recall, chat_model: String) -> Self {
        let (send, mut jobs) = mpsc::channel::<Job>(WAITING);
        let recall = recall.clone();
        recall.runtime.clone().spawn(async move {
            while let Some(job) = jobs.recv().await {
                if let Err(e) = draw(&recall, &chat_model, job).await {
                    warn!("elyd: drawing intents: {e}");
                }
            }
        });
        Drawing(send)
    }

    /// Queues `job`; a full queue drops it with a warning.
    pub fn send(&self, job: Job) {
        if let Err(e) = self.0.try_send(job) {
            warn!("elyd: an intents job is dropped: {e}");
        }
    }
}

async fn draw(recall: &Recall, chat_model: &str, job: Job) -> Result<(), String> {
    let (kind, reference) = &job.source;
    let drafts = ask(&recall.inference, chat_model, &job.text).await?;
    if drafts.is_empty() {
        info!("elyd: no intent in a {kind} of {}", job.app);
        return Ok(());
    }
    let elyd = &recall.elyd;
    let _gate = elyd.gate.read().await;
    // Drawn from what Wipe emptied, so it stays out of the new store.
    if elyd.wiped.load(Ordering::SeqCst) != job.wiped {
        info!("elyd: dropped intents drawn before /ely was wiped");
        return Ok(());
    }
    let (kept, changed) = open(elyd)
        .and_then(|mut conn| note(&mut conn, &drafts, (kind, reference), now_ms()))
        .map_err(|e| e.to_string())?;
    info!(
        "elyd: drew intents {kept:?} from a {kind} of {}, current {changed:?}",
        job.app
    );
    if changed.is_some() {
        announce(elyd, &job.connection)
            .await
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub struct Intents(pub Recall);

impl Intents {
    fn elyd(&self) -> &Arc<Elyd> {
        &self.0.elyd
    }

    /// Settles a call as `Recall::settle` does; a missing intent is audited as a refusal, as `Memory.Edit` does.
    fn settle<T>(
        &self,
        caller: &Caller,
        (action, target): (&str, &str),
        done: Result<T, Error>,
    ) -> Result<T, Error> {
        if let Err(Error::NotFound(message)) = &done {
            self.elyd()
                .append(caller, action, target, "denied", message)?;
        }
        self.0.settle(caller, (action, target), done)
    }
}

fn targets(ids: &[u64]) -> String {
    ids.iter().map(u64::to_string).collect::<Vec<_>>().join(",")
}

#[interface(name = "org.elyos.Ely.Intents")]
impl Intents {
    async fn list(
        &self,
        statuses: Vec<String>,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<Row>, Error> {
        let elyd = self.elyd();
        let _gate = elyd.gate.read().await;
        let caller = elyd.caller(&header);
        let action = "Intents.List";
        elyd.check(&caller, "intents.read", action, "")?;
        let done = open(elyd)
            .and_then(|conn| list(&conn, &statuses))
            .and_then(|rows| {
                let ids: Vec<u64> = rows.iter().map(|row| row.0).collect();
                elyd.audit(&caller, action, &targets(&ids), &statuses.join(","))?;
                Ok(rows)
            });
        self.0.settle(&caller, (action, ""), done)
    }

    async fn add(
        &self,
        title: String,
        detail: String,
        due: i64,
        parent: u64,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<u64, Error> {
        let elyd = self.elyd();
        let _gate = elyd.gate.read().await;
        let caller = elyd.caller(&header);
        let action = "Intents.Add";
        elyd.check(&caller, "intents.write", action, "")?;
        let draft = Draft { title, detail, due };
        let change = serde_json::json!({"title": draft.title, "detail": draft.detail, "due": due, "parent": parent}).to_string();
        let done = open(elyd).and_then(|mut conn| {
            add(&mut conn, &draft, parent, now_ms(), |intent| {
                elyd.audit(&caller, action, &intent.to_string(), &change)
            })
        });
        let intent = self.settle(&caller, (action, ""), done)?;
        info!("elyd: {} added intent {intent}", caller.app);
        Ok(intent)
    }

    async fn update(
        &self,
        id: u64,
        title: String,
        detail: String,
        due: i64,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let elyd = self.elyd();
        let _gate = elyd.gate.read().await;
        let caller = elyd.caller(&header);
        let (action, target) = ("Intents.Update", id.to_string());
        elyd.check(&caller, "intents.write", action, &target)?;
        let draft = Draft { title, detail, due };
        let change = serde_json::json!({"title": draft.title, "detail": draft.detail, "due": due})
            .to_string();
        let done = open(elyd).and_then(|mut conn| {
            update(&mut conn, id, &draft, now_ms(), || {
                elyd.audit(&caller, action, &target, &change)
            })
        });
        let is_current = self.settle(&caller, (action, &target), done)?;
        info!("elyd: {} updated intent {id}", caller.app);
        if is_current {
            announce_settled(&self.0, &caller, (action, &target), connection).await?;
        }
        Ok(())
    }

    async fn set_status(
        &self,
        id: u64,
        status: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let elyd = self.elyd();
        let _gate = elyd.gate.read().await;
        let caller = elyd.caller(&header);
        let (action, target) = ("Intents.SetStatus", id.to_string());
        elyd.check(&caller, "intents.write", action, &target)?;
        let change = serde_json::json!({ "status": status }).to_string();
        let done = open(elyd).and_then(|mut conn| {
            set_status(&mut conn, id, &status, now_ms(), || {
                elyd.audit(&caller, action, &target, &change)
            })
        });
        let changed = self.settle(&caller, (action, &target), done)?;
        info!(
            "elyd: {} set intent {id} {status}, current {changed:?}",
            caller.app
        );
        match changed {
            Some(_) => announce_settled(&self.0, &caller, (action, &target), connection).await,
            None => Ok(()),
        }
    }

    #[zbus(property)]
    async fn current(&self, #[zbus(header)] header: Option<Header<'_>>) -> zbus::fdo::Result<u64> {
        let header = header.ok_or_else(|| {
            zbus::fdo::Error::Failed("Current is read only through the bus".to_owned())
        })?;
        let elyd = self.elyd();
        let _gate = elyd.gate.read().await;
        let caller = elyd.caller(&header);
        let action = "Intents.Current";
        let done = elyd
            .check(&caller, "intents.read", action, "")
            .and_then(|()| {
                let intent = open(elyd).and_then(|conn| current(&conn));
                self.0.settle(&caller, (action, ""), intent)
            })
            .and_then(|intent| {
                elyd.audit(&caller, action, &intent.to_string(), "")?;
                Ok(intent)
            });
        done.map_err(|e| match e {
            Error::Denied(reason) => zbus::fdo::Error::AccessDenied(reason),
            other => zbus::fdo::Error::Failed(other.to_string()),
        })
    }
}

#[cfg(test)]
#[path = "intents_tests.rs"]
mod tests;
