//! `org.elyos.Ely.Memory`: the owner's long-term memories, written, searched, edited and forgotten by scope, each with its source and time (docs/elyd.md section 3, docs/ely-data.md section 5).

use crate::bus::refusal;
use crate::bus::{Caller, Elyd, Error, now_ms};
use crate::store::{self, MEMORY};
use log::info;
use reqwest::header::CONTENT_TYPE;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params, params_from_iter};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::Arc;
use zbus::interface;
use zbus::message::Header;

/// The kinds of memory (docs/ely-data.md section 5).
pub const KINDS: [&str; 4] = ["fact", "preference", "person", "project"];
/// The sources of a memory (docs/ely-data.md section 5).
pub const SOURCES: [&str; 3] = ["conversation", "terminal", "user"];
/// The most memories one `Search` or `List` returns (docs/elyd.md section 3).
pub const LIMIT: u32 = 100;
// The constant of reciprocal rank fusion (Cormack, Clarke and Büttcher 2009).
const FUSION: f64 = 60.0;

/// A memory as `Search` returns it: `(id, scope, kind, text, updated_at)`.
pub type Hit = (u64, String, String, String, i64);
/// A memory as `List` returns it: `(id, kind, text, source_kind, source_ref, updated_at)`.
pub type Listed = (u64, String, String, String, String, i64);

/// A memory to write, without its ID.
pub struct New<'a> {
    pub scope: &'a str,
    pub kind: &'a str,
    pub text: &'a str,
    pub source_kind: &'a str,
    pub source_ref: &'a str,
    pub now: i64,
    pub generation: i64,
    pub vector: &'a [f32],
}

fn sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("memory.sqlite: {e}"))
}

fn blob(vector: &[f32]) -> Vec<u8> {
    vector
        .iter()
        .flat_map(|value| value.to_le_bytes())
        .collect()
}

/// Writes `new` and returns its ID; `audit` runs with that ID before the write commits, and its failure undoes the write.
pub fn add(
    conn: &mut Connection,
    new: &New,
    audit: impl FnOnce(u64) -> Result<(), Error>,
) -> Result<u64, Error> {
    let tx = conn.transaction().map_err(sql)?;
    tx.execute(
        "INSERT INTO memories (kind, scope, text, source_kind, source_ref, created_at, updated_at, generation) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6, ?7)",
        params![new.kind, new.scope, new.text, new.source_kind, new.source_ref, new.now, new.generation],
    )
    .map_err(sql)?;
    let id = tx.last_insert_rowid();
    tx.execute(
        "INSERT INTO memories_fts (rowid, text) VALUES (?1, ?2)",
        params![id, new.text],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO memories_vec (rowid, embedding) VALUES (?1, ?2)",
        params![id, blob(new.vector)],
    )
    .map_err(sql)?;
    let id = u64::try_from(id).map_err(|_| Error::failed(format!("memory.sqlite: ID {id}")))?;
    audit(id)?;
    tx.commit().map_err(sql)?;
    Ok(id)
}

/// The store's key for the D-Bus ID `id`; an ID beyond it names no memory.
pub fn key(id: u64) -> Option<i64> {
    i64::try_from(id).ok()
}

/// The scope and text of memory `id`, or `None` when there is none.
pub fn find(conn: &Connection, id: u64) -> Result<Option<(String, String)>, Error> {
    let Some(key) = key(id) else {
        return Ok(None);
    };
    conn.query_row(
        "SELECT scope, text FROM memories WHERE id = ?1",
        [key],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .optional()
    .map_err(sql)
}

/// Memory `id` read in a write transaction and handed to `allow` (`None` when there is none), so nothing changes it between the decision and the change.
fn take<'c>(
    conn: &'c mut Connection,
    id: u64,
    allow: impl FnOnce(Option<&str>) -> Result<(), Error>,
) -> Result<(rusqlite::Transaction<'c>, i64, String), Error> {
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let found = find(&tx, id)?;
    allow(found.as_ref().map(|(scope, _)| scope.as_str()))?;
    let missing = || Error::NotFound(format!("no memory {id}"));
    let (_, before) = found.ok_or_else(missing)?;
    Ok((tx, key(id).ok_or_else(missing)?, before))
}

