//! `org.elyos.Ely.Agent`: the index calls, the owner's files as `ely-agent` reads them, kept in `index.sqlite` with a local vector per chunk (docs/elyd.md section 3, docs/ely-data.md section 5); and the Skill runs handed to `ely-agent` (`runs`).

use crate::bus::{Caller, Error, now_ms};
pub use crate::chunk::CHUNK;
use crate::intents;
use crate::memory::Recall;
use crate::runs;
use crate::store::INDEX;
use log::info;
use rusqlite::{Connection, Transaction, params};
use zbus::interface;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::Fd;

/// The kinds of indexed file, as `schema/index/1.sql` checks them.
pub const KINDS: [&str; 4] = ["mail", "document", "terminal_history", "other"];

/// A file to keep, without its vectors.
pub struct Document<'a> {
    pub path: &'a str,
    pub kind: &'a str,
    pub mtime: i64,
    pub sha256: &'a str,
    pub chunks: &'a [String],
}

fn sql(e: rusqlite::Error) -> Error {
    Error::failed(format!("index.sqlite: {e}"))
}

fn blob(vector: &[f32]) -> Vec<u8> {
    vector
        .iter()
        .flat_map(|value| value.to_le_bytes())
        .collect()
}

/// Why `document` cannot be kept, or `None` when it can.
pub fn invalid(document: &Document) -> Option<String> {
    if !document.path.starts_with('/') {
        return Some("the path is not absolute".to_owned());
    }
    if !KINDS.contains(&document.kind) {
        return Some(format!("no index kind {}", document.kind));
    }
    if document.sha256.len() != 64
        || !document
            .sha256
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Some("the sha256 is not 64 lowercase hexadecimal digits".to_owned());
    }
    document
        .chunks
        .iter()
        .position(|chunk| chunk.trim().is_empty() || chunk.chars().count() > CHUNK)
        .map(|at| format!("chunk {at} is empty or over {CHUNK} characters"))
}

