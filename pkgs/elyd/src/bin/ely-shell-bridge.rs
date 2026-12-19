//! The desktop shell's connection to elyd (docs/elyd.md section 2): the shell runs it as the user unit `ely-shell.service`, writes one JSON command per line to its stdin and reads elyd's replies and signals as JSON lines on its stdout, in the order elyd sent them. It ends when stdin closes. It never logs a conversation's text or a credential.
use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::process::ExitCode;

use futures::StreamExt;
use log::{error, info, warn};
use serde::Deserialize;
use serde_json::{Value, json};
use zbus::message::Message;
use zbus::zvariant;

#[zbus::proxy(
    interface = "org.elyos.Ely.Chat",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Chat {
    fn start(
        &self,
        session: &str,
        text: &str,
        options: HashMap<&str, zvariant::Value<'_>>,
    ) -> zbus::Result<String>;
    fn cancel(&self, request: &str) -> zbus::Result<()>;
    fn local_only(&self) -> zbus::Result<bool>;
    fn set_local_only(&self, enabled: bool) -> zbus::Result<()>;
    fn feedback(&self, request: &str, signal: &str) -> zbus::Result<()>;
}

#[zbus::proxy(
    interface = "org.elyos.Ely.Skills",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Skills {
    fn answer(&self, request: &str, allow: bool) -> zbus::Result<()>;
}

#[zbus::proxy(
    interface = "org.elyos.Ely.Agent",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Agent {
    fn register(&self) -> zbus::Result<()>;
}

/// An intent as `Intents.List` gives it: `(id, title, status, detail, due, created_at)`.
type Intent = (u64, String, String, String, i64, i64);

#[zbus::proxy(
    interface = "org.elyos.Ely.Intents",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Intents {
    fn list(&self, statuses: &[&str]) -> zbus::Result<Vec<Intent>>;
    #[zbus(property)]
    fn current(&self) -> zbus::Result<u64>;
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
enum Command {
    /// Answered by `started` with elyd's request ID, or `refused` with the error's name.
    Start {
        tag: u64,
        session: String,
        text: String,
        provider: Option<String>,
        credential: Option<String>,
        #[serde(default)]
        retry: bool,
    },
    /// The turn's end comes as its `failed` or `done`; `cancelRefused` with the error's name when elyd ends nothing.
    Cancel { request: String },
    /// The value comes as `localOnly` once elyd broadcasts it; when elyd refuses, `localOnlyRefused` with the error's name and the value elyd now holds.
    SetLocalOnly { enabled: bool },
    /// The user's answer to a `confirmRequested`; `answerRefused` with the error's name when elyd takes none (TASKS.md D63).
    Answer { request: String, allow: bool },
    /// The user's reaction to a finished turn of this connection: `feedback` once elyd wrote it, `feedbackRefused` with the error's name when elyd did not.
    Feedback { request: String, signal: String },
}

type Failure = Box<dyn std::error::Error>;

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let runtime = match tokio::runtime::Builder::new_current_thread().build() {
        Ok(runtime) => runtime,
        Err(e) => {
            error!("ely-shell-bridge: no runtime: {e}");
            return ExitCode::FAILURE;
        }
    };
    match runtime.block_on(run()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            error!("ely-shell-bridge: {e}");
            ExitCode::FAILURE
        }
    }
}

