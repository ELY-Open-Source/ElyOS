//! One sentence turned into a change of `ely-settings.json` by the local chat model (docs/elyd.md section 3, TASKS.md D98). The patch only goes back to the caller; proposing it is the user's step.

use crate::bus::Error;
use crate::intents::shape;
use crate::memory::Recall;
use crate::patch;
use log::{info, warn};
use serde_json::{Value, json};
use std::sync::atomic::Ordering;
use zbus::interface;
use zbus::message::Header;

const AUTO_LOGIN: &str = "desktop.autoLogin.user";
const FONT: &str = "desktop.font";
const IDLE_LOCK: &str = "desktop.lock.idleSeconds";
const APPS_THEME: &str = "desktop.appsTheme.enable";
/// The options below `ely` a sentence may set, with what the model is told of each; programs are `ely.packages`.
const OPTIONS: [(&str, &str); 4] = [
    (
        IDLE_LOCK,
        "after how many seconds without input the screen locks by itself; null for never",
    ),
    (
        AUTO_LOGIN,
        "the user logged in at start without a password; null for asking for the password",
    ),
    (
        APPS_THEME,
        "whether applications follow the desktop's colors",
    ),
    (FONT, "the interface's font; null for the default one"),
];

/// What the model answers for a sentence that asks for nothing it may change.
fn none() -> Value {
    json!({ "none": true })
}

/// Sentences with their answers, for the user `owner` with the programs `installed`: removing one is shown only when there is one, as `form` takes no other.
fn examples(owner: &str, installed: &[Value]) -> Vec<(String, Value)> {
    let set = |option: &str, value: Value| json!({ "option": option, "value": value });
    let removed = installed
        .first()
        .and_then(Value::as_str)
        .map(|name| (format!("不要 {name} 了"), json!({ "remove": [name] })));
    let said = [
        ("装一下 VLC", json!({ "install": ["vlc"] })),
        (
            "please install krita and audacity",
            json!({ "install": ["krita", "audacity"] }),
        ),
        ("五分钟没人用就锁屏", set(IDLE_LOCK, json!(300))),
        ("never lock the screen", set(IDLE_LOCK, Value::Null)),
        ("开机直接进桌面", set(AUTO_LOGIN, json!(owner))),
        ("开机要输密码", set(AUTO_LOGIN, Value::Null)),
        ("让应用跟随桌面的颜色", set(APPS_THEME, json!(true))),
        ("用默认的字体", set(FONT, Value::Null)),
        ("现在几点了", none()),
        ("把屏幕调亮", none()),
        ("讲个笑话", none()),
    ];
    removed
        .into_iter()
        .chain(said.map(|(said, answer)| (said.to_owned(), answer)))
        .collect()
}

/// The programs `settings` install, none when they do not say.
fn packages(settings: &Value) -> Result<Vec<Value>, String> {
    match settings.pointer("/ely/packages") {
        None => Ok(Vec::new()),
        Some(Value::Array(programs)) => Ok(programs.clone()),
        Some(_) => Err("ely.packages of the settings is no list".to_owned()),
    }
}

/// The JSON Schema of the answers: one option with a value `schema`, that of the settings, allows it, programs to install or to remove from `installed`, or `none`. Only `owner` can be logged in automatically.
fn form(schema: &Value, owner: &str, installed: &[Value]) -> Result<Value, String> {
    let allowed = |option: &str| {
        let pointer: String = std::iter::once("ely")
            .chain(option.split('.'))
            .map(|name| format!("/properties/{name}"))
            .collect();
        schema
            .pointer(&pointer)
            .cloned()
            .ok_or_else(|| format!("the settings' schema has no ely.{option}"))
    };
    let object = |fields: Value| {
        let required: Vec<&String> = fields
            .as_object()
            .into_iter()
            .flat_map(|f| f.keys())
            .collect();
        json!({ "type": "object", "additionalProperties": false, "required": required, "properties": fields })
    };
    let names = |items: Value| json!({ "type": "array", "minItems": 1, "items": items });
    let mut forms = Vec::new();
    for (option, _) in OPTIONS {
        let mut value = allowed(option)?;
        if option == AUTO_LOGIN {
            value = json!({ "enum": [owner, null] });
        }
        forms.push(object(
            json!({ "option": { "const": option }, "value": value }),
        ));
    }
    let package = allowed("packages")?["items"].take();
    forms.push(object(json!({ "install": names(package) })));
    if !installed.is_empty() {
        forms.push(object(
            json!({ "remove": names(json!({ "enum": installed })) }),
        ));
    }
    forms.push(object(json!({ "none": { "const": true } })));
    Ok(json!({ "anyOf": forms }))
}

/// The request that asks `model` for the answer to `text` in `form`.
fn request(model: &str, form: &Value, (owner, installed): (&str, &[Value]), text: &str) -> Value {
    let options: String = OPTIONS
        .iter()
        .map(|(option, means)| format!("- {option}: {means}\n"))
        .collect();
    let prompt = format!(
        "Turn what the user asks of their computer into one change of its settings. The settings:\n{options}Programs are installed and removed by their nixpkgs names. Anything else, such as a question, a talk or another setting, is {}. Answer only JSON.",
        none()
    );
    let mut messages = vec![json!({ "role": "system", "content": prompt })];
    for (said, answer) in examples(owner, installed) {
        messages.push(json!({ "role": "user", "content": said }));
        messages.push(json!({ "role": "assistant", "content": answer.to_string() }));
    }
    messages.push(json!({ "role": "user", "content": text }));
    json!({
        "model": model,
        "messages": messages,
        "response_format": { "type": "json_schema", "json_schema": { "name": "change", "strict": true, "schema": form } },
        "temperature": 0,
        "stream": false,
    })
}

