use super::*;
use crate::store::DIRS;
use minisign::{KeyAlgorithm, KeyPair};
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use tempfile::TempDir;

const SKILL: &str = "---\nname: notes\ndescription: Takes notes.\nmetadata:\n  ely: '{\"version\":\"1.2.0\",\"permissions\":{\"programs\":[\"git\"],\"files\":{\"read\":[\"$CWD\"]}}}'\n---\n\nTakes notes.\n";

/// The manifest of `SKILL` with its keys sorted, as TASKS.md D62 (1) hashes it.
const SORTED: &str = r#"{"files":{"read":["$CWD"]},"programs":["git"]}"#;

fn sha256(text: &str) -> String {
    hex(&Sha256::digest(text))
}

fn ely() -> TempDir {
    let root = tempfile::tempdir().unwrap();
    for dir in DIRS {
        std::fs::create_dir(root.path().join(dir)).unwrap();
    }
    root
}

fn pair() -> KeyPair {
    KeyPair::generate_unencrypted_keypair(KeyAlgorithm::Ed25519).unwrap()
}

fn id(pair: &KeyPair) -> String {
    format!(
        "{:016X}",
        u64::from_le_bytes(pair.pk.keynum().try_into().unwrap())
    )
}

fn trust(dir: &Path, name: &str, pair: &KeyPair) {
    std::fs::create_dir_all(dir).unwrap();
    let text = pair.pk.to_box().unwrap().into_string();
    std::fs::write(dir.join(format!("{name}.pub")), text).unwrap();
}

fn sign(pair: &KeyPair, nar: &[u8], comment: &str) -> String {
    minisign::sign(Some(&pair.pk), &pair.sk, nar, Some(comment), None)
        .unwrap()
        .into_string()
}

fn vouching(permissions: &str) -> String {
    format!(
        "name=notes version=1.2.0 permissions={}",
        sha256(permissions)
    )
}

/// The Skill `notes` with `skill` as its SKILL.md and an executable script, under `parent`.
fn skill(parent: &Path, skill: &str) -> PathBuf {
    let dir = parent.join("notes");
    std::fs::create_dir_all(dir.join("scripts")).unwrap();
    std::fs::write(dir.join("SKILL.md"), skill).unwrap();
    std::fs::write(dir.join("scripts/run"), "#!/bin/sh\necho run\n").unwrap();
    std::fs::set_permissions(
        dir.join("scripts/run"),
        std::fs::Permissions::from_mode(0o755),
    )
    .unwrap();
    dir
}

fn fd(bytes: &[u8]) -> OwnedFd {
    let mut file = tempfile::tempfile().unwrap();
    file.write_all(bytes).unwrap();
    file.into()
}

/// A root, its official keys trusting one pair, and that pair.
struct Setup {
    root: TempDir,
    official: TempDir,
    pair: KeyPair,
}

impl Setup {
    fn new() -> Self {
        let setup = Setup {
            root: ely(),
            official: tempfile::tempdir().unwrap(),
            pair: pair(),
        };
        trust(setup.official.path(), "elyos", &setup.pair);
        setup
    }

    fn keys(&self) -> Vec<Key> {
        keys(self.official.path(), self.root.path()).unwrap()
    }

    /// The installed Skill, or the name its signature told and the error.
    fn install(&self, nar: &[u8], signature: &str) -> Result<Vouched, (String, Box<Error>)> {
        let keys = self.keys();
        let signed = signed(&keys, fd(nar), fd(signature.as_bytes()))
            .map_err(|e| (String::new(), Box::new(e)))?;
        let name = signed.vouched.name.clone();
        install(self.root.path(), &keys, signed, 0, |_| Ok(())).map_err(|e| (name, Box::new(e)))
    }

    /// The listed user Skills and the names of those denied.
    fn listing(&self, keys: &[Key]) -> (Vec<Row>, Vec<String>) {
        let mut denied = Vec::new();
        let rows = list(self.root.path(), keys, 0, |name, _| {
            denied.push(name.to_owned());
            Ok(())
        })
        .unwrap();
        (rows, denied)
    }