async fn run() -> Result<(), Failure> {
    let connection = zbus::Connection::system().await?;
    let chat = ChatProxy::builder(&connection)
        .cache_properties(zbus::proxy::CacheProperties::No)
        .build()
        .await?;
    let mut signals = chat.inner().receive_all_signals().await?;
    let mut owners = chat.inner().receive_owner_changed().await?;
    let skills = SkillsProxy::new(&connection).await?;
    let mut confirms = skills.inner().receive_signal("ConfirmRequested").await?;
    let agent = AgentProxy::new(&connection).await?;
    register(&agent).await;
    let intents = IntentsProxy::builder(&connection)
        .cache_properties(zbus::proxy::CacheProperties::No)
        .build()
        .await?;
    let mut changes = zbus::fdo::PropertiesProxy::builder(&connection)
        .destination("org.elyos.Ely")?
        .path("/org/elyos/Ely")?
        .build()
        .await?
        .receive_properties_changed()
        .await?;
    print(&json!({ "localOnly": local_only(&chat).await }))?;
    print(&json!({ "intent": intent(&intents, None).await }))?;
    let (sender, mut lines) = tokio::sync::mpsc::unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            match line {
                Ok(line) => {
                    if sender.send(line).is_err() {
                        return;
                    }
                }
                Err(e) => {
                    error!("ely-shell-bridge: reading stdin: {e}");
                    return;
                }
            }
        }
    });
    loop {
        tokio::select! {
            line = lines.recv() => match line {
                Some(line) => command(&chat, &skills, &line).await?,
                None => {
                    info!("ely-shell-bridge: stdin closed");
                    return Ok(());
                }
            },
            Some(message) = signals.next() => signal(&message)?,
            Some(message) = confirms.next() => {
                let (request, skill, kind, permissions, seconds): (String, String, String, Vec<String>, u32) = message.body().deserialize()?;
                info!("ely-shell-bridge: elyd asks to confirm {request}, the {kind} of {skill}, within {seconds} s");
                print(&json!({ "confirmRequested": { "request": request, "skill": skill, "kind": kind, "permissions": permissions, "seconds": seconds } }))?;
            },
            Some(change) = changes.next() => {
                let args = change.args()?;
                if args.interface_name().as_str() == "org.elyos.Ely.Intents" {
                    let current = args.changed_properties().get("Current").map(u64::try_from).transpose()?;
                    print(&json!({ "intent": intent(&intents, current).await }))?;
                }
            },
            Some(owner) = owners.next() => match owner {
                Some(owner) => {
                    info!("ely-shell-bridge: org.elyos.Ely is now {owner}");
                    register(&agent).await;
                    print(&json!({ "localOnly": local_only(&chat).await }))?;
                    print(&json!({ "intent": intent(&intents, None).await }))?;
                }
                None => {
                    warn!("ely-shell-bridge: org.elyos.Ely left the bus");
                    print(&json!({ "lost": true }))?;
                }
            },
        }
    }
}

/// The ID, creation time and title of intent `current`, of elyd's current intent when `None`; null when there is none or elyd cannot say.
async fn intent(intents: &IntentsProxy<'_>, current: Option<u64>) -> Option<Value> {
    let title = async {
        let id = match current {
            Some(id) => id,
            None => intents.current().await?,
        };
        if id == 0 {
            return Ok(None);
        }
        // The current intent is always one being worked on.
        let doing = intents.list(&["doing"]).await?;
        Ok::<_, zbus::Error>(
            doing
                .into_iter()
                .find(|row| row.0 == id)
                .map(|row| json!({ "id": id, "created": row.5, "title": row.1 })),
        )
    };
    let title = title
        .await
        .inspect_err(|e| warn!("ely-shell-bridge: the current intent: {e}"))
        .ok()
        .flatten();
    info!(
        "ely-shell-bridge: the current intent is {}",
        if title.is_some() { "set" } else { "none" }
    );
    title
}

/// elyd's "local only", or null when elyd cannot say.
async fn local_only(chat: &ChatProxy<'_>) -> Option<bool> {
    chat.local_only()
        .await
        .inspect_err(|e| warn!("ely-shell-bridge: LocalOnly: {e}"))
        .ok()
}

/// Registers this connection as the shell elyd asks for confirmations; without it chat still works, so a failure is only logged.
async fn register(agent: &AgentProxy<'_>) {
    match agent.register().await {
        Ok(()) => info!("ely-shell-bridge: registered with elyd"),
        Err(e) => error!("ely-shell-bridge: registering with elyd: {e}"),
    }
}