/// Replaces the text of memory `id` with `text` and its vector with `vector`, stamped `(now, generation)`, once `allow` lets the change to the memory's scope; `audit` gets the text before and runs before the change commits.
pub fn edit(
    conn: &mut Connection,
    id: u64,
    (text, vector): (&str, &[f32]),
    (now, generation): (i64, i64),
    allow: impl FnOnce(Option<&str>) -> Result<(), Error>,
    audit: impl FnOnce(&str) -> Result<(), Error>,
) -> Result<(), Error> {
    let (tx, key, before) = take(conn, id, allow)?;
    tx.execute(
        "UPDATE memories SET text = ?2, updated_at = ?3, generation = ?4 WHERE id = ?1",
        params![key, text, now, generation],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO memories_fts (memories_fts, rowid, text) VALUES ('delete', ?1, ?2)",
        params![key, before],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO memories_fts (rowid, text) VALUES (?1, ?2)",
        params![key, text],
    )
    .map_err(sql)?;
    tx.execute("DELETE FROM memories_vec WHERE rowid = ?1", [key])
        .map_err(sql)?;
    tx.execute(
        "INSERT INTO memories_vec (rowid, embedding) VALUES (?1, ?2)",
        params![key, blob(vector)],
    )
    .map_err(sql)?;
    audit(&before)?;
    tx.commit().map_err(sql)
}

/// Deletes memory `id` from the table, the full-text index and the vectors once `allow` lets the change to its scope; `audit` gets its text and runs before the deletion commits.
pub fn forget(
    conn: &mut Connection,
    id: u64,
    allow: impl FnOnce(Option<&str>) -> Result<(), Error>,
    audit: impl FnOnce(&str) -> Result<(), Error>,
) -> Result<(), Error> {
    let (tx, key, before) = take(conn, id, allow)?;
    tx.execute("DELETE FROM memories WHERE id = ?1", [key])
        .map_err(sql)?;
    tx.execute(
        "INSERT INTO memories_fts (memories_fts, rowid, text) VALUES ('delete', ?1, ?2)",
        params![key, before],
    )
    .map_err(sql)?;
    tx.execute("DELETE FROM memories_vec WHERE rowid = ?1", [key])
        .map_err(sql)?;
    audit(&before)?;
    tx.commit().map_err(sql)
}

/// A memory as a generation's change records it (docs/ely-data.md section 8).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Row {
    pub kind: String,
    pub scope: String,
    pub text: String,
    pub source_kind: String,
    pub source_ref: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub generation: i64,
}

/// Memory `key` as a change records it, or `None` when there is none.
pub fn row(conn: &Connection, key: i64) -> Result<Option<Row>, Error> {
    conn.query_row(
        "SELECT kind, scope, text, source_kind, source_ref, created_at, updated_at, generation FROM memories WHERE id = ?1",
        [key],
        |row| {
            Ok(Row {
                kind: row.get(0)?,
                scope: row.get(1)?,
                text: row.get(2)?,
                source_kind: row.get(3)?,
                source_ref: row.get(4)?,
                created_at: row.get(5)?,
                updated_at: row.get(6)?,
                generation: row.get(7)?,
            })
        },
    )
    .optional()
    .map_err(sql)
}

