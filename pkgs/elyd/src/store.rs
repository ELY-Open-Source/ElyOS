//! The SQLite stores under `/ely`: layout, connections, migrations and the journal's audit (docs/ely-data.md sections 1 to 4).

use log::info;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::fs::{self, OpenOptions, Permissions};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;
use time::format_description::BorrowedFormatItem;
use time::macros::format_description;
use time::{Date, OffsetDateTime};

/// The only entries of `/ely`.
pub const DIRS: [&str; 6] = [
    "journal",
    "memory",
    "intents",
    "skills",
    "models",
    "evolution",
];

/// Where a store lives under `/ely`: one file, or a directory of daily shards.
pub enum Place {
    File(&'static str),
    Shards(&'static str),
}

/// A store's place, its files' mode, and its migrations: the i-th takes `user_version` from i to i + 1.
pub struct Store {
    pub place: Place,
    pub mode: u32,
    pub migrations: &'static [&'static str],
}

impl Store {
    /// The file this store writes to at `now`.
    pub fn path(&self, root: &Path, now: i64) -> Result<PathBuf, String> {
        match self.place {
            Place::File(file) => Ok(root.join(file)),
            Place::Shards(dir) => shard_path(&root.join(dir), now),
        }
    }

    /// Opens `path`, one of this store's files, creating and migrating it.
    pub fn open(&self, path: &Path) -> Result<Connection, String> {
        open(path, self.mode, self.migrations)
    }
}

pub const JOURNAL: Store = Store {
    place: Place::Shards("journal"),
    mode: 0o600,
    migrations: &[
        include_str!("../schema/journal/1.sql"),
        include_str!("../schema/journal/2.sql"),
    ],
};

pub const MEMORY: Store = Store {
    place: Place::File("memory/memory.sqlite"),
    mode: 0o600,
    migrations: &[include_str!("../schema/memory/1.sql")],
};

pub const INDEX: Store = Store {
    place: Place::File("memory/index.sqlite"),
    mode: 0o600,
    migrations: &[include_str!("../schema/index/1.sql")],
};

pub const INTENTS: Store = Store {
    place: Place::File("intents/intents.sqlite"),
    mode: 0o600,
    migrations: &[include_str!("../schema/intents/1.sql")],
};

pub const SKILLS: Store = Store {
    place: Place::File("skills/skills.sqlite"),
    mode: 0o600,
    migrations: &[include_str!("../schema/skills/1.sql")],
};

pub const MODELS: Store = Store {
    place: Place::File("models/models.sqlite"),
    mode: 0o640,
    migrations: &[include_str!("../schema/models/1.sql")],
};

pub const EVOLUTION: Store = Store {
    place: Place::File("evolution/evolution.sqlite"),
    mode: 0o600,
    migrations: &[include_str!("../schema/evolution/1.sql")],
};

/// Every store elyd opens; tests iterate this same list.
pub const STORES: [Store; 7] = [JOURNAL, MEMORY, INDEX, INTENTS, SKILLS, MODELS, EVOLUTION];

/// The `vec0` tables sized for the embedding model: their store, name and statement (docs/ely-data.md sections 5 and 6).
pub const VEC: [(&Store, &str, &str); 2] = [
    (
        &MEMORY,
        "memories_vec",
        include_str!("../schema/memory/vec.sql"),
    ),
    (
        &INDEX,
        "chunks_vec",
        include_str!("../schema/index/vec.sql"),
    ),
];

/// Loads sqlite-vec into every connection opened after this call; SQLite ignores a second registration.
pub fn register_vec() -> Result<(), String> {
    type Init = unsafe extern "C" fn(
        *mut rusqlite::ffi::sqlite3,
        *mut *mut std::ffi::c_char,
        *const rusqlite::ffi::sqlite3_api_routines,
    ) -> std::ffi::c_int;
    // SAFETY: sqlite3_vec_init is an SQLite extension entry point with exactly this signature.
    let code = unsafe {
        rusqlite::ffi::sqlite3_auto_extension(Some(std::mem::transmute::<*const (), Init>(
            sqlite_vec::sqlite3_vec_init as *const (),
        )))
    };
    if code != rusqlite::ffi::SQLITE_OK {
        return Err(format!(
            "registering sqlite-vec: {}",
            rusqlite::ffi::Error::new(code)
        ));
    }
    Ok(())
}

const DAY_MS: i64 = 86_400_000;
const SHARD_DATE: &[BorrowedFormatItem<'static>] = format_description!("[year]-[month]-[day]");

/// One row of the journal's `audit` table.
pub type AuditRow = (i64, String, String, String, String, String);

/// Fails unless `/ely` holds exactly the six directories, none of them a symbolic link.
pub fn check_layout(root: &Path) -> Result<(), String> {
    let entries = fs::read_dir(root).map_err(|e| format!("{}: {e}", root.display()))?;
    for entry in entries {
        let path = entry
            .map_err(|e| format!("{}: {e}", root.display()))?
            .path();
        if !path
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|n| DIRS.contains(&n))
        {
            return Err(format!(
                "{}: not one of /ely's six directories",
                path.display()
            ));
        }
    }
    for dir in DIRS {
        let path = root.join(dir);
        match fs::symlink_metadata(&path) {
            Ok(meta) if meta.is_dir() => {}
            Ok(meta) if meta.file_type().is_symlink() => {
                return Err(format!(
                    "{}: a symbolic link, not a directory",
                    path.display()
                ));
            }
            Ok(_) => return Err(format!("{}: not a directory", path.display())),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                return Err(format!("{}: missing", path.display()));
            }
            Err(e) => return Err(format!("{}: {e}", path.display())),
        }
    }
    Ok(())
}

