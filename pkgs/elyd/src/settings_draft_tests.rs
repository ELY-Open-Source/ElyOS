use super::*;
use proptest::prelude::*;

const OWNER: &str = "alice";

fn object(properties: Value) -> Value {
    json!({ "type": "object", "additionalProperties": false, "properties": properties })
}

/// As modules/nixos/ely-config/settings-schema.nix makes it, of the options here.
fn schema() -> Value {
    let nullable = |schema: Value| json!({ "anyOf": [{ "type": "null" }, schema] });
    object(json!({ "ely": object(json!({
        "desktop": object(json!({
            "appsTheme": object(json!({ "enable": { "type": "boolean" } })),
            "autoLogin": object(json!({ "user": nullable(json!({ "type": "string", "pattern": "[^ \\t\\n]" })) })),
            "font": nullable(json!({ "enum": ["Noto Sans CJK SC"] })),
            "lock": object(json!({ "idleSeconds": nullable(json!({ "type": "integer", "minimum": 1 })) })),
        })),
        "packages": { "type": "array", "items": { "type": "string", "pattern": "^(?:[a-z0-9-]+(\\.[a-z0-9-]+)*)$" } },
        "storage": object(json!({ "device": { "type": "string" } })),
    })) }))
}

fn validator() -> jsonschema::Validator {
    jsonschema::validator_for(&schema()).unwrap()
}

/// The patch drafted from `answer` when `settings` are read.
fn patch_for(settings: &Value, answer: &str) -> Result<String, Error> {
    let installed = packages(settings).map_err(Error::Failed)?;
    let form = form(&schema(), OWNER, &installed).unwrap();
    drafted(answer, &form, settings, &validator())
}

/// What becomes of `settings` by `answer`.
fn changed(settings: &Value, answer: &str) -> Result<Value, Error> {
    let patch = patch_for(settings, answer)?;
    Ok(crate::settings::patched(settings, &patch, &validator()).unwrap())
}