/// Writes `row` with `vector` as memory `key`, replacing what was there, or as a new memory when `key` is `None`; returns its key. Without a vector the next search gives it one (`Recall::revector_all`).
pub fn put(
    conn: &Connection,
    key: Option<i64>,
    row: &Row,
    vector: Option<&[f32]>,
) -> Result<i64, Error> {
    if let Some(key) = key {
        remove(conn, key)?;
    }
    conn.execute(
        "INSERT INTO memories (id, kind, scope, text, source_kind, source_ref, created_at, updated_at, generation) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
        params![key, row.kind, row.scope, row.text, row.source_kind, row.source_ref, row.created_at, row.updated_at, row.generation],
    )
    .map_err(sql)?;
    let key = conn.last_insert_rowid();
    conn.execute(
        "INSERT INTO memories_fts (rowid, text) VALUES (?1, ?2)",
        params![key, row.text],
    )
    .map_err(sql)?;
    if let Some(vector) = vector {
        conn.execute(
            "INSERT INTO memories_vec (rowid, embedding) VALUES (?1, ?2)",
            params![key, blob(vector)],
        )
        .map_err(sql)?;
    }
    Ok(key)
}

/// Deletes memory `key` from the table, the full-text index and the vectors; a missing one is no error.
pub fn remove(conn: &Connection, key: i64) -> Result<(), Error> {
    if let Some(found) = row(conn, key)? {
        conn.execute("DELETE FROM memories WHERE id = ?1", [key])
            .map_err(sql)?;
        conn.execute(
            "INSERT INTO memories_fts (memories_fts, rowid, text) VALUES ('delete', ?1, ?2)",
            params![key, found.text],
        )
        .map_err(sql)?;
    }
    conn.execute("DELETE FROM memories_vec WHERE rowid = ?1", [key])
        .map_err(sql)?;
    Ok(())
}

/// The memories without a vector, which a change of embedding model leaves behind.
pub fn unvectored(conn: &Connection) -> Result<Vec<(u64, String)>, Error> {
    conn.prepare(
        "SELECT id, text FROM memories m WHERE NOT EXISTS (SELECT 1 FROM memories_vec v WHERE v.rowid = m.id) ORDER BY id",
    )
    .map_err(sql)?
    .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
    .map_err(sql)?
    .collect::<Result<_, _>>()
    .map_err(sql)
}

/// Gives memory `id` the vector `vector` of `text` unless it has changed or got one since.
pub fn revector(conn: &mut Connection, id: u64, text: &str, vector: &[f32]) -> Result<(), Error> {
    let Some(key) = key(id) else {
        return Ok(());
    };
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let current = find(&tx, id)?.is_some_and(|(_, found)| found == text);
    let vectored: bool = tx
        .query_row(
            "SELECT EXISTS (SELECT 1 FROM memories_vec WHERE rowid = ?1)",
            [key],
            |row| row.get(0),
        )
        .map_err(sql)?;
    if current && !vectored {
        tx.execute(
            "INSERT INTO memories_vec (rowid, embedding) VALUES (?1, ?2)",
            params![key, blob(vector)],
        )
        .map_err(sql)?;
    }
    tx.commit().map_err(sql)
}

/// The memories of `scope`, the latest change first, `limit` of them after skipping `offset`.
pub fn list(conn: &Connection, scope: &str, offset: u32, limit: u32) -> Result<Vec<Listed>, Error> {
    let mut statement = conn
        .prepare(
            "SELECT id, kind, text, source_kind, source_ref, updated_at FROM memories WHERE scope = ?1 ORDER BY updated_at DESC, id DESC LIMIT ?2 OFFSET ?3",
        )
        .map_err(sql)?;
    statement
        .query_map(params![scope, limit, offset], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get(5)?,
            ))
        })
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)
}

/// `query` as an FTS5 expression matching any of its words, each quoted so that none is read as syntax; `None` without words.
pub fn words(query: &str) -> Option<String> {
    let quoted: Vec<String> = query
        .split_whitespace()
        .map(|word| format!("\"{}\"", word.replace('"', "\"\"")))
        .collect();
    (!quoted.is_empty()).then(|| quoted.join(" OR "))
}

