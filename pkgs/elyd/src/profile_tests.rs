use super::*;
use crate::store::{self, Entry, MEMORY};
use proptest::prelude::*;
use tempfile::TempDir;

const HARD: &str = "fix this ```let x = 1;```";

fn logged(at: usize, session: &str, kind: &str, route: Option<&str>, body: &str) -> Logged {
    Logged {
        reference: format!("2026-12-19/{at}"),
        ts: at as i64,
        app: "org.example.A".to_owned(),
        session: session.to_owned(),
        kind: kind.to_owned(),
        route: route.map(str::to_owned),
        body: body.to_owned(),
    }
}

fn signal(at: usize, entry: usize, signal: &str) -> Logged {
    let body = json!({"entry": format!("2026-12-19/{entry}"), "signal": signal}).to_string();
    logged(at, "", "signal", None, &body)
}

fn terminal(at: usize, command: &str) -> Logged {
    let body = json!({"cwd": "/", "command": command, "exit": 0}).to_string();
    logged(at, "", "terminal", None, &body)
}

proptest! {
    #[test]
    fn a_turn_that_must_stay_local_an_easy_one_or_one_without_a_cloud_provider_is_local(
        text in ".{0,500}",
        route in prop::option::of(Just(r#"{"hard": {"cloud": 1.0, "local": 0.0}}"#)),
    ) {
        prop_assert_eq!(suggest(&text, true, true, route).unwrap(), "local");
        prop_assert_eq!(suggest(&text, false, false, route).unwrap(), "local");
        let expected = if hard(&text) { "cloud" } else { "local" };
        prop_assert_eq!(suggest(&text, false, true, route).unwrap(), expected);
        prop_assert_eq!(suggest(&text, false, true, None).unwrap(), expected);
    }
}

#[test]
fn a_hard_turn_goes_where_hard_questions_get_adopted_replies_more_often() {
    let long = "a".repeat(LONG + 1);
    assert!(hard(&long) && !hard(&"a".repeat(LONG)));
    for (route, expected) in [
        (r#"{"hard": {"local": 0.5, "cloud": 0.5}}"#, "local"),
        (r#"{"hard": {"local": 0.4, "cloud": 0.5}}"#, "cloud"),
        (r#"{"hard": {"local": 0.9}}"#, "cloud"),
        (r#"{"easy": {"local": 0.1, "cloud": 0.9}}"#, "cloud"),
    ] {
        assert_eq!(
            suggest(&long, false, true, Some(route)).unwrap(),
            expected,
            "{route}"
        );
    }
    assert!(suggest(&long, false, true, Some("[]")).is_err());
}

#[test]
fn the_journal_gives_route_shares_style_tools_and_hours() {
    let entries = vec![
        logged(1, "s1", "user", None, "what time is it"),
        logged(2, "s1", "assistant", Some("local"), "noon"),
        logged(3, "s2", "user", None, HARD),
        logged(4, "s2", "assistant", Some("cloud"), "a much longer answer"),
        logged(5, "s1", "user", None, "and now"),
        logged(
            6,
            "s1",
            "assistant",
            Some("local"),
            "a long rejected answer",
        ),
        signal(7, 2, "adopted"),
        signal(8, 4, "rejected"),
        signal(9, 4, "adopted"),
        signal(26, 6, "adopted"),
        signal(10, 6, "rejected"),
        signal(11, 99, "adopted"),
        logged(12, "", "skill_run", None, "{}"),
        signal(13, 12, "succeeded"),
        terminal(14, "/usr/bin/git status"),
        terminal(15, "git log"),
        terminal(16, "ls -l"),
        terminal(17, "  "),
        logged(25, "s3", "user", None, "late"),
    ];
    let found = profile(&entries, |ts| Some((ts % 24) as u32)).unwrap();
    let route: Rates = serde_json::from_str(&found["route"]).unwrap();
    assert_eq!(
        route,
        serde_json::from_value(json!({"easy": {"local": 0.5}, "hard": {"cloud": 1.0}})).unwrap()
    );
    assert_eq!(found["style"], "short");
    assert_eq!(found["tools"], "git,ls");
    assert_eq!(found["hours"], "1,3,5");
    assert_eq!(found.len(), 4);
    assert!(profile(&[], |_| None).unwrap().is_empty());
    assert!(profile(&[logged(1, "", "signal", None, "x")], |_| None).is_err());
}

/// A `/ely` with the evolution store and a journal holding one adopted local reply and one terminal command.
fn root() -> TempDir {
    store::register_vec().unwrap();
    let dir = tempfile::tempdir().unwrap();
    for sub in ["memory", "evolution", "journal"] {
        std::fs::create_dir(dir.path().join(sub)).unwrap();
    }
    MEMORY
        .open(&dir.path().join("memory/memory.sqlite"))
        .unwrap()
        .execute_batch(&include_str!("../schema/memory/vec.sql").replace("{dim}", "2"))
        .unwrap();
    generations::open(dir.path()).unwrap();
    let journal = dir.path().join("journal");
    let entry = |kind: &str, route: Option<&str>, body: &str| Entry {
        ts: 86_400_000,
        session: "s".to_owned(),
        app: "org.example.A".to_owned(),
        kind: kind.to_owned(),
        route: route.map(str::to_owned),
        model: None,
        body: body.to_owned(),
    };
    let written = store::append_entries(
        &journal,
        &[
            entry("user", None, "hi"),
            entry("assistant", Some("local"), "hello"),
            entry(
                "terminal",
                None,
                r#"{"cwd": "/", "command": "git status", "exit": 0}"#,
            ),
        ],
    )
    .unwrap();
    let body = json!({"entry": written[1], "signal": "adopted"}).to_string();
    store::append_entries(&journal, &[entry("signal", None, &body)]).unwrap();
    dir
}

#[test]
fn each_new_profile_value_is_proposed_once_and_not_while_l2_is_off() {
    let root = root();
    let conn = generations::open(root.path()).unwrap();
    conn.execute(
        "INSERT INTO profile (key, value, generation) VALUES ('tools', 'git', 1)",
        [],
    )
    .unwrap();
    assert_eq!(propose(root.path(), 5).unwrap().len(), 2);
    let proposed: Vec<serde_json::Value> = generations::pending(&conn)
        .unwrap()
        .into_iter()
        .map(|(_, layer, body)| {
            assert_eq!(layer, "L2");
            serde_json::from_str(&body).unwrap()
        })
        .collect();
    let route = json!({"easy": {"local": 1.0}}).to_string();
    let hours = profile(
        &store::logged(&root.path().join("journal")).unwrap(),
        local_hour,
    )
    .unwrap()["hours"]
        .clone();
    assert_eq!(
        proposed,
        vec![
            json!({"summary": format!("hours: {hours}"), "changes": [{"target": "profile:hours", "after": {"value": hours}}]}),
            json!({"summary": format!("route: {route}"), "changes": [{"target": "profile:route", "after": {"value": route}}]}),
        ]
    );
    assert!(propose(root.path(), 6).unwrap().is_empty());
    conn.execute("DELETE FROM proposals", []).unwrap();
    generations::set_layer(&conn, "L2", false).unwrap();
    assert!(propose(root.path(), 7).unwrap().is_empty());
}
