use super::*;
use crate::evolved_skills::{draft, list, runnable};
use crate::store::{DIRS, Entry};
use std::cell::RefCell;
use std::os::unix::fs::PermissionsExt;
use tempfile::TempDir;

fn entry(ts: i64, kind: &str, body: serde_json::Value) -> Entry {
    Entry {
        ts,
        session: String::new(),
        app: "org.example.Terminal".to_owned(),
        kind: kind.to_owned(),
        route: None,
        model: None,
        body: body.to_string(),
    }
}

/// A `/ely` with the trial Skill drafted from a two-command flow run three times; its name.
fn drafted() -> (TempDir, String) {
    let root = tempfile::tempdir().unwrap();
    for dir in DIRS {
        std::fs::create_dir(root.path().join(dir)).unwrap();
    }
    store::open_all(root.path(), 0).unwrap();
    let journal = root.path().join("journal");
    for (at, command) in ["touch a", "ls"].repeat(3).iter().enumerate() {
        let body = serde_json::json!({"cwd": "/w", "command": command, "exit": 0});
        store::append_entries(&journal, &[entry(86_400_000 + at as i64, "terminal", body)])
            .unwrap();
    }
    let name = draft(root.path(), 5, |_, _| Ok(())).unwrap().remove(0);
    (root, name)
}

fn ran(root: &Path, name: &str, signal: &str) {
    let exit = i32::from(signal == "failed");
    let body = serde_json::json!({"run": "r", "skill": name, "input": ["scripts/run"], "cwd": "/w", "exit": exit});
    store::append_signalled(
        &root.join("journal"),
        &entry(86_500_000, "skill_run", body),
        signal,
    )
    .unwrap();
}

fn current(root: &Path) -> i64 {
    generations::current(&generations::open(root).unwrap()).unwrap()
}