/// Opens or creates every store (the journal: its shard for `now`), migrating each to this elyd's version.
pub fn open_all(root: &Path, now: i64) -> Result<(), String> {
    for store in &STORES {
        store.open(&store.path(root, now)?)?;
    }
    Ok(())
}

/// Deletes everything inside the six directories of `/ely`, keeping the directories themselves (docs/ely-data.md section 9).
pub fn wipe(root: &Path) -> Result<(), String> {
    kept_shard()?.take();
    for dir in DIRS {
        let dir = root.join(dir);
        for entry in fs::read_dir(&dir).map_err(|e| format!("{}: {e}", dir.display()))? {
            let path = entry.map_err(|e| format!("{}: {e}", dir.display()))?.path();
            let meta =
                fs::symlink_metadata(&path).map_err(|e| format!("{}: {e}", path.display()))?;
            if meta.is_dir() {
                fs::remove_dir_all(&path)
            } else {
                fs::remove_file(&path)
            }
            .map_err(|e| format!("{}: {e}", path.display()))?;
        }
    }
    info!("elyd: wiped {}", root.display());
    Ok(())
}

/// Opens `path` with the connection settings of docs/ely-data.md section 2, creating it with `mode` and migrating it.
pub fn open(path: &Path, mode: u32, migrations: &[&str]) -> Result<Connection, String> {
    let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
    if !path
        .try_exists()
        .map_err(|e| format!("{}: {e}", path.display()))?
    {
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(mode)
            .open(path)
            .and_then(|_| fs::set_permissions(path, Permissions::from_mode(mode)))
            .map_err(|e| format!("{}: {e}", path.display()))?;
    }
    let mut conn = Connection::open(path).map_err(context)?;
    conn.busy_timeout(Duration::from_secs(5)).map_err(context)?;
    let journal_mode: String = conn
        .pragma_update_and_check(None, "journal_mode", "WAL", |row| row.get(0))
        .map_err(context)?;
    if journal_mode != "wal" {
        return Err(format!(
            "{}: journal_mode is {journal_mode}, not wal",
            path.display()
        ));
    }
    conn.pragma_update(None, "foreign_keys", "ON")
        .map_err(context)?;
    conn.pragma_update(None, "recursive_triggers", "ON")
        .map_err(context)?;
    let from = migrate(&mut conn, migrations).map_err(|e| format!("{}: {e}", path.display()))?;
    if from != migrations.len() {
        info!(
            "elyd: migrated {} from version {from} to {}",
            path.display(),
            migrations.len()
        );
    }
    Ok(conn)
}

