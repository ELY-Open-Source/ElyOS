//! The desktop shell's connection to the system configuration channel (docs/elyd.md section 6): the launcher's settings run it, write one JSON command per line to its stdin and read its answers and the channel's results as JSON lines on its stdout.
#[path = "../answer.rs"]
mod answer;
#[path = "../lines.rs"]
mod lines;

use std::collections::HashMap;
use std::process::ExitCode;

use answer::with_signals;
use futures::StreamExt;
use lines::print;
use log::{error, info, warn};
use serde::Deserialize;
use serde_json::{Value, json};
use zbus::message::Message;
use zbus::zvariant;

const NAME: &str = "org.elyos.Config";
const SETTINGS: &str = "/etc/nixos/ely-settings.json";
/// The reason of the settings' proposals, which tells them from others when they are found open.
const REASON: &str = "settings";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
enum Command {
    /// Proposes `value` for the option at `path` below `ely` and builds it: `proposed` with the proposal's ID, then `built` or `failed`; `refused` when either call is, which leaves a proposal that has its ID open.
    Change { path: Vec<String>, value: Value },
    /// `applying` once an administrator has confirmed it, then `applied` or `failed`; `applyRefused` when none has or the channel refuses.
    Apply { id: u64, closure: String },
    /// `rejected`, as when another caller rejects it, or `rejectRefused`.
    Reject { id: u64 },
    /// Shows a desktop notification.
    Notify { app: String, summary: String },
}

type Failure = Box<dyn std::error::Error>;

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let runtime = match tokio::runtime::Builder::new_current_thread().build() {
        Ok(runtime) => runtime,
        Err(e) => {
            error!("ely-settings-bridge: no runtime: {e}");
            return ExitCode::FAILURE;
        }
    };
    match runtime.block_on(run()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            error!("ely-settings-bridge: {e}");
            ExitCode::FAILURE
        }
    }
}

async fn run() -> Result<(), Failure> {
    let connection = zbus::Connection::system().await?;
    let channel = zbus::Proxy::new(&connection, NAME, "/org/elyos/Config", NAME).await?;
    // The signals last: until tell_open reads them, answers would wait behind their full queue.
    let mut owners = channel.receive_owner_changed().await?;
    let mut signals = channel.receive_all_signals().await?;
    // Before the first command: what a command ends is not told as open after it.
    tell_open(&channel, &mut signals).await?;
    let mut lines = lines::read();
    // Apply is answered only once the password is typed; other commands and signals go on meanwhile.
    let (answers, mut answered) = tokio::sync::mpsc::unbounded_channel();
    loop {
        tokio::select! {
            line = lines.recv() => match line {
                Some(line) => match serde_json::from_str(&line)? {
                    Command::Change { path, value } => change(&channel, &mut signals, &path, value).await?,
                    Command::Apply { id, closure } => {
                        let (channel, answers) = (channel.clone(), answers.clone());
                        tokio::spawn(async move {
                            if answers.send(apply(&channel, id, &closure).await).is_err() {
                                warn!("ely-settings-bridge: Apply({id}) was answered after the end");
                            }
                        });
                    }
                    Command::Reject { id } => reject(&channel, &mut signals, id).await?,
                    Command::Notify { app, summary } => {
                        if let Err(e) = notify(&app, &summary).await {
                            error!("ely-settings-bridge: a notification: {e}");
                        }
                    }
                },
                None => {
                    info!("ely-settings-bridge: stdin closed");
                    return Ok(());
                }
            },
            Some(answer) = answered.recv() => print(&answer)?,
            Some(message) = signals.next() => {
                if let Some(line) = signal(&message)? {
                    print(&line)?;
                }
            },
            Some(owner) = owners.next() => {
                if owner.is_none() {
                    warn!("ely-settings-bridge: {NAME} left the bus");
                    print(&json!({ "lost": true }))?;
                } else {
                    tell_open(&channel, &mut signals).await?;
                }
            },
        }
    }
}

/// The channel's answer to `method`, and what `signals` told until then. The channel tells the results of what it answers about first, and an answer behind a full stream never comes (answer.rs).
async fn ask<B, R>(
    channel: &zbus::Proxy<'_>,
    signals: &mut zbus::proxy::SignalStream<'_>,
    method: &str,
    body: &B,
) -> (zbus::Result<R>, Vec<Message>)
where
    B: serde::Serialize + zvariant::DynamicType,
    R: for<'d> zvariant::DynamicDeserialize<'d>,
{
    with_signals(channel.call(method, body), signals).await
}

/// Prints the lines for the signals that came with an answer, after it.
fn tell(come: &[Message]) -> Result<(), Failure> {
    for message in come {
        if let Some(line) = signal(message)? {
            print(&line)?;
        }
    }
    Ok(())
}