fn ranked(
    conn: &Connection,
    statement: &str,
    first: &dyn rusqlite::ToSql,
    scopes: &[String],
    limit: u32,
) -> Result<Vec<u64>, Error> {
    let marks: Vec<String> = (3..3 + scopes.len()).map(|at| format!("?{at}")).collect();
    let marks = marks.join(", ");
    let mut values: Vec<&dyn rusqlite::ToSql> = vec![first, &limit];
    values.extend(scopes.iter().map(|scope| scope as &dyn rusqlite::ToSql));
    conn.prepare(&statement.replace("{scopes}", &marks))
        .map_err(sql)?
        .query_map(params_from_iter(values), |row| row.get(0))
        .map_err(sql)?
        .collect::<Result<_, _>>()
        .map_err(sql)
}

/// The memories of `scopes` nearest `vector` and matching the words of `query`, merged by reciprocal rank fusion, at most `limit`, the best first, all read in one transaction.
pub fn search(
    conn: &Connection,
    query: &str,
    vector: &[f32],
    scopes: &[String],
    limit: u32,
) -> Result<Vec<Hit>, Error> {
    if scopes.is_empty() {
        return Ok(Vec::new());
    }
    let tx = conn.unchecked_transaction().map_err(sql)?;
    let mut lists = vec![ranked(
        &tx,
        "SELECT m.id FROM memories m JOIN memories_vec v ON v.rowid = m.id WHERE m.scope IN ({scopes}) ORDER BY vec_distance_cosine(v.embedding, ?1), m.id LIMIT ?2",
        &blob(vector),
        scopes,
        limit,
    )?];
    if let Some(expression) = words(query) {
        lists.push(ranked(
            &tx,
            "SELECT m.id FROM memories_fts JOIN memories m ON m.id = memories_fts.rowid WHERE memories_fts MATCH ?1 AND m.scope IN ({scopes}) ORDER BY bm25(memories_fts), m.id LIMIT ?2",
            &expression,
            scopes,
            limit,
        )?);
    }
    let mut scores: HashMap<u64, f64> = HashMap::new();
    for list in &lists {
        for (rank, id) in list.iter().enumerate() {
            *scores.entry(*id).or_default() += 1.0 / (FUSION + rank as f64 + 1.0);
        }
    }
    let mut order: Vec<(u64, f64)> = scores.into_iter().collect();
    order.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
    order.truncate(usize::try_from(limit).unwrap_or(usize::MAX));
    order
        .into_iter()
        .map(|(id, _)| {
            tx.query_row(
                "SELECT id, scope, kind, text, updated_at FROM memories WHERE id = ?1",
                [id],
                |row| {
                    Ok((
                        row.get(0)?,
                        row.get(1)?,
                        row.get(2)?,
                        row.get(3)?,
                        row.get(4)?,
                    ))
                },
            )
            .map_err(sql)
        })
        .collect()
}

/// The vector the local embedding model `model` gives `text`, from the inference service behind `client`. Never logs the text.
pub async fn embed(client: &reqwest::Client, model: &str, text: &str) -> Result<Vec<f32>, Error> {
    #[derive(Deserialize)]
    struct Datum {
        embedding: Vec<f32>,
    }
    #[derive(Deserialize)]
    struct Embeddings {
        data: Vec<Datum>,
    }
    let body = serde_json::json!({"model": model, "input": text}).to_string();
    let response = client
        .post("http://localhost/v1/embeddings")
        .header(CONTENT_TYPE, "application/json")
        .body(body)
        .send()
        .await
        .map_err(|e| Error::failed(format!("an embedding from the inference service: {e}")))?;
    let status = response.status();
    if !status.is_success() {
        return Err(Error::failed(format!(
            "the inference service answered an embedding request with {status}"
        )));
    }
    let bytes = response
        .bytes()
        .await
        .map_err(|e| Error::failed(format!("an embedding from the inference service: {e}")))?;
    let embeddings: Embeddings = serde_json::from_slice(&bytes).map_err(|e| {
        Error::failed(format!(
            "the inference service's embedding is none ({:?} at line {} column {})",
            e.classify(),
            e.line(),
            e.column()
        ))
    })?;
    embeddings
        .data
        .into_iter()
        .next()
        .map(|datum| datum.embedding)
        .ok_or_else(|| Error::failed("the inference service gave no embedding".to_owned()))
}

