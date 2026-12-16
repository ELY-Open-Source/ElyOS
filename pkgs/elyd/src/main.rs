//! elyd: the ElyOS AI service. It alone writes `/ely` and serves `org.elyos.Ely` on the system bus (docs/elyd.md).

mod bus;
mod identity;
mod models;
mod store;

use log::{error, info};
use std::collections::HashMap;
use std::convert::Infallible;
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Arc;

const ROOT: &str = "/ely";
const APPS: &str = "/etc/ely/apps.json";
const MODELS: &str = "/etc/ely/models.json";

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let Err(message) = run();
    error!("elyd: {message}");
    ExitCode::FAILURE
}

fn run() -> Result<Infallible, String> {
    let owner_name = std::env::args()
        .nth(1)
        .ok_or("usage: elyd <owner's user name>")?;
    let owner = nix::unistd::User::from_name(&owner_name)
        .map_err(|e| format!("looking up {owner_name}: {e}"))?
        .ok_or_else(|| format!("no user {owner_name}"))?
        .uid
        .as_raw();
    let apps: HashMap<String, Vec<String>> =
        serde_json::from_str(&std::fs::read_to_string(APPS).map_err(|e| format!("{APPS}: {e}"))?)
            .map_err(|e| format!("{APPS}: {e}"))?;
    let models: models::Models = serde_json::from_str(
        &std::fs::read_to_string(MODELS).map_err(|e| format!("{MODELS}: {e}"))?,
    )
    .map_err(|e| format!("{MODELS}: {e}"))?;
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
    });
    let _connection = zbus::blocking::connection::Builder::system()
        .and_then(|builder| builder.name("org.elyos.Ely"))
        .and_then(|builder| builder.serve_at("/org/elyos/Ely", bus::Audit(elyd)))
        .and_then(|builder| builder.build())
        .map_err(|e| format!("serving org.elyos.Ely: {e}"))?;
    info!("elyd: serving org.elyos.Ely for {owner_name} (UID {owner})");
    loop {
        std::thread::park();
    }
}
