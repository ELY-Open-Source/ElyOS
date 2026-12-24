use super::*;
use crate::generations::{open, set_layer};
use crate::models::{Chat, Embedding, Finetune, setup};
use proptest::prelude::*;
use std::os::unix::fs::MetadataExt;
use tempfile::TempDir;

fn ely() -> TempDir {
    store::register_vec().unwrap();
    let root = tempfile::tempdir().unwrap();
    for dir in store::DIRS {
        fs::create_dir(root.path().join(dir)).unwrap();
    }
    store::open_all(root.path(), 0).unwrap();
    root
}

fn declared(dir: &Path, content: &[u8]) -> Declared {
    let sha256 = format!("{:x}", Sha256::digest(content));
    let file = dir.join(format!("{sha256}.gguf"));
    fs::write(&file, content).unwrap();
    Declared {
        name: "probe".into(),
        license: "Apache-2.0".into(),
        file,
        sha256,
    }
}

fn models(dir: &Path, base: Option<PathBuf>, min_cases: usize) -> Models {
    Models {
        chat: Chat {
            model: declared(dir, b"chat"),
            base,
        },
        embedding: Embedding {
            model: declared(dir, b"embedding"),
            dim: 3,
        },
        finetune: Finetune { min_cases },
        link: false,
    }
}

fn supply(dir: &Path, name: &str, kind: &str, online: Option<bool>) {
    let supply = dir.join(name);
    fs::create_dir(&supply).unwrap();
    fs::write(supply.join("type"), format!("{kind}\n")).unwrap();
    if let Some(online) = online {
        fs::write(supply.join("online"), format!("{}\n", u8::from(online))).unwrap();
    }
}

proptest! {
    #[test]
    fn the_machine_is_on_ac_power_with_a_mains_supply_online_or_none_at_all(
        supplies in proptest::collection::vec((any::<bool>(), any::<bool>()), 0..5)
    ) {
        let dir = tempfile::tempdir().unwrap();
        for (at, (mains, online)) in supplies.iter().enumerate() {
            if *mains {
                supply(dir.path(), &format!("AC{at}"), "Mains", Some(*online));
            } else {
                supply(dir.path(), &format!("BAT{at}"), "Battery", None);
            }
        }
        let expected = supplies.iter().all(|(mains, _)| !mains) || supplies.iter().any(|(mains, online)| *mains && *online);
        prop_assert_eq!(on_ac(dir.path()), Ok(expected));
    }
}

#[test]
fn a_missing_power_supply_listing_is_an_error() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("power_supply");
    assert!(on_ac(&missing).unwrap_err().contains("power_supply"));
}

#[test]
fn training_waits_for_each_condition_in_turn() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let power = tempfile::tempdir().unwrap();
    supply(power.path(), "AC", "Mains", Some(false));
    let conn = open(root.path()).unwrap();
    let unplugged = models(source.path(), None, 2);
    let declared = models(source.path(), Some(source.path().to_owned()), 2);
    let asked = |idle: bool| move || -> Result<bool, String> { Ok(idle) };
    let never = || -> Result<bool, String> { panic!("logind is asked before AC power holds") };
    let reason = |found: Result<Option<String>, Error>| found.unwrap().unwrap();
    assert_eq!(
        reason(unmet(&conn, &declared, power.path(), 2, never)),
        "L4 is off"
    );
    set_layer(&conn, "L4", true).unwrap();
    assert_eq!(
        reason(unmet(&conn, &unplugged, power.path(), 2, never)),
        "ely.ai.models.chat.base is not declared"
    );
    assert_eq!(
        reason(unmet(&conn, &declared, power.path(), 2, never)),
        "not on AC power"
    );
    fs::write(power.path().join("AC/online"), "1\n").unwrap();
    assert_eq!(
        reason(unmet(&conn, &declared, power.path(), 2, asked(false))),
        "the sessions are not idle"
    );
    assert_eq!(
        reason(unmet(&conn, &declared, power.path(), 1, asked(true))),
        "1 evaluation cases, fewer than 2"
    );
    crate::remember::insert(&conn, "L4", &proposal(&"a".repeat(64)), 0).unwrap();
    assert_eq!(
        reason(unmet(&conn, &declared, power.path(), 2, asked(true))),
        "1 L4 proposals are pending"
    );
    conn.execute("UPDATE proposals SET status = 'discarded'", [])
        .unwrap();
    assert_eq!(
        unmet(&conn, &declared, power.path(), 2, asked(true)).unwrap(),
        None
    );
}

#[test]
fn the_data_holds_each_cases_input_and_expected_reply() {
    let case = |input: &str, expected: &str| Case {
        id: 1,
        app: "a".into(),
        input: input.into(),
        expected: expected.into(),
    };
    assert_eq!(
        data(&[case("q \"1\"", "r\n1"), case("q2", "r2")]),
        "{\"prompt\":\"q \\\"1\\\"\",\"reply\":\"r\\n1\"}\n{\"prompt\":\"q2\",\"reply\":\"r2\"}\n"
    );
}

#[test]
fn a_trained_adapter_is_installed_recorded_for_the_chat_model_and_in_the_presets_once() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let models = models(source.path(), Some(source.path().to_owned()), 1);
    setup(root.path(), &models, 7).unwrap();
    let trained = source.path().join("adapter.gguf");
    fs::write(&trained, b"adapter").unwrap();
    let sha256 = record(root.path(), &models, &trained, 9).unwrap().unwrap();
    assert_eq!(sha256, format!("{:x}", Sha256::digest(b"adapter")));
    let installed = root.path().join(format!("models/{sha256}.gguf"));
    assert_eq!(fs::read(&installed).unwrap(), b"adapter");
    assert_eq!(fs::metadata(&installed).unwrap().mode() & 0o777, 0o640);
    let conn = store::MODELS
        .open(&store::MODELS.path(root.path(), 0).unwrap())
        .unwrap();
    let row: (String, String, String, String, i64, i64, i64) = conn
        .query_row(
            "SELECT file, role, name, base, bytes, added_at, generation FROM models WHERE sha256 = ?1",
            [&sha256],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?)),
        )
        .unwrap();
    let chat = &models.chat.model.sha256;
    assert_eq!(
        row,
        (
            format!("{sha256}.gguf"),
            "lora".into(),
            "LoRA on probe".into(),
            chat.clone(),
            7,
            9,
            1
        )
    );
    assert_eq!(crate::models::active_adapter(&conn, chat).unwrap(), None);
    let presets = fs::read_to_string(root.path().join(crate::models::PRESET)).unwrap();
    assert!(
        presets.contains(&format!("[{chat}-{sha256}]\n")),
        "{presets}"
    );
    assert_eq!(record(root.path(), &models, &trained, 10).unwrap(), None);
}
