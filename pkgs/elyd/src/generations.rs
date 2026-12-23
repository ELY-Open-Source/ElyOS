//! The generations of `/ely/evolution`: layers, proposals, evaluation cases, and committing and undoing changes (docs/ely-data.md section 8, TASKS.md D64).

use crate::bus::{Error, now_ms};
use crate::memory::{self, Row};
use crate::models;
use crate::store::{self, EVOLUTION, MEMORY, MODELS};
use log::{info, warn};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::Deserialize;
use std::collections::HashMap;
use std::path::Path;

/// The four layers (PRD 3).
pub const LAYERS: [&str; 4] = ["L1", "L2", "L3", "L4"];
/// Whether each layer without a row in `layers` is on (docs/ely-data.md section 8).
const LAYERS_ON: [bool; 4] = [true, true, true, false];
pub fn sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("evolution.sqlite: {e}"))
}

pub fn memory_sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("memory.sqlite: {e}"))
}

fn open_models(root: &Path) -> Result<Connection, Error> {
    MODELS
        .path(root, now_ms())
        .and_then(|path| MODELS.open(&path))
        .map_err(Error::failed)
}

fn models_sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("models.sqlite: {e}"))
}

pub fn open(root: &Path) -> Result<Connection, Error> {
    EVOLUTION
        .path(root, now_ms())
        .and_then(|path| EVOLUTION.open(&path))
        .map_err(Error::failed)
}

pub fn open_memory(root: &Path) -> Result<Connection, Error> {
    MEMORY
        .path(root, now_ms())
        .and_then(|path| MEMORY.open(&path))
        .map_err(Error::failed)
}

/// Each layer and whether it is on.
pub fn layers(conn: &Connection) -> Result<Vec<(String, bool)>, Error> {
    LAYERS
        .iter()
        .zip(LAYERS_ON)
        .map(|(layer, on)| {
            let set: Option<bool> = conn
                .query_row(
                    "SELECT enabled FROM layers WHERE layer = ?1",
                    [layer],
                    |row| row.get(0),
                )
                .optional()
                .map_err(sql)?;
            Ok(((*layer).to_owned(), set.unwrap_or(on)))
        })
        .collect()
}

/// Whether `layer` is on.
pub fn on(conn: &Connection, layer: &str) -> Result<bool, Error> {
    Ok(layers(conn)?
        .into_iter()
        .any(|(found, on)| found == layer && on))
}

pub fn set_layer(conn: &Connection, layer: &str, enabled: bool) -> Result<(), Error> {
    if !LAYERS.contains(&layer) {
        return Err(Error::Invalid(format!("{layer} is not one of L1 to L4")));
    }
    conn.execute(
        "INSERT INTO layers (layer, enabled) VALUES (?1, ?2) ON CONFLICT (layer) DO UPDATE SET enabled = excluded.enabled",
        params![layer, enabled],
    )
    .map_err(sql)?;
    Ok(())
}

/// A generation as `Generations` gives it: `(id, parent, created_at, summary, scored, score, state)`.
pub type Generation = (u64, u64, i64, String, bool, f64, String);

fn id(value: i64) -> Result<u64, Error> {
    u64::try_from(value).map_err(|_| Error::failed(format!("evolution.sqlite: ID {value}")))
}

pub fn generations(conn: &Connection) -> Result<Vec<Generation>, Error> {
    let mut statement = conn
        .prepare("SELECT id, COALESCE(parent, 0), created_at, summary, score, state FROM generations ORDER BY id")
        .map_err(sql)?;
    let rows = statement
        .query_map([], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get::<_, Option<f64>>(4)?,
                row.get(5)?,
            ))
        })
        .map_err(sql)?;
    rows.map(|row| {
        let (generation, parent, created_at, summary, score, state) = row.map_err(sql)?;
        Ok((
            id(generation)?,
            id(parent)?,
            created_at,
            summary,
            score.is_some(),
            score.unwrap_or(0.0),
            state,
        ))
    })
    .collect()
}