#[test]
fn an_answer_changes_its_option_or_the_programs() {
    let settings =
        json!({ "ely": { "desktop": { "font": null }, "packages": ["gimp", "vlc", "krita"] } });
    for (answer, pointer, value) in [
        (
            json!({ "option": IDLE_LOCK, "value": 600 }),
            "/ely/desktop/lock/idleSeconds",
            json!(600),
        ),
        (
            json!({ "option": AUTO_LOGIN, "value": OWNER }),
            "/ely/desktop/autoLogin/user",
            json!(OWNER),
        ),
        (
            json!({ "option": FONT, "value": "Noto Sans CJK SC" }),
            "/ely/desktop/font",
            json!("Noto Sans CJK SC"),
        ),
        (
            json!({ "install": ["blender", "vlc", "blender"] }),
            "/ely/packages",
            json!(["gimp", "vlc", "krita", "blender"]),
        ),
        (
            json!({ "remove": ["krita", "gimp"] }),
            "/ely/packages",
            json!(["vlc"]),
        ),
    ] {
        let after = changed(&settings, &answer.to_string()).unwrap();
        assert_eq!(after.pointer(pointer), Some(&value), "{answer}");
    }
    let first = changed(&json!({}), r#"{"install": ["blender"]}"#).unwrap();
    assert_eq!(first, json!({ "ely": { "packages": ["blender"] } }));
}

#[test]
fn an_answer_that_is_no_change_it_may_make_fails_without_being_quoted() {
    let settings = json!({ "ely": { "packages": ["gimp"] } });
    for answer in [
        "secret",
        r#""secret""#,
        "{}",
        r#"["secret"]"#,
        r#"{"option": "desktop.lock.idleSeconds"}"#,
        r#"{"option": "desktop.lock.idleSeconds", "value": "secret"}"#,
        r#"{"option": "desktop.lock.idleSeconds", "value": 0}"#,
        r#"{"option": "desktop.lock.idleSeconds", "value": 600, "secret": 1}"#,
        r#"{"option": "desktop.autoLogin.user", "value": "secret"}"#,
        r#"{"option": "desktop.font", "value": "secret"}"#,
        r#"{"option": "storage.device", "value": "secret"}"#,
        r#"{"option": "packages", "value": ["secret"]}"#,
        r#"{"install": []}"#,
        r#"{"install": ["not a secret"]}"#,
        r#"{"install": ["secret"], "remove": ["gimp"]}"#,
        r#"{"remove": ["secret"]}"#,
        r#"{"none": false}"#,
    ] {
        match changed(&settings, answer) {
            Err(Error::Failed(why)) => assert!(!why.contains("secret"), "{answer}: {why}"),
            other => panic!("{answer}: {other:?}"),
        }
    }
}

#[test]
fn a_sentence_without_a_change_is_told_from_one_already_done() {
    let settings =
        json!({ "ely": { "desktop": { "lock": { "idleSeconds": 300 } }, "packages": ["gimp"] } });
    assert!(matches!(
        changed(&settings, &none().to_string()),
        Err(Error::NotFound(_))
    ));
    for answer in [
        r#"{"option": "desktop.lock.idleSeconds", "value": 300}"#,
        r#"{"install": ["gimp"]}"#,
    ] {
        assert!(
            matches!(changed(&settings, answer), Err(Error::Invalid(_))),
            "{answer}"
        );
    }
}

#[test]
fn every_example_is_an_answer_the_form_takes() {
    for installed in [
        vec![],
        vec![json!("vlc")],
        vec![json!("krita"), json!("gimp")],
    ] {
        let form = form(&schema(), OWNER, &installed).unwrap();
        for (said, answer) in examples(OWNER, &installed) {
            assert!(
                jsonschema::is_valid(&form, &answer),
                "{installed:?}: {said}: {answer}"
            );
        }
    }
}

#[test]
fn programs_that_are_no_list_are_not_taken_for_none() {
    let settings = json!({ "ely": { "packages": "vlc" } });
    assert!(patch_for(&settings, r#"{"install": ["blender"]}"#).is_err());
}

#[test]
fn a_schema_without_one_of_the_options_is_told() {
    let mut schema = schema();
    schema["properties"]["ely"]["properties"]["desktop"]["properties"]
        .as_object_mut()
        .unwrap()
        .remove("font");
    let why = form(&schema, OWNER, &[]).unwrap_err();
    assert!(why.contains("desktop.font"), "{why}");
}

/// Settings with or without programs, and without `ely`.
fn any_settings() -> impl Strategy<Value = Value> {
    let programs = proptest::collection::btree_set("[a-d]", 0..4);
    prop_oneof![
        Just(json!({})),
        Just(json!({ "ely": { "desktop": { "font": null } } })),
        programs.prop_map(|programs| json!({ "ely": { "packages": programs } })),
    ]
}

proptest! {
    #[test]
    fn a_patch_undoes_nothing_the_programs_have_become_since(
        read in any_settings(),
        main in any_settings(),
        name in "[a-e]",
        install in any::<bool>(),
    ) {
        let key = if install { "install" } else { "remove" };
        if let Ok(patch) = patch_for(&read, &json!({ key: [name] }).to_string())
            && let Ok(after) = crate::settings::patched(&main, &patch, &validator())
        {
            let others = |settings: &Value| -> Vec<Value> {
                packages(settings).unwrap().into_iter().filter(|program| *program != json!(name)).collect()
            };
            prop_assert_eq!(others(&after), others(&main), "{} read, {} by {}", read, main, patch);
        }
    }

    #[test]
    fn programs_the_sentence_does_not_name_stay(
        installed in proptest::collection::btree_set("[a-e]", 1..5),
        named in proptest::collection::vec("[a-g]", 1..4),
        install in any::<bool>(),
    ) {
        let settings = json!({ "ely": { "desktop": { "font": null }, "packages": installed } });
        let key = if install { "install" } else { "remove" };
        if let Ok(after) = changed(&settings, &json!({ key: named }).to_string()) {
            let programs: Vec<&str> = after["ely"]["packages"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
            for name in "abcdefg".split("").filter(|name| !name.is_empty()) {
                let is_named = named.iter().any(|other| other == name);
                let expected = if is_named { install } else { installed.contains(name) };
                prop_assert_eq!(programs.contains(&name), expected, "{}", name);
            }
            prop_assert_eq!(&after["ely"]["desktop"], &settings["ely"]["desktop"]);
        } else if install {
            prop_assert!(named.iter().all(|name| installed.contains(name)));
        } else {
            prop_assert!(named.iter().any(|name| !installed.contains(name)));
        }
    }
}