fn row(root: &Path, name: &str) -> (String, Option<String>, i64, String) {
    SKILLS
        .open(&SKILLS.path(root, 5).unwrap())
        .unwrap()
        .query_row(
            "SELECT state, signer, generation, nar_sha256 FROM skills WHERE name = ?1",
            [name],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .unwrap()
}

/// Whether the Skill `name` is in the trial area alone, unsigned, recorded and listed as on trial.
fn on_trial(root: &Path, name: &str) -> bool {
    let (trial, accepted, signature) = places(root, name);
    let none = |_: &str, _: &str| -> Result<(), Error> { panic!("nothing is denied") };
    present(&trial).unwrap()
        && !present(&accepted).unwrap()
        && !present(&signature).unwrap()
        && row(root, name).0 == "trial"
        && row(root, name).1.is_none()
        && list(root, 7, none).unwrap()[0].2 == "trial"
}

#[test]
fn a_trial_skill_needs_l3_and_a_succeeded_run_of_it_and_stays_on_trial_when_promoting_fails() {
    let (root, name) = drafted();
    let root = root.path();
    let before = current(root);
    let fine = |_: i64, _: &str, _: &Vouched| Ok(());
    assert!(matches!(
        promote(root, "flow-00000000", fine),
        Err(Error::NotFound(_))
    ));
    assert!(matches!(promote(root, &name, fine), Err(Error::Invalid(_))));
    ran(root, &name, "failed");
    ran(root, "flow-00000000", "succeeded");
    assert!(matches!(promote(root, &name, fine), Err(Error::Invalid(_))));
    ran(root, &name, "succeeded");
    generations::set_layer(&generations::open(root).unwrap(), "L3", false).unwrap();
    assert!(matches!(promote(root, &name, fine), Err(Error::Invalid(_))));
    generations::set_layer(&generations::open(root).unwrap(), "L3", true).unwrap();
    let refused = promote(root, &name, |_, _, _| {
        Err(Error::Failed("no audit".to_owned()))
    });
    assert!(matches!(refused, Err(Error::Failed(_))));
    assert!(on_trial(root, &name));
    assert_eq!(current(root), before);
    assert_eq!(
        generations::generations(&generations::open(root).unwrap())
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn a_promoted_skill_is_signed_accepted_and_a_generation_that_a_rollback_puts_back_on_trial() {
    let (root, name) = drafted();
    let root = root.path();
    let (trial, accepted, signature) = places(root, &name);
    let nar = user_skills::archive(&trial).unwrap();
    let nar_sha256 = row(root, &name).3;
    ran(root, &name, "succeeded");
    let before = current(root);
    let audited = RefCell::new(Vec::new());
    let generation = promote(root, &name, |generation, summary, vouched| {
        let vouched = Vouched {
            name: vouched.name.clone(),
            version: vouched.version.clone(),
            permissions: vouched.permissions.clone(),
            signer: vouched.signer.clone(),
        };
        audited
            .borrow_mut()
            .push((generation, summary.to_owned(), vouched));
        Ok(())
    })
    .unwrap();
    assert_eq!(generation, before + 1);
    let key = local_key(root).unwrap().unwrap();
    let (verified, ..) =
        user_skills::checked(&[key], &accepted, &utf8(&signature).unwrap()).unwrap();
    assert_eq!(
        *audited.borrow(),
        vec![(generation, format!("skill {name}"), verified)]
    );
    assert_eq!(current(root), generation);
    assert!(
        present(&accepted).unwrap() && present(&signature).unwrap() && !present(&trial).unwrap()
    );
    for key in [SECRET, PUBLIC] {
        let mode = std::fs::metadata(root.join(key))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600);
    }
    let signer = local_key(root).unwrap().unwrap().id;
    assert_eq!(
        row(root, &name),
        (
            "active".to_owned(),
            Some(signer.clone()),
            generation,
            nar_sha256.clone()
        )
    );
    let change: (String, String, String, String) = generations::open(root)
        .unwrap()
        .query_row(
            "SELECT layer, target, before, after FROM changes WHERE generation = ?1",
            [generation],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .unwrap();
    let recorded = |state: &str| {
        serde_json::to_string(&Promoted {
            state: state.to_owned(),
            nar_sha256: nar_sha256.clone(),
        })
        .unwrap()
    };
    assert_eq!(
        change,
        (
            "L3".to_owned(),
            format!("skill:{name}"),
            recorded("trial"),
            recorded("active")
        )
    );
    let none = |_: &str, _: &str| -> Result<(), Error> { panic!("nothing is denied") };
    assert_eq!(list(root, 7, none).unwrap()[0].2, "active");
    assert_eq!(runnable(root, &name, 7).unwrap().unwrap().nar, nar);
    generations::rollback(root, before).unwrap();
    assert!(on_trial(root, &name));
    assert_eq!(row(root, &name).2, before);
    assert_eq!(runnable(root, &name, 7).unwrap().unwrap().nar, nar);
    assert_eq!(promote(root, &name, |_, _, _| Ok(())).unwrap(), before + 2);
    assert_eq!(row(root, &name).1, Some(signer));
    std::fs::remove_file(root.join(PUBLIC)).unwrap();
    assert!(matches!(runnable(root, &name, 7), Err(Error::Denied(_))));
    pair(root).unwrap();
    assert!(matches!(runnable(root, &name, 7), Err(Error::Denied(_))));
}

#[test]
fn a_generation_that_fails_to_commit_after_the_skill_row_did_leaves_the_skill_on_trial() {
    let (root, name) = drafted();
    let root = root.path();
    ran(root, &name, "succeeded");
    let before = current(root);
    let drafted_in = row(root, &name).2;
    // A deferred foreign key fails only at COMMIT, after skills.sqlite committed.
    generations::open(root)
        .unwrap()
        .execute_batch(
            "CREATE TABLE nowhere (id INTEGER PRIMARY KEY);
             CREATE TABLE blocked (id INTEGER REFERENCES nowhere(id) DEFERRABLE INITIALLY DEFERRED);
             CREATE TRIGGER block AFTER INSERT ON generations BEGIN INSERT INTO blocked VALUES (NEW.id); END;",
        )
        .unwrap();
    assert!(matches!(
        promote(root, &name, |_, _, _| Ok(())),
        Err(Error::Failed(_))
    ));
    assert!(on_trial(root, &name));
    assert_eq!(row(root, &name).2, drafted_in);
    assert_eq!(current(root), before);
}