/// Tells the settings' open proposals with their patches as `open`, for a shell that has started anew, none without any; then what `signals` told until the channel answered.
async fn tell_open(
    channel: &zbus::Proxy<'_>,
    signals: &mut zbus::proxy::SignalStream<'_>,
) -> Result<(), Failure> {
    type Open = (u64, String, String, String, i64);
    type Listed = (Vec<Open>, Vec<u64>);
    let (listed, come) = ask::<_, Listed>(channel, signals, "Proposals", &()).await;
    let (open, _applied) = match listed {
        Ok(proposals) => proposals,
        Err(e) => {
            warn!("ely-settings-bridge: Proposals: {}", kind(&e));
            Listed::default()
        }
    };
    let mut own = Vec::new();
    for (id, _app, reason, patch, _created) in open {
        if reason == REASON {
            let patch: Value = serde_json::from_str(&patch)?;
            own.push(json!({ "id": id, "patch": patch }));
        }
    }
    if !own.is_empty() {
        info!("ely-settings-bridge: {} proposals are open", own.len());
        print(&json!({ "open": own }))?;
    }
    tell(&come)
}

async fn change(
    channel: &zbus::Proxy<'_>,
    signals: &mut zbus::proxy::SignalStream<'_>,
    path: &[String],
    value: Value,
) -> Result<(), Failure> {
    let settings: Value = match std::fs::read(SETTINGS)
        .map_err(|e| e.to_string())
        .and_then(|text| serde_json::from_slice(&text).map_err(|e| e.to_string()))
    {
        Ok(settings) => settings,
        Err(e) => {
            error!("ely-settings-bridge: {SETTINGS}: {e}");
            print(
                &json!({ "refused": { "error": "failed", "detail": format!("{SETTINGS}: {e}") } }),
            )?;
            return Ok(());
        }
    };
    let patch = patch(&settings, path, value).to_string();
    propose(channel, signals, &path.join("."), &patch).await
}

/// Proposes `patch`, which sets `option`, and builds it.
async fn propose(
    channel: &zbus::Proxy<'_>,
    signals: &mut zbus::proxy::SignalStream<'_>,
    option: &str,
    patch: &str,
) -> Result<(), Failure> {
    let (proposed, come) = ask::<_, u64>(channel, signals, "Propose", &(patch, REASON)).await;
    let id = match proposed {
        Ok(id) => id,
        Err(e) => {
            warn!("ely-settings-bridge: Propose for {option}: {}", kind(&e));
            print(&json!({ "refused": refusal(None, &e) }))?;
            return tell(&come);
        }
    };
    // Without the value: where the user is stays out of the log.
    info!("ely-settings-bridge: proposal {id} sets {option}");
    print(&json!({ "proposed": { "id": id } }))?;
    tell(&come)?;
    let (built, come) = ask::<_, ()>(channel, signals, "Build", &id).await;
    if let Err(e) = built {
        warn!("ely-settings-bridge: Build({id}): {}", kind(&e));
        print(&json!({ "refused": refusal(Some(id), &e) }))?;
    }
    tell(&come)
}

async fn reject(
    channel: &zbus::Proxy<'_>,
    signals: &mut zbus::proxy::SignalStream<'_>,
    id: u64,
) -> Result<(), Failure> {
    let (rejected, come) = ask::<_, ()>(channel, signals, "Reject", &id).await;
    match rejected {
        // The signal tells it.
        Ok(()) => info!("ely-settings-bridge: proposal {id} is rejected"),
        Err(e) => {
            warn!("ely-settings-bridge: Reject({id}): {}", kind(&e));
            print(&json!({ "rejectRefused": refusal(Some(id), &e) }))?;
        }
    }
    tell(&come)
}

async fn apply(channel: &zbus::Proxy<'_>, id: u64, closure: &str) -> Value {
    match channel.call::<_, _, ()>("Apply", &(id, closure)).await {
        Ok(()) => {
            info!("ely-settings-bridge: proposal {id} is being applied");
            json!({ "applying": { "id": id } })
        }
        Err(e) => {
            warn!("ely-settings-bridge: Apply({id}): {}", kind(&e));
            json!({ "applyRefused": refusal(Some(id), &e) })
        }
    }
}

async fn notify(app: &str, summary: &str) -> zbus::Result<()> {
    let hints: HashMap<&str, zvariant::Value<'_>> = HashMap::new();
    let actions: &[&str] = &[];
    zbus::Connection::session()
        .await?
        .call_method(
            Some("org.freedesktop.Notifications"),
            "/org/freedesktop/Notifications",
            Some("org.freedesktop.Notifications"),
            "Notify",
            &(
                app,
                0u32,
                "preferences-system",
                summary,
                "",
                actions,
                hints,
                -1i32,
            ),
        )
        .await?;
    Ok(())
}

/// A failed call for the log: the name of the channel's error without its message, which may quote the settings and is in the channel's own log.
fn kind(e: &zbus::Error) -> String {
    match e {
        zbus::Error::MethodError(name, ..) => name.to_string(),
        _ => e.to_string(),
    }
}

