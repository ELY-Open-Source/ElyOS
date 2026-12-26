//! Changes to `ely-settings.json`, proposed as JSON Patches (docs/elyd.md section 6).
use serde_json::Value;

/// The JSON Schema of the settings, generated from the `ely.*` options.
const SCHEMA: &str = "/etc/ely/settings-schema.json";

/// The schema of this system's settings, and what checks them by it.
pub fn schema() -> Result<(Value, jsonschema::Validator), String> {
    std::fs::read(SCHEMA)
        .map_err(|e| e.to_string())
        .and_then(|text| serde_json::from_slice::<Value>(&text).map_err(|e| e.to_string()))
        .and_then(|schema| match jsonschema::validator_for(&schema) {
            Ok(validator) => Ok((schema, validator)),
            Err(e) => Err(e.to_string()),
        })
        .map_err(|e| format!("{SCHEMA}: {e}"))
}

/// `settings` with the JSON Patch `patch` applied; refused when the patch is none, does not apply, changes nothing or gives settings `schema` does not allow.
pub fn patched(
    settings: &Value,
    patch: &str,
    schema: &jsonschema::Validator,
) -> Result<Value, String> {
    let patch: json_patch::Patch =
        serde_json::from_str(patch).map_err(|e| format!("the patch is no JSON Patch: {e}"))?;
    let mut changed = settings.clone();
    json_patch::patch(&mut changed, &patch.0)
        .map_err(|e| format!("the patch does not apply: {e}"))?;
    if changed == *settings {
        return Err("the patch changes nothing".to_owned());
    }
    let refused: Vec<String> = schema
        .iter_errors(&changed)
        .map(|e| format!("{}: {e}", e.instance_path()))
        .collect();
    if refused.is_empty() {
        Ok(changed)
    } else {
        Err(refused.join("; "))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;
    use serde_json::json;

    fn schema() -> jsonschema::Validator {
        jsonschema::validator_for(&json!({
            "type": "object",
            "additionalProperties": false,
            "properties": {
                "seconds": { "anyOf": [{ "type": "null" }, { "type": "integer", "minimum": 1 }] },
                "names": { "type": "array", "items": { "type": "string", "pattern": "^(?:[a-z]+)$" } },
            },
        }))
        .unwrap()
    }

    #[test]
    fn a_patch_that_cannot_stand_is_refused_with_its_reason() {
        let settings = json!({ "seconds": 5 });
        for (patch, reason) in [
            ("{", "no JSON Patch"),
            (r#"{"seconds": 6}"#, "no JSON Patch"),
            (
                r#"[{"op": "set", "path": "/seconds", "value": 6}]"#,
                "no JSON Patch",
            ),
            (r#"[{"op": "remove", "path": "/names"}]"#, "does not apply"),
            (
                r#"[{"op": "test", "path": "/seconds", "value": 6}]"#,
                "does not apply",
            ),
            ("[]", "changes nothing"),
            (
                r#"[{"op": "replace", "path": "/seconds", "value": 5}]"#,
                "changes nothing",
            ),
            (
                r#"[{"op": "replace", "path": "/seconds", "value": 0}]"#,
                "/seconds: ",
            ),
            (
                r#"[{"op": "add", "path": "/names", "value": ["a", "B"]}]"#,
                "/names/1: ",
            ),
            (r#"[{"op": "add", "path": "/other", "value": 1}]"#, "other"),
            (r#"[{"op": "replace", "path": "", "value": []}]"#, "object"),
        ] {
            let refused = patched(&settings, patch, &schema()).unwrap_err();
            assert!(refused.contains(reason), "{patch}: {refused}");
        }
    }

    #[test]
    fn a_patch_with_a_key_twice_is_refused_or_read_as_it_is_told() {
        let settings = json!({ "seconds": 5 });
        for patch in [
            r#"[{"op": "test", "op": "add", "path": "/seconds", "value": 6}]"#,
            r#"[{"op": "add", "path": "/names", "path": "/seconds", "value": 6}]"#,
            r#"[{"op": "add", "path": "/seconds", "value": 7, "value": 6}]"#,
            r#"[{"op": "add", "path": "", "value": {"seconds": 7, "seconds": 6}}]"#,
        ] {
            // As the channel commits it, tells it and lists it.
            let told = serde_json::from_str::<Value>(patch).unwrap().to_string();
            let changed = patched(&settings, patch, &schema());
            assert!(
                changed.is_err() || changed == patched(&settings, &told, &schema()),
                "{patch}: {changed:?}"
            );
        }
    }

    proptest! {
        #[test]
        fn the_patch_between_two_allowed_settings_gives_the_second(
            before in proptest::option::of(1..9u32),
            after in proptest::option::of(1..9u32),
            names in proptest::collection::vec("[a-z]{1,3}", 0..4),
        ) {
            let settings = json!({ "seconds": before });
            let wanted = json!({ "seconds": after, "names": names });
            let patch = serde_json::to_string(&json_patch::diff(&settings, &wanted)).unwrap();
            prop_assert_eq!(patched(&settings, &patch, &schema()), Ok(wanted));
        }
    }
}