async fn command(
    chat: &ChatProxy<'_>,
    skills: &SkillsProxy<'_>,
    line: &str,
) -> Result<(), Failure> {
    let command: Command = serde_json::from_str(line).map_err(|e| {
        format!(
            "a command that is none ({:?} at line {} column {})",
            e.classify(),
            e.line(),
            e.column()
        )
    })?;
    match command {
        Command::Start {
            tag,
            session,
            text,
            provider,
            credential,
            retry,
        } => {
            let mut options = HashMap::new();
            if retry {
                options.insert("retry", zvariant::Value::from(true));
            }
            if let Some(provider) = &provider {
                options.insert("provider", zvariant::Value::from(provider.as_str()));
            }
            if let Some(credential) = &credential {
                options.insert("credential", zvariant::Value::from(credential.as_str()));
            }
            match chat.start(&session, &text, options).await {
                Ok(request) => {
                    info!("ely-shell-bridge: start {tag} is request {request}");
                    print(&json!({ "started": { "tag": tag, "request": request } }))
                }
                Err(e) => {
                    warn!("ely-shell-bridge: start {tag}: {e}");
                    print(&json!({ "refused": { "tag": tag, "error": error_name(&e) } }))
                }
            }
        }
        Command::Cancel { request } => match chat.cancel(&request).await {
            Ok(()) => {
                info!("ely-shell-bridge: cancelled {request}");
                Ok(())
            }
            Err(e) => {
                warn!("ely-shell-bridge: cancel {request}: {e}");
                print(&json!({ "cancelRefused": { "request": request, "error": error_name(&e) } }))
            }
        },
        Command::SetLocalOnly { enabled } => match chat.set_local_only(enabled).await {
            Ok(()) => {
                info!("ely-shell-bridge: local only set to {enabled}");
                Ok(())
            }
            Err(e) => {
                warn!("ely-shell-bridge: SetLocalOnly({enabled}): {e}");
                let held = local_only(chat).await;
                print(
                    &json!({ "localOnlyRefused": { "error": error_name(&e), "localOnly": held } }),
                )
            }
        },
        Command::Answer { request, allow } => match skills.answer(&request, allow).await {
            Ok(()) => {
                info!("ely-shell-bridge: answered {request} with {allow}");
                Ok(())
            }
            Err(e) => {
                warn!("ely-shell-bridge: answer {request}: {e}");
                print(&json!({ "answerRefused": { "request": request, "error": error_name(&e) } }))
            }
        },
        Command::Feedback { request, signal } => match chat.feedback(&request, &signal).await {
            Ok(()) => {
                info!("ely-shell-bridge: feedback {signal} on {request}");
                print(&json!({ "feedback": { "request": request, "signal": signal } }))
            }
            Err(e) => {
                warn!("ely-shell-bridge: feedback {signal} on {request}: {e}");
                print(
                    &json!({ "feedbackRefused": { "request": request, "signal": signal, "error": error_name(&e) } }),
                )
            }
        },
    }
}

/// The last part of an `org.elyos.Ely.Error.*` name; `unavailable` for any other failure, such as elyd not being on the bus.
fn error_name(e: &zbus::Error) -> String {
    match e {
        zbus::Error::MethodError(name, _, _) => name
            .as_str()
            .strip_prefix("org.elyos.Ely.Error.")
            .unwrap_or("unavailable")
            .to_owned(),
        _ => "unavailable".to_owned(),
    }
}

fn signal(message: &Message) -> Result<(), Failure> {
    let header = message.header();
    let member = header.member().map(|member| member.as_str()).unwrap_or("");
    let body = message.body();
    let line = match member {
        "Delta" => {
            let (request, text): (String, String) = body.deserialize()?;
            json!({ "delta": { "request": request, "text": text } })
        }
        "Done" => {
            let (request, route, model): (String, String, String) = body.deserialize()?;
            info!("ely-shell-bridge: {request} done via {route}");
            json!({ "done": { "request": request, "route": route, "model": model } })
        }
        "Failed" => {
            let (request, error): (String, String) = body.deserialize()?;
            info!("ely-shell-bridge: {request} failed: {error}");
            json!({ "failed": { "request": request, "error": error } })
        }
        "LocalOnlyChanged" => {
            let enabled: bool = body.deserialize()?;
            info!("ely-shell-bridge: local only is now {enabled}");
            json!({ "localOnly": enabled })
        }
        other => {
            warn!("ely-shell-bridge: an unknown signal {other} from elyd");
            return Ok(());
        }
    };
    print(&line)
}

fn print(line: &Value) -> Result<(), Failure> {
    let mut out = std::io::stdout().lock();
    serde_json::to_writer(&mut out, line)?;
    out.write_all(b"\n")?;
    out.flush()?;
    Ok(())
}