/// Removes `path` with its chunks, their full-text rows and vectors; returns whether it was there.
fn forget(tx: &Transaction, path: &str) -> Result<bool, Error> {
    let chunks: Vec<(i64, String)> = tx
        .prepare("SELECT c.id, c.text FROM chunks c JOIN documents d ON d.id = c.document WHERE d.path = ?1")
        .and_then(|mut statement| {
            statement
                .query_map([path], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect()
        })
        .map_err(sql)?;
    for (id, text) in &chunks {
        tx.execute(
            "INSERT INTO chunks_fts (chunks_fts, rowid, text) VALUES ('delete', ?1, ?2)",
            params![id, text],
        )
        .map_err(sql)?;
        tx.execute("DELETE FROM chunks_vec WHERE rowid = ?1", [id])
            .map_err(sql)?;
    }
    Ok(tx
        .execute("DELETE FROM documents WHERE path = ?1", [path])
        .map_err(sql)?
        > 0)
}

/// Replaces what is kept for `document.path` with `document` and one vector per chunk, at `now`; `audit` runs before the change commits, and its failure undoes it.
pub fn put(
    conn: &mut Connection,
    document: &Document,
    vectors: &[Vec<f32>],
    now: i64,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<(), Error> {
    let tx = conn.transaction().map_err(sql)?;
    forget(&tx, document.path)?;
    tx.execute(
        "INSERT INTO documents (path, kind, mtime, sha256, indexed_at) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            document.path,
            document.kind,
            document.mtime,
            document.sha256,
            now
        ],
    )
    .map_err(sql)?;
    let id = tx.last_insert_rowid();
    for (seq, (text, vector)) in document.chunks.iter().zip(vectors).enumerate() {
        tx.execute(
            "INSERT INTO chunks (document, seq, text) VALUES (?1, ?2, ?3)",
            params![id, seq, text],
        )
        .map_err(sql)?;
        let chunk = tx.last_insert_rowid();
        tx.execute(
            "INSERT INTO chunks_fts (rowid, text) VALUES (?1, ?2)",
            params![chunk, text],
        )
        .map_err(sql)?;
        tx.execute(
            "INSERT INTO chunks_vec (rowid, embedding) VALUES (?1, ?2)",
            params![chunk, blob(vector)],
        )
        .map_err(sql)?;
    }
    audit()?;
    tx.commit().map_err(sql)
}

/// Stamps `path` with `mtime` when the content kept for it has `sha256`, and returns whether it did; `audit` runs before the change commits.
pub fn touch(
    conn: &mut Connection,
    (path, sha256): (&str, &str),
    mtime: i64,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<bool, Error> {
    let tx = conn.transaction().map_err(sql)?;
    let stamped = tx
        .execute(
            "UPDATE documents SET mtime = ?1 WHERE path = ?2 AND sha256 = ?3",
            params![mtime, path, sha256],
        )
        .map_err(sql)?;
    if stamped == 0 {
        return Ok(false);
    }
    audit()?;
    tx.commit().map_err(sql)?;
    Ok(true)
}

/// Removes `path`; `audit` runs before the change commits. Fails as `NotFound` when it is not indexed.
pub fn remove(
    conn: &mut Connection,
    path: &str,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<(), Error> {
    let tx = conn.transaction().map_err(sql)?;
    if !forget(&tx, path)? {
        return Err(Error::NotFound("the file is not indexed".to_owned()));
    }
    audit()?;
    tx.commit().map_err(sql)
}

/// Every indexed file: `(path, mtime, sha256)`, by path.
pub fn list(conn: &Connection) -> Result<Vec<(String, i64, String)>, Error> {
    conn.prepare("SELECT path, mtime, sha256 FROM documents ORDER BY path")
        .and_then(|mut statement| {
            statement
                .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
                .collect()
        })
        .map_err(sql)
}

/// The index and calendar calls, served only while collection is on (`ely.ai.collect.enable`, TASKS.md D61), and the Skill runs.
pub struct Agent {
    pub recall: Recall,
    pub collect: bool,
}

impl Agent {
    /// Checks `index.write`, which no caller holds while collection is off.
    fn indexing(&self, caller: &Caller, action: &str, target: &str) -> Result<(), Error> {
        if !self.collect {
            let reason = "collection is off".to_owned();
            return Err(self.recall.elyd.deny(caller, action, target, reason));
        }
        self.recall
            .elyd
            .check(caller, "index.write", action, target)
    }

    fn open(&self) -> Result<Connection, Error> {
        INDEX
            .path(&self.recall.elyd.root, now_ms())
            .and_then(|path| INDEX.open(&path))
            .map_err(Error::failed)
    }

    /// Writes the allowed row of `action` on `target`.
    fn audit(
        &self,
        caller: &Caller,
        action: &str,
        target: &str,
        detail: &str,
    ) -> Result<(), Error> {
        self.recall.elyd.audit(caller, action, target, detail)
    }
}

#[interface(name = "org.elyos.Ely.Agent")]
impl Agent {
    /// Keeps the file at `path` as `chunks`, each with a vector of the local embedding model; content with the sha256 already kept only takes the new `mtime`.
    async fn index_put(
        &self,
        path: String,
        kind: String,
        mtime: i64,
        sha256: String,
        chunks: Vec<String>,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.IndexPut";
        self.indexing(&caller, action, &path)?;
        let document = Document {
            path: &path,
            kind: &kind,
            mtime,
            sha256: &sha256,
            chunks: &chunks,
        };
        let detail =
            serde_json::json!({"kind": kind, "sha256": sha256, "chunks": chunks.len()}).to_string();
        let audit = || self.audit(&caller, action, &path, &detail);
        let done = async {
            if let Some(reason) = invalid(&document) {
                return Err(Error::Invalid(reason));
            }
            if touch(&mut self.open()?, (&path, &sha256), mtime, audit)? {
                return Ok(());
            }
            let mut vectors = Vec::with_capacity(chunks.len());
            for chunk in &chunks {
                vectors.push(recall.vector(chunk).await?);
            }
            put(&mut self.open()?, &document, &vectors, now_ms(), audit)
        }
        .await;
        recall.settle(&caller, (action, &path), done)?;
        info!(
            "elyd: {} indexed a {kind} file in {} chunks",
            caller.app,
            chunks.len()
        );
        Ok(())
    }

    /// Forgets the file at `path`.
    async fn index_remove(
        &self,
        path: String,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.IndexRemove";
        self.indexing(&caller, action, &path)?;
        let done = self.open().and_then(|mut conn| {
            remove(&mut conn, &path, || self.audit(&caller, action, &path, ""))
        });
        if let Err(Error::NotFound(_)) = &done {
            self.audit(&caller, action, &path, "not indexed")?;
        }
        recall.settle(&caller, (action, &path), done)?;
        info!("elyd: {} removed an indexed file", caller.app);
        Ok(())
    }

    /// Every indexed file as `(path, mtime, sha256)`.
    async fn index_list(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<(String, i64, String)>, Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.IndexList";
        self.indexing(&caller, action, "")?;
        let done = self.open().and_then(|conn| list(&conn)).and_then(|files| {
            self.audit(&caller, action, "", &files.len().to_string())?;
            Ok(files)
        });
        recall.settle(&caller, (action, ""), done)
    }

    /// Keeps event `uid` of the calendar file at `path` as an open intent (docs/elyd.md section 3).
    async fn calendar_put(
        &self,
        path: String,
        uid: String,
        ics: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.CalendarPut";
        self.indexing(&caller, action, &path)?;
        let done = intents::open(&recall.elyd).and_then(|mut conn| {
            intents::calendar_put(&mut conn, (&path, &uid), &ics, now_ms(), |intent| {
                let detail = serde_json::json!({"uid": uid, "intent": intent}).to_string();
                self.audit(&caller, action, &path, &detail)
            })
        });
        let (kept, is_current) = recall.settle(&caller, (action, &path), done)?;
        info!("elyd: {} put a calendar event, intent {kept:?}", caller.app);
        if is_current {
            intents::announce_settled(recall, &caller, (action, &path), connection).await?;
        }
        Ok(())
    }

    /// Forgets event `uid` of the calendar file at `path` and drops its intent.
    async fn calendar_remove(
        &self,
        path: String,
        uid: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.CalendarRemove";
        self.indexing(&caller, action, &path)?;
        let done = intents::open(&recall.elyd).and_then(|mut conn| {
            intents::calendar_remove(&mut conn, (&path, &uid), now_ms(), |intent| {
                let detail = serde_json::json!({"uid": uid, "intent": intent}).to_string();
                self.audit(&caller, action, &path, &detail)
            })
        });
        if let Err(Error::NotFound(_)) = &done {
            self.audit(&caller, action, &path, "not kept")?;
        }
        let (intent, changed) = recall.settle(&caller, (action, &path), done)?;
        info!(
            "elyd: {} removed a calendar event, dropped intent {intent}, current {changed:?}",
            caller.app
        );
        match changed {
            Some(_) => {
                intents::announce_settled(recall, &caller, (action, &path), connection).await
            }
            None => Ok(()),
        }
    }

    /// Every kept calendar event as `(path, uid)`.
    async fn calendar_list(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<(String, String)>, Error> {
        let recall = &self.recall;
        let _gate = recall.elyd.gate.read().await;
        let caller = recall.elyd.caller(&header);
        let action = "Agent.CalendarList";
        self.indexing(&caller, action, "")?;
        let done = intents::open(&recall.elyd)
            .and_then(|conn| intents::calendar_list(&conn))
            .and_then(|events| {
                self.audit(&caller, action, "", &events.len().to_string())?;
                Ok(events)
            });
        recall.settle(&caller, (action, ""), done)
    }

    /// Makes the caller the owner's `ely-shell` or `ely-agent` connection that unicast signals go to (docs/elyd.md section 2).
    async fn register(&self, #[zbus(header)] header: Header<'_>) -> Result<(), Error> {
        let _gate = self.recall.elyd.gate.read().await;
        runs::register(&self.recall.elyd, &header)
    }

    /// Ends `run`, which this `ely-agent` connection was handed, and sends `RunFinished` to the one who asked for it.
    async fn run_done(
        &self,
        run: String,
        exit: i32,
        output: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let _gate = self.recall.elyd.gate.read().await;
        runs::done(&self.recall.elyd, connection, &header, &run, exit, &output).await
    }

    /// Asks the user for `permission`, outside the manifest of `run`, for that run only.
    async fn request_permission(
        &self,
        run: String,
        permission: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<bool, Error> {
        let _gate = self.recall.elyd.gate.read().await;
        runs::request(&self.recall.elyd, connection, &header, &run, &permission).await
    }

    /// Hands `ely-agent` a run of `skill`: its directory as a NAR on a read-only descriptor, the command line `input` as a JSON string array, and the manifest `permissions` as JSON (TASKS.md D61).
    #[zbus(signal)]
    pub async fn run_requested(
        emitter: &SignalEmitter<'_>,
        run: &str,
        skill: &str,
        nar: Fd<'_>,
        input: &str,
        cwd: &str,
        permissions: &str,
    ) -> zbus::Result<()>;
}

#[cfg(test)]
#[path = "index_tests.rs"]
mod tests;
