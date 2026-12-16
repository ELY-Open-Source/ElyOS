use super::*;
use proptest::prelude::*;
use std::collections::HashSet;
use tempfile::TempDir;

const SCOPES: [&str; 3] = ["documents", "personal", "terminal"];

fn memory() -> (TempDir, Connection) {
    store::register_vec().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let conn = MEMORY.open(&dir.path().join("memory.sqlite")).unwrap();
    conn.execute_batch(&include_str!("../schema/memory/vec.sql").replace("{dim}", "4"))
        .unwrap();
    (dir, conn)
}

fn write(conn: &mut Connection, scope: &str, text: &str, vector: [f32; 4]) -> u64 {
    let new = New {
        scope,
        kind: "fact",
        text,
        source_kind: "user",
        source_ref: "user",
        now: 1,
        generation: 1,
        vector: &vector,
    };
    add(conn, &new, |_| Ok(())).unwrap()
}

fn count(conn: &Connection, statement: &str, id: u64) -> u64 {
    conn.query_row(statement, [id], |row| row.get(0)).unwrap()
}

fn scopes(picked: &[bool]) -> Vec<String> {
    SCOPES
        .iter()
        .zip(picked)
        .filter(|(_, on)| **on)
        .map(|(scope, _)| (*scope).to_owned())
        .collect()
}

proptest! {
    #[test]
    fn a_search_finds_every_memory_of_its_scopes_and_none_of_the_others(
        written in prop::collection::vec((0..SCOPES.len(), prop::array::uniform4(-1.0f32..1.0)), 0..12),
        picked in prop::array::uniform3(any::<bool>()),
        query in prop::array::uniform4(-1.0f32..1.0),
    ) {
        let (_dir, mut conn) = memory();
        let mut expected = HashSet::new();
        for (at, (scope, vector)) in written.iter().enumerate() {
            let id = write(&mut conn, SCOPES[*scope], &format!("note {at}"), *vector);
            if picked[*scope] {
                expected.insert(id);
            }
        }
        let hits = search(&conn, "note", &query, &scopes(&picked), LIMIT).unwrap();
        let found: HashSet<u64> = hits.iter().map(|hit| hit.0).collect();
        prop_assert_eq!(found.len(), hits.len());
        prop_assert_eq!(found, expected);
        for hit in &hits {
            prop_assert!(scopes(&picked).contains(&hit.1), "{:?}", hit);
        }
    }

    #[test]
    fn a_forgotten_memory_is_gone_from_the_table_the_text_index_and_the_vectors(
        written in prop::collection::vec(any::<bool>(), 1..10),
    ) {
        let (_dir, mut conn) = memory();
        let ids: Vec<(u64, bool)> = written
            .iter()
            .enumerate()
            .map(|(at, gone)| (write(&mut conn, "personal", &format!("word{at} shared"), [at as f32, 1.0, 0.0, 0.0]), *gone))
            .collect();
        for (id, gone) in &ids {
            if *gone {
                forget(&mut conn, *id, |_| Ok(()), |_| Ok(())).unwrap();
            }
        }
        let all = vec!["personal".to_owned()];
        let found: HashSet<u64> = search(&conn, "shared", &[1.0, 1.0, 0.0, 0.0], &all, LIMIT).unwrap().iter().map(|hit| hit.0).collect();
        let listed: HashSet<u64> = list(&conn, "personal", 0, LIMIT).unwrap().iter().map(|row| row.0).collect();
        for (at, (id, gone)) in ids.iter().enumerate() {
            prop_assert_eq!(find(&conn, *id).unwrap().is_none(), *gone);
            prop_assert_eq!(found.contains(id), !gone);
            prop_assert_eq!(listed.contains(id), !gone);
            let matches = format!("SELECT count(*) FROM memories_fts WHERE memories_fts MATCH 'word{at}' AND rowid = ?1");
            prop_assert_eq!(count(&conn, &matches, *id), u64::from(!gone));
            prop_assert_eq!(count(&conn, "SELECT count(*) FROM memories_vec WHERE rowid = ?1", *id), u64::from(!gone));
        }
    }

    #[test]
    fn a_search_reads_only_what_the_owners_application_reads_and_a_change_is_refused_before_the_memory_is_looked_at(
        uid in prop::option::of(999u32..1002),
        known in any::<bool>(),
        reads in prop::array::uniform3(any::<bool>()),
        writes in prop::array::uniform3(any::<bool>()),
        requested in prop::array::uniform3(any::<bool>()),
        target in prop::option::of(0..SCOPES.len()),
        written in prop::collection::vec(0..SCOPES.len(), 0..8),
    ) {
        let mut grants: Vec<String> = scopes(&reads).iter().map(|scope| format!("memory.read:{scope}")).collect();
        grants.extend(scopes(&writes).iter().map(|scope| format!("memory.write:{scope}")));
        let apps = HashMap::from([("org.example.A".to_owned(), grants)]);
        let who = Caller { uid, app: (if known { "org.example.A" } else { "org.example.B" }).to_owned() };
        let trusted = uid == Some(1000) && known;
        let wanted = if requested.contains(&true) { scopes(&requested) } else { scopes(&reads) };
        let may_read = trusted && !wanted.is_empty() && wanted.iter().all(|scope| scopes(&reads).contains(scope));
        let reading = readable(1000, &apps, &who, scopes(&requested));
        prop_assert_eq!(reading.is_ok(), may_read, "{:?}", reading);
        if let Ok(read) = reading {
            prop_assert_eq!(&read, &wanted);
            let (_dir, mut conn) = memory();
            for (at, scope) in written.iter().enumerate() {
                write(&mut conn, SCOPES[*scope], &format!("note {at}"), [1.0, 0.0, 0.0, 0.0]);
            }
            for hit in search(&conn, "note", &[1.0, 0.0, 0.0, 0.0], &read, LIMIT).unwrap() {
                prop_assert!(scopes(&reads).contains(&hit.1), "{:?}", hit);
            }
        }
        let expected = match target {
            _ if !trusted || !writes.contains(&true) => "denied",
            None => "missing",
            Some(at) if writes[at] => "allowed",
            Some(_) => "denied",
        };
        let decided = match writing(1000, &apps, &who, target.map(|at| SCOPES[at])) {
            Writing::Allowed => "allowed",
            Writing::Denied(_) => "denied",
            Writing::Missing => "missing",
        };
        prop_assert_eq!(decided, expected);
    }

    #[test]
    fn an_id_beyond_the_stores_keys_names_no_memory(id in (i64::MAX as u64 + 1)..=u64::MAX) {
        let (_dir, mut conn) = memory();
        write(&mut conn, "personal", "kept", [1.0, 0.0, 0.0, 0.0]);
        prop_assert_eq!(find(&conn, id).unwrap(), None);
        let missing = |scope: Option<&str>| {
            assert_eq!(scope, None);
            Err(Error::NotFound(format!("no memory {id}")))
        };
        prop_assert!(matches!(forget(&mut conn, id, missing, |_| Ok(())), Err(Error::NotFound(_))));
        prop_assert!(matches!(edit(&mut conn, id, ("x", &[0.0; 4]), (1, 1), missing, |_| Ok(())), Err(Error::NotFound(_))));
    }

    #[test]
    fn a_query_is_never_read_as_full_text_syntax(query in "\\PC*") {
        let (_dir, mut conn) = memory();
        write(&mut conn, "personal", "plain", [1.0, 0.0, 0.0, 0.0]);
        prop_assert!(search(&conn, &query, &[1.0, 0.0, 0.0, 0.0], &["personal".to_owned()], 5).is_ok());
    }
}