/// The memory scopes `caller` holds `kind` (`read` or `write`) for: none unless it is the owner running a known application.
pub fn held(owner: u32, caller: &Caller, kind: &str) -> Vec<String> {
    let prefix = format!("memory.{kind}:");
    caller
        .scopes
        .iter()
        .filter(|scope| refusal(owner, caller, scope).is_none())
        .filter_map(|scope| scope.strip_prefix(&prefix).map(str::to_owned))
        .collect()
}

/// Why `caller` holds no memory scope of `kind` at all.
fn none_held(owner: u32, caller: &Caller, kind: &str) -> String {
    let scope = format!("memory.{kind}");
    refusal(owner, caller, &scope)
        .unwrap_or_else(|| format!("{} does not have a scope {scope}:<scope>", caller.app))
}

/// The scopes a search by `caller` reads: those it names, or every scope it reads when it names none; `Err` is why it may not.
pub fn readable(
    owner: u32,
    caller: &Caller,
    requested: Vec<String>,
) -> Result<Vec<String>, String> {
    let scopes = if requested.is_empty() {
        held(owner, caller, "read")
    } else {
        requested
    };
    if scopes.is_empty() {
        return Err(none_held(owner, caller, "read"));
    }
    for scope in &scopes {
        if let Some(reason) = refusal(owner, caller, &format!("memory.read:{scope}")) {
            return Err(reason);
        }
    }
    Ok(scopes)
}

/// How a change by `caller` to a memory of `scope` (`None`: there is no such memory) is decided: one who writes no scope at all is refused before the memory is looked at.
#[derive(Debug, PartialEq)]
pub enum Writing {
    Allowed,
    Denied(String),
    Missing,
}

pub fn writing(owner: u32, caller: &Caller, scope: Option<&str>) -> Writing {
    if held(owner, caller, "write").is_empty() {
        return Writing::Denied(none_held(owner, caller, "write"));
    }
    let Some(scope) = scope else {
        return Writing::Missing;
    };
    refusal(owner, caller, &format!("memory.write:{scope}"))
        .map_or(Writing::Allowed, Writing::Denied)
}

/// The `detail` of the row a call writes when it fails once allowed; `None` for a refusal or a missing memory, which write their own.
pub fn failure(e: &Error) -> Option<String> {
    (!matches!(e, Error::Denied(_) | Error::NotFound(_))).then(|| e.to_string())
}

/// What a search and a turn that recalls memories share: the store, and the embedding model behind the inference service, whose client runs on `runtime`.
#[derive(Clone)]
pub struct Recall {
    pub elyd: Arc<Elyd>,
    pub inference: reqwest::Client,
    pub model: String,
    pub runtime: tokio::runtime::Handle,
}

impl Recall {
    /// The vector of `text`, asked for on the runtime the client needs.
    pub async fn vector(&self, text: &str) -> Result<Vec<f32>, Error> {
        let (client, model, text) = (self.inference.clone(), self.model.clone(), text.to_owned());
        self.runtime
            .spawn(async move { embed(&client, &model, &text).await })
            .await
            .map_err(|e| Error::failed(format!("an embedding request ended abnormally: {e}")))?
    }

    fn open(&self) -> Result<Connection, Error> {
        MEMORY
            .path(&self.elyd.root, now_ms())
            .and_then(|path| MEMORY.open(&path))
            .map_err(Error::failed)
    }

