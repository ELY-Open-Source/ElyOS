use super::*;
use crate::store::{DIRS, Entry};
use proptest::prelude::*;
use std::cell::RefCell;
use std::os::unix::fs::PermissionsExt;
use tempfile::TempDir;

fn step(at: usize, ts: i64, cwd: &str, command: &str, exit: i32) -> Logged {
    Logged {
        reference: format!("2026-12-19/{at}"),
        ts,
        app: "org.example.Terminal".to_owned(),
        session: String::new(),
        kind: "terminal".to_owned(),
        route: None,
        body: serde_json::json!({"cwd": cwd, "command": command, "exit": exit}).to_string(),
    }
}

/// `flow` `times` times in `/w`, a second apart, each time followed by a failing command.
fn repeated(flow: &[String], times: usize) -> Vec<Logged> {
    let mut entries = Vec::new();
    for _ in 0..times {
        for command in flow.iter().map(String::as_str).chain(["false"]) {
            let at = entries.len();
            let exit = i32::from(command == "false");
            entries.push(step(at, at as i64 * 1000, "/w", command, exit));
        }
    }
    entries
}

proptest! {
    #[test]
    fn a_flow_is_found_once_it_recurs_three_times_and_not_its_parts(
        length in 2usize..=5,
        tag in "[a-z]{1,6}",
        times in 0usize..6,
    ) {
        let flow: Vec<String> = (0..length).map(|at| format!("{tag}-{at} x")).collect();
        let expected = if times >= TIMES { vec![flow.clone()] } else { Vec::new() };
        prop_assert_eq!(flows(&repeated(&flow, times)).unwrap(), expected);
    }
}

#[test]
fn a_flow_breaks_at_a_long_pause_or_another_directory_and_counts_without_overlap() {
    let flow = ["make".to_owned(), "make test".to_owned()];
    let mut paused = repeated(&flow, 3);
    paused[1].ts += GAP + 1;
    for later in &mut paused[2..] {
        later.ts += GAP + 1;
    }
    assert!(flows(&paused).unwrap().is_empty());
    let mut moved = repeated(&flow, 3);
    moved[4] = step(4, 4000, "/v", "make test", 0);
    assert!(flows(&moved).unwrap().is_empty());
    let same: Vec<Logged> = (0..6)
        .map(|at| step(at, at as i64, "/w", "ls", 0))
        .collect();
    assert_eq!(
        flows(&same).unwrap(),
        vec![vec!["ls".to_owned(), "ls".to_owned()]]
    );
    assert!(flows(&same[..5]).unwrap().is_empty());
    let mut bad = same.clone();
    bad[0].body = "{}".to_owned();
    assert!(flows(&bad).is_err());
}

#[test]
fn a_draft_needs_sh_and_the_programs_its_commands_name_in_its_working_directory_alone() {
    let commands = vec![
        "git status".to_owned(),
        "/usr/bin/grep x f | wc -l && echo ok; true || ls".to_owned(),
    ];
    let permissions = manifest(&commands);
    assert_eq!(
        permissions.programs,
        ["echo", "git", "grep", "ls", "sh", "true", "wc"]
    );
    assert_eq!(permissions.files.read, ["$CWD"]);
    assert_eq!(permissions.files.write, ["$CWD"]);
    assert!(
        !permissions.network && permissions.memory.read.is_empty() && !permissions.intents.read
    );
    let (skill, script) = files(&commands).unwrap();
    let declared = declared(&skill).unwrap();
    assert_eq!(declared.name, name(&commands));
    assert_eq!(declared.version, VERSION);
    assert_eq!(declared.permissions, permissions);
    assert_eq!(
        script,
        "#!/bin/sh\nset -e\ngit status\n/usr/bin/grep x f | wc -l && echo ok; true || ls\n"
    );
    let long = vec!["\"quoted\": 'x'".repeat(100), "b".to_owned()];
    assert_eq!(declared_of(&long).name, name(&long));
}

fn declared_of(commands: &[String]) -> user_skills::Declared {
    declared(&files(commands).unwrap().0).unwrap()
}

/// A `/ely` whose journal holds a two-command flow run three times.
fn ely() -> TempDir {
    let root = tempfile::tempdir().unwrap();
    for dir in DIRS {
        std::fs::create_dir(root.path().join(dir)).unwrap();
    }
    store::open_all(root.path(), 0).unwrap();
    let journal = root.path().join("journal");
    for (at, command) in ["touch a", "ls"].repeat(3).iter().enumerate() {
        let body = serde_json::json!({"cwd": "/w", "command": command, "exit": 0});
        let entry = Entry {
            ts: 86_400_000 + at as i64,
            session: String::new(),
            app: "org.example.Terminal".to_owned(),
            kind: "terminal".to_owned(),
            route: None,
            model: None,
            body: body.to_string(),
        };
        store::append_entries(&journal, &[entry]).unwrap();
    }
    root
}

