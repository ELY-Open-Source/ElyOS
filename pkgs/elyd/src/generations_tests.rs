use super::*;
use crate::store::{Entry, JOURNAL};
use proptest::prelude::*;
use std::collections::BTreeMap;
use tempfile::TempDir;

/// A `/ely` with the memory store sized for 4-dimensional vectors and the evolution store.
fn root() -> TempDir {
    store::register_vec().unwrap();
    let dir = tempfile::tempdir().unwrap();
    for sub in ["memory", "evolution", "journal", "models"] {
        std::fs::create_dir(dir.path().join(sub)).unwrap();
    }
    MODELS
        .open(&dir.path().join("models/models.sqlite"))
        .unwrap()
        .execute_batch(
            "INSERT INTO models VALUES ('c', 'c.gguf', 'chat', 'c', NULL, 1, 'MIT', 0, 1);
             INSERT INTO models VALUES ('a0', 'a0.gguf', 'lora', 'a', 'c', 1, 'MIT', 0, 1), ('a1', 'a1.gguf', 'lora', 'a', 'c', 1, 'MIT', 0, 1), ('a2', 'a2.gguf', 'lora', 'a', 'c', 1, 'MIT', 0, 1);",
        )
        .unwrap();
    MEMORY
        .open(&dir.path().join("memory/memory.sqlite"))
        .unwrap()
        .execute_batch(&include_str!("../schema/memory/vec.sql").replace("{dim}", "4"))
        .unwrap();
    open(dir.path()).unwrap();
    dir
}

const VECTOR: [f32; 4] = [1.0, 0.0, 0.0, 0.0];

fn written(text: &str) -> Written {
    Written {
        kind: "fact".to_owned(),
        scope: "personal".to_owned(),
        text: text.to_owned(),
        source_kind: "user".to_owned(),
        source_ref: "user".to_owned(),
    }
}