    /// Passes `result` on; a call that failed once allowed writes a row with the error, after any row it wrote for the attempt.
    pub fn settle<T>(
        &self,
        caller: &Caller,
        (action, target): (&str, &str),
        result: Result<T, Error>,
    ) -> Result<T, Error> {
        let Err(e) = result else {
            return result;
        };
        let Some(detail) = failure(&e) else {
            return Err(e);
        };
        Err(match self.elyd.audit(caller, action, target, &detail) {
            Ok(()) => e,
            Err(audit) => audit,
        })
    }

    /// Gives the memories a change of embedding model left without a vector one.
    pub async fn revector_all(&self) -> Result<(), Error> {
        let missing = unvectored(&self.open()?)?;
        for (id, text) in &missing {
            let vector = self.vector(text).await?;
            revector(&mut self.open()?, *id, text, &vector)?;
        }
        if !missing.is_empty() {
            info!(
                "elyd: gave {} memories a vector of the embedding model",
                missing.len()
            );
        }
        Ok(())
    }

    /// Searches `scopes` (an empty list: every scope the caller reads) for `query` and audits the hits as `Memory.Search`; a scope the caller does not read, or none at all, is denied.
    pub async fn search(
        &self,
        caller: &Caller,
        query: &str,
        scopes: Vec<String>,
        limit: u32,
    ) -> Result<Vec<Hit>, Error> {
        let action = "Memory.Search";
        let scopes = readable(self.elyd.owner, caller, scopes)
            .map_err(|reason| self.elyd.deny(caller, action, "", reason))?;
        let found = async {
            if query.trim().is_empty() {
                return Err(Error::Invalid("the query is empty".to_owned()));
            }
            if limit == 0 || limit > LIMIT {
                return Err(Error::Invalid(format!("the limit is not 1 to {LIMIT}")));
            }
            self.revector_all().await?;
            let vector = self.vector(query).await?;
            let hits = search(&self.open()?, query, &vector, &scopes, limit)?;
            let ids: Vec<String> = hits.iter().map(|hit| hit.0.to_string()).collect();
            self.elyd.audit(caller, action, &ids.join(","), query)?;
            Ok(hits)
        }
        .await;
        let hits = self.settle(caller, (action, ""), found)?;
        info!("elyd: {} searched memory: {} hits", caller.app, hits.len());
        Ok(hits)
    }
}

pub struct Memory(pub Recall);

fn change(before: Option<&str>, after: Option<&str>) -> String {
    serde_json::json!({"before": before, "after": after}).to_string()
}