    fn list(&self) -> Vec<Row> {
        let (rows, denied) = self.listing(&self.keys());
        assert!(denied.is_empty(), "{denied:?}");
        rows
    }

    fn user(&self) -> Vec<String> {
        let entries = match std::fs::read_dir(self.root.path().join(USER)) {
            Ok(entries) => entries,
            Err(e) if e.kind() == ErrorKind::NotFound => return Vec::new(),
            Err(e) => panic!("{e}"),
        };
        let mut names: Vec<String> = entries
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }
}

fn listed() -> Vec<Row> {
    vec![("notes".into(), "user".into(), "active".into(), false, false)]
}

#[test]
fn a_skill_signed_by_a_trusted_key_installs_and_lists_until_a_file_or_the_key_changes() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    let vouched = setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    assert_eq!(
        vouched,
        Vouched {
            name: "notes".into(),
            version: "1.2.0".into(),
            permissions: sha256(SORTED),
            signer: id(&setup.pair),
        }
    );
    assert_eq!(setup.user(), ["notes", "notes.minisig"]);
    let dir = setup.root.path().join(USER).join("notes");
    let mode = |path: &str| {
        std::fs::metadata(dir.join(path))
            .unwrap()
            .permissions()
            .mode()
            & 0o777
    };
    let modes = ["", "scripts", "scripts/run", "SKILL.md", "../notes.minisig"].map(mode);
    assert_eq!(modes, [0o700, 0o700, 0o700, 0o600, 0o600]);
    assert_eq!(setup.list(), listed());
    assert_eq!(setup.listing(&[]), (Vec::new(), vec!["notes".to_owned()]));
    std::fs::write(dir.join("scripts/run"), "#!/bin/sh\necho changed\n").unwrap();
    assert_eq!(
        setup.listing(&setup.keys()),
        (Vec::new(), vec!["notes".to_owned()])
    );
}

#[test]
fn a_third_party_key_under_ely_is_trusted() {
    let setup = Setup::new();
    let third = pair();
    trust(&setup.root.path().join(THIRD_PARTY), "friend", &third);
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    let vouched = setup
        .install(&nar, &sign(&third, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    assert_eq!(vouched.signer, id(&third));
    assert_eq!(setup.list(), listed());
}

#[test]
fn a_reinstall_replaces_the_skill_and_keeps_its_first_run_confirmation_only_for_the_same_manifest()
{
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    let signature = sign(&setup.pair, &nar, &vouching(SORTED));
    setup.install(&nar, &signature).ok().unwrap();
    let conn = SKILLS
        .open(&SKILLS.path(setup.root.path(), 0).unwrap())
        .unwrap();
    conn.execute("UPDATE skills SET first_run_confirmed = 1", [])
        .unwrap();
    setup.install(&nar, &signature).ok().unwrap();
    assert_eq!(setup.user(), ["notes", "notes.minisig"]);
    assert!(setup.list()[0].3);
    let wider = SKILL.replace(r#"["git"]"#, r#"["git","curl"]"#);
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), &wider)).unwrap();
    let permissions = SORTED.replace(r#"["git"]"#, r#"["git","curl"]"#);
    setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(&permissions)))
        .ok()
        .unwrap();
    assert_eq!(setup.list(), listed());
    let script =
        std::fs::read_to_string(setup.root.path().join(USER).join("notes/SKILL.md")).unwrap();
    assert_eq!(script, wider);
}