pub fn current(conn: &Connection) -> Result<i64, Error> {
    conn.query_row(
        "SELECT id FROM generations WHERE state = 'current'",
        [],
        |row| row.get(0),
    )
    .map_err(sql)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Body {
    summary: String,
    changes: Vec<serde_json::Value>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Change {
    target: String,
    after: serde_json::Value,
}

/// A memory a proposal writes.
#[derive(Deserialize, Debug, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Written {
    pub kind: String,
    pub scope: String,
    pub text: String,
    pub source_kind: String,
    pub source_ref: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Value {
    value: String,
}

/// One change of a proposal: a memory (`None`: a new one) and what it becomes (`None`: deleted), a profile key and its value, or a LoRA adapter and whether it is the active one.
#[derive(Debug, PartialEq)]
pub enum Edit {
    Memory(Option<i64>, Option<Written>),
    Profile(String, Option<String>),
    Model(String, bool),
}

/// `value` as `T` when it is a JSON object; serde would also take an array for a struct.
fn object<T: serde::de::DeserializeOwned>(
    what: &str,
    value: serde_json::Value,
) -> Result<T, String> {
    if !value.is_object() {
        return Err(format!("{what} is no JSON object"));
    }
    serde_json::from_value(value).map_err(|e| format!("{what} is not its object's form: {e}"))
}

/// What a change of `target` makes it: `None` for a JSON `null`, a deletion.
fn after<T: serde::de::DeserializeOwned>(
    target: &str,
    value: serde_json::Value,
) -> Result<Option<T>, String> {
    if value.is_null() {
        return Ok(None);
    }
    object(&format!("the change of {target}"), value).map(Some)
}

/// `written` unless its kind, source kind or text is one `Memory.Add` and `memory.sqlite` refuse.
fn checked(target: &str, written: Option<Written>) -> Result<Option<Written>, String> {
    match &written {
        Some(found) if !memory::KINDS.contains(&found.kind.as_str()) => {
            Err(format!("the change of {target} has no memory kind"))
        }
        Some(found) if !memory::SOURCES.contains(&found.source_kind.as_str()) => {
            Err(format!("the change of {target} has no memory source kind"))
        }
        Some(found) if found.text.trim().is_empty() => {
            Err(format!("the change of {target} has an empty text"))
        }
        _ => Ok(written),
    }
}

/// A proposal's summary and changes, or why its body is no proposal (docs/ely-data.md section 8).
pub fn edits(body: &str) -> Result<(String, Vec<Edit>), String> {
    let body: serde_json::Value = serde_json::from_str(body)
        .map_err(|e| format!("the body is no proposal ({})", crate::intents::shape(&e)))?;
    let body: Body = object("the body", body)?;
    if body.changes.is_empty() {
        return Err("the proposal changes nothing".to_owned());
    }
    let edits = body
        .changes
        .into_iter()
        .map(|change| {
            let change: Change = object("a change", change)?;
            let target = change.target.as_str();
            match target.split_once(':') {
                None if target == "memory" => {
                    match checked(target, after(target, change.after)?)? {
                        Some(written) => Ok(Edit::Memory(None, Some(written))),
                        None => Err("a new memory is null".to_owned()),
                    }
                }
                Some(("memory", id)) => {
                    let id = id
                        .parse::<i64>()
                        .ok()
                        .filter(|id| *id > 0)
                        .ok_or_else(|| format!("{target} names no memory"))?;
                    Ok(Edit::Memory(
                        Some(id),
                        checked(target, after(target, change.after)?)?,
                    ))
                }
                Some(("profile", key)) if !key.is_empty() => Ok(Edit::Profile(
                    key.to_owned(),
                    after::<Value>(target, change.after)?.map(|value| value.value),
                )),
                Some(("model", sha256))
                    if sha256.len() == 64
                        && sha256
                            .bytes()
                            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) =>
                {
                    let active: models::Active =
                        object(&format!("the change of {target}"), change.after)?;
                    Ok(Edit::Model(sha256.to_owned(), active.active))
                }
                _ => Err(format!("{target} is no target a proposal can change")),
            }
        })
        .collect::<Result<_, String>>()?;
    Ok((body.summary, edits))
}

/// Refuses as `Invalid` a memory `edits` write whose source is not the user or a journal entry of its kind (docs/ely-data.md section 5).
pub fn sourced(journal: &Path, edits: &[Edit]) -> Result<(), Error> {
    for edit in edits {
        let Edit::Memory(_, Some(written)) = edit else {
            continue;
        };
        let (kind, at) = (written.source_kind.as_str(), written.source_ref.as_str());
        let entries: &[&str] = match kind {
            "user" if at == "user" => continue,
            "conversation" => &["user", "assistant"],
            "terminal" => &["terminal"],
            _ => &[],
        };
        let invalid = || {
            Error::Invalid(format!(
                "a {kind} memory's source {at:?} is no entry of its kind"
            ))
        };
        if entries.is_empty() || store::reference(at).is_err() {
            return Err(invalid());
        }
        match store::entry(journal, at).map_err(Error::failed)? {
            Some((found, ..)) if entries.contains(&found.as_str()) => {}
            _ => return Err(invalid()),
        }
    }
    Ok(())
}

/// Every memory of `conn` by ID, to tell whether the store changed.
pub fn snapshot(conn: &Connection) -> Result<Vec<(i64, Row)>, Error> {
    let failed = |e| Error::failed(format!("{}: {e}", conn.path().unwrap_or("memories")));
    conn.prepare(
        "SELECT id, kind, scope, text, source_kind, source_ref, created_at, updated_at, generation FROM memories ORDER BY id",
    )
    .map_err(failed)?
    .query_map([], |row| {
        Ok((
            row.get(0)?,
            Row {
                kind: row.get(1)?,
                scope: row.get(2)?,
                text: row.get(3)?,
                source_kind: row.get(4)?,
                source_ref: row.get(5)?,
                created_at: row.get(6)?,
                updated_at: row.get(7)?,
                generation: row.get(8)?,
            },
        ))
    })
    .map_err(failed)?
    .collect::<Result<_, _>>()
    .map_err(failed)
}

/// A change as `changes` records it: its target and the object before and after, as JSON.
type Recorded = (String, Option<String>, Option<String>);

fn json<T: serde::Serialize>(value: &T) -> Result<String, Error> {
    serde_json::to_string(value).map_err(|e| Error::failed(format!("a change as JSON: {e}")))
}

/// Applies the memory edits of `edits` to `conn` stamped `(now, generation)`, each with its vector from `vectors`; the profile and model edits are left `None`.
pub fn apply_memory(
    conn: &Connection,
    edits: &[Edit],
    vectors: &[Option<Vec<f32>>],
    (now, generation): (i64, i64),
) -> Result<Vec<Option<Recorded>>, Error> {
    edits
        .iter()
        .zip(vectors)
        .map(|(edit, vector)| {
            let Edit::Memory(key, written) = edit else {
                return Ok(None);
            };
            let before = key.map(|key| memory::row(conn, key)).transpose()?;
            let before = match (key, before) {
                (Some(key), None | Some(None)) => {
                    return Err(Error::NotFound(format!("no memory {key}")));
                }
                (_, found) => found.flatten(),
            };
            let after = written.as_ref().map(|written| Row {
                kind: written.kind.clone(),
                scope: written.scope.clone(),
                text: written.text.clone(),
                source_kind: written.source_kind.clone(),
                source_ref: written.source_ref.clone(),
                created_at: before.as_ref().map_or(now, |before| before.created_at),
                updated_at: now,
                generation,
            });
            let key = match (&after, vector) {
                (Some(row), Some(vector)) => memory::put(conn, *key, row, Some(vector))?,
                (None, _) => {
                    let key = key.expect("a change deleting a memory names it");
                    memory::remove(conn, key)?;
                    key
                }
                (Some(_), None) => unreachable!("every memory written has a vector"),
            };
            Ok(Some((
                format!("memory:{key}"),
                before.as_ref().map(json).transpose()?,
                after.as_ref().map(json).transpose()?,
            )))
        })
        .collect()
}

#[derive(serde::Serialize, Deserialize)]
struct Profiled {
    value: String,
    generation: i64,
}

/// Sets or deletes profile `key` as of `generation` and records the change.
fn apply_profile(
    conn: &Connection,
    key: &str,
    value: Option<&str>,
    generation: i64,
) -> Result<Recorded, Error> {
    let before: Option<Profiled> = conn
        .query_row(
            "SELECT value, generation FROM profile WHERE key = ?1",
            [key],
            |row| {
                Ok(Profiled {
                    value: row.get(0)?,
                    generation: row.get(1)?,
                })
            },
        )
        .optional()
        .map_err(sql)?;
    let after = value.map(|value| Profiled {
        value: value.to_owned(),
        generation,
    });
    restore_profile(conn, key, after.as_ref())?;
    Ok((
        format!("profile:{key}"),
        before.as_ref().map(json).transpose()?,
        after.as_ref().map(json).transpose()?,
    ))
}

fn restore_profile(conn: &Connection, key: &str, value: Option<&Profiled>) -> Result<(), Error> {
    match value {
        Some(value) => conn.execute(
            "INSERT INTO profile (key, value, generation) VALUES (?1, ?2, ?3) ON CONFLICT (key) DO UPDATE SET value = excluded.value, generation = excluded.generation",
            params![key, value.value, value.generation],
        ),
        None => conn.execute("DELETE FROM profile WHERE key = ?1", [key]),
    }
    .map_err(sql)?;
    Ok(())
}

/// The cosine similarity of `a` and `b`.
pub fn cosine(a: &[f32], b: &[f32]) -> Result<f64, String> {
    if a.len() != b.len() {
        return Err(format!("vectors of {} and {} dimensions", a.len(), b.len()));
    }
    let (mut dot, mut aa, mut bb) = (0.0f64, 0.0f64, 0.0f64);
    for (x, y) in a.iter().zip(b) {
        let (x, y) = (f64::from(*x), f64::from(*y));
        dot += x * y;
        aa += x * x;
        bb += y * y;
    }
    if aa == 0.0 || bb == 0.0 {
        return Err("a vector of length zero".to_owned());
    }
    Ok(dot / (aa.sqrt() * bb.sqrt()))
}

pub fn mean(scores: &[f64]) -> f64 {
    scores.iter().sum::<f64>() / scores.len() as f64
}

#[derive(Deserialize)]
struct Signal {
    entry: String,
    signal: String,
}

/// Turns the signals written since the last scan into evaluation cases: an `adopted` reply becomes one, an `edited` or `rejected` one stops being one (docs/ely-data.md section 8).
pub fn scan(journal: &Path, conn: &mut Connection) -> Result<(), Error> {
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let scanned: Option<String> = tx
        .query_row(
            "SELECT value FROM meta WHERE key = 'eval_scanned'",
            [],
            |row| row.get(0),
        )
        .optional()
        .map_err(sql)?;
    let signals = store::signals_after(journal, scanned.as_deref()).map_err(Error::failed)?;
    let Some((last, _)) = signals.last() else {
        return Ok(());
    };
    for (reference, body) in &signals {
        let signal: Signal = serde_json::from_str(body).map_err(|e| {
            Error::failed(format!(
                "the signal {reference} is none ({})",
                crate::intents::shape(&e)
            ))
        })?;
        match signal.signal.as_str() {
            "adopted" => {
                let known: bool = tx
                    .query_row(
                        "SELECT EXISTS (SELECT 1 FROM eval_cases WHERE source_ref = ?1)",
                        [&signal.entry],
                        |row| row.get(0),
                    )
                    .map_err(sql)?;
                if known {
                    continue;
                }
                match case(journal, &signal.entry)? {
                    Some((input, expected)) => {
                        tx.execute(
                            "INSERT INTO eval_cases (source_ref, input, expected, created_at) VALUES (?1, ?2, ?3, ?4)",
                            params![signal.entry, input, expected, now_ms()],
                        )
                        .map_err(sql)?;
                    }
                    None => warn!(
                        "elyd: the adopted reply {} has no question before it in its session",
                        signal.entry
                    ),
                }
            }
            "edited" | "rejected" => {
                for table in ["proposal_evals", "eval_results"] {
                    tx.execute(
                        &format!("DELETE FROM {table} WHERE eval_case IN (SELECT id FROM eval_cases WHERE source_ref = ?1)"),
                        [&signal.entry],
                    )
                    .map_err(sql)?;
                }
                tx.execute(
                    "DELETE FROM eval_cases WHERE source_ref = ?1",
                    [&signal.entry],
                )
                .map_err(sql)?;
            }
            _ => {}
        }
    }
    tx.execute(
        "INSERT INTO meta (key, value) VALUES ('eval_scanned', ?1) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        [last],
    )
    .map_err(sql)?;
    tx.commit().map_err(sql)
}

/// The question and the reply of the `assistant` entry `reply`: the last `user` entry before it in its session.
fn case(journal: &Path, reply: &str) -> Result<Option<(String, String)>, Error> {
    let Some((kind, app, session, expected)) =
        store::entry(journal, reply).map_err(Error::failed)?
    else {
        return Ok(None);
    };
    if kind != "assistant" {
        return Ok(None);
    }
    let entries = store::session_entries(journal, &app, &session).map_err(Error::failed)?;
    let question = entries
        .iter()
        .position(|entry| entry.reference == reply)
        .and_then(|at| {
            entries[..at]
                .iter()
                .rev()
                .find(|entry| entry.kind == "user")
        });
    Ok(question.map(|question| (question.body.clone(), expected)))
}

/// An evaluation case and the application whose turn it came from.
pub struct Case {
    pub id: i64,
    pub app: String,
    pub input: String,
    pub expected: String,
}

pub fn cases(journal: &Path, conn: &Connection) -> Result<Vec<Case>, Error> {
    let mut statement = conn
        .prepare("SELECT id, source_ref, input, expected FROM eval_cases ORDER BY id")
        .map_err(sql)?;
    let rows = statement
        .query_map([], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, String>(1)?,
                row.get(2)?,
                row.get(3)?,
            ))
        })
        .map_err(sql)?;
    rows.map(|row| {
        let (id, source, input, expected) = row.map_err(sql)?;
        let (_, app, _, _) = store::entry(journal, &source)
            .map_err(Error::failed)?
            .ok_or_else(|| {
                Error::failed(format!("the evaluation case {id}'s reply {source} is gone"))
            })?;
        Ok(Case {
            id,
            app,
            input,
            expected,
        })
    })
    .collect()
}