#[interface(name = "org.elyos.Ely.Memory")]
impl Memory {
    /// Writes a memory the user gave and returns its ID.
    async fn add(
        &self,
        scope: String,
        kind: String,
        text: String,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<u64, Error> {
        let recall = &self.0;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Memory.Add";
        recall
            .elyd
            .check(&caller, &format!("memory.write:{scope}"), action, "")?;
        let added = async {
            if !KINDS.contains(&kind.as_str()) {
                return Err(Error::Invalid(format!("no memory kind {kind}")));
            }
            if text.trim().is_empty() {
                return Err(Error::Invalid("the text is empty".to_owned()));
            }
            let vector = recall.vector(&text).await?;
            let now = now_ms();
            let generation =
                store::current_generation(&recall.elyd.root, now).map_err(Error::failed)?;
            let new = New {
                scope: &scope,
                kind: &kind,
                text: &text,
                source_kind: "user",
                source_ref: "user",
                now,
                generation,
                vector: &vector,
            };
            add(&mut recall.open()?, &new, |id| {
                recall
                    .elyd
                    .audit(&caller, action, &id.to_string(), &change(None, Some(&text)))
            })
        }
        .await;
        let id = recall.settle(&caller, (action, ""), added)?;
        info!("elyd: {} added memory {id} to {scope}", caller.app);
        Ok(id)
    }

    /// The memories of the caller's readable `scopes` (all of them when empty) best matching `query`.
    async fn search(
        &self,
        query: String,
        scopes: Vec<String>,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<Hit>, Error> {
        let _gate = self.0.elyd.gate.read().await;
        let caller = self.0.elyd.caller(&header);
        self.0.search(&caller, &query, scopes, limit).await
    }

    /// Replaces the text of memory `id`.
    async fn edit(
        &self,
        id: u64,
        text: String,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        let recall = &self.0;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let (action, target) = ("Memory.Edit", id.to_string());
        self.writer(&caller, action, &target)?;
        let edited = async {
            let scope = find(&recall.open()?, id)?.map(|(scope, _)| scope);
            self.allow(&caller, action, &target, scope.as_deref())?;
            if text.trim().is_empty() {
                return Err(Error::Invalid("the text is empty".to_owned()));
            }
            let vector = recall.vector(&text).await?;
            let now = now_ms();
            let generation =
                store::current_generation(&recall.elyd.root, now).map_err(Error::failed)?;
            edit(
                &mut recall.open()?,
                id,
                (&text, &vector),
                (now, generation),
                |scope| self.allow(&caller, action, &target, scope),
                |before| {
                    recall
                        .elyd
                        .audit(&caller, action, &target, &change(Some(before), Some(&text)))
                },
            )
        }
        .await;
        recall.settle(&caller, (action, &target), edited)?;
        info!("elyd: {} edited memory {id}", caller.app);
        Ok(())
    }

    /// Deletes memory `id` for good.
    async fn forget(&self, id: u64, #[zbus(header)] header: Header<'_>) -> Result<(), Error> {
        let recall = &self.0;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let (action, target) = ("Memory.Forget", id.to_string());
        self.writer(&caller, action, &target)?;
        let forgotten = recall.open().and_then(|mut conn| {
            forget(
                &mut conn,
                id,
                |scope| self.allow(&caller, action, &target, scope),
                |before| {
                    recall
                        .elyd
                        .audit(&caller, action, &target, &change(Some(before), None))
                },
            )
        });
        recall.settle(&caller, (action, &target), forgotten)?;
        info!("elyd: {} forgot memory {id}", caller.app);
        Ok(())
    }

    /// The memories of `scope`, the latest change first.
    async fn list(
        &self,
        scope: String,
        offset: u32,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<Listed>, Error> {
        let recall = &self.0;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Memory.List";
        recall
            .elyd
            .check(&caller, &format!("memory.read:{scope}"), action, "")?;
        let listed = (|| {
            if limit == 0 || limit > LIMIT {
                return Err(Error::Invalid(format!("the limit is not 1 to {LIMIT}")));
            }
            let listed = list(&recall.open()?, &scope, offset, limit)?;
            let ids: Vec<String> = listed.iter().map(|row| row.0.to_string()).collect();
            recall.elyd.audit(&caller, action, &ids.join(","), &scope)?;
            Ok(listed)
        })();
        recall.settle(&caller, (action, ""), listed)
    }
}

impl Memory {
    /// Refuses a caller who writes no memory scope at all, before any memory is looked at.
    fn writer(&self, caller: &Caller, action: &str, target: &str) -> Result<(), Error> {
        let elyd = &self.0.elyd;
        if held(elyd.owner, caller, "write").is_empty() {
            let reason = none_held(elyd.owner, caller, "write");
            return Err(elyd.deny(caller, action, target, reason));
        }
        Ok(())
    }

    /// Decides a change to a memory of `scope`, auditing a refusal and a missing memory.
    fn allow(
        &self,
        caller: &Caller,
        action: &str,
        target: &str,
        scope: Option<&str>,
    ) -> Result<(), Error> {
        let elyd = &self.0.elyd;
        match writing(elyd.owner, caller, scope) {
            Writing::Allowed => Ok(()),
            Writing::Denied(reason) => Err(elyd.deny(caller, action, target, reason)),
            Writing::Missing => {
                elyd.append(caller, action, target, "denied", "no such memory")?;
                Err(Error::NotFound(format!("no memory {target}")))
            }
        }
    }
}

#[cfg(test)]
#[path = "memory_tests.rs"]
mod tests;