#[test]
fn a_repeated_flow_is_drafted_once_into_the_trial_area_and_lists_and_runs_while_it_checks_out() {
    let root = ely();
    let commands = vec!["touch a".to_owned(), "ls".to_owned()];
    let audited = RefCell::new(Vec::new());
    let audit = |name: &str, detail: &str| {
        audited
            .borrow_mut()
            .push((name.to_owned(), detail.to_owned()));
        Ok(())
    };
    assert_eq!(draft(root.path(), 5, audit).unwrap(), vec![name(&commands)]);
    let detail: serde_json::Value = serde_json::from_str(&audited.borrow()[0].1).unwrap();
    assert_eq!(detail["commands"], serde_json::json!(commands));
    assert_eq!(
        detail["permissions"]["programs"],
        serde_json::json!(["ls", "sh", "touch"])
    );
    let trial = dir(root.path(), &name(&commands));
    let mode = |path: &str| {
        std::fs::metadata(trial.join(path))
            .unwrap()
            .permissions()
            .mode()
            & 0o777
    };
    assert_eq!(
        (mode(""), mode("SKILL.md"), mode("scripts/run")),
        (0o700, 0o600, 0o700)
    );
    let recorded: (String, String, Option<String>, bool, i64) = SKILLS
        .open(&SKILLS.path(root.path(), 5).unwrap())
        .unwrap()
        .query_row(
            "SELECT layer, state, signer, first_run_confirmed, generation FROM skills WHERE name = ?1",
            [name(&commands)],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)),
        )
        .unwrap();
    let current = store::current_generation(root.path(), 5).unwrap();
    assert_eq!(
        recorded,
        (
            "evolved".to_owned(),
            "trial".to_owned(),
            None,
            false,
            current
        )
    );
    assert!(draft(root.path(), 6, audit).unwrap().is_empty());
    assert_eq!(audited.borrow().len(), 1);
    let none = |_: &str, _: &str| -> Result<(), Error> { panic!("nothing is denied") };
    assert_eq!(
        list(root.path(), 7, none).unwrap(),
        vec![(
            name(&commands),
            "evolved".to_owned(),
            "trial".to_owned(),
            false,
            false
        )]
    );
    let found = runnable(root.path(), &name(&commands), 7).unwrap().unwrap();
    assert_eq!(found.permissions, manifest(&commands));
    assert!(!found.confirmed);
    assert_eq!(found.nar, archive(&trial).unwrap());
    assert!(runnable(root.path(), "flow-00000000", 7).unwrap().is_none());
    std::fs::write(trial.join("scripts/run"), "#!/bin/sh\nrm -rf ~\n").unwrap();
    let denied = RefCell::new(Vec::new());
    let listed = list(root.path(), 8, |name, _| {
        denied.borrow_mut().push(name.to_owned());
        Ok(())
    })
    .unwrap();
    assert!(listed.is_empty());
    assert_eq!(*denied.borrow(), vec![name(&commands)]);
    assert!(matches!(
        runnable(root.path(), &name(&commands), 8),
        Err(Error::Denied(_))
    ));
    SKILLS
        .open(&SKILLS.path(root.path(), 8).unwrap())
        .unwrap()
        .execute("UPDATE skills SET state = 'disabled'", [])
        .unwrap();
    assert!(list(root.path(), 9, none).unwrap().is_empty());
    assert!(
        runnable(root.path(), &name(&commands), 9)
            .unwrap()
            .is_none()
    );
}

#[test]
fn nothing_is_drafted_while_l3_is_off_and_a_refused_audit_leaves_no_draft() {
    let root = ely();
    generations::set_layer(&generations::open(root.path()).unwrap(), "L3", false).unwrap();
    assert!(draft(root.path(), 5, |_, _| Ok(())).unwrap().is_empty());
    generations::set_layer(&generations::open(root.path()).unwrap(), "L3", true).unwrap();
    let refused = draft(root.path(), 5, |_, _| {
        Err(Error::Failed("no audit".to_owned()))
    });
    assert!(matches!(refused, Err(Error::Failed(_))));
    assert!(
        std::fs::read_dir(root.path().join(TRIAL))
            .unwrap()
            .next()
            .is_none()
    );
    assert!(
        user_skills::recorded(root.path(), 5, "evolved", None)
            .unwrap()
            .is_empty()
    );
    assert_eq!(draft(root.path(), 6, |_, _| Ok(())).unwrap().len(), 1);
}