#[test]
fn an_edit_replaces_the_text_in_the_index_and_stamps_the_memory() {
    let (_dir, mut conn) = memory();
    let id = write(&mut conn, "personal", "lives in Lyon", [1.0, 0.0, 0.0, 0.0]);
    edit(
        &mut conn,
        id,
        ("lives in Paris", &[0.0, 1.0, 0.0, 0.0]),
        (7, 3),
        |scope| {
            assert_eq!(scope, Some("personal"));
            Ok(())
        },
        |before| {
            assert_eq!(before, "lives in Lyon");
            Ok(())
        },
    )
    .unwrap();
    let personal = vec!["personal".to_owned()];
    assert_eq!(
        search(&conn, "Paris", &[0.0, 1.0, 0.0, 0.0], &personal, 5).unwrap(),
        [(
            id,
            "personal".to_owned(),
            "fact".to_owned(),
            "lives in Paris".to_owned(),
            7
        )]
    );
    assert_eq!(
        count(
            &conn,
            "SELECT count(*) FROM memories_fts WHERE memories_fts MATCH 'Lyon' AND rowid = ?1",
            id
        ),
        0
    );
    assert_eq!(
        count(&conn, "SELECT generation FROM memories WHERE id = ?1", id),
        3
    );
}

#[test]
fn a_failed_audit_leaves_the_memory_as_it_was() {
    let (_dir, mut conn) = memory();
    let refused = || Err(Error::Failed("audit".to_owned()));
    let new = New {
        scope: "personal",
        kind: "fact",
        text: "never written",
        source_kind: "user",
        source_ref: "user",
        now: 1,
        generation: 1,
        vector: &[1.0, 0.0, 0.0, 0.0],
    };
    assert!(add(&mut conn, &new, |_| refused()).is_err());
    assert_eq!(list(&conn, "personal", 0, LIMIT).unwrap(), []);
    let id = write(&mut conn, "personal", "kept", [1.0, 0.0, 0.0, 0.0]);
    assert!(
        edit(
            &mut conn,
            id,
            ("changed", &[0.0, 1.0, 0.0, 0.0]),
            (2, 1),
            |_| Ok(()),
            |_| refused()
        )
        .is_err()
    );
    assert!(forget(&mut conn, id, |_| Ok(()), |_| refused()).is_err());
    assert!(forget(&mut conn, id, |_| refused(), |_| Ok(())).is_err());
    assert_eq!(
        find(&conn, id).unwrap(),
        Some(("personal".to_owned(), "kept".to_owned()))
    );
    assert_eq!(
        count(
            &conn,
            "SELECT count(*) FROM memories_vec WHERE rowid = ?1",
            id
        ),
        1
    );
}