/// The pending proposals of the layers that are on, as `(id, layer, body)`.
pub fn pending(conn: &Connection) -> Result<Vec<(i64, String, String)>, Error> {
    let on: Vec<String> = layers(conn)?
        .into_iter()
        .filter_map(|(layer, on)| on.then_some(layer))
        .collect();
    let mut statement = conn
        .prepare("SELECT id, layer, body FROM proposals WHERE status = 'pending' ORDER BY id")
        .map_err(sql)?;
    let rows = statement
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
        .map_err(sql)?
        .collect::<Result<Vec<(i64, String, String)>, _>>()
        .map_err(sql)?;
    Ok(rows
        .into_iter()
        .filter(|(_, layer, _)| on.contains(layer))
        .collect())
}

pub fn discard(conn: &Connection, proposals: &[i64]) -> Result<(), Error> {
    for proposal in proposals {
        conn.execute(
            "UPDATE proposals SET status = 'discarded' WHERE id = ?1",
            [proposal],
        )
        .map_err(sql)?;
    }
    Ok(())
}

/// The edits of one proposal with the vectors of the memories they write.
pub type Applied<'a> = (&'a [Edit], &'a [Option<Vec<f32>>]);

/// A change a rollback undoes, as `(target, before, after)`.
pub type Undo = (String, Option<String>, Option<String>);