#[test]
fn an_install_is_denied_unless_the_signature_and_skill_md_check_out() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let dir = skill(source.path(), SKILL);
    let nar = archive(&dir).unwrap();
    let mut tampered = nar.clone();
    *tampered.last_mut().unwrap() ^= 1;
    let linked = tempfile::tempdir().unwrap();
    std::os::unix::fs::symlink("SKILL.md", skill(linked.path(), SKILL).join("link")).unwrap();
    let linked = archive(&linked.path().join("notes")).unwrap();
    let file = archive(&dir.join("SKILL.md")).unwrap();
    let cases: [(&[u8], String, &str, &str); 7] = [
        (
            &nar,
            sign(&pair(), &nar, &vouching(SORTED)),
            "",
            "no trusted key signed it",
        ),
        (
            &tampered,
            sign(&setup.pair, &nar, &vouching(SORTED)),
            "",
            "does not verify",
        ),
        (
            &nar,
            sign(&setup.pair, &nar, "name=notes version=1.2.0"),
            "",
            "is not name=",
        ),
        (
            &nar,
            sign(
                &setup.pair,
                &nar,
                "name=../notes version=1.2.0 permissions=0",
            ),
            "",
            "is not name=",
        ),
        (
            &nar,
            sign(&setup.pair, &nar, &vouching("{}")),
            "notes",
            "its SKILL.md declares",
        ),
        (
            &linked,
            sign(&setup.pair, &linked, &vouching(SORTED)),
            "notes",
            "symbolic link",
        ),
        (
            &file,
            sign(&setup.pair, &file, &vouching(SORTED)),
            "notes",
            "is a file",
        ),
    ];
    for (nar, signature, name, reason) in cases {
        let Err((refused, error)) = setup.install(nar, &signature) else {
            panic!("{reason}: installed");
        };
        assert_eq!(refused, name, "{reason}");
        assert!(
            matches!(&*error, Error::Denied(e) if e.contains(reason)),
            "{reason}: {error:?}"
        );
        assert!(setup.list().is_empty(), "{reason}");
        assert!(setup.user().is_empty(), "{reason}: {:?}", setup.user());
    }
}

#[test]
fn an_install_takes_only_regular_files_no_longer_than_the_limits() {
    let setup = Setup::new();
    let (reader, _writer) = nix::unistd::pipe().unwrap();
    let piped = signed(&setup.keys(), reader, fd(b"")).err().unwrap();
    assert!(
        matches!(&piped, Error::Invalid(e) if e.contains("not a regular file")),
        "{piped:?}"
    );
    let long = vec![b'x'; LARGEST_SIGNATURE as usize + 1];
    let longer = signed(&setup.keys(), fd(b""), fd(&long)).err().unwrap();
    assert!(
        matches!(&longer, Error::Invalid(e) if e.contains("longer than")),
        "{longer:?}"
    );
}

#[test]
fn skill_md_declares_its_name_version_and_manifest_hash() {
    let notes = declared(SKILL).unwrap();
    assert_eq!(
        (notes.name, notes.version, notes.sha256),
        ("notes".to_owned(), "1.2.0".to_owned(), sha256(SORTED))
    );
    assert_eq!(notes.permissions.programs, ["git"]);
    assert_eq!(notes.permissions.files.read, ["$CWD"]);
    let bare = declared("---\nname: bare\ndescription: Bare.\n---\n").unwrap();
    assert_eq!(
        (bare.name, bare.version, bare.sha256),
        ("bare".to_owned(), "0.0.0".to_owned(), sha256("{}"))
    );
    assert_eq!(bare.permissions, Permissions::default());
    let unknown = SKILL.replace("programs", "programmes");
    assert!(
        declared(&unknown)
            .unwrap_err()
            .contains("permissions of SKILL.md")
    );
    assert!(
        declared("---\nname: open\n")
            .unwrap_err()
            .contains("does not end")
    );
    assert!(
        declared("name: none\n")
            .unwrap_err()
            .contains("does not start")
    );
}

#[test]
fn keys_come_from_pub_files_and_a_bad_one_is_an_error() {
    let setup = Setup::new();
    std::fs::write(setup.official.path().join("README"), "not a key").unwrap();
    let trusted = setup.keys();
    assert_eq!(
        trusted.iter().map(|key| key.id.clone()).collect::<Vec<_>>(),
        [id(&setup.pair)]
    );
    std::fs::write(
        setup.official.path().join("bad.pub"),
        "untrusted comment: x\nnot base64\n",
    )
    .unwrap();
    let bad = keys(setup.official.path(), setup.root.path())
        .err()
        .unwrap();
    assert!(bad.contains("bad.pub"), "{bad}");
}

