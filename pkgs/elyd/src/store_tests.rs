use super::*;
use proptest::collection::vec;
use proptest::prelude::*;
use tempfile::TempDir;

const APPS: [&str; 3] = ["ely-shell", "ely-agent", "unknown"];
const ACTIONS: [&str; 3] = ["Audit.Query", "Memory.Search", "Skills.Run"];

fn ely() -> TempDir {
    let root = tempfile::tempdir().unwrap();
    for dir in DIRS {
        fs::create_dir(root.path().join(dir)).unwrap();
    }
    root
}

fn rows(conn: &Connection, table: &str) -> Vec<String> {
    let mut statement = conn
        .prepare(&format!(
            "SELECT quote(id) || ',' || quote(ts) || ',' || quote(app) FROM {table} ORDER BY id"
        ))
        .unwrap();
    statement
        .query_map([], |row| row.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect()
}

fn schema(conn: &Connection) -> Vec<String> {
    let mut statement = conn.prepare("SELECT type || ' ' || name || ' ' || coalesce(sql, '') FROM sqlite_master ORDER BY name").unwrap();
    statement
        .query_map([], |row| row.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect()
}

/// The store kept in the file `name` under `/ely`.
fn store(name: &str) -> &'static Store {
    STORES
        .iter()
        .find(|store| matches!(store.place, Place::File(file) if file == name))
        .unwrap()
}

fn creates(count: usize) -> Vec<String> {
    (1..=count)
        .map(|i| format!("CREATE TABLE t{i} (x INTEGER PRIMARY KEY);"))
        .collect()
}

#[test]
fn every_schema_runs_with_its_mode_and_a_second_open_keeps_it() {
    register_vec().unwrap();
    let root = ely();
    open_all(root.path(), 0).unwrap();
    for store in &STORES {
        let path = store.path(root.path(), 0).unwrap();
        assert_eq!(
            fs::metadata(&path).unwrap().permissions().mode() & 0o777,
            store.mode,
            "{}",
            path.display()
        );
        let before = schema(&store.open(&path).unwrap());
        let conn = store.open(&path).unwrap();
        assert_eq!(user_version(&conn).unwrap(), store.migrations.len());
        assert_eq!(schema(&conn), before);
        for (_, table, sql) in VEC
            .iter()
            .filter(|(vec_store, ..)| vec_store.path(root.path(), 0).unwrap() == path)
        {
            conn.execute_batch(&sql.replace("{dim}", "4")).unwrap();
            conn.execute(
                &format!("INSERT INTO {table} (rowid, embedding) VALUES (1, '[1, 0, 0, 0]')"),
                [],
            )
            .unwrap_or_else(|e| panic!("{table}: {e}"));
        }
    }
    assert!(
        root.path()
            .join("journal/1970-01-01.sqlite")
            .try_exists()
            .unwrap()
    );
}

#[test]
fn the_layout_check_names_a_stray_entry_and_a_missing_directory() {
    let root = ely();
    check_layout(root.path()).unwrap();
    fs::write(root.path().join("stray"), "").unwrap();
    assert!(check_layout(root.path()).unwrap_err().contains("stray"));
    fs::remove_file(root.path().join("stray")).unwrap();
    fs::remove_dir(root.path().join("journal")).unwrap();
    assert!(
        check_layout(root.path())
            .unwrap_err()
            .ends_with("journal: missing")
    );
    std::os::unix::fs::symlink("models", root.path().join("journal")).unwrap();
    assert!(
        check_layout(root.path())
            .unwrap_err()
            .ends_with("journal: a symbolic link, not a directory")
    );
    fs::remove_file(root.path().join("journal")).unwrap();
    fs::write(root.path().join("journal"), "").unwrap();
    assert!(
        check_layout(root.path())
            .unwrap_err()
            .ends_with("journal: not a directory")
    );
}

#[test]
fn the_layout_check_reports_the_error_it_cannot_see_past() {
    let root = ely();
    fs::set_permissions(root.path(), Permissions::from_mode(0o400)).unwrap();
    let error = check_layout(root.path()).unwrap_err();
    fs::set_permissions(root.path(), Permissions::from_mode(0o700)).unwrap();
    assert!(
        error.contains("Permission denied") && !error.contains("missing"),
        "{error}"
    );
}

#[test]
fn a_query_fails_on_a_journal_entry_that_is_no_shard() {
    let journal = tempfile::tempdir().unwrap();
    for name in ["1970-01-01.sqlite-wal", "1970-01-01.sqlite-shm"] {
        fs::write(journal.path().join(name), "").unwrap();
    }
    assert_eq!(query_audit(journal.path(), 0, 1, "", "", 10).unwrap(), []);
    fs::write(journal.path().join("notes.txt"), "").unwrap();
    let error = query_audit(journal.path(), 0, 1, "", "", 10).unwrap_err();
    assert!(error.ends_with("notes.txt: not a journal shard"), "{error}");
}

#[test]
fn every_primary_key_column_refuses_null() {
    let root = ely();
    open_all(root.path(), 0).unwrap();
    for store in &STORES {
        let path = store.path(root.path(), 0).unwrap();
        let conn = store.open(&path).unwrap();
        let mut tables = conn
            .prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite%' AND name NOT LIKE '%fts%'")
            .unwrap();
        let tables: Vec<String> = tables
            .query_map([], |row| row.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        for table in tables {
            let mut columns = conn
                .prepare("SELECT name, type, \"notnull\" FROM pragma_table_info(?1) WHERE pk > 0")
                .unwrap();
            let columns: Vec<(String, String, bool)> = columns
                .query_map([&table], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
                .unwrap()
                .map(Result::unwrap)
                .collect();
            if let [(_, kind, _)] = columns.as_slice()
                && kind == "INTEGER"
            {
                continue;
            }
            for (column, _, not_null) in columns {
                assert!(not_null, "{}: {table}.{column} takes NULL", path.display());
            }
        }
    }
}

#[test]
fn evolution_starts_with_one_current_generation_and_refuses_a_second() {
    let root = ely();
    open_all(root.path(), 0).unwrap();
    let evolution = store("evolution/evolution.sqlite");
    let conn = evolution
        .open(&evolution.path(root.path(), 0).unwrap())
        .unwrap();
    let current: Vec<(i64, Option<i64>)> = conn
        .prepare("SELECT id, parent FROM generations WHERE state = 'current'")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(current, [(1, None)]);
    let second =
        "INSERT INTO generations (parent, created_at, summary, state) VALUES (1, 0, '', 'current')";
    assert!(conn.execute(second, []).is_err());
    conn.execute("UPDATE generations SET state = 'past' WHERE id = 1", [])
        .unwrap();
    conn.execute(second, []).unwrap();
}

#[test]
fn entries_appended_together_are_all_written_or_none() {
    let ely = ely();
    let journal = ely.path().join("journal");
    let entry = |kind: &str| Entry {
        ts: DAY_MS,
        session: "s".to_owned(),
        app: "ely-shell".to_owned(),
        kind: kind.to_owned(),
        route: None,
        model: None,
        body: "{}".to_owned(),
    };
    append_entries(&journal, &[entry("user")]).unwrap();
    JOURNAL
        .open(&shard_path(&journal, DAY_MS).unwrap())
        .unwrap()
        .execute_batch("CREATE TRIGGER no_user BEFORE INSERT ON entries WHEN NEW.kind = 'user' BEGIN SELECT RAISE(ABORT, 'no user'); END")
        .unwrap();
    assert!(
        append_entries(&journal, &[entry("signal"), entry("user")])
            .unwrap_err()
            .contains("no user")
    );
    let kinds: Vec<String> = session_entries(&journal, "ely-shell", "s")
        .unwrap()
        .into_iter()
        .map(|found| found.kind)
        .collect();
    assert_eq!(kinds, ["user"]);
}

#[test]
fn an_entry_written_with_its_signal_is_what_the_signal_names_and_both_are_found_again() {
    let ely = ely();
    let journal = ely.path().join("journal");
    let run = Entry {
        ts: DAY_MS,
        session: String::new(),
        app: "org.example.A".to_owned(),
        kind: "skill_run".to_owned(),
        route: None,
        model: None,
        body: "{}".to_owned(),
    };
    append_signalled(&journal, &run, "succeeded").unwrap();
    let signals = signals_after(&journal, None).unwrap();
    assert_eq!(signals.len(), 1);
    let named: serde_json::Value = serde_json::from_str(&signals[0].1).unwrap();
    assert_eq!(named["signal"], "succeeded");
    let found = entry(&journal, named["entry"].as_str().unwrap()).unwrap();
    assert_eq!(
        found,
        Some((
            "skill_run".to_owned(),
            "org.example.A".to_owned(),
            String::new(),
            "{}".to_owned()
        ))
    );
    assert_eq!(signals_after(&journal, Some(&signals[0].0)).unwrap(), []);
    assert_eq!(entry(&journal, "1970-01-09/1").unwrap(), None);
    assert!(entry(&journal, "not a reference").is_err());
}

#[test]
fn a_first_version_shard_keeps_its_entries_and_takes_activity() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("shard.sqlite");
    let old = open(&path, 0o600, &JOURNAL.migrations[..1]).unwrap();
    for kind in ["user", "terminal"] {
        old.execute(
            "INSERT INTO entries (ts, session, app, kind, body) VALUES (1, 's', 'ely-shell', ?1, 'b')",
            [kind],
        )
        .unwrap();
    }
    assert!(old.execute("INSERT INTO entries (ts, session, app, kind, body) VALUES (1, '', 'elyd', 'activity', 'b')", []).is_err());
    let before = rows(&old, "entries");
    drop(old);
    let conn = JOURNAL.open(&path).unwrap();
    assert_eq!(rows(&conn, "entries"), before);
    conn.execute("INSERT INTO entries (ts, session, app, kind, body) VALUES (1, '', 'elyd', 'activity', 'b')", [])
        .unwrap();
    assert!(
        conn.execute("DELETE FROM entries WHERE id = 1", [])
            .is_err()
    );
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn journal_rows_cannot_be_changed_deleted_or_replaced(
        written in vec((any::<i64>(), 0..APPS.len()), 1..8),
        pick in any::<prop::sample::Index>(),
    ) {
        let dir = tempfile::tempdir().unwrap();
        let conn = JOURNAL.open(&dir.path().join("shard.sqlite")).unwrap();
        for (ts, app) in &written {
            conn.execute(
                "INSERT INTO audit (ts, app, action, target, decision, detail) VALUES (?1, ?2, 'Audit.Query', '', 'allowed', '')",
                params![ts, APPS[*app]],
            ).unwrap();
            conn.execute(
                "INSERT INTO entries (ts, session, app, kind, body) VALUES (?1, 's', ?2, 'user', 'b')",
                params![ts, APPS[*app]],
            ).unwrap();
        }
        let id = pick.index(written.len()) as i64 + 1;
        let before = (rows(&conn, "audit"), rows(&conn, "entries"));
        for sql in [
            "UPDATE audit SET detail = 'x' WHERE id = ?1",
            "DELETE FROM audit WHERE id = ?1",
            "INSERT OR REPLACE INTO audit (id, ts, app, action, target, decision, detail) VALUES (?1, 0, 'a', 'b', '', 'allowed', '')",
            "UPDATE entries SET body = 'x' WHERE id = ?1",
            "DELETE FROM entries WHERE id = ?1",
            "INSERT OR REPLACE INTO entries (id, ts, session, app, kind, body) VALUES (?1, 0, 's', 'a', 'user', 'b')",
        ] {
            prop_assert!(conn.execute(sql, [id]).is_err(), "{} succeeded", sql);
        }
        prop_assert_eq!((rows(&conn, "audit"), rows(&conn, "entries")), before);
    }

    #[test]
    fn a_primary_key_takes_one_row(key in "[a-z0-9]{1,12}") {
        let root = ely();
        open_all(root.path(), 0).unwrap();
        let mut cases: Vec<(&Store, &str)> = STORES
            .iter()
            .map(|store| (store, "INSERT INTO meta (key, value) VALUES (?1, 'v')"))
            .collect();
        cases.extend([
            (store("models/models.sqlite"), "INSERT INTO models (sha256, file, role, name, bytes, license, added_at, generation) VALUES (?1, 'f', 'chat', 'n', 1, 'l', 0, 0)"),
            (store("skills/skills.sqlite"), "INSERT INTO skills (name, layer, state, version, nar_sha256, permissions_sha256, first_run_confirmed, installed_at, generation) VALUES (?1, 'user', 'trial', '1', 'n', 'p', 0, 0, 0)"),
            (store("intents/intents.sqlite"), "INSERT INTO calendar (path, uid, ics) VALUES (?1, 'u', 'i')"),
            (store("evolution/evolution.sqlite"), "INSERT INTO profile (key, value, generation) VALUES (?1, 'v', 0)"),
            (store("memory/index.sqlite"), "INSERT INTO documents (path, kind, mtime, sha256, indexed_at) VALUES (?1, 'other', 0, 's', 0)"),
        ]);
        for (store, sql) in cases {
            let path = store.path(root.path(), 0).unwrap();
            let file = path.display();
            let conn = store.open(&path).unwrap();
            conn.execute(sql, [&key]).unwrap();
            prop_assert!(conn.execute(sql, [&key]).is_err(), "{}: {} took a second row", file, sql);
            prop_assert!(conn.execute(sql, [rusqlite::types::Null]).is_err(), "{}: {} took a NULL key", file, sql);
        }
    }

    #[test]
    fn a_failed_migration_leaves_the_store_as_it_was(applied in 0usize..3, more in 0usize..3) {
        let mut conn = Connection::open_in_memory().unwrap();
        let good = creates(applied + more);
        let first: Vec<&str> = good[..applied].iter().map(String::as_str).collect();
        migrate(&mut conn, &first).unwrap();
        let before = schema(&conn);
        let mut next: Vec<&str> = good.iter().map(String::as_str).collect();
        next.push("CREATE TABLE half (x INTEGER); INSERT INTO missing VALUES (1);");
        let error = migrate(&mut conn, &next).unwrap_err();
        prop_assert!(error.contains(&format!("migration {}", applied + more + 1)), "{}", error);
        prop_assert_eq!(schema(&conn), before);
        prop_assert_eq!(user_version(&conn).unwrap(), applied);
    }

    #[test]
    fn a_store_a_newer_elyd_wrote_is_refused(known in 0usize..4, newer in 1usize..4) {
        let mut conn = Connection::open_in_memory().unwrap();
        let all = creates(known + newer);
        let all: Vec<&str> = all.iter().map(String::as_str).collect();
        migrate(&mut conn, &all).unwrap();
        prop_assert!(migrate(&mut conn, &all[..known]).unwrap_err().contains("newer"));
        prop_assert_eq!(user_version(&conn).unwrap(), known + newer);
    }

    #[test]
    fn a_row_lands_in_the_shard_of_its_utc_day(ts in 0i64..4_102_444_800_000) {
        let path = shard_path(Path::new("journal"), ts).unwrap();
        let start = shard_start(path.file_name().unwrap().to_str().unwrap()).unwrap();
        prop_assert!(start <= ts && ts < start + DAY_MS, "{} in {}", ts, path.display());
    }

    #[test]
    fn a_query_returns_the_matching_rows_in_time_order(
        written in vec((0i64..4 * DAY_MS, 0..APPS.len(), 0..ACTIONS.len()), 0..24),
        since in -DAY_MS..5 * DAY_MS,
        span in 0i64..5 * DAY_MS,
        app in proptest::option::of(0..APPS.len()),
        action in proptest::option::of(0..ACTIONS.len()),
        limit in 0u32..30,
    ) {
        let journal = tempfile::tempdir().unwrap();
        for (ts, a, b) in &written {
            let row = (*ts, APPS[*a].to_owned(), ACTIONS[*b].to_owned(), String::new(), "allowed".to_owned(), String::new());
            append_audit(journal.path(), &row).unwrap();
        }
        let app = app.map_or("", |a| APPS[a]);
        let action = action.map_or("", |b| ACTIONS[b]);
        let mut expected: Vec<AuditRow> = written
            .iter()
            .filter(|(ts, a, b)| (since..=since + span).contains(ts) && (app.is_empty() || APPS[*a] == app) && (action.is_empty() || ACTIONS[*b] == action))
            .map(|(ts, a, b)| (*ts, APPS[*a].to_owned(), ACTIONS[*b].to_owned(), String::new(), "allowed".to_owned(), String::new()))
            .collect();
        expected.sort_by_key(|row| row.0);
        expected.truncate(limit as usize);
        prop_assert_eq!(query_audit(journal.path(), since, since + span, app, action, limit).unwrap(), expected);
    }
}

#[test]
fn writers_on_threads_of_their_own_keep_no_caller_of_the_journal_waiting_until_it_fails() {
    let journal = tempfile::tempdir().unwrap();
    let path = journal.path().to_owned();
    let row = |app: &str| {
        (
            0,
            app.to_owned(),
            "Audit.Query".to_owned(),
            String::new(),
            "allowed".to_owned(),
            String::new(),
        )
    };
    let until = std::time::Instant::now() + Duration::from_secs(8);
    let errors: Vec<String> = std::thread::scope(|scope| {
        let callers: Vec<_> = APPS
            .iter()
            .map(|app| {
                let path = &path;
                scope.spawn(move || {
                    let mut errors = Vec::new();
                    while std::time::Instant::now() < until {
                        if let Err(e) = append_audit(path, &row(app)) {
                            errors.push(e);
                        }
                        if let Err(e) = query_audit(path, 0, 0, app, "", 1) {
                            errors.push(e);
                        }
                    }
                    errors
                })
            })
            .collect();
        callers
            .into_iter()
            .flat_map(|caller| caller.join().unwrap())
            .collect()
    });
    assert_eq!(errors, Vec::<String>::new());
}

#[test]
fn a_shard_being_created_keeps_no_read_of_the_journal_from_failing() {
    let journal = tempfile::tempdir().unwrap();
    let path = journal.path().to_owned();
    let done = std::sync::atomic::AtomicBool::new(false);
    let (written, read) = std::thread::scope(|scope| {
        let reader = scope.spawn(|| {
            let (mut queries, mut errors) = (0u32, Vec::new());
            while !done.load(std::sync::atomic::Ordering::SeqCst) {
                queries += 1;
                if let Err(e) = query_audit(&path, -1, -1, "", "", 1) {
                    errors.push(e);
                }
            }
            (queries, errors)
        });
        let writer = scope.spawn(|| {
            (0..400)
                .filter_map(|day| {
                    let row = (
                        day * DAY_MS,
                        APPS[0].to_owned(),
                        ACTIONS[0].to_owned(),
                        String::new(),
                        "allowed".to_owned(),
                        String::new(),
                    );
                    append_audit(&path, &row).err()
                })
                .collect::<Vec<String>>()
        });
        let written = writer.join();
        done.store(true, std::sync::atomic::Ordering::SeqCst);
        (written, reader.join())
    });
    let (queries, errors) = read.unwrap();
    assert_eq!(written.unwrap(), Vec::<String>::new());
    assert!(queries > 0);
    assert_eq!(errors, Vec::<String>::new());
}