/// Runs the migrations `user_version` lacks in one transaction and returns the version it found; refuses a store a newer elyd wrote.
pub fn migrate(conn: &mut Connection, migrations: &[&str]) -> Result<usize, String> {
    let target = migrations.len();
    if user_version(conn)? == target {
        return Ok(target);
    }
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|e| e.to_string())?;
    let version = user_version(&tx)?;
    if version > target {
        return Err(format!(
            "user_version {version} is newer than this elyd's {target}"
        ));
    }
    for (number, sql) in migrations.iter().enumerate().skip(version) {
        tx.execute_batch(sql)
            .map_err(|e| format!("migration {} failed: {e}", number + 1))?;
    }
    tx.pragma_update(None, "user_version", target as i64)
        .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(version)
}

fn user_version(conn: &Connection) -> Result<usize, String> {
    conn.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))
        .map_err(|e| e.to_string())
        .and_then(|v| usize::try_from(v).map_err(|_| format!("user_version {v} is negative")))
}

/// The journal shard that holds rows written at `ts`: `YYYY-MM-DD.sqlite` by UTC date.
pub fn shard_path(journal: &Path, ts: i64) -> Result<PathBuf, String> {
    let date = OffsetDateTime::from_unix_timestamp_nanos(i128::from(ts) * 1_000_000)
        .map_err(|e| format!("time {ts}: {e}"))?
        .date();
    let name = date.format(SHARD_DATE).map_err(|e| e.to_string())?;
    Ok(journal.join(format!("{name}.sqlite")))
}

/// The first millisecond of the shard named `name`, or `None` for a name that is no shard's; callers report that `None`.
fn shard_start(name: &str) -> Option<i64> {
    let date = Date::parse(name.strip_suffix(".sqlite")?, SHARD_DATE).ok()?;
    Some(date.midnight().assume_utc().unix_timestamp() * 1000)
}

/// The journal shard elyd used last, kept open: a closing connection takes the file for itself, and other callers waiting on its lock can wait past `busy_timeout`.
static SHARD: Mutex<Option<(PathBuf, Connection)>> = Mutex::new(None);

/// `SHARD`, held until the guard drops.
fn kept_shard() -> Result<MutexGuard<'static, Option<(PathBuf, Connection)>>, String> {
    SHARD
        .lock()
        .map_err(|_| "the journal connection's lock is poisoned".to_owned())
}

/// The connection to the shard at `path`: the one `kept`, or a new one opened after the kept one is closed.
fn connection<'a>(
    kept: &'a mut Option<(PathBuf, Connection)>,
    path: &Path,
) -> Result<&'a mut Connection, String> {
    let connection = match kept.take() {
        Some((open, connection)) if open == path => connection,
        other => {
            drop(other);
            JOURNAL.open(path)?
        }
    };
    Ok(&mut kept.insert((path.to_owned(), connection)).1)
}

/// Runs `f` on the connection to the shard at `path`, one call at a time.
fn on_shard<T>(
    path: &Path,
    f: impl FnOnce(&mut Connection) -> Result<T, String>,
) -> Result<T, String> {
    f(connection(&mut *kept_shard()?, path)?)
}

/// Appends one audit row to the shard of its `ts`.
pub fn append_audit(journal: &Path, row: &AuditRow) -> Result<(), String> {
    let path = shard_path(journal, row.0)?;
    on_shard(&path, |conn| {
        conn.execute(
            "INSERT INTO audit (ts, app, action, target, decision, detail) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![row.0, row.1, row.2, row.3, row.4, row.5],
        )
        .map_err(|e| format!("{}: {e}", path.display()))?;
        Ok(())
    })
}