/// A proposal that passed alone: its ID, layer, summary, edits and their vectors.
pub type Passing = (i64, String, String, Vec<Edit>, Vec<Option<Vec<f32>>>);

pub fn memory_row(target: &str, before: &str) -> Result<Row, Error> {
    serde_json::from_str(before).map_err(|e| Error::failed(format!("the change of {target}: {e}")))
}

/// The generations a rollback to `to` undoes, the current one first, and their changes in the order to undo them.
pub fn plan(root: &Path, to: i64) -> Result<(Vec<i64>, Vec<Undo>), Error> {
    let conn = open(root)?;
    let exists: bool = conn
        .query_row(
            "SELECT EXISTS (SELECT 1 FROM generations WHERE id = ?1)",
            [to],
            |row| row.get(0),
        )
        .map_err(sql)?;
    if !exists {
        return Err(Error::NotFound(format!("no generation {to}")));
    }
    let mut chain = vec![current(&conn)?];
    while let Some(parent) = conn
        .query_row(
            "SELECT parent FROM generations WHERE id = ?1",
            [chain[chain.len() - 1]],
            |row| row.get::<_, Option<i64>>(0),
        )
        .map_err(sql)?
    {
        chain.push(parent);
    }
    let at = chain
        .iter()
        .skip(1)
        .position(|generation| *generation == to)
        .ok_or_else(|| {
            Error::Invalid(format!("generation {to} is no ancestor of the current one"))
        })?;
    let undone = chain[..=at].to_vec();
    let mut changes = Vec::new();
    let mut statement = conn
        .prepare("SELECT target, before, after FROM changes WHERE generation = ?1 ORDER BY id DESC")
        .map_err(sql)?;
    for generation in &undone {
        let rows = statement
            .query_map([generation], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?))
            })
            .map_err(sql)?;
        for row in rows {
            changes.push(row.map_err(sql)?);
        }
    }
    Ok((undone, changes))
}