#[test]
fn skill_names_follow_the_agent_skills_rules() {
    for name in ["a", "git-workflow", "x1-2y"] {
        assert!(valid_name(name), "{name}");
    }
    for name in [
        "",
        "-a",
        "a-",
        "a--b",
        "A",
        "a_b",
        "a/b",
        "..",
        &"a".repeat(65),
    ] {
        assert!(!valid_name(name), "{name}");
    }
}

#[test]
fn a_failure_after_the_skill_moved_in_puts_the_old_one_back() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    let wider = SKILL.replace(r#"["git"]"#, r#"["git","curl"]"#);
    let source = tempfile::tempdir().unwrap();
    let newer = archive(&skill(source.path(), &wider)).unwrap();
    let permissions = SORTED.replace(r#"["git"]"#, r#"["git","curl"]"#);
    let keys = setup.keys();
    let signature = sign(&setup.pair, &newer, &vouching(&permissions));
    let newer = signed(&keys, fd(&newer), fd(signature.as_bytes()))
        .ok()
        .unwrap();
    let failed = install(setup.root.path(), &keys, newer, 0, |vouched| {
        assert_eq!(
            std::fs::read_to_string(setup.root.path().join(USER).join("notes/SKILL.md")).unwrap(),
            wider
        );
        Err(Error::Failed(format!("auditing {}", vouched.name)))
    });
    assert!(matches!(failed, Err(Error::Failed(e)) if e == "auditing notes"));
    assert_eq!(setup.user(), ["notes", "notes.minisig"]);
    let kept =
        std::fs::read_to_string(setup.root.path().join(USER).join("notes/SKILL.md")).unwrap();
    assert_eq!(kept, SKILL);
    assert_eq!(setup.list(), listed());
    let fresh = Setup::new();
    let signature = sign(&fresh.pair, &nar, &vouching(SORTED));
    let signed = signed(&fresh.keys(), fd(&nar), fd(signature.as_bytes()))
        .ok()
        .unwrap();
    let failed = install(fresh.root.path(), &fresh.keys(), signed, 0, |_| {
        Err(Error::Failed("audit".to_owned()))
    });
    assert!(failed.is_err());
    assert!(fresh.user().is_empty(), "{:?}", fresh.user());
    assert!(fresh.list().is_empty());
}

#[test]
fn a_trusted_key_of_another_algorithm_does_not_hide_the_one_that_signed() {
    let setup = Setup::new();
    let other = KeyPair::generate_unencrypted_keypair(KeyAlgorithm::SlhDsa).unwrap();
    trust(setup.official.path(), "a-post-quantum", &other);
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    let vouched = setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    assert_eq!(vouched.signer, id(&setup.pair));
    assert_eq!(setup.list(), listed());
}

#[test]
fn skill_md_must_follow_the_agent_skills_fields_and_the_manifest_shape() {
    let cases = [
        (
            SKILL.replace("description: Takes notes.\n", ""),
            "no description",
        ),
        (
            SKILL.replace(
                "description: Takes notes.\n",
                "description: Takes notes.\nlicence: MIT\n",
            ),
            "unknown field",
        ),
        (
            SKILL.replace("name: notes\n", "name: notes\nversion: 1\n"),
            "unknown field",
        ),
        (
            SKILL.replace(
                "description: Takes notes.",
                &format!("description: {}", "x".repeat(1025)),
            ),
            "description of SKILL.md",
        ),
        (
            SKILL.replace(
                "description: Takes notes.",
                &format!("description: x\ncompatibility: {}", "x".repeat(501)),
            ),
            "compatibility of SKILL.md",
        ),
        (SKILL.replace("1.2.0", "1.2"), "the version 1.2"),
        (
            SKILL.replace(
                r#"{"programs":["git"],"files":{"read":["$CWD"]}}"#,
                r#"[{},[],false,{},{}]"#,
            ),
            "not an object",
        ),
        (
            SKILL.replace(r#"{"read":["$CWD"]}"#, r#"[["$CWD"],[]]"#),
            "permissions.files",
        ),
        (
            SKILL.replace(r#""version""#, r#""extra":1,"version""#),
            "metadata.ely",
        ),
    ];
    for (skill, reason) in cases {
        let error = declared(&skill).unwrap_err();
        assert!(error.contains(reason), "{reason}: {error}");
    }
}

/// `ely` with its object at `pointer` written as the array of its values.
fn arrayed(ely: &Value, pointer: &str) -> Value {
    let mut ely = ely.clone();
    let node = ely.pointer_mut(pointer).unwrap();
    *node = Value::Array(node.as_object().unwrap().values().cloned().collect());
    ely
}

fn objects(value: &Value, pointer: String, found: &mut Vec<String>) {
    if let Value::Object(fields) = value {
        for (key, inner) in fields {
            objects(inner, format!("{pointer}/{key}"), found);
        }
        found.push(pointer);
    }
}

#[test]
fn every_object_of_metadata_ely_written_as_an_array_is_denied() {
    let ely = serde_json::json!({"version": "1.2.0", "permissions": {"files": {"read": ["$CWD"], "write": ["$HOME/out"]}, "programs": ["git"], "network": false, "memory": {"read": ["terminal"], "write": []}, "intents": {"read": true, "write": false}}});
    let skill = |ely: &Value| {
        format!("---\nname: notes\ndescription: Takes notes.\nmetadata:\n  ely: '{ely}'\n---\n")
    };
    declared(&skill(&ely)).unwrap();
    let mut found = Vec::new();
    objects(&ely, String::new(), &mut found);
    assert_eq!(found.len(), 5, "{found:?}");
    for pointer in found {
        let error = declared(&skill(&arrayed(&ely, &pointer))).unwrap_err();
        assert!(
            error.contains("not") && error.contains("object"),
            "{pointer:?}: {error}"
        );
    }
}

/// `nar` with the entry name `from` written as `to`, both at most 8 bytes.
fn renamed(nar: &[u8], from: &str, to: &str) -> Vec<u8> {
    let field = |text: &str| {
        let mut bytes = (text.len() as u64).to_le_bytes().to_vec();
        bytes.extend(text.as_bytes());
        bytes.resize(16, 0);
        bytes
    };
    let [from, to] = [from, to].map(|name| [field("name"), field(name)].concat());
    let at = nar
        .windows(from.len())
        .position(|window| window == from)
        .unwrap();
    [&nar[..at], &to, &nar[at + from.len()..]].concat()
}

#[test]
fn an_install_is_denied_when_its_content_is_not_canonical_or_not_utf_8() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let dir = skill(source.path(), SKILL);
    std::fs::write(dir.join("x"), "x").unwrap();
    std::fs::write(dir.join("y"), "y").unwrap();
    let nar = archive(&dir).unwrap();
    let invalid = tempfile::tempdir().unwrap();
    let invalid = skill(invalid.path(), SKILL);
    let mut bytes = SKILL.as_bytes().to_vec();
    bytes.extend(b"\xff\n");
    std::fs::write(invalid.join("SKILL.md"), bytes).unwrap();
    let invalid = archive(&invalid).unwrap();
    let cases = [
        (renamed(&nar, "y", "x"), "twice"),
        (renamed(&nar, "y", ".."), "names the entry"),
        (renamed(&nar, "y", "../y"), "outside its directories"),
        (renamed(&nar, "y", "/tmp/y"), "outside its directories"),
        (renamed(&nar, "y", "z/y"), "outside its directories"),
        (renamed(&nar, "y", "."), "names the entry"),
        (invalid, "not UTF-8"),
    ];
    for (nar, reason) in cases {
        let Err((name, error)) = setup.install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        else {
            panic!("{reason}: installed");
        };
        assert_eq!(name, "notes", "{reason}");
        assert!(
            matches!(&*error, Error::Denied(e) if e.contains(reason)),
            "{reason}: {error:?}"
        );
        assert!(setup.user().is_empty(), "{reason}: {:?}", setup.user());
    }
}

#[test]
fn a_signature_file_that_is_not_utf_8_denies_only_its_skill() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    std::fs::write(setup.root.path().join(USER).join("notes.minisig"), b"\xff").unwrap();
    assert_eq!(
        setup.listing(&setup.keys()),
        (Vec::new(), vec!["notes".to_owned()])
    );
}

#[test]
fn a_failure_to_put_the_old_skill_back_keeps_it_where_it_was_staged() {
    let setup = Setup::new();
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    let wider = SKILL.replace(r#"["git"]"#, r#"["git","curl"]"#);
    let source = tempfile::tempdir().unwrap();
    let newer = archive(&skill(source.path(), &wider)).unwrap();
    let permissions = SORTED.replace(r#"["git"]"#, r#"["git","curl"]"#);
    let keys = setup.keys();
    let signature = sign(&setup.pair, &newer, &vouching(&permissions));
    let newer = signed(&keys, fd(&newer), fd(signature.as_bytes()))
        .ok()
        .unwrap();
    let user = setup.root.path().join(USER);
    let failed = install(setup.root.path(), &keys, newer, 0, |_| {
        let staged = std::fs::read_dir(&user)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .find(|path| {
                std::fs::metadata(path).unwrap().is_dir() && path.file_name().unwrap() != "notes"
            })
            .unwrap();
        std::fs::rename(&staged, user.join("moved")).unwrap();
        Err(Error::Failed("audit".to_owned()))
    });
    assert!(failed.is_err());
    let kept = std::fs::read_to_string(user.join("moved/SKILL.md")).unwrap();
    assert_eq!(kept, SKILL);
    assert!(
        setup
            .user()
            .iter()
            .any(|name| name.ends_with(".minisig") && name.starts_with(".notes-")),
        "{:?}",
        setup.user()
    );
    assert_eq!(
        setup.listing(&setup.keys()),
        (Vec::new(), vec!["notes".to_owned()])
    );
}

#[test]
fn a_runnable_user_skill_holds_its_checked_nar_and_manifest_and_its_first_run_is_confirmed_once() {
    let setup = Setup::new();
    let keys = setup.keys();
    assert!(
        runnable(setup.root.path(), &keys, "notes", 0)
            .unwrap()
            .is_none()
    );
    let source = tempfile::tempdir().unwrap();
    let nar = archive(&skill(source.path(), SKILL)).unwrap();
    setup
        .install(&nar, &sign(&setup.pair, &nar, &vouching(SORTED)))
        .ok()
        .unwrap();
    let found = runnable(setup.root.path(), &keys, "notes", 0)
        .unwrap()
        .unwrap();
    assert_eq!(found.nar, nar);
    assert_eq!(found.permissions.programs, ["git"]);
    assert!(!found.confirmed);
    confirm_first_run(setup.root.path(), "user", "notes", &"0".repeat(64), 0).unwrap();
    assert!(!setup.list()[0].3, "another manifest's confirmation counts");
    confirm_first_run(setup.root.path(), "user", "notes", &found.sha256, 0).unwrap();
    assert!(
        runnable(setup.root.path(), &keys, "notes", 0)
            .unwrap()
            .unwrap()
            .confirmed
    );
    std::fs::write(
        setup.root.path().join(USER).join("notes/scripts/run"),
        "#!/bin/sh\necho changed\n",
    )
    .unwrap();
    let changed = runnable(setup.root.path(), &keys, "notes", 0)
        .err()
        .unwrap();
    assert!(matches!(&changed, Error::Denied(_)), "{changed:?}");
}