#[test]
fn a_body_gives_its_summary_and_edits_and_any_other_is_no_proposal() {
    let body = serde_json::json!({"summary": "s", "changes": [
        {"target": "memory", "after": {"kind": "fact", "scope": "personal", "text": "t", "source_kind": "user", "source_ref": "user"}},
        {"target": "memory:3", "after": null},
        {"target": "profile:tone", "after": {"value": "short"}},
        {"target": "profile:tone", "after": null},
        {"target": format!("model:{}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), "after": {"active": true}},
    ]});
    assert_eq!(
        edits(&body.to_string()).unwrap(),
        (
            "s".to_owned(),
            vec![
                Edit::Memory(None, Some(written("t"))),
                Edit::Memory(Some(3), None),
                Edit::Profile("tone".to_owned(), Some("short".to_owned())),
                Edit::Profile("tone".to_owned(), None),
                Edit::Model(
                    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".to_owned(),
                    true
                ),
            ]
        )
    );
    for bad in [
        serde_json::json!({"summary": "s", "changes": []}),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory:0", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory:x", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "profile:", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "skill:a", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory:1", "after": {"text": "t"}}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "profile:a", "after": {"value": "v", "x": 1}}]}),
        serde_json::json!({"changes": [{"target": "memory:1", "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory:1"}]}),
        serde_json::json!({"summary": "s", "changes": [["memory:1", null]]}),
        serde_json::json!(["s", [{"target": "memory:1", "after": null}]]),
        serde_json::json!({"summary": "s", "changes": [{"target": "memory", "after": ["fact", "personal", "t", "user", "user"]}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "profile:a", "after": ["v"]}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": "model:abc", "after": {"active": true}}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": format!("model:{}", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"), "after": {"active": true}}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": format!("model:{}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), "after": null}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": format!("model:{}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), "after": {"active": "yes"}}]}),
        serde_json::json!({"summary": "s", "changes": [{"target": format!("model:{}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), "after": {"active": true, "x": 1}}]}),
        memory("kind", "x"),
        memory("source_kind", "web"),
        memory("text", ""),
    ] {
        assert!(edits(&bad.to_string()).is_err(), "{bad}");
    }
}

/// A proposal adding a memory whose `field` is `value`.
fn memory(field: &str, value: &str) -> serde_json::Value {
    let mut after = serde_json::json!({"kind": "fact", "scope": "personal", "text": "t", "source_kind": "user", "source_ref": "user"});
    after[field] = value.into();
    serde_json::json!({"summary": "s", "changes": [{"target": "memory", "after": after}]})
}

#[test]
fn a_memory_a_proposal_writes_names_a_journal_entry_of_its_source_or_the_user() {
    let dir = root();
    let journal = dir.path().join("journal");
    JOURNAL
        .open(&store::shard_path(&journal, 86_400_000).unwrap())
        .unwrap();
    let written = store::append_entries(
        &journal,
        &[entry("s", "user", "q"), entry("", "terminal", "{}")],
    )
    .unwrap();
    let (date, _) = written[0].split_once('/').unwrap();
    let missing = format!("{date}/99");
    let check = |kind: &str, reference: &str| {
        let after = Written {
            source_kind: kind.to_owned(),
            source_ref: reference.to_owned(),
            ..self::written("t")
        };
        sourced(
            &journal,
            &[Edit::Memory(Some(1), None), Edit::Memory(None, Some(after))],
        )
    };
    for (kind, reference) in [
        ("user", "user"),
        ("conversation", written[0].as_str()),
        ("terminal", written[1].as_str()),
    ] {
        check(kind, reference).unwrap();
    }
    for (kind, reference) in [
        ("user", written[0].as_str()),
        ("conversation", "user"),
        ("conversation", "test"),
        ("conversation", written[1].as_str()),
        ("terminal", written[0].as_str()),
        ("conversation", missing.as_str()),
    ] {
        let checked = check(kind, reference);
        assert!(
            matches!(checked, Err(Error::Invalid(_))),
            "{kind} {reference}: {checked:?}"
        );
    }
}

proptest! {
    #[test]
    fn cosine_is_symmetric_bounded_and_one_for_a_vector_with_itself(
        a in prop::collection::vec(-1.0f32..1.0, 4),
        b in prop::collection::vec(-1.0f32..1.0, 4),
    ) {
        match (cosine(&a, &b), cosine(&b, &a)) {
            (Ok(ab), Ok(ba)) => {
                prop_assert!((ab - ba).abs() < 1e-9);
                prop_assert!((-1.0 - 1e-9..=1.0 + 1e-9).contains(&ab));
                prop_assert!((cosine(&a, &a).unwrap() - 1.0).abs() < 1e-6);
            }
            (Err(_), Err(_)) => prop_assert!(a.iter().all(|x| *x == 0.0) || b.iter().all(|x| *x == 0.0)),
            other => prop_assert!(false, "{other:?}"),
        }
    }
}

#[test]
fn cosine_of_unlike_lengths_or_a_zero_vector_is_an_error() {
    assert!(cosine(&[1.0], &[1.0, 0.0]).is_err());
    assert!(cosine(&[0.0, 0.0], &[1.0, 0.0]).is_err());
}

/// What the memory, profile and models hold: every memory's row, every profile key's value and generation, and the active LoRA adapter.
type State = (
    BTreeMap<i64, Row>,
    BTreeMap<String, (String, i64)>,
    Option<String>,
);

fn state(root: &Path) -> State {
    let memories = open_memory(root).unwrap();
    memories
        .execute(
            "INSERT INTO memories_fts (memories_fts) VALUES ('integrity-check')",
            [],
        )
        .unwrap();
    let ids: Vec<i64> = memories
        .prepare("SELECT id FROM memories ORDER BY id")
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let vectored: Vec<i64> = memories
        .prepare("SELECT rowid FROM memories_vec ORDER BY rowid")
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    // A rollback leaves the memories it put back without a vector, never a vector without its memory.
    assert!(
        vectored.iter().all(|id| ids.contains(id)),
        "{vectored:?} {ids:?}"
    );
    let rows = ids
        .iter()
        .map(|id| (*id, memory::row(&memories, *id).unwrap().unwrap()))
        .collect();
    let profile = open(root)
        .unwrap()
        .prepare("SELECT key, value, generation FROM profile")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, (row.get(1)?, row.get(2)?))))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let adapter = MODELS
        .open(&root.join("models/models.sqlite"))
        .unwrap()
        .query_row("SELECT sha256 FROM active WHERE role = 'lora'", [], |row| {
            row.get(0)
        })
        .optional()
        .unwrap();
    (rows, profile, adapter)
}

/// One change a generated proposal makes; a memory is picked by its place among those there are.
#[derive(Debug, Clone)]
enum Step {
    Add(String),
    Edit(usize, String),
    Delete(usize),
    Set(u8, String),
    Unset(u8),
    Model(u8, bool),
}

fn step() -> impl Strategy<Value = Step> {
    prop_oneof![
        "[a-z]{1,6}".prop_map(Step::Add),
        (any::<usize>(), "[a-z]{1,6}").prop_map(|(at, text)| Step::Edit(at, text)),
        any::<usize>().prop_map(Step::Delete),
        (0u8..3, "[a-z]{1,6}").prop_map(|(key, value)| Step::Set(key, value)),
        (0u8..3).prop_map(Step::Unset),
        (0u8..3, any::<bool>()).prop_map(|(adapter, active)| Step::Model(adapter, active)),
    ]
}

/// The edits of `steps` against the memories `root` holds; each memory is changed at most once.
fn proposal(root: &Path, steps: &[Step]) -> Vec<Edit> {
    let mut ids: Vec<i64> = state(root).0.keys().copied().collect();
    steps
        .iter()
        .filter_map(|step| match step {
            Step::Add(text) => Some(Edit::Memory(None, Some(written(text)))),
            Step::Edit(at, text) if !ids.is_empty() => {
                let id = ids.remove(at % ids.len());
                Some(Edit::Memory(Some(id), Some(written(text))))
            }
            Step::Delete(at) if !ids.is_empty() => {
                Some(Edit::Memory(Some(ids.remove(at % ids.len())), None))
            }
            Step::Set(key, value) => Some(Edit::Profile(format!("k{key}"), Some(value.clone()))),
            Step::Unset(key) => Some(Edit::Profile(format!("k{key}"), None)),
            Step::Model(adapter, active) => Some(Edit::Model(format!("a{adapter}"), *active)),
            _ => None,
        })
        .collect()
}

fn vectors(edits: &[Edit]) -> Vec<Option<Vec<f32>>> {
    edits
        .iter()
        .map(|edit| matches!(edit, Edit::Memory(_, Some(_))).then(|| VECTOR.to_vec()))
        .collect()
}

/// Commits `edits` as a generation after the current one and returns its ID.
fn generation(root: &Path, id: i64, edits: Vec<Edit>) -> i64 {
    let conn = open(root).unwrap();
    conn.execute(
        "INSERT INTO proposals (id, created_at, layer, body, status) VALUES (?1, 0, 'L1', '', 'pending')",
        [id],
    )
    .unwrap();
    let vectors = vectors(&edits);
    let passing: Vec<Passing> = vec![(id, "L1".to_owned(), format!("p{id}"), edits, vectors)];
    let base = snapshot(&open_memory(root).unwrap()).unwrap();
    commit(
        root,
        current(&conn).unwrap(),
        &passing,
        &base,
        (&[], &[], 0.0),
    )
    .unwrap()
    .unwrap()
    .0
}

/// `written(text)` as a memory created at `at`.
fn user_row(text: &str, at: i64) -> Row {
    let written = written(text);
    Row {
        kind: written.kind,
        scope: written.scope,
        text: written.text,
        source_kind: written.source_kind,
        source_ref: written.source_ref,
        created_at: at,
        updated_at: at,
        generation: 1,
    }
}

fn states(root: &Path) -> BTreeMap<i64, String> {
    open(root)
        .unwrap()
        .prepare("SELECT id, state FROM generations")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]
    #[test]
    fn a_rollback_to_an_ancestor_restores_its_memories_and_profile_and_leaves_the_later_generations_unreachable(
        proposals in prop::collection::vec(prop::collection::vec(step(), 1..5), 1..5),
        pick: usize,
        then in prop::collection::vec(step(), 1..4),
    ) {
        let dir = root();
        let root = dir.path();
        let mut seen = vec![(1, state(root))];
        for (at, steps) in proposals.iter().enumerate() {
            let edits = proposal(root, steps);
            let made = generation(root, at as i64 + 1, edits);
            seen.push((made, state(root)));
        }
        let (to, expected) = seen[pick % (seen.len() - 1)].clone();
        prop_assert_eq!(rollback(root, to).unwrap(), if to == 1 { String::new() } else { format!("p{}", to - 1) });
        prop_assert_eq!(state(root), expected);
        let after = states(root);
        for (id, state) in &after {
            let expected = match id.cmp(&to) {
                std::cmp::Ordering::Less => "past",
                std::cmp::Ordering::Equal => "current",
                std::cmp::Ordering::Greater => "rolled_back",
            };
            prop_assert_eq!(state.as_str(), expected, "{:?}", after);
        }
        let undone = *after.keys().max().unwrap();
        if undone > to {
            let refused = rollback(root, undone);
            prop_assert!(matches!(refused, Err(Error::Invalid(_))), "{refused:?}");
        }
        let next = generation(root, 99, proposal(root, &then));
        let parent: i64 = open(root).unwrap().query_row("SELECT parent FROM generations WHERE id = ?1", [next], |row| row.get(0)).unwrap();
        prop_assert_eq!(parent, to);
    }
}

type Contents = (Vec<String>, BTreeMap<String, (String, i64)>, Option<String>);

/// The memories of `root` by content, IDs left out, its profile and active LoRA adapter.
fn contents(root: &Path) -> Contents {
    let (rows, profile, adapter) = state(root);
    let mut rows: Vec<String> = rows
        .values()
        .map(|row| serde_json::to_string(row).unwrap())
        .collect();
    rows.sort();
    (rows, profile, adapter)
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]
    #[test]
    fn a_rollback_puts_back_the_ancestor_and_keeps_what_the_user_added_since_even_under_a_reused_id(
        proposals in prop::collection::vec((prop::collection::vec(step(), 1..5), any::<bool>()), 1..6),
        pick: usize,
        first: usize,
    ) {
        let dir = root();
        let root = dir.path();
        let memories = open_memory(root).unwrap();
        let mut seen = vec![(1, contents(root))];
        let mut added: Vec<(i64, Row)> = Vec::new();
        for (at, (steps, user)) in proposals.iter().enumerate() {
            let made = generation(root, at as i64 + 1, proposal(root, steps));
            seen.push((made, contents(root)));
            if *user {
                let row = user_row(&format!("u{at}"), at as i64 + 1);
                memory::put(&memories, None, &row, Some(&VECTOR)).unwrap();
                added.push((made, row));
            }
        }
        let (pick, first) = (pick % (seen.len() - 1), first % (seen.len() - 1));
        let (to, (mut rows, profile, adapter)) = seen[pick.min(first)].clone();
        rows.extend(
            added
                .iter()
                .filter(|(after, _)| *after >= to)
                .map(|(_, row)| serde_json::to_string(row).unwrap()),
        );
        rows.sort();
        if pick != first {
            rollback(root, seen[pick.max(first)].0).unwrap();
        }
        rollback(root, to).unwrap();
        prop_assert_eq!(contents(root), (rows, profile, adapter));
    }
}

#[test]
fn a_boot_goes_back_to_the_generation_it_names_and_reports_a_value_it_cannot_go_back_to() {
    let dir = root();
    let root = dir.path();
    for bad in ["0", "-1", "x", ""] {
        let found = crate::boot::go_back(root, bad);
        assert!(matches!(found, Err(Error::Invalid(_))), "{found:?}");
    }
    let found = crate::boot::go_back(root, "1");
    assert!(matches!(found, Ok(None)), "{found:?}");
    generation(root, 1, vec![Edit::Memory(None, Some(written("a")))]);
    let found = crate::boot::go_back(root, "1");
    assert!(
        matches!(&found, Ok(Some(summary)) if summary.is_empty()),
        "{found:?}"
    );
    assert_eq!(states(root)[&2], "rolled_back");
    let found = crate::boot::go_back(root, "2");
    assert!(matches!(found, Err(Error::Invalid(_))), "{found:?}");
}

#[test]
fn the_boot_menu_gets_the_ancestors_of_the_current_generation_newest_first() {
    let dir = root();
    let root = dir.path();
    let published = root.join("generations.json");
    let read = || -> Vec<i64> {
        let found: Vec<serde_json::Value> =
            serde_json::from_str(&std::fs::read_to_string(&published).unwrap()).unwrap();
        found.iter().map(|g| g["id"].as_i64().unwrap()).collect()
    };
    crate::boot::publish(root, &published).unwrap();
    assert!(read().is_empty());
    let changed = root.join("generations.changed");
    std::fs::remove_file(&changed).unwrap();
    generation(root, 1, vec![Edit::Memory(None, Some(written("a")))]);
    generation(root, 2, vec![Edit::Memory(None, Some(written("b")))]);
    crate::boot::publish(root, &published).unwrap();
    assert_eq!(read(), vec![2, 1]);
    assert!(changed.try_exists().unwrap());
    rollback(root, 2).unwrap();
    generation(root, 3, vec![Edit::Memory(None, Some(written("c")))]);
    crate::boot::publish(root, &published).unwrap();
    assert_eq!(read(), vec![2, 1]);
    assert!(std::fs::metadata(root.join("generations.json.tmp")).is_err());
}

#[test]
fn a_rollback_to_the_current_generation_or_a_missing_one_is_refused() {
    let dir = root();
    assert!(matches!(rollback(dir.path(), 1), Err(Error::Invalid(_))));
    assert!(matches!(rollback(dir.path(), 7), Err(Error::NotFound(_))));
}

#[test]
fn a_rollback_puts_a_memory_back_without_a_vector_for_the_next_search_to_give() {
    let dir = root();
    let root = dir.path();
    let memories = open_memory(root).unwrap();
    memory::put(&memories, None, &user_row("before", 5), Some(&VECTOR)).unwrap();
    generation(root, 1, vec![Edit::Memory(Some(1), Some(written("after")))]);
    assert!(memory::unvectored(&memories).unwrap().is_empty());
    rollback(root, 1).unwrap();
    assert_eq!(
        memory::unvectored(&memories).unwrap(),
        vec![(1, "before".to_owned())]
    );
}

#[test]
fn a_rollback_leaves_a_memory_that_took_the_id_of_one_the_generation_wrote() {
    let dir = root();
    let root = dir.path();
    generation(root, 1, vec![Edit::Memory(None, Some(written("added")))]);
    let memories = open_memory(root).unwrap();
    memory::remove(&memories, 1).unwrap();
    let user = user_row("user", 5);
    assert_eq!(
        memory::put(&memories, None, &user, Some(&VECTOR)).unwrap(),
        1
    );
    rollback(root, 1).unwrap();
    assert_eq!(state(root).0, BTreeMap::from([(1, user.clone())]));

    let kept = user_row("kept", 6);
    memory::put(&memories, Some(1), &kept, Some(&VECTOR)).unwrap();
    generation(
        root,
        2,
        vec![Edit::Memory(Some(1), Some(written("changed")))],
    );
    memory::remove(&memories, 1).unwrap();
    assert_eq!(
        memory::put(&memories, None, &user, Some(&VECTOR)).unwrap(),
        1
    );
    rollback(root, 1).unwrap();
    assert_eq!(state(root).0, BTreeMap::from([(1, user), (2, kept)]));
}

#[test]
fn a_memory_put_back_under_a_new_id_is_not_taken_for_one_of_its_batch_that_had_that_id() {
    let dir = root();
    let root = dir.path();
    let add = || Edit::Memory(None, Some(written("a")));
    generation(root, 1, vec![add(), add()]);
    let kept = generation(root, 2, vec![Edit::Memory(Some(2), None)]);
    generation(root, 3, vec![Edit::Memory(Some(1), None)]);
    let user = user_row("user", 5);
    let memories = open_memory(root).unwrap();
    assert_eq!(
        memory::put(&memories, None, &user, Some(&VECTOR)).unwrap(),
        1
    );
    rollback(root, kept).unwrap();
    rollback(root, 1).unwrap();
    assert_eq!(state(root).0, BTreeMap::from([(1, user)]));
}

#[test]
fn a_generation_is_not_committed_when_the_memories_changed_since_its_evaluation() {
    let dir = root();
    let root = dir.path();
    let base = snapshot(&open_memory(root).unwrap()).unwrap();
    memory::put(
        &open_memory(root).unwrap(),
        None,
        &user_row("new", 5),
        Some(&VECTOR),
    )
    .unwrap();
    let before = state(root);
    let conn = open(root).unwrap();
    conn.execute(
        "INSERT INTO proposals (id, created_at, layer, body, status) VALUES (1, 0, 'L1', '', 'pending')",
        [],
    )
    .unwrap();
    let edits = vec![Edit::Memory(None, Some(written("a")))];
    let vectors = vectors(&edits);
    let passing: Vec<Passing> = vec![(1, "L1".to_owned(), "p1".to_owned(), edits, vectors)];
    let committed = commit(root, 1, &passing, &base, (&[], &[], 0.0));
    assert!(matches!(committed, Err(Error::Failed(_))), "{committed:?}");
    assert_eq!(state(root), before);
    assert_eq!(current(&conn).unwrap(), 1);
}

#[test]
fn a_generation_whose_layer_was_switched_off_is_not_committed_and_its_proposal_stays_pending() {
    let dir = root();
    let root = dir.path();
    let before = state(root);
    let conn = open(root).unwrap();
    conn.execute(
        "INSERT INTO proposals (id, created_at, layer, body, status) VALUES (1, 0, 'L1', '', 'pending')",
        [],
    )
    .unwrap();
    set_layer(&conn, "L1", false).unwrap();
    let edits = vec![Edit::Memory(None, Some(written("a")))];
    let vectors = vectors(&edits);
    let passing: Vec<Passing> = vec![(1, "L1".to_owned(), "p1".to_owned(), edits, vectors)];
    let base = snapshot(&open_memory(root).unwrap()).unwrap();
    assert_eq!(
        commit(root, 1, &passing, &base, (&[], &[], 0.0)).unwrap(),
        None
    );
    assert_eq!(state(root), before);
    assert_eq!(current(&conn).unwrap(), 1);
    let status: String = conn
        .query_row("SELECT status FROM proposals WHERE id = 1", [], |row| {
            row.get(0)
        })
        .unwrap();
    assert_eq!(status, "pending");
}

#[test]
fn a_change_to_a_memory_that_is_gone_applies_nothing() {
    let dir = root();
    let before = state(dir.path());
    let mut memories = open_memory(dir.path()).unwrap();
    let tx = memories.transaction().unwrap();
    let edits = vec![
        Edit::Memory(None, Some(written("a"))),
        Edit::Memory(Some(42), None),
    ];
    let applied = apply_memory(&tx, &edits, &vectors(&edits), (1, 1));
    assert!(matches!(applied, Err(Error::NotFound(_))), "{applied:?}");
    drop(tx);
    assert_eq!(state(dir.path()), before);
}

#[test]
fn layers_default_to_l1_to_l3_on_and_l4_off_and_only_the_four_can_be_set() {
    let dir = root();
    let conn = open(dir.path()).unwrap();
    let on = |conn: &Connection| {
        layers(conn)
            .unwrap()
            .into_iter()
            .map(|(_, on)| on)
            .collect::<Vec<_>>()
    };
    assert_eq!(on(&conn), [true, true, true, false]);
    set_layer(&conn, "L4", true).unwrap();
    set_layer(&conn, "L1", false).unwrap();
    assert_eq!(on(&conn), [false, true, true, true]);
    assert!(matches!(
        set_layer(&conn, "L5", true),
        Err(Error::Invalid(_))
    ));
}

fn entry(session: &str, kind: &str, body: &str) -> Entry {
    Entry {
        ts: 86_400_000,
        session: session.to_owned(),
        app: "org.example.A".to_owned(),
        kind: kind.to_owned(),
        route: None,
        model: None,
        body: body.to_owned(),
    }
}

fn signal(journal: &Path, reply: &str, signal: &str) {
    let body = serde_json::json!({"entry": reply, "signal": signal}).to_string();
    store::append_entries(journal, &[entry("s", "signal", &body)]).unwrap();
}

fn listed(conn: &Connection) -> Vec<(String, String, String)> {
    conn.prepare("SELECT source_ref, input, expected FROM eval_cases ORDER BY id")
        .unwrap()
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap()
}

#[test]
fn an_adopted_reply_becomes_one_case_with_its_question_and_a_later_rejection_takes_it_out() {
    let dir = root();
    let journal = dir.path().join("journal");
    JOURNAL
        .open(&store::shard_path(&journal, 86_400_000).unwrap())
        .unwrap();
    let written = store::append_entries(
        &journal,
        &[
            entry("s", "user", "first"),
            entry("s", "assistant", "one"),
            entry("s", "user", "second"),
            entry("s", "assistant", "two"),
            entry("t", "assistant", "alone"),
        ],
    )
    .unwrap();
    let mut conn = open(dir.path()).unwrap();
    signal(&journal, &written[3], "adopted");
    signal(&journal, &written[3], "adopted");
    signal(&journal, &written[4], "adopted");
    signal(&journal, &written[2], "adopted");
    scan(&journal, &mut conn).unwrap();
    assert_eq!(
        listed(&conn),
        [(written[3].clone(), "second".to_owned(), "two".to_owned())]
    );
    scan(&journal, &mut conn).unwrap();
    assert_eq!(listed(&conn).len(), 1);
    conn.execute(
        "INSERT INTO eval_results (generation, eval_case, score) SELECT 1, id, 0.5 FROM eval_cases",
        [],
    )
    .unwrap();
    signal(&journal, &written[1], "adopted");
    signal(&journal, &written[3], "rejected");
    scan(&journal, &mut conn).unwrap();
    assert_eq!(
        listed(&conn),
        [(written[1].clone(), "first".to_owned(), "one".to_owned())]
    );
    let results: i64 = conn
        .query_row("SELECT COUNT(*) FROM eval_results", [], |row| row.get(0))
        .unwrap();
    assert_eq!(results, 0);
}