/// Makes `patch`, which replaces the list of programs, apply only while the list is as `settings` have it, or without one the object that takes it: what others install or remove meanwhile would be undone. Without that object the patch has this condition itself.
fn guard(patch: &mut Value, settings: &Value) {
    let read = ["/ely/packages", "/ely"]
        .into_iter()
        .find_map(|path| Some((path, settings.pointer(path)?)));
    if let (Some((path, value)), Some(operations)) = (read, patch.as_array_mut()) {
        operations.insert(0, json!({ "op": "test", "path": path, "value": value }));
    }
}

/// The patch that makes the change the model's `answer` names in `settings`. No message quotes the answer.
fn drafted(
    answer: &str,
    form: &Value,
    settings: &Value,
    schema: &jsonschema::Validator,
) -> Result<String, Error> {
    let mut answer: Value = serde_json::from_str(answer)
        .map_err(|e| Error::failed(format!("the model's answer is not JSON ({})", shape(&e))))?;
    if !jsonschema::is_valid(form, &answer) {
        return Err(Error::failed(
            "the model's answer is no change it may make".to_owned(),
        ));
    }
    if answer == none() {
        return Err(Error::NotFound(
            "the request names no setting to change and no program".to_owned(),
        ));
    }
    let mut programs = packages(settings).map_err(Error::failed)?;
    let (path, value) = if let Some(option) = answer["option"].as_str() {
        (
            option.split('.').map(str::to_owned).collect(),
            answer["value"].take(),
        )
    } else {
        if let Some(names) = answer["install"].as_array() {
            for name in names {
                if !programs.contains(name) {
                    programs.push(name.clone());
                }
            }
        }
        if let Some(names) = answer["remove"].as_array() {
            programs.retain(|program| !names.contains(program));
        }
        (vec!["packages".to_owned()], Value::Array(programs))
    };
    let pointer = format!("/ely/{}", path.join("/"));
    if settings.pointer(&pointer) == Some(&value) {
        return Err(Error::Invalid("the settings are so already".to_owned()));
    }
    let mut patch = patch::patch(settings, &path, value);
    if path == ["packages"] {
        guard(&mut patch, settings);
    }
    let patch = patch.to_string();
    crate::settings::patched(settings, &patch, schema).map_err(|e| {
        warn!("elyd: a drafted change gives settings that are not allowed");
        Error::Failed(format!(
            "the change gives settings that are not allowed: {e}"
        ))
    })?;
    Ok(patch)
}

pub struct Settings {
    pub recall: Recall,
    pub chat_model: String,
    /// The owner's user name.
    pub owner: String,
}

impl Settings {
    async fn answer(&self, text: &str) -> Result<String, Error> {
        if text.trim().is_empty() {
            return Err(Error::Invalid("the request is empty".to_owned()));
        }
        let (schema, validator) = crate::settings::schema().map_err(Error::failed)?;
        let settings = patch::settings().map_err(Error::failed)?;
        let installed = packages(&settings).map_err(Error::failed)?;
        let form = form(&schema, &self.owner, &installed).map_err(Error::failed)?;
        let body = request(&self.chat_model, &form, (&self.owner, &installed), text);
        let client = self.recall.inference.clone();
        let answer = self
            .recall
            .runtime
            .spawn(async move { crate::stream::complete(&client, &body).await })
            .await
            .map_err(|e| Error::failed(format!("a settings request ended abnormally: {e}")))?
            .map_err(Error::failed)?;
        drafted(&answer, &form, &settings, &validator)
    }
}

#[interface(name = "org.elyos.Ely.Settings")]
impl Settings {
    /// The JSON Patch of `ely-settings.json` that does what `text` asks, by the local chat model; audited with the patch or the error.
    async fn draft(
        &self,
        text: String,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<String, Error> {
        let elyd = &self.recall.elyd;
        let caller = elyd.caller(&header);
        let action = "Settings.Draft";
        let wiped = {
            let _gate = elyd.gate.read().await;
            elyd.check(&caller, "chat", action, "")?;
            elyd.wiped.load(Ordering::SeqCst)
        };
        // Without the gate: a wipe does not wait for the model.
        let mut drafted = self.answer(&text).await;
        let _gate = elyd.gate.read().await;
        if elyd.wiped.load(Ordering::SeqCst) != wiped {
            drafted = Err(Error::Failed("cancelled".to_owned()));
        }
        let detail = match &drafted {
            Ok(patch) => patch.clone(),
            Err(e) => e.to_string(),
        };
        elyd.audit(&caller, action, "", &detail)?;
        info!(
            "elyd: drafted {} change of the settings for {}",
            if drafted.is_ok() { "a" } else { "no" },
            caller.app
        );
        drafted
    }
}

#[cfg(test)]
#[path = "settings_draft_tests.rs"]
mod tests;