/// Takes `/ely` back to `to`, an ancestor of the current generation, undoing the generations after it; its summary. Memories come back without a vector (docs/ely-data.md section 8).
pub fn rollback(root: &Path, to: i64) -> Result<String, Error> {
    let (undone, changes) = plan(root, to)?;
    let summary = restore(root, to, &undone, &changes)?;
    info!("elyd: rolled back to generation {to}, undoing {undone:?}");
    Ok(summary)
}

/// Puts every object of `restored` back as it was, marks `undone` rolled back and `to` current; the summary of `to`.
pub fn restore(root: &Path, to: i64, undone: &[i64], restored: &[Undo]) -> Result<String, Error> {
    let named: i64 = open(root)?
        .query_row(
            "SELECT COALESCE(MAX(CAST(substr(target, 8) AS INTEGER)), 0) FROM changes WHERE target LIKE 'memory:%'",
            [],
            |row| row.get(0),
        )
        .map_err(sql)?;
    let mut memories = open_memory(root)?;
    let tx = memories
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(memory_sql)?;
    // Where a memory put back under a new ID went, by its old ID and `created_at`: later undos of it follow it there.
    let mut moved: HashMap<(i64, i64), i64> = HashMap::new();
    for (target, before, after) in restored {
        let Some(key) = target.strip_prefix("memory:") else {
            continue;
        };
        let key: i64 = key
            .parse()
            .map_err(|_| Error::failed(format!("{target} names no memory")))?;
        let left = after
            .as_deref()
            .map(|after| memory_row(target, after))
            .transpose()?;
        let at = left
            .as_ref()
            .and_then(|left| moved.get(&(key, left.created_at)).copied())
            .unwrap_or(key);
        // A memory created at another time took the ID since; it stays, and the one undone gets a new ID.
        let ours = match (memory::row(&tx, at)?, &left) {
            (None, _) => true,
            (Some(found), Some(left)) => found.created_at == left.created_at,
            (Some(_), None) => false,
        };
        match before {
            Some(before) => {
                let row = memory_row(target, before)?;
                // A new ID is one no change names: memories of one batch share their `created_at`, so an ID one of them had would name two.
                let at = if ours {
                    at
                } else {
                    tx.query_row(
                        "SELECT MAX(COALESCE(MAX(id), 0), ?1) + 1 FROM memories",
                        [named],
                        |row| row.get(0),
                    )
                    .map_err(memory_sql)?
                };
                let put = memory::put(&tx, Some(at), &row, None)?;
                if put != key {
                    moved.insert((key, row.created_at), put);
                }
                if !ours {
                    info!(
                        "elyd: memory {key} is another one now; {target} comes back as memory {put}"
                    );
                }
            }
            None if ours => memory::remove(&tx, at)?,
            None => {}
        }
    }
    tx.commit().map_err(memory_sql)?;
    let mut models_conn = open_models(root)?;
    let modeled = models_conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(models_sql)?;
    for (target, before, ..) in restored {
        if let Some(sha256) = target.strip_prefix("model:") {
            let before: models::Active = before
                .as_deref()
                .map(serde_json::from_str)
                .transpose()
                .map_err(|e| Error::failed(format!("the change of {target}: {e}")))?
                .ok_or_else(|| {
                    Error::failed(format!("the change of {target} has no state before it"))
                })?;
            models::put_active(&modeled, sha256, before.active).map_err(Error::failed)?;
        }
    }
    modeled.commit().map_err(models_sql)?;
    let mut conn = open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    for (target, before, ..) in restored {
        if let Some(key) = target.strip_prefix("profile:") {
            let before: Option<Profiled> = before
                .as_deref()
                .map(serde_json::from_str)
                .transpose()
                .map_err(|e| Error::failed(format!("the change of {target}: {e}")))?;
            restore_profile(&tx, key, before.as_ref())?;
        }
        if let Some(name) = target.strip_prefix("skill:") {
            crate::promote::restore(root, name, before.as_deref(), to)?;
        }
    }
    for generation in undone {
        tx.execute(
            "UPDATE generations SET state = 'rolled_back' WHERE id = ?1",
            [generation],
        )
        .map_err(sql)?;
    }
    tx.execute(
        "UPDATE generations SET state = 'current' WHERE id = ?1",
        [to],
    )
    .map_err(sql)?;
    for ((key, created_at), put) in &moved {
        tx.execute(
            "UPDATE changes SET target = ?2 WHERE target = ?1 AND generation IN (SELECT id FROM generations WHERE state != 'rolled_back') AND ?3 IN (json_extract(before, '$.created_at'), json_extract(after, '$.created_at'))",
            params![format!("memory:{key}"), format!("memory:{put}"), created_at],
        )
        .map_err(sql)?;
    }
    let summary = tx
        .query_row(
            "SELECT summary FROM generations WHERE id = ?1",
            [to],
            |row| row.get(0),
        )
        .map_err(sql)?;
    tx.commit().map_err(sql)?;
    Ok(summary)
}

