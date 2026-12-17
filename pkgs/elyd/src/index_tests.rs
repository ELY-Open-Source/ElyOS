use super::*;
use crate::store;
use proptest::prelude::*;
use tempfile::TempDir;

const SHA: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

fn index() -> (TempDir, Connection) {
    store::register_vec().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let conn = INDEX.open(&dir.path().join("index.sqlite")).unwrap();
    conn.execute_batch(&include_str!("../schema/index/vec.sql").replace("{dim}", "2"))
        .unwrap();
    (dir, conn)
}

fn document<'a>(path: &'a str, sha256: &'a str, chunks: &'a [String]) -> Document<'a> {
    Document {
        path,
        kind: "document",
        mtime: 1,
        sha256,
        chunks,
    }
}

fn rows(conn: &Connection) -> (u64, u64, u64) {
    let count = |sql: &str| conn.query_row(sql, [], |row| row.get(0)).unwrap();
    (
        count("SELECT count(*) FROM chunks"),
        count("SELECT count(*) FROM chunks_vec"),
        count("SELECT count(*) FROM chunks_fts WHERE chunks_fts MATCH 'word'"),
    )
}

#[test]
fn a_document_is_refused_for_a_relative_path_an_unknown_kind_a_bad_digest_or_a_bad_chunk() {
    let good = vec!["word".to_owned()];
    assert_eq!(invalid(&document("/a", SHA, &good)), None);
    assert!(invalid(&document("a", SHA, &good)).is_some());
    assert!(
        invalid(&Document {
            kind: "web",
            ..document("/a", SHA, &good)
        })
        .is_some()
    );
    assert!(invalid(&document("/a", &SHA.to_uppercase(), &good)).is_some());
    assert!(invalid(&document("/a", &SHA[1..], &good)).is_some());
    for bad in [" ".to_owned(), "x".repeat(CHUNK + 1)] {
        assert!(invalid(&document("/a", SHA, &[bad])).is_some());
    }
    assert_eq!(invalid(&document("/a", SHA, &["字".repeat(CHUNK)])), None);
}

#[test]
fn a_failed_audit_keeps_nothing() {
    let (_dir, mut conn) = index();
    let chunks = vec!["word".to_owned()];
    let refused = put(
        &mut conn,
        &document("/a", SHA, &chunks),
        &[vec![0.0, 1.0]],
        1,
        || Err(Error::Failed("audit".to_owned())),
    );
    assert!(refused.is_err());
    assert_eq!((list(&conn).unwrap().len(), rows(&conn)), (0, (0, 0, 0)));
}

#[test]
fn a_new_embedding_model_empties_the_index() {
    let (_dir, mut conn) = index();
    let chunks = vec!["word".to_owned()];
    put(
        &mut conn,
        &document("/a", SHA, &chunks),
        &[vec![0.0, 1.0]],
        1,
        || Ok(()),
    )
    .unwrap();
    conn.execute_batch(&format!(
        "DROP TABLE chunks_vec; {}",
        include_str!("../schema/index/vec.sql").replace("{dim}", "3")
    ))
    .unwrap();
    assert_eq!((list(&conn).unwrap().len(), rows(&conn)), (0, (0, 0, 0)));
}

proptest! {
    #[test]
    fn the_index_holds_exactly_the_last_put_of_each_path_with_a_vector_and_text_row_per_chunk(
        steps in prop::collection::vec((0..3usize, prop::option::of(1..4usize)), 1..20),
    ) {
        let (_dir, mut conn) = index();
        let paths = ["/home/a/x", "/home/a/y", "/home/a/z"];
        let mut expected: std::collections::BTreeMap<&str, Vec<(String, Vec<f32>)>> = Default::default();
        let mut words = Vec::new();
        for (at, (path, chunks)) in steps.into_iter().enumerate() {
            let path = paths[path];
            match chunks {
                Some(n) => {
                    let chunks: Vec<String> = (0..n).map(|i| format!("w{at}x{i}")).collect();
                    let vectors: Vec<Vec<f32>> = (0..n).map(|i| vec![at as f32, i as f32]).collect();
                    let sha = format!("{at:064x}");
                    put(&mut conn, &document(path, &sha, &chunks), &vectors, 1, || Ok(())).unwrap();
                    words.extend(chunks.iter().cloned());
                    expected.insert(path, chunks.into_iter().zip(vectors).collect());
                }
                None => {
                    let removed = remove(&mut conn, path, || Ok(()));
                    prop_assert_eq!(removed.is_ok(), expected.remove(path).is_some());
                }
            }
        }
        let listed: Vec<String> = list(&conn).unwrap().into_iter().map(|(path, _, _)| path).collect();
        prop_assert_eq!(listed, expected.keys().map(|p| (*p).to_owned()).collect::<Vec<_>>());
        let stored: Vec<(String, String, Vec<u8>)> = conn
            .prepare("SELECT d.path, c.text, v.embedding FROM chunks c JOIN documents d ON d.id = c.document JOIN chunks_vec v ON v.rowid = c.id ORDER BY d.path, c.seq")
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        let wanted: Vec<(String, String, Vec<u8>)> = expected
            .iter()
            .flat_map(|(path, chunks)| chunks.iter().map(|(text, vector)| ((*path).to_owned(), text.clone(), blob(vector))))
            .collect();
        prop_assert_eq!(stored, wanted);
        prop_assert_eq!(rows(&conn).0, rows(&conn).1);
        let ids = |sql: &str, word: &str| -> Vec<i64> {
            conn.prepare(sql)
                .unwrap()
                .query_map([word], |row| row.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        for word in &words {
            prop_assert_eq!(
                ids("SELECT rowid FROM chunks_fts WHERE chunks_fts MATCH ?1", word),
                ids("SELECT id FROM chunks WHERE text = ?1", word),
                "{}",
                word
            );
        }
    }
}

#[test]
fn unchanged_content_takes_the_new_mtime_only() {
    let (_dir, mut conn) = index();
    let chunks = vec!["word".to_owned()];
    put(
        &mut conn,
        &document("/a", SHA, &chunks),
        &[vec![0.0, 1.0]],
        1,
        || Ok(()),
    )
    .unwrap();
    assert!(touch(&mut conn, ("/a", SHA), 9, || Ok(())).unwrap());
    let other = SHA.replace('0', "f");
    assert!(!touch(&mut conn, ("/a", &other), 10, || unreachable!()).unwrap());
    assert!(!touch(&mut conn, ("/b", SHA), 10, || unreachable!()).unwrap());
    assert_eq!(
        list(&conn).unwrap(),
        vec![("/a".to_owned(), 9, SHA.to_owned())]
    );
    let indexed_at: i64 = conn
        .query_row("SELECT indexed_at FROM documents", [], |row| row.get(0))
        .unwrap();
    assert_eq!((indexed_at, rows(&conn)), (1, (1, 1, 1)));
}

#[test]
fn removing_a_path_not_indexed_fails_without_naming_it() {
    let (_dir, mut conn) = index();
    match remove(&mut conn, "/home/a/secret", || unreachable!()) {
        Err(Error::NotFound(message)) => assert!(!message.contains("secret"), "{message}"),
        other => panic!("{other:?}"),
    }
}