/// The journal's shards with their first millisecond, in date order; fails on an entry that is neither a shard nor its WAL or shared-memory file.
fn shards(journal: &Path) -> Result<Vec<(i64, PathBuf)>, String> {
    let mut shards = Vec::new();
    for entry in fs::read_dir(journal).map_err(|e| format!("{}: {e}", journal.display()))? {
        let path = entry
            .map_err(|e| format!("{}: {e}", journal.display()))?
            .path();
        let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
        let sidecar_of = name
            .strip_suffix("-wal")
            .or_else(|| name.strip_suffix("-shm"));
        match (shard_start(sidecar_of.unwrap_or(name)), sidecar_of) {
            (Some(_), Some(_)) => {}
            (Some(start), None) => shards.push((start, path)),
            (None, _) => return Err(format!("{}: not a journal shard", path.display())),
        }
    }
    shards.sort();
    Ok(shards)
}

/// Audit rows with `since <= ts <= until`, of `app` and `action` unless empty, in `ts` order, at most `limit`.
pub fn query_audit(
    journal: &Path,
    since: i64,
    until: i64,
    app: &str,
    action: &str,
    limit: u32,
) -> Result<Vec<AuditRow>, String> {
    let mut rows = Vec::new();
    let mut kept = kept_shard()?;
    for (start, path) in shards(journal)? {
        if start > until || start.saturating_add(DAY_MS) <= since || rows.len() >= limit as usize {
            continue;
        }
        let conn = connection(&mut kept, &path)?;
        let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
        let mut statement = conn
                .prepare(
                    "SELECT ts, app, action, target, decision, detail FROM audit \
                     WHERE ts BETWEEN ?1 AND ?2 AND (?3 = '' OR app = ?3) AND (?4 = '' OR action = ?4) \
                     ORDER BY ts, id LIMIT ?5",
                )
                .map_err(context)?;
        let found = statement
            .query_map(
                params![
                    since,
                    until,
                    app,
                    action,
                    i64::from(limit) - rows.len() as i64
                ],
                |row| {
                    Ok((
                        row.get(0)?,
                        row.get(1)?,
                        row.get(2)?,
                        row.get(3)?,
                        row.get(4)?,
                        row.get(5)?,
                    ))
                },
            )
            .map_err(context)?;
        for row in found {
            rows.push(row.map_err(context)?);
        }
    }
    Ok(rows)
}

/// One row of the journal's `entries` table.
#[derive(Clone)]
pub struct Entry {
    pub ts: i64,
    pub session: String,
    pub app: String,
    pub kind: String,
    pub route: Option<String>,
    pub model: Option<String>,
    pub body: String,
}

/// Appends `entries`, all or none, to the shard of the first one's `ts` and returns their references (`<date>/<entries.id>`); the caller gives them one `ts`.
pub fn append_entries(journal: &Path, entries: &[Entry]) -> Result<Vec<String>, String> {
    append(journal, entries, None)
}

/// Appends `entry` and a `signal` entry pointing at it in one transaction (docs/ely-data.md section 4).
pub fn append_signalled(journal: &Path, entry: &Entry, signal: &str) -> Result<(), String> {
    append(journal, std::slice::from_ref(entry), Some(signal)).map(drop)
}