/// Writes `passing` as the new generation after `current`, with `(cases, scores, whole)`, unless a layer of theirs is off now (`None`) or the memories are no longer `base`, the ones evaluated; its ID and summary. The transactions are all open before any commits: `memory.sqlite`, `models.sqlite`, then `evolution.sqlite`.
pub fn commit(
    root: &Path,
    current: i64,
    passing: &[Passing],
    base: &[(i64, Row)],
    (cases, scores, whole): (&[&Case], &[f64], f64),
) -> Result<Option<(i64, String)>, Error> {
    let mut conn = open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    for (id, layer, ..) in passing {
        if !on(&tx, layer)? {
            info!("elyd: layer {layer} of proposal {id} is off now; the proposals stay pending");
            return Ok(None);
        }
    }
    let next: i64 = tx
        .query_row(
            "SELECT COALESCE(MAX(id), 0) + 1 FROM generations",
            [],
            |row| row.get(0),
        )
        .map_err(sql)?;
    let now = now_ms();
    let mut memories = open_memory(root)?;
    let written = memories
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(memory_sql)?;
    if snapshot(&written)? != base {
        return Err(Error::failed(
            "memory.sqlite changed while the proposals were evaluated together".to_owned(),
        ));
    }
    let recorded = passing
        .iter()
        .map(|(_, _, _, edits, vectors)| apply_memory(&written, edits, vectors, (now, next)))
        .collect::<Result<Vec<_>, _>>()?;
    let mut models_conn = open_models(root)?;
    let modeled = models_conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(models_sql)?;
    let summary = passing
        .iter()
        .map(|passed| passed.2.as_str())
        .collect::<Vec<_>>()
        .join("\n");
    tx.execute(
        "UPDATE generations SET state = 'past' WHERE state = 'current'",
        [],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (?1, ?2, ?3, ?4, ?5, 'current')",
        params![next, current, now, summary, whole],
    )
    .map_err(sql)?;
    for ((id, layer, _, edits, _), recorded) in passing.iter().zip(recorded) {
        for (edit, change) in edits.iter().zip(recorded) {
            let made = match (edit, change) {
                (_, Some(change)) => vec![change],
                (Edit::Profile(key, value), None) => {
                    vec![apply_profile(&tx, key, value.as_deref(), next)?]
                }
                (Edit::Model(sha256, active), None) => {
                    models::activate(&modeled, sha256, *active).map_err(Error::failed)?
                }
                (Edit::Memory(..), None) => unreachable!("every memory edit is recorded"),
            };
            for (target, before, after) in made {
                tx.execute(
                    "INSERT INTO changes (generation, layer, target, before, after) VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![next, layer, target, before, after],
                )
                .map_err(sql)?;
            }
        }
        tx.execute(
            "UPDATE proposals SET status = 'accepted' WHERE id = ?1",
            [id],
        )
        .map_err(sql)?;
    }
    for (case, score) in cases.iter().zip(scores) {
        tx.execute(
            "INSERT INTO eval_results (generation, eval_case, score) VALUES (?1, ?2, ?3)",
            params![next, case.id, score],
        )
        .map_err(sql)?;
    }
    written.commit().map_err(memory_sql)?;
    modeled.commit().map_err(models_sql)?;
    tx.commit().map_err(sql)?;
    Ok(Some((next, summary)))
}

#[cfg(test)]
#[path = "generations_tests.rs"]
mod tests;
