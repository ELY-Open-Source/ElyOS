//! Reading `ely-settings.json` as its owner may, and the JSON Patches that set one of its options (docs/elyd.md section 6).
use serde_json::{Value, json};

const SETTINGS: &str = "/etc/nixos/ely-settings.json";

/// The settings of `main`.
pub fn settings() -> Result<Value, String> {
    std::fs::read(SETTINGS)
        .map_err(|e| e.to_string())
        .and_then(|text| serde_json::from_slice(&text).map_err(|e| e.to_string()))
        .map_err(|e| format!("{SETTINGS}: {e}"))
}

/// The JSON Patch that sets the option at `path` below `ely` to `value`. Objects around it that `settings` lacks come with it, on the condition that the object taking them is as read: `add` would replace what it has gained since.
pub fn patch(settings: &Value, path: &[String], mut value: Value) -> Value {
    let names: Vec<&str> = std::iter::once("ely")
        .chain(path.iter().map(String::as_str))
        .collect();
    let mut held = settings;
    let mut depth = 0;
    while depth < names.len() - 1 {
        let Some(object) = held.get(names[depth]) else {
            break;
        };
        held = object;
        depth += 1;
    }
    let pointer =
        |count: usize| -> String { names[..count].iter().flat_map(|name| ["/", name]).collect() };
    let mut operations = Vec::new();
    if depth < names.len() - 1 {
        operations.push(json!({ "op": "test", "path": pointer(depth), "value": held }));
    }
    for name in names[depth + 1..].iter().rev() {
        value = json!({ *name: value });
    }
    operations.push(json!({ "op": "add", "path": pointer(depth + 1), "value": value }));
    Value::Array(operations)
}

#[cfg(test)]
mod tests {
    use super::patch;
    use proptest::prelude::*;
    use serde_json::{Value, json};

    fn settings() -> impl Strategy<Value = Value> {
        let leaf = prop_oneof![Just(json!(1)), Just(json!(null)), Just(json!("text"))];
        prop::sample::subsequence(vec!["a", "b", "c", "d"], 0..=4).prop_flat_map(move |names| {
            prop::collection::vec(leaf.clone(), names.len()).prop_map(move |values| {
                let mut desktop = serde_json::Map::new();
                for (name, value) in names.iter().zip(values) {
                    desktop.insert((*name).to_owned(), value);
                }
                json!({ "ely": { "desktop": desktop, "packages": ["blender"] } })
            })
        })
    }

    proptest! {
        #[test]
        fn a_patch_sets_its_option_and_keeps_the_others(before in settings(), option in "[a-f]", nested in any::<bool>(), value in 0..9) {
            let mut path = vec!["desktop".to_owned()];
            if nested {
                path.push("lock".to_owned());
            }
            path.push(option);
            let mut after = before.clone();
            let patch: json_patch::Patch = serde_json::from_value(patch(&before, &path, json!(value))).unwrap();
            json_patch::patch(&mut after, &patch).unwrap();
            let pointer = format!("/ely/{}", path.join("/"));
            prop_assert_eq!(after.pointer(&pointer), Some(&json!(value)));
            let mut expected = before;
            let desktop = expected.pointer_mut("/ely/desktop").unwrap();
            if nested {
                desktop["lock"] = json!({ path[2].as_str(): value });
            } else {
                desktop[path[1].as_str()] = json!(value);
            }
            prop_assert_eq!(after, expected);
        }
    }

    /// Settings with or without the objects around an option.
    fn sparse() -> impl Strategy<Value = Value> {
        prop_oneof![
            Just(json!({})),
            Just(json!({ "ely": { "packages": ["blender"] } })),
            Just(json!({ "ely": { "desktop": { "lock": { "a": 1, "b": 2 } } } })),
            settings(),
        ]
    }

    /// The pointers of the values in `value` that are no objects, with the values.
    fn leaves(value: &Value, at: &str, found: &mut Vec<(String, Value)>) {
        match value {
            Value::Object(fields) => {
                for (name, field) in fields {
                    leaves(field, &format!("{at}/{name}"), found);
                }
            }
            _ => found.push((at.to_owned(), value.clone())),
        }
    }

    proptest! {
        #[test]
        fn a_patch_drops_nothing_main_has_gained_since(read in sparse(), main in sparse(), option in "[a-f]", value in 3..9) {
            let path = ["desktop".to_owned(), "lock".to_owned(), option];
            let patch: json_patch::Patch = serde_json::from_value(patch(&read, &path, json!(value))).unwrap();
            let mut after = main.clone();
            if json_patch::patch(&mut after, &patch).is_ok() {
                let pointer = format!("/ely/{}", path.join("/"));
                let mut before = Vec::new();
                leaves(&main, "", &mut before);
                for (at, held) in before.into_iter().filter(|(at, _)| *at != pointer) {
                    prop_assert_eq!(after.pointer(&at), Some(&held), "{} of {} after {:?}", at, main, patch);
                }
            }
        }
    }

    #[test]
    fn a_patch_makes_every_object_settings_lack() {
        assert_eq!(
            patch(
                &json!({}),
                &["desktop".to_owned(), "lock".to_owned()],
                json!(null)
            ),
            json!([
                { "op": "test", "path": "", "value": {} },
                { "op": "add", "path": "/ely", "value": { "desktop": { "lock": null } } }
            ])
        );
    }
}
