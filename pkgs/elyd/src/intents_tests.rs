use super::*;
use proptest::prelude::*;
use tempfile::TempDir;

fn store() -> (TempDir, Connection) {
    let dir = tempfile::tempdir().unwrap();
    let conn = INTENTS.open(&dir.path().join("intents.sqlite")).unwrap();
    (dir, conn)
}

fn draft(title: &str) -> Draft {
    Draft {
        title: title.to_owned(),
        detail: String::new(),
        due: 0,
    }
}

fn ok<T>(_: T) -> Result<(), Error> {
    Ok(())
}

fn refused<T>(_: T) -> Result<(), Error> {
    Err(Error::Failed("audit".to_owned()))
}

fn add_one(conn: &mut Connection, title: &str) -> u64 {
    add(conn, &draft(title), 0, 1, ok).unwrap()
}

fn row(conn: &Connection, intent: u64) -> Row {
    list(conn, &[])
        .unwrap()
        .into_iter()
        .find(|row| row.0 == intent)
        .unwrap()
}

fn source(conn: &Connection, intent: u64) -> (String, String) {
    conn.query_row(
        "SELECT source_kind, source_ref FROM intents WHERE id = ?1",
        [intent as i64],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .unwrap()
}

const ICS: &str = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//test//EN\r\nBEGIN:VEVENT\r\nUID:a@b\r\nDTSTAMP:20261201T000000Z\r\nDTSTART:20261218T090000Z\r\nSUMMARY:Review the budget\r\nDESCRIPTION:Q1 numbers\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nUID:a@b\r\nRECURRENCE-ID:20261225T090000Z\r\nDTSTAMP:20261201T000000Z\r\nDTSTART:20261226T090000Z\r\nSUMMARY:Moved review\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";

#[test]
fn an_added_intent_is_open_from_the_owner_listed_with_its_creation_time_and_hangs_under_an_existing_parent()
 {
    let (_dir, mut conn) = store();
    let parent = add_one(&mut conn, "Ship T55");
    let child = add(
        &mut conn,
        &Draft {
            title: " Write the test ".to_owned(),
            detail: "VM".to_owned(),
            due: 5,
        },
        parent,
        2,
        ok,
    )
    .unwrap();
    assert_eq!(
        row(&conn, child),
        (
            child,
            "Write the test".to_owned(),
            "open".to_owned(),
            "VM".to_owned(),
            5,
            2
        )
    );
    assert_eq!(source(&conn, child), ("user".to_owned(), String::new()));
    let edge: (u64, u64) = conn
        .query_row("SELECT parent, child FROM edges", [], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })
        .unwrap();
    assert_eq!(edge, (parent, child));
}

#[test]
fn an_add_is_refused_for_an_empty_title_a_negative_due_or_a_missing_parent() {
    let (_dir, mut conn) = store();
    assert!(matches!(
        add(&mut conn, &draft(" "), 0, 1, ok),
        Err(Error::Invalid(_))
    ));
    let early = Draft {
        due: -1,
        ..draft("a")
    };
    assert!(matches!(
        add(&mut conn, &early, 0, 1, ok),
        Err(Error::Invalid(_))
    ));
    assert!(matches!(
        add(&mut conn, &draft("a"), 9, 1, ok),
        Err(Error::NotFound(_))
    ));
    assert!(matches!(
        add(&mut conn, &draft("a"), u64::MAX, 1, ok),
        Err(Error::NotFound(_))
    ));
    assert_eq!(list(&conn, &[]).unwrap(), vec![]);
}

#[test]
fn a_write_whose_audit_fails_leaves_nothing() {
    let (_dir, mut conn) = store();
    assert!(add(&mut conn, &draft("a"), 0, 1, refused).is_err());
    assert_eq!(list(&conn, &[]).unwrap(), vec![]);
    let intent = add_one(&mut conn, "a");
    assert!(update(&mut conn, intent, &draft("b"), 2, || refused(())).is_err());
    assert!(set_status(&mut conn, intent, "doing", 2, || refused(())).is_err());
    assert_eq!(row(&conn, intent).1, "a");
    assert_eq!(row(&conn, intent).2, "open");
    assert_eq!(current(&conn).unwrap(), 0);
}

#[test]
fn update_and_set_status_name_a_missing_intent_and_an_unknown_status() {
    let (_dir, mut conn) = store();
    let intent = add_one(&mut conn, "a");
    assert!(matches!(
        update(&mut conn, intent + 1, &draft("b"), 2, || ok(())),
        Err(Error::NotFound(_))
    ));
    assert!(matches!(
        set_status(&mut conn, intent + 1, "done", 2, || ok(())),
        Err(Error::NotFound(_))
    ));
    assert!(matches!(
        set_status(&mut conn, intent, "later", 2, || ok(())),
        Err(Error::Invalid(_))
    ));
    assert!(!update(&mut conn, intent, &draft("b"), 2, || ok(())).unwrap());
    assert_eq!(row(&conn, intent).1, "b");
    set_status(&mut conn, intent, "doing", 3, || ok(())).unwrap();
    assert!(update(&mut conn, intent, &draft("c"), 4, || ok(())).unwrap());
}