/// What a refused call tells: the proposal it was for, the last part of its `org.elyos.Config.Error.*` name in lower case, `unreachable` for any other failure, and its message.
fn refusal(id: Option<u64>, e: &zbus::Error) -> Value {
    let (error, detail) = match e {
        zbus::Error::MethodError(name, message, _) => (
            name.as_str().strip_prefix("org.elyos.Config.Error."),
            message.clone(),
        ),
        _ => (None, None),
    };
    json!({
        "id": id,
        "error": error.unwrap_or("unreachable").to_lowercase(),
        "detail": last_line(&detail.unwrap_or_else(|| e.to_string())),
    })
}

/// The line for a result signal; none for a member the settings show nothing for.
fn signal(message: &Message) -> Result<Option<Value>, Failure> {
    let header = message.header();
    let body = message.body();
    Ok(match header.member().map(|member| member.as_str()) {
        Some("Built") => {
            let (id, _settings, closures, closure): (u64, String, String, String) =
                body.deserialize()?;
            let packages = closures
                .lines()
                .filter(|line| !line.trim().is_empty())
                .count();
            Some(json!({ "built": { "id": id, "packages": packages, "closure": closure } }))
        }
        Some("Applied") => {
            let id: u64 = body.deserialize()?;
            Some(json!({ "applied": { "id": id } }))
        }
        Some("Rejected") => {
            let id: u64 = body.deserialize()?;
            Some(json!({ "rejected": { "id": id } }))
        }
        Some("Failed") => {
            let (id, log): (u64, String) = body.deserialize()?;
            warn!("ely-settings-bridge: proposal {id} failed");
            Some(json!({ "failed": { "id": id, "detail": last_line(&log) } }))
        }
        _ => None,
    })
}

fn last_line(text: &str) -> &str {
    text.trim_end().lines().last().unwrap_or("").trim()
}

/// The JSON Patch that sets the option at `path` below `ely` to `value`. Objects around it that `settings` lacks come with it, on the condition that the object taking them is as read: `add` would replace what it has gained since.
fn patch(settings: &Value, path: &[String], mut value: Value) -> Value {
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
    use super::{NAME, last_line, patch, propose, reject};
    use futures::StreamExt;
    use proptest::prelude::*;
    use serde_json::{Value, json};
    use std::os::unix::net::UnixStream;
    use std::time::Duration;
    use zbus::connection::Builder;
    use zbus::message::Type;

    const PATH: &str = "/org/elyos/Config";

    /// Answers the calls to `peer` as the channel would, each after 65 results, one more than a queue holds.
    async fn flood(peer: zbus::Connection) {
        let mut calls = zbus::MessageStream::from(&peer);
        while let Some(Ok(call)) = calls.next().await {
            if call.message_type() != Type::MethodCall {
                continue;
            }
            for id in 0..65_u64 {
                peer.emit_signal(None::<&str>, PATH, NAME, "RolledBack", &(id, ""))
                    .await
                    .unwrap();
            }
            let header = call.header();
            match header.member().unwrap().as_str() {
                "GetNameOwner" => peer.reply(&header, &":1.0").await.unwrap(),
                "Propose" => peer.reply(&header, &7_u64).await.unwrap(),
                "Build" | "Reject" => peer.reply(&header, &()).await.unwrap(),
                other => panic!("{other} is called"),
            }
        }
    }

    #[test]
    fn an_answer_behind_more_signals_than_a_queue_holds_comes() {
        let (done, answered) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            zbus::block_on(async {
                let (one, other) = UnixStream::pair().unwrap();
                let (connection, peer) = futures::try_join!(
                    Builder::async_io_unix_stream(one).p2p().build(),
                    Builder::async_io_unix_stream(other)
                        .server(zbus::Guid::generate())
                        .unwrap()
                        .p2p()
                        .build(),
                )
                .unwrap();
                let asking = async {
                    let channel = zbus::Proxy::new(&connection, NAME, PATH, NAME)
                        .await
                        .unwrap();
                    let mut signals = channel.receive_all_signals().await.unwrap();
                    propose(&channel, &mut signals, "desktop.font", "[]")
                        .await
                        .unwrap();
                    done.send("Propose and Build").unwrap();
                    reject(&channel, &mut signals, 7).await.unwrap();
                    done.send("Reject").unwrap();
                };
                tokio::select! {
                    () = flood(peer) => panic!("the peer left"),
                    () = asking => (),
                }
            });
        });
        for call in ["Propose and Build", "Reject"] {
            assert_eq!(answered.recv_timeout(Duration::from_secs(20)), Ok(call));
        }
    }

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

    #[test]
    fn a_log_is_told_by_its_last_line() {
        assert_eq!(
            last_line("building\n  error: no such option\n\n"),
            "error: no such option"
        );
        assert_eq!(last_line(""), "");
    }
}