#[test]
fn the_words_of_a_query_are_quoted_and_joined_by_or() {
    assert_eq!(words("  "), None);
    assert_eq!(words("a \"b"), Some("\"a\" OR \"\"\"b\"".to_owned()));
}

#[test]
fn a_change_of_embedding_model_leaves_memories_a_vector_short_until_they_get_one() {
    let (_dir, mut conn) = memory();
    let kept = write(&mut conn, "personal", "kept", [1.0, 0.0, 0.0, 0.0]);
    let changed = write(&mut conn, "personal", "changed", [0.0, 1.0, 0.0, 0.0]);
    let sql = include_str!("../schema/memory/vec.sql");
    assert!(crate::models::size_vectors(&mut conn, "memories_vec", sql, "b", 4).unwrap());
    assert_eq!(
        unvectored(&conn).unwrap(),
        [(kept, "kept".to_owned()), (changed, "changed".to_owned())]
    );
    revector(&mut conn, kept, "kept", &[0.0, 0.0, 1.0, 0.0]).unwrap();
    revector(
        &mut conn,
        changed,
        "before the change",
        &[0.0, 0.0, 0.0, 1.0],
    )
    .unwrap();
    revector(&mut conn, kept, "kept", &[1.0, 0.0, 0.0, 0.0]).unwrap();
    assert_eq!(
        unvectored(&conn).unwrap(),
        [(changed, "changed".to_owned())]
    );
    let personal = vec!["personal".to_owned()];
    let hits = search(&conn, "none", &[0.0, 0.0, 1.0, 0.0], &personal, LIMIT).unwrap();
    assert_eq!(hits.iter().map(|hit| hit.0).collect::<Vec<_>>(), [kept]);
}

#[test]
fn a_commit_that_fails_after_the_audit_row_fails_the_call_and_changes_nothing() {
    let (_dir, mut conn) = memory();
    let id = write(&mut conn, "personal", "kept", [1.0, 0.0, 0.0, 0.0]);
    conn.commit_hook(Some(|| true)).unwrap();
    let mut audited = 0;
    let new = New {
        scope: "personal",
        kind: "fact",
        text: "never written",
        source_kind: "user",
        source_ref: "user",
        now: 1,
        generation: 1,
        vector: &[0.0, 1.0, 0.0, 0.0],
    };
    let added = add(&mut conn, &new, |_| {
        audited += 1;
        Ok(())
    });
    let forgotten = forget(
        &mut conn,
        id,
        |_| Ok(()),
        |_| {
            audited += 1;
            Ok(())
        },
    );
    assert_eq!(audited, 2);
    for failed in [added.map(|_| ()), forgotten] {
        assert!(failure(&failed.unwrap_err()).is_some());
    }
    conn.commit_hook(None::<fn() -> bool>).unwrap();
    assert_eq!(
        list(&conn, "personal", 0, LIMIT)
            .unwrap()
            .iter()
            .map(|row| row.0)
            .collect::<Vec<_>>(),
        [id]
    );
}

#[test]
fn only_a_refusal_and_a_missing_memory_write_no_failure_row() {
    assert_eq!(failure(&Error::Denied("no".to_owned())), None);
    assert_eq!(failure(&Error::NotFound("no memory 9".to_owned())), None);
    assert_eq!(
        failure(&Error::Invalid("the text is empty".to_owned())).as_deref(),
        Some("org.elyos.Ely.Error.Invalid: the text is empty")
    );
}