#[test]
fn list_filters_by_status_and_refuses_an_unknown_one() {
    let (_dir, mut conn) = store();
    let a = add_one(&mut conn, "a");
    let b = add_one(&mut conn, "b");
    set_status(&mut conn, b, "done", 2, || ok(())).unwrap();
    let ids = |statuses: &[&str]| -> Vec<u64> {
        let statuses: Vec<String> = statuses.iter().map(|s| (*s).to_owned()).collect();
        list(&conn, &statuses)
            .unwrap()
            .iter()
            .map(|row| row.0)
            .collect()
    };
    assert_eq!(ids(&["open"]), vec![a]);
    assert_eq!(ids(&["open", "done"]), vec![a, b]);
    assert_eq!(ids(&[]), vec![a, b]);
    assert!(matches!(
        list(&conn, &["later".to_owned()]),
        Err(Error::Invalid(_))
    ));
}

proptest! {
    #[test]
    fn the_current_intent_is_the_last_set_doing_until_it_leaves_doing(
        steps in prop::collection::vec((0usize..3, 0usize..4), 0..24)
    ) {
        let (_dir, mut conn) = store();
        let ids: Vec<u64> = ["a", "b", "c"].iter().map(|t| add_one(&mut conn, t)).collect();
        let mut expected = 0;
        for (which, to) in steps {
            let (intent, to) = (ids[which], STATUSES[to]);
            let before = expected;
            if to == "doing" {
                expected = intent;
            } else if expected == intent {
                expected = 0;
            }
            let changed = set_status(&mut conn, intent, to, 2, || ok(())).unwrap();
            prop_assert_eq!(changed, (expected != before).then_some(expected));
            prop_assert_eq!(current(&conn).unwrap(), expected);
        }
    }
}

#[test]
fn drawn_intents_are_doing_the_last_current_and_an_open_one_is_taken_again() {
    let (_dir, mut conn) = store();
    let open = add_one(&mut conn, "Fix the build");
    let done = add_one(&mut conn, "Old");
    set_status(&mut conn, done, "done", 2, || ok(())).unwrap();
    let (kept, changed) = note(
        &mut conn,
        &[draft(" Fix the build "), draft("Old")],
        ("terminal", "app@1"),
        3,
    )
    .unwrap();
    assert_eq!(kept[0], open);
    assert_ne!(kept[1], done);
    assert_eq!(changed, Some(kept[1]));
    assert_eq!(current(&conn).unwrap(), kept[1]);
    assert_eq!(row(&conn, open).2, "doing");
    assert_eq!(row(&conn, done).2, "done");
    assert_eq!(
        source(&conn, kept[1]),
        ("terminal".to_owned(), "app@1".to_owned())
    );
    assert_eq!(
        note(&mut conn, &[draft("Old")], ("terminal", "app@2"), 4).unwrap(),
        (vec![kept[1]], None)
    );
}