fn append(journal: &Path, entries: &[Entry], signal: Option<&str>) -> Result<Vec<String>, String> {
    let first = entries
        .first()
        .ok_or_else(|| "no entries to append".to_owned())?;
    let path = shard_path(journal, first.ts)?;
    let date = path
        .file_stem()
        .and_then(|stem| stem.to_str())
        .ok_or_else(|| format!("{}: not a journal shard", path.display()))?
        .to_owned();
    let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
    on_shard(&path, |connection| {
        let transaction = connection.transaction().map_err(context)?;
        let insert = |entry: &Entry| {
            transaction
                .execute(
                    "INSERT INTO entries (ts, session, app, kind, route, model, body) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![entry.ts, entry.session, entry.app, entry.kind, entry.route, entry.model, entry.body],
                )
                .map(|_| format!("{date}/{}", transaction.last_insert_rowid()))
                .map_err(context)
        };
        let references = entries.iter().map(insert).collect::<Result<Vec<_>, _>>()?;
        if let Some(signal) = signal {
            insert(&Entry {
                kind: "signal".to_owned(),
                route: None,
                model: None,
                body: serde_json::json!({"entry": references[0], "signal": signal}).to_string(),
                ..first.clone()
            })?;
        }
        transaction.commit().map_err(context)?;
        Ok(references)
    })
}

/// The date and `entries.id` a reference `<date>/<entries.id>` names.
pub fn reference(reference: &str) -> Result<(String, i64), String> {
    reference
        .split_once('/')
        .filter(|(date, _)| shard_start(&format!("{date}.sqlite")).is_some())
        .and_then(|(date, id)| Some((date.to_owned(), id.parse().ok()?)))
        .ok_or_else(|| format!("{reference:?} is no journal reference"))
}

fn shard_date(path: &Path) -> Result<String, String> {
    path.file_stem()
        .and_then(|stem| stem.to_str())
        .map(str::to_owned)
        .ok_or_else(|| format!("{}: not a journal shard", path.display()))
}

/// The `signal` entries after the one `after` names (`None`: from the first), in shard and ID order, each with its reference and body.
pub fn signals_after(journal: &Path, after: Option<&str>) -> Result<Vec<(String, String)>, String> {
    let (from, last) = after.map(reference).transpose()?.unwrap_or_default();
    let mut found = Vec::new();
    let mut kept = kept_shard()?;
    for (_, path) in shards(journal)? {
        let date = shard_date(&path)?;
        if date < from {
            continue;
        }
        let conn = connection(&mut kept, &path)?;
        let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
        let mut statement = conn
            .prepare("SELECT id, body FROM entries WHERE kind = 'signal' AND id > ?1 ORDER BY id")
            .map_err(context)?;
        let rows = statement
            .query_map([if date == from { last } else { 0 }], |row| {
                Ok((format!("{date}/{}", row.get::<_, i64>(0)?), row.get(1)?))
            })
            .map_err(context)?;
        for row in rows {
            found.push(row.map_err(context)?);
        }
    }
    Ok(found)
}

