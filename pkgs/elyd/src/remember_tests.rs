use super::*;
use crate::generations::{Edit, Written, edits, set_layer};
use crate::memory::Row;
use crate::store::{self, MEMORY};
use proptest::prelude::*;
use tempfile::TempDir;

/// A `/ely` with the memory store sized for 2-dimensional vectors and the evolution store.
fn root() -> TempDir {
    store::register_vec().unwrap();
    let dir = tempfile::tempdir().unwrap();
    for sub in ["memory", "evolution"] {
        std::fs::create_dir(dir.path().join(sub)).unwrap();
    }
    MEMORY
        .open(&dir.path().join("memory/memory.sqlite"))
        .unwrap()
        .execute_batch(&include_str!("../schema/memory/vec.sql").replace("{dim}", "2"))
        .unwrap();
    generations::open(dir.path()).unwrap();
    dir
}

fn remember(root: &Path, text: &str, created_at: i64, vector: [f32; 2]) -> i64 {
    let row = Row {
        kind: "fact".to_owned(),
        scope: SCOPE.to_owned(),
        text: text.to_owned(),
        source_kind: "user".to_owned(),
        source_ref: "user".to_owned(),
        created_at,
        updated_at: created_at,
        generation: 1,
    };
    memory::put(
        &generations::open_memory(root).unwrap(),
        None,
        &row,
        Some(&vector),
    )
    .unwrap()
}

/// The pending proposals' edits, oldest first.
fn proposed(root: &Path) -> Vec<(String, Vec<Edit>)> {
    let conn = generations::open(root).unwrap();
    generations::pending(&conn)
        .unwrap()
        .into_iter()
        .map(|(_, layer, body)| {
            assert_eq!(layer, "L1");
            edits(&body).unwrap()
        })
        .collect()
}

fn fact(text: &str) -> Drawn {
    Drawn {
        kind: "fact".to_owned(),
        text: text.to_owned(),
    }
}

proptest! {
    #[test]
    fn an_answer_gives_its_memories_and_one_of_an_unknown_kind_gives_none(
        drawn in prop::collection::vec((0..memory::KINDS.len(), "[a-z][a-z ]{0,10}"), 0..4),
        kind in "[a-z]{1,8}",
    ) {
        let memories: Vec<Value> = drawn.iter().map(|(kind, text)| json!({"kind": memory::KINDS[*kind], "text": text})).collect();
        let answer = json!({"memories": memories}).to_string();
        let expected: Vec<Drawn> = drawn.iter().map(|(kind, text)| Drawn { kind: memory::KINDS[*kind].to_owned(), text: text.clone() }).collect();
        prop_assert_eq!(super::drawn(&answer).unwrap(), expected);
        prop_assume!(!memory::KINDS.contains(&kind.as_str()));
        let unknown = json!({"memories": [{"kind": kind, "text": "t"}]}).to_string();
        prop_assert!(super::drawn(&unknown).is_err());
    }
}

#[test]
fn an_answer_not_of_the_memories_form_gives_none() {
    for bad in [
        "not json",
        "[]",
        r#"{"memories": {}}"#,
        r#"{"memories": ["fact"]}"#,
        r#"{"memories": [{"kind": "fact"}]}"#,
        r#"{"memories": [{"kind": "fact", "text": " "}]}"#,
        r#"{"memories": [{"kind": "fact", "text": "t", "scope": "work"}]}"#,
        r#"{"memories": [], "intents": []}"#,
    ] {
        assert!(drawn(bad).is_err(), "{bad}");
    }
}

#[test]
fn a_drawn_memory_is_proposed_once_and_not_when_a_memory_or_proposal_has_its_text() {
    let root = root();
    remember(root.path(), "Lives in Paris", 1, [1.0, 0.0]);
    let first = propose(
        root.path(),
        &[
            fact(" likes tea "),
            fact("LIVES IN PARIS"),
            fact("Likes tea"),
        ],
        "conversation/2026-12-19.jsonl#1",
        5,
    )
    .unwrap();
    assert_eq!(first.len(), 1);
    assert!(
        propose(root.path(), &[fact("likes TEA")], "r", 6)
            .unwrap()
            .is_empty()
    );
    let after = Written {
        kind: "fact".to_owned(),
        scope: SCOPE.to_owned(),
        text: "likes tea".to_owned(),
        source_kind: "conversation".to_owned(),
        source_ref: "conversation/2026-12-19.jsonl#1".to_owned(),
    };
    assert_eq!(
        proposed(root.path()),
        vec![(
            "likes tea".to_owned(),
            vec![Edit::Memory(None, Some(after))]
        )]
    );
}

#[test]
fn nothing_is_proposed_while_l1_is_off() {
    let root = root();
    remember(root.path(), "a", 1, [1.0, 0.0]);
    remember(root.path(), "a", 2, [1.0, 0.0]);
    set_layer(&generations::open(root.path()).unwrap(), "L1", false).unwrap();
    assert!(
        propose(root.path(), &[fact("b")], "r", 5)
            .unwrap()
            .is_empty()
    );
    assert!(duplicates(root.path(), 5).unwrap().is_empty());
}

#[test]
fn the_newer_of_two_memories_with_one_text_or_close_vectors_is_proposed_for_deletion_once() {
    let root = root();
    remember(root.path(), "Likes tea", 1, [1.0, 0.0]);
    let again = remember(root.path(), " likes TEA", 3, [0.0, 1.0]);
    let close = remember(root.path(), "Enjoys tea", 2, [0.99, 0.05]);
    remember(root.path(), "Lives in Paris", 4, [-1.0, 0.2]);
    assert_eq!(duplicates(root.path(), 5).unwrap().len(), 2);
    assert_eq!(
        proposed(root.path()),
        vec![
            (
                " likes TEA".to_owned(),
                vec![Edit::Memory(Some(again), None)]
            ),
            (
                "Enjoys tea".to_owned(),
                vec![Edit::Memory(Some(close), None)]
            ),
        ]
    );
    assert!(duplicates(root.path(), 6).unwrap().is_empty());
}