#[test]
fn the_models_answer_is_kept_only_when_every_intent_is_valid() {
    assert_eq!(
        drafts(r#"{"intents": [{"title": "a", "detail": "b", "due": 3}, {"title": "c"}]}"#)
            .unwrap(),
        vec![
            Draft {
                title: "a".to_owned(),
                detail: "b".to_owned(),
                due: 3
            },
            draft("c")
        ]
    );
    assert_eq!(drafts(r#"{"intents": []}"#).unwrap(), vec![]);
    for bad in [
        "not json",
        r#"{"intents": [{"title": ""}]}"#,
        r#"{"intents": [{"title": "a", "due": -2}]}"#,
        r#"{"intents": [{"title": "a", "owner": "b"}]}"#,
        r#"{"tasks": []}"#,
        r#"{"intents": [["x", "", 0]]}"#,
        r#"[["x", "", 0]]"#,
        r#"{"intents": [{"title": "a\u0000b"}]}"#,
        r#"{"intents": [{"title": "a", "detail": "\u0000"}]}"#,
    ] {
        assert!(drafts(bad).is_err(), "{bad}");
    }
}

#[test]
fn a_bad_answer_is_named_without_its_text() {
    for bad in [
        r#"{"intents": [{"title": "x", "due": "ely-secret"}]}"#,
        r#"{"intents": [{"title": "x", "ely-secret": 1}]}"#,
        r#"{"intents": [{"title": 7, "detail": "ely-secret"}]}"#,
        "ely-secret",
    ] {
        let error = drafts(bad).unwrap_err();
        assert!(!error.contains("ely-secret"), "{error}");
    }
}

#[test]
fn an_event_is_its_summary_description_and_start_without_its_overrides() {
    assert_eq!(
        event(ICS, "a@b").unwrap(),
        Draft {
            title: "Review the budget".to_owned(),
            detail: "Q1 numbers".to_owned(),
            due: 1_797_584_400_000
        }
    );
    let zoned = ICS.replace(
        "DTSTART:20261218T090000Z",
        "DTSTART;TZID=Asia/Shanghai:20261218T170000",
    );
    assert_eq!(event(&zoned, "a@b").unwrap().due, 1_797_584_400_000);
    let unknown = ICS.replace(
        "DTSTART:20261218T090000Z",
        "DTSTART;TZID=Nowhere/Else:20261218T170000",
    );
    assert!(matches!(event(&unknown, "a@b"), Err(Error::Invalid(_))));
    assert!(matches!(event(ICS, "c@d"), Err(Error::Invalid(_))));
    let untitled = ICS.replace("SUMMARY:Review the budget\r\n", "");
    assert!(matches!(event(&untitled, "a@b"), Err(Error::Invalid(_))));
    assert!(matches!(event("BEGIN:", "a@b"), Err(Error::Invalid(_))));
    let impossible = ICS.replace("DTSTART:20261218T090000Z", "DTSTART:20260230T090000Z");
    assert!(matches!(event(&impossible, "a@b"), Err(Error::Invalid(_))));
    let undated = ICS.replace("DTSTART:20261218T090000Z\r\n", "");
    assert_eq!(event(&undated, "a@b").unwrap().due, 0);
    match event("BEGIN:ely-secret", "a@b") {
        Err(Error::Invalid(message)) => assert!(!message.contains("ely-secret"), "{message}"),
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_calendar_event_is_an_open_intent_kept_once_per_change_and_dropped_when_removed() {
    let (_dir, mut conn) = store();
    let at = ("/home/o/.calendars/work/a.ics", "a@b");
    let intent = calendar_put(&mut conn, at, ICS, 1, ok).unwrap().0.unwrap();
    assert_eq!(row(&conn, intent).1, "Review the budget");
    assert_eq!(row(&conn, intent).2, "open");
    assert_eq!(
        source(&conn, intent),
        (
            "calendar".to_owned(),
            r#"["/home/o/.calendars/work/a.ics","a@b"]"#.to_owned()
        )
    );
    let mut told = None;
    let unchanged = calendar_put(&mut conn, at, ICS, 2, |intent| {
        told = Some(intent);
        Ok(())
    });
    assert_eq!((unchanged.unwrap(), told), ((None, false), Some(None)));
    assert!(calendar_put(&mut conn, at, ICS, 2, refused).is_err());
    let renamed = ICS.replace("Review the budget", "Budget review");
    assert!(calendar_put(&mut conn, at, &renamed, 3, refused).is_err());
    assert_eq!(row(&conn, intent).1, "Review the budget");
    assert_eq!(
        calendar_put(&mut conn, at, &renamed, 3, ok).unwrap(),
        (Some(intent), false)
    );
    assert_eq!(row(&conn, intent).1, "Budget review");
    assert_eq!(
        calendar_list(&conn).unwrap(),
        vec![(at.0.to_owned(), at.1.to_owned())]
    );
    set_status(&mut conn, intent, "doing", 4, || ok(())).unwrap();
    let moved = ICS.replace("20261218T090000Z", "20261219T090000Z");
    assert_eq!(
        calendar_put(&mut conn, at, &moved, 4, ok).unwrap(),
        (Some(intent), true)
    );
    assert_eq!(
        calendar_remove(&mut conn, at, 5, ok).unwrap(),
        (intent, Some(0))
    );
    assert_eq!(row(&conn, intent).2, "dropped");
    assert_eq!(calendar_list(&conn).unwrap(), vec![]);
    assert!(matches!(
        calendar_remove(&mut conn, at, 6, ok),
        Err(Error::NotFound(_))
    ));
}

#[test]
fn a_calendar_event_is_refused_for_a_relative_path_or_an_empty_uid() {
    let (_dir, mut conn) = store();
    for at in [("a.ics", "a@b"), ("/a.ics", "")] {
        assert!(matches!(
            calendar_put(&mut conn, at, ICS, 1, ok),
            Err(Error::Invalid(_))
        ));
    }
    assert_eq!(calendar_list(&conn).unwrap(), vec![]);
}

#[test]
fn events_whose_path_and_uid_would_join_alike_keep_their_own_intents() {
    let (_dir, mut conn) = store();
    let ics = |uid: &str| ICS.replace("UID:a@b", &format!("UID:{uid}"));
    let first = calendar_put(&mut conn, ("/x/a.ics", "b.ics#c"), &ics("b.ics#c"), 1, ok)
        .unwrap()
        .0
        .unwrap();
    let second = calendar_put(&mut conn, ("/x/a.ics#b.ics", "c"), &ics("c"), 1, ok)
        .unwrap()
        .0
        .unwrap();
    assert_ne!(first, second);
    calendar_remove(&mut conn, ("/x/a.ics", "b.ics#c"), 2, ok).unwrap();
    assert_eq!(row(&conn, first).2, "dropped");
    assert_eq!(row(&conn, second).2, "open");
}

#[test]
fn a_failed_announcement_fails_the_call_with_a_row_saying_the_change_is_made() {
    let failed = stands(Error::Failed(
        "announcing the current intent: gone".to_owned(),
    ));
    let detail = crate::memory::failure(&failed).unwrap();
    assert!(detail.contains("the change is made, but"), "{detail}");
    assert!(
        detail.contains("announcing the current intent: gone"),
        "{detail}"
    );
}