/// The entry `at` names as `(kind, app, session, body)`, or `None` when there is none.
pub fn entry(journal: &Path, at: &str) -> Result<Option<(String, String, String, String)>, String> {
    let (date, id) = reference(at)?;
    let path = journal.join(format!("{date}.sqlite"));
    if !path
        .try_exists()
        .map_err(|e| format!("{}: {e}", path.display()))?
    {
        return Ok(None);
    }
    let mut kept = kept_shard()?;
    connection(&mut kept, &path)?
        .query_row(
            "SELECT kind, app, session, body FROM entries WHERE id = ?1",
            [id],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .optional()
        .map_err(|e| format!("{}: {e}", path.display()))
}

/// One entry of a session: `reference` is `<date>/<entries.id>` (docs/ely-data.md section 4).
#[derive(Clone, Debug, PartialEq)]
pub struct SessionEntry {
    pub reference: String,
    pub kind: String,
    pub route: Option<String>,
    pub body: String,
}

/// The `user`, `assistant` and `signal` entries `app` wrote in `session`, in the order written.
pub fn session_entries(
    journal: &Path,
    app: &str,
    session: &str,
) -> Result<Vec<SessionEntry>, String> {
    let mut found = Vec::new();
    let mut kept = kept_shard()?;
    for (_, path) in shards(journal)? {
        let date = path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .ok_or_else(|| format!("{}: not a journal shard", path.display()))?
            .to_owned();
        let conn = connection(&mut kept, &path)?;
        let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
        let mut statement = conn
                .prepare(
                    "SELECT id, kind, route, body FROM entries \
                     WHERE app = ?1 AND session = ?2 AND kind IN ('user', 'assistant', 'signal') ORDER BY ts, id",
                )
                .map_err(context)?;
        for row in statement
            .query_map(params![app, session], |row| {
                Ok(SessionEntry {
                    reference: format!("{date}/{}", row.get::<_, i64>(0)?),
                    kind: row.get(1)?,
                    route: row.get(2)?,
                    body: row.get(3)?,
                })
            })
            .map_err(context)?
        {
            found.push(row.map_err(context)?);
        }
    }
    Ok(found)
}

/// One entry of the journal as the L2 profile reads it (docs/ely-data.md section 4).
#[derive(Clone, Debug, PartialEq)]
pub struct Logged {
    pub reference: String,
    pub ts: i64,
    pub app: String,
    pub session: String,
    pub kind: String,
    pub route: Option<String>,
    pub body: String,
}

/// The `user`, `assistant`, `signal`, `terminal` and `skill_run` entries, in shard and ID order.
pub fn logged(journal: &Path) -> Result<Vec<Logged>, String> {
    let mut found = Vec::new();
    let mut kept = kept_shard()?;
    for (_, path) in shards(journal)? {
        let date = shard_date(&path)?;
        let conn = connection(&mut kept, &path)?;
        let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
        let mut statement = conn
            .prepare(
                "SELECT id, ts, app, session, kind, route, body FROM entries \
                 WHERE kind IN ('user', 'assistant', 'signal', 'terminal', 'skill_run') ORDER BY id",
            )
            .map_err(context)?;
        for row in statement
            .query_map([], |row| {
                Ok(Logged {
                    reference: format!("{date}/{}", row.get::<_, i64>(0)?),
                    ts: row.get(1)?,
                    app: row.get(2)?,
                    session: row.get(3)?,
                    kind: row.get(4)?,
                    route: row.get(5)?,
                    body: row.get(6)?,
                })
            })
            .map_err(context)?
        {
            found.push(row.map_err(context)?);
        }
    }
    Ok(found)
}

/// The current AI generation, which every memory written now records (docs/ely-data.md sections 5 and 8).
pub fn current_generation(root: &Path, now: i64) -> Result<i64, String> {
    let path = EVOLUTION.path(root, now)?;
    EVOLUTION
        .open(&path)?
        .query_row(
            "SELECT id FROM generations WHERE state = 'current'",
            [],
            |row| row.get(0),
        )
        .map_err(|e| format!("{}: the current generation: {e}", path.display()))
}

/// Whether "local only" is on: `local_only` in evolution's `meta`, off until first set (docs/ely-data.md section 8).
pub fn local_only(root: &Path, now: i64) -> Result<bool, String> {
    let path = EVOLUTION.path(root, now)?;
    let value: Option<String> = EVOLUTION
        .open(&path)?
        .query_row(
            "SELECT value FROM meta WHERE key = 'local_only'",
            [],
            |row| row.get(0),
        )
        .optional()
        .map_err(|e| format!("{}: {e}", path.display()))?;
    match value.as_deref() {
        None | Some("false") => Ok(false),
        Some("true") => Ok(true),
        Some(other) => Err(format!("{}: local_only is {other:?}", path.display())),
    }
}

pub fn set_local_only(root: &Path, now: i64, enabled: bool) -> Result<(), String> {
    let path = EVOLUTION.path(root, now)?;
    EVOLUTION
        .open(&path)?
        .execute(
            "INSERT INTO meta (key, value) VALUES ('local_only', ?1) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            params![if enabled { "true" } else { "false" }],
        )
        .map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(())
}

#[cfg(test)]
#[path = "store_tests.rs"]
mod tests;
