//! elyd: the ElyOS AI service. It alone writes `/ely` and serves `org.elyos.Ely` on the system bus (docs/elyd.md).

mod answer;
mod boot;
mod boot_entry;
mod bus;
mod chat;
mod chunk;
mod collect;
mod collect_wire;
mod config;
mod confirm;
mod evolution;
mod evolve;
mod evolved_skills;
mod finetune;
mod generations;
mod identity;
mod index;
mod intents;
mod memory;
mod models;
mod nar;
mod patch;
mod permissions;
mod profile;
mod promote;
mod remember;
mod runs;
mod settings;
mod settings_draft;
mod skills;
mod store;
mod stream;
mod terminal;
mod user_skills;

use log::{error, info};
use std::collections::HashMap;
use std::convert::Infallible;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;

const ROOT: &str = "/ely";
const APPS: &str = "/etc/ely/apps.json";
const MODELS: &str = "/etc/ely/models.json";
const PROVIDERS: &str = "/etc/ely/providers.json";
const USAGE: &str = "usage: elyd <owner's user name> [--collect]";

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    // A panic's message can quote what a provider sent; the log gets its place only (D53).
    std::panic::set_hook(Box::new(|info| match info.location() {
        Some(at) => error!("elyd: panicked at {at}"),
        None => error!("elyd: panicked"),
    }));
    let Err(message) = run();
    error!("elyd: {message}");
    ExitCode::FAILURE
}

fn run() -> Result<Infallible, String> {
    let mut args = std::env::args().skip(1);
    let owner_name = args.next().ok_or(USAGE)?;
    // ely.ai.collect.enable (docs/elyd.md section 1).
    let collect = match args.next().as_deref() {
        None => false,
        Some("--collect") => true,
        Some(other) => return Err(format!("{USAGE}, not {other}")),
    };
    let user = nix::unistd::User::from_name(&owner_name)
        .map_err(|e| format!("looking up {owner_name}: {e}"))?
        .ok_or_else(|| format!("no user {owner_name}"))?;
    let owner = user.uid.as_raw();
    let apps: HashMap<String, Vec<String>> =
        serde_json::from_str(&std::fs::read_to_string(APPS).map_err(|e| format!("{APPS}: {e}"))?)
            .map_err(|e| format!("{APPS}: {e}"))?;
    let models: models::Models = serde_json::from_str(
        &std::fs::read_to_string(MODELS).map_err(|e| format!("{MODELS}: {e}"))?,
    )
    .map_err(|e| format!("{MODELS}: {e}"))?;
    let providers: chat::Providers = serde_json::from_str(
        &std::fs::read_to_string(PROVIDERS).map_err(|e| format!("{PROVIDERS}: {e}"))?,
    )
    .map_err(|e| format!("{PROVIDERS}: {e}"))?;
    let root = PathBuf::from(ROOT);
    store::check_layout(&root)?;
    store::register_vec()?;
    let now = bus::now_ms();
    store::open_all(&root, now)?;
    models::setup(&root, &models, now)?;
    let lookups = zbus::blocking::Connection::system()
        .and_then(|bus| zbus::blocking::fdo::DBusProxy::new(&bus))
        .map_err(|e| format!("connecting to the system bus: {e}"))?;
    let elyd = Arc::new(bus::Elyd {
        root,
        owner,
        apps,
        lookups,
        gate: tokio::sync::RwLock::new(()),
        wiped: std::sync::atomic::AtomicI64::new(i64::MIN),
        runs: runs::Runs::default(),
        confirmations: confirm::Confirmations::default(),
        answers: chat::Answers::default(),
        generating: tokio::sync::Mutex::new(()),
    });
    if boot::first_start(Path::new(boot::CHOSEN)).map_err(|e| e.to_string())?
        && let Err(e) = boot::carry_out(&elyd)
    {
        error!("elyd: going back to the generation the boot chose: {e}");
    }
    boot::announce(&elyd.root);
    let chat_model = models.chat.model.sha256.clone();
    let chat = chat::Chat::new(
        Arc::clone(&elyd),
        providers,
        chat_model.clone(),
        models.embedding.model.sha256.clone(),
    )?;
    let memory = memory::Memory(chat.recall());
    let agent = index::Agent {
        recall: chat.recall(),
        collect,
    };
    let evolution = evolution::Evolution {
        elyd: Arc::clone(&elyd),
        turns: chat.turns(),
        evolver: evolve::Evolver {
            elyd: Arc::clone(&elyd),
            recall: chat.recall(),
            models,
        },
    };
    let terminal = terminal::Terminal(Arc::clone(&elyd), chat.drawing());
    let intents = intents::Intents(chat.recall());
    let settings = settings_draft::Settings {
        recall: chat.recall(),
        chat_model,
        owner: owner_name.clone(),
    };
    let skills = skills::Skills(Arc::clone(&elyd));
    if collect {
        collect::serve(Arc::clone(&elyd), user.dir)?;
    }
    let watching = Arc::clone(&elyd);
    let connection = zbus::blocking::connection::Builder::system()
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", bus::Audit(elyd)))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", chat))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", memory))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", intents))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", settings))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", skills))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", agent))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", evolution))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", terminal))
        .and_then(|builder| builder.build())
        .map_err(|e| format!("serving org.elyos.Ely: {e}"))?;
    config::follow(Arc::clone(&watching), &connection)?;
    // Watched before the name is taken, so no ely-agent can register and leave unseen, and read while it is, as answers wait behind a full queue.
    let (come, mut owners) = zbus::block_on(async {
        let bus = zbus::fdo::DBusProxy::new(connection.inner()).await?;
        let mut owners = bus.receive_name_owner_changed().await?;
        let taking = connection.inner().request_name("org.elyos.Ely");
        let (taken, come) = answer::with_signals(taking, &mut owners).await;
        taken.map(|()| (come, owners))
    })
    .map_err(|e: zbus::Error| format!("taking org.elyos.Ely: {e}"))?;
    info!(
        "elyd: serving org.elyos.Ely for {owner_name} (UID {owner}), collection {}",
        if collect { "on" } else { "off" }
    );
    // A run's ely-agent that leaves the bus never sends its RunDone, and a shell that leaves never answers (docs/elyd.md section 3).
    let mut come = come.into_iter();
    while let Some(change) = come
        .next()
        .or_else(|| zbus::block_on(futures::StreamExt::next(&mut owners)))
    {
        let args = change
            .args()
            .map_err(|e| format!("reading NameOwnerChanged: {e}"))?;
        if let (zbus::names::BusName::Unique(name), None) = (args.name(), args.new_owner().as_ref())
        {
            watching.confirmations.left(name.as_str());
            watching.answers.left(name.as_str());
            zbus::block_on(async {
                let _gate = watching.gate.read().await;
                let left = |run: &runs::Run| run.agent.as_str() == name.as_str();
                runs::end(
                    &watching,
                    connection.inner(),
                    left,
                    "ely-agent left the bus",
                    true,
                )
                .await;
            });
        }
    }
    Err("the bus's NameOwnerChanged signals ended".to_owned())
}
