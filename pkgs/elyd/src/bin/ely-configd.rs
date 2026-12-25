//! ely-configd: the system configuration channel (docs/elyd.md section 6). Run as root, it alone changes `/etc/nixos`, builds and switches the system; it serves `org.elyos.Config` on the system bus.
#[path = "../identity.rs"]
mod identity;
#[path = "../proposals.rs"]
mod proposals;
#[path = "../settings.rs"]
mod settings;

use std::collections::HashMap;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use log::{error, info, warn};
use proposals::{
    ENDED, MAIN, OPEN, Open, REPO, applied_proposals, branch, commit, committed_id, discard, end,
    end_applied, git, in_main, new_tree, next_id, open_proposals, run, sweep, tree,
};
use serde_json::Value;
use zbus::interface;
use zbus::message::Header;
use zbus::names::BusName;
use zbus::object_server::SignalEmitter;

const NAME: &str = "org.elyos.Config";
const PATH: &str = "/org/elyos/Config";
/// The host flake's settings, which a proposal's patch changes.
const SETTINGS: &str = "ely-settings.json";
/// The JSON Schema of `SETTINGS`, generated from the `ely.*` options.
const SCHEMA: &str = "/etc/ely/settings-schema.json";
/// The polkit action of `Apply`.
const APPLY: &str = "org.elyos.config.apply";
/// The note on each applied commit of `main` naming the system it built.
const NOTES: &str = "ely-system";
/// The host flake's input for ElyOS, which `Upgrade` updates.
const INPUT: &str = "elyos";
/// The application `Upgrade`'s proposals are from: the timer's service.
const UPGRADER: &str = "ely-upgrade";
const PROFILE: &str = "/nix/var/nix/profiles/system";
const CURRENT: &str = "/run/current-system";

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.elyos.Config.Error")]
enum Error {
    #[zbus(error)]
    ZBus(zbus::Error),
    Denied(String),
    Busy(String),
    Failed(String),
    Invalid(String),
}

/// Held from what opens a proposal, ends it or moves `main` until the signal that tells of it is sent: whoever `Proposals` answers has been sent the signals of all it lists.
static NEWS: Mutex<()> = Mutex::new(());

fn news() -> MutexGuard<'static, ()> {
    NEWS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The turn at the repository and the system, which one call at a time has; given back when dropped.
struct Turn(Arc<AtomicBool>);

impl Drop for Turn {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

struct Config {
    /// The names of the users who may propose changes, by UID: the owner and elyd, as the module names them; none where only the background upgrade is in use.
    proposers: HashMap<u32, String>,
    busy: Arc<AtomicBool>,
}

impl Config {
    fn turn(&self) -> Result<Turn, Error> {
        if self.busy.swap(true, Ordering::SeqCst) {
            return Err(Error::Busy("another change is under way".to_owned()));
        }
        Ok(Turn(Arc::clone(&self.busy)))
    }

    /// The turn to switch to `closure` as proposal `id`, refused unless it may be applied.
    async fn turn_to_apply(&self, id: u64, closure: &str) -> Result<Turn, Error> {
        let turn = self.turn()?;
        let closure = closure.to_owned();
        apart(move || applicable(id, &closure).map(|()| turn)).await
    }

    /// The application ID of a caller of `method` who is elyd or the owner; everyone else and a Skill run, whose manifest grants no such right, is refused.
    async fn proposer(
        &self,
        method: &str,
        header: &Header<'_>,
        connection: &zbus::Connection,
    ) -> Result<String, Error> {
        let refuse = |who: String| {
            warn!("ely-configd: {method} refused to {who}");
            Error::Denied(format!("{who} may not change the configuration"))
        };
        let credentials = zbus::fdo::DBusProxy::new(connection)
            .await?
            .get_connection_credentials(BusName::Unique(sender(header)?.to_owned()))
            .await
            .map_err(|e| Error::Denied(format!("the caller's credentials: {e}")))?;
        let uid = credentials
            .unix_user_id()
            .ok_or_else(|| refuse("a caller without a UID".to_owned()))?;
        match self.proposers.get(&uid).map(String::as_str) {
            Some("elyd") => return Ok("elyd".to_owned()),
            Some(_owner) => {}
            None => return Err(refuse(format!("UID {uid}"))),
        }
        let Some(pid) = credentials.process_id() else {
            warn!("ely-configd: the bus gave no PID for the caller of {method}");
            return Ok(identity::UNKNOWN.to_owned());
        };
        let cgroup = match std::fs::read_to_string(format!("/proc/{pid}/cgroup")) {
            Ok(cgroup) => cgroup,
            Err(e) => {
                warn!("ely-configd: /proc/{pid}/cgroup of the caller of {method}: {e}");
                return Ok(identity::UNKNOWN.to_owned());
            }
        };
        if let Some(run) = identity::run_id(&cgroup) {
            return Err(refuse(format!("Skill run {run}")));
        }
        Ok(identity::app_id(&cgroup).unwrap_or_else(|| identity::UNKNOWN.to_owned()))
    }
}

fn sender<'a>(header: &'a Header<'_>) -> Result<&'a zbus::names::UniqueName<'a>, Error> {
    header
        .sender()
        .ok_or_else(|| Error::Denied("the call came without a sender".to_owned()))
}

/// Runs `work` on a thread of its own, as it waits for programs while the bus must stay served.
async fn apart<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Error> + Send + 'static,
) -> Result<T, Error> {
    let (done, result) = futures::channel::oneshot::channel();
    std::thread::spawn(move || {
        if done.send(work()).is_err() {
            warn!("ely-configd: a caller left before its reply");
        }
    });
    result
        .await
        .map_err(|_| Error::Failed("the call ended without a result".to_owned()))?
}

/// Asks polkit to have the caller confirm switching to `closure` as proposal `id`, with an administrator's password each time.
async fn authorize(
    connection: &zbus::Connection,
    header: &Header<'_>,
    id: u64,
    closure: &str,
) -> Result<(), Error> {
    let subject = (
        "system-bus-name",
        HashMap::from([(
            "name",
            zbus::zvariant::Value::from(sender(header)?.as_str()),
        )]),
    );
    let details = HashMap::from([("id", id.to_string()), ("closure", closure.to_owned())]);
    // polkit's AllowUserInteraction: it may ask for the password.
    let flags = 1u32;
    let reply = connection
        .call_method(
            Some("org.freedesktop.PolicyKit1"),
            "/org/freedesktop/PolicyKit1/Authority",
            Some("org.freedesktop.PolicyKit1.Authority"),
            "CheckAuthorization",
            &(subject, APPLY, details, flags, ""),
        )
        .await
        .map_err(|e| Error::Failed(format!("asking polkit: {e}")))?;
    let (authorized, _challenge, _details) = reply
        .body()
        .deserialize::<(bool, bool, HashMap<String, String>)>()
        .map_err(|e| Error::Failed(format!("polkit's answer: {e}")))?;
    if authorized {
        return Ok(());
    }
    warn!("ely-configd: applying proposal {id} was not authorized");
    Err(Error::Denied(format!(
        "applying proposal {id} was not authorized"
    )))
}

#[interface(name = "org.elyos.Config")]
impl Config {
    /// Commits `ely-settings.json` of `main` with the JSON Patch `patch` applied as a new proposal and returns its ID.
    async fn propose(
        &self,
        patch: String,
        reason: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<u64, Error> {
        let app = self.proposer("Propose", &header, connection).await?;
        let turn = self.turn()?;
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        apart(move || {
            let _news = news();
            let id = propose_settings(&app, &reason, &patch)?;
            drop(turn);
            emit(
                Config::proposed(&emitter, id, &app, &reason, &patch),
                "Proposed",
            );
            Ok(id)
        })
        .await
    }

    /// Starts building proposal `id`; `Built` or `Failed` tells the result.
    async fn build(
        &self,
        id: u64,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        self.proposer("Build", &header, connection).await?;
        let turn = self.turn()?;
        known(id)?;
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        std::thread::spawn(move || {
            match settings_diff(id).and_then(|diff| Ok((diff, build_system(id)?))) {
                Ok((diff, built)) => {
                    drop(turn);
                    emit(
                        Config::built(&emitter, id, &diff, &built.closure_diff, &built.closure),
                        "Built",
                    );
                }
                Err(log) => finish(&emitter, id, turn, Err(log)),
            }
        });
        Ok(())
    }

    /// Starts switching the system to `closure`, which proposal `id` was built as, once an administrator has confirmed it; `Applied` or `Failed` tells the result.
    async fn apply(
        &self,
        id: u64,
        closure: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        self.proposer("Apply", &header, connection).await?;
        // Checked before the password is asked for, and again after it, as other calls have their turn meanwhile.
        drop(self.turn_to_apply(id, &closure).await?);
        authorize(connection, &header, id, &closure).await?;
        let turn = self.turn_to_apply(id, &closure).await?;
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        std::thread::spawn(move || {
            let switched = switch_system(&closure);
            finish(&emitter, id, turn, switched.map(|()| closure));
        });
        Ok(())
    }

    /// Deletes proposal `id`.
    async fn reject(
        &self,
        id: u64,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        self.proposer("Reject", &header, connection).await?;
        let turn = self.turn()?;
        known(id)?;
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        apart(move || {
            let _news = news();
            end(id).map_err(Error::Failed)?;
            sweep();
            drop(turn);
            info!("ely-configd: proposal {id} rejected");
            emit(Config::rejected(&emitter, id), "Rejected");
            Ok(())
        })
        .await
    }

    /// The open proposals and the IDs of the ones in `main`, for callers who may have missed signals.
    #[zbus(out_args("open", "applied"))]
    async fn proposals(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(Vec<Open>, Vec<u64>), Error> {
        self.proposer("Proposals", &header, connection).await?;
        apart(|| {
            let _news = news();
            open_proposals()
                .and_then(|open| Ok((open, applied_proposals()?)))
                .map_err(Error::Failed)
        })
        .await
    }

    /// Updates the ElyOS input in a new proposal and returns its ID, then builds and applies it; 0 when the input has not changed.
    async fn upgrade(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<u64, Error> {
        let uid = zbus::fdo::DBusProxy::new(connection)
            .await?
            .get_connection_unix_user(BusName::Unique(sender(&header)?.to_owned()))
            .await
            .map_err(|e| Error::Denied(format!("the caller's UID: {e}")))?;
        if uid != 0 {
            warn!("ely-configd: Upgrade refused to UID {uid}");
            return Err(Error::Denied(format!("UID {uid} is not root")));
        }
        let turn = self.turn()?;
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        let (proposed, id) = futures::channel::oneshot::channel();
        std::thread::spawn(move || {
            let result = propose_upgrade(&emitter);
            // Without a proposal to go on with, the turn is given back before the reply.
            let next = result
                .as_ref()
                .ok()
                .copied()
                .filter(|id| *id != 0)
                .map(|id| (id, turn));
            if proposed.send(result).is_err() {
                warn!("ely-configd: the Upgrade caller left before its reply");
            }
            if let Some((id, turn)) = next {
                let switched = build_system(id).and_then(|built| {
                    emit(
                        Config::built(&emitter, id, "[]", &built.closure_diff, &built.closure),
                        "Built",
                    );
                    switch_system(&built.closure).map(|()| built.closure)
                });
                finish(&emitter, id, turn, switched);
            }
        });
        id.await
            .map_err(|_| Error::Failed("the upgrade ended without a result".to_owned()))?
            .map_err(Error::Failed)
    }

    #[zbus(signal)]
    async fn proposed(
        emitter: &SignalEmitter<'_>,
        id: u64,
        app: &str,
        reason: &str,
        patch: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn built(
        emitter: &SignalEmitter<'_>,
        id: u64,
        settings_diff: &str,
        closure_diff: &str,
        closure: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn applied(emitter: &SignalEmitter<'_>, id: u64) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn rejected(emitter: &SignalEmitter<'_>, id: u64) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn failed(emitter: &SignalEmitter<'_>, id: u64, log: &str) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn rolled_back(emitter: &SignalEmitter<'_>, id: u64, log: &str) -> zbus::Result<()>;
}

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    match serve() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            error!("ely-configd: {e}");
            ExitCode::FAILURE
        }
    }
}

fn serve() -> Result<(), String> {
    let proposers = std::env::args()
        .skip(1)
        .map(|name| {
            nix::unistd::User::from_name(&name)
                .map_err(|e| format!("looking up {name}: {e}"))?
                .map(|user| (user.uid.as_raw(), name.clone()))
                .ok_or_else(|| format!("no user {name}"))
        })
        .collect::<Result<_, String>>()?;
    let config = Config {
        proposers,
        busy: Arc::new(AtomicBool::new(false)),
    };
    for directory in [OPEN, ENDED] {
        std::fs::create_dir_all(directory).map_err(|e| format!("{directory}: {e}"))?;
    }
    let connection = zbus::blocking::connection::Builder::system()
        .and_then(|builder| builder.serve_at(PATH, config))
        .and_then(zbus::blocking::connection::Builder::build)
        .map_err(|e| format!("the system bus: {e}"))?;
    let emitter = SignalEmitter::new(connection.inner(), PATH)
        .map_err(|e| format!("the signals: {e}"))?
        .into_owned();
    // Before the name is taken, so no proposal starts from a main that is still to go back; applied proposals end first, as they would be open again once main has gone back.
    end_applied();
    let rolled_back = follow_running_system()?;
    sweep();
    let told = news();
    connection
        .request_name(NAME)
        .map_err(|e| format!("taking {NAME}: {e}"))?;
    info!("ely-configd: serving {NAME}");
    for (id, log) in rolled_back {
        emit(Config::rolled_back(&emitter, id, &log), "RolledBack");
    }
    drop(told);
    loop {
        std::thread::park();
    }
}

fn emit(signal: impl std::future::Future<Output = zbus::Result<()>>, name: &str) {
    if let Err(e) = zbus::block_on(signal) {
        error!("ely-configd: emitting {name}: {e}");
    }
}

/// Refuses an ID no open proposal has: an open one has its worktree in `OPEN` and is not in `main`.
fn known(id: u64) -> Result<(), Error> {
    let tree = tree(id);
    let there = tree
        .try_exists()
        .map_err(|e| Error::Failed(format!("{}: {e}", tree.display())))?;
    if there && !in_main(id).map_err(Error::Failed)? {
        Ok(())
    } else {
        Err(Error::Invalid(format!("no proposal {id}")))
    }
}

/// `ely-settings.json` as `commit` has it.
fn settings_of(commit: &str) -> Result<Value, String> {
    let text = run(
        "reading the settings",
        git(Path::new(REPO)).args(["show", &format!("{commit}:{SETTINGS}")]),
    )?;
    serde_json::from_str(&text).map_err(|e| format!("{SETTINGS} of {commit}: {e}"))
}

/// A new proposal of `app` changing the settings of `main` by `patch`, committed.
fn propose_settings(app: &str, reason: &str, patch: &str) -> Result<u64, Error> {
    let schema = std::fs::read_to_string(SCHEMA)
        .map_err(|e| e.to_string())
        .and_then(|text| serde_json::from_str::<Value>(&text).map_err(|e| e.to_string()))
        .and_then(|schema| jsonschema::validator_for(&schema).map_err(|e| e.to_string()))
        .map_err(|e| Error::Failed(format!("{SCHEMA}: {e}")))?;
    let before = settings_of(MAIN).map_err(Error::Failed)?;
    let after = settings::patched(&before, patch, &schema).map_err(|e| {
        info!("ely-configd: a proposal of {app} refused: {e}");
        Error::Invalid(e)
    })?;
    let id = next_id().map_err(Error::Failed)?;
    let tree = new_tree(id).map_err(Error::Failed)?;
    let file = tree.join(SETTINGS);
    let committed = std::fs::write(&file, format!("{after:#}\n"))
        .map_err(|e| format!("{}: {e}", file.display()))
        .and_then(|()| commit(&tree, id, app, reason, patch));
    if let Err(e) = committed {
        error!("ely-configd: proposal {id}: {e}");
        discard(id);
        return Err(Error::Failed(e));
    }
    info!("ely-configd: proposal {id} of {app} changes {SETTINGS}");
    Ok(id)
}

/// What proposal `id` changes in the settings, as a JSON Patch.
fn settings_diff(id: u64) -> Result<String, String> {
    let branch = branch(id);
    let before = settings_of(&format!("{branch}^"))?;
    let after = settings_of(&branch)?;
    serde_json::to_string(&json_patch::diff(&before, &after))
        .map_err(|e| format!("the settings' difference: {e}"))
}

/// A new proposal updating the ElyOS input of `main`, committed and announced; 0 when the input has not changed.
fn propose_upgrade(emitter: &SignalEmitter<'static>) -> Result<u64, String> {
    let id = next_id()?;
    let tree = {
        let _news = news();
        new_tree(id)?
    };
    let changed = run(
        "updating the input",
        Command::new("nix")
            .args(["flake", "update", INPUT, "--flake"])
            .arg(&tree),
    )
    .and_then(|_| {
        run(
            "comparing the lock",
            git(&tree).args(["status", "--porcelain"]),
        )
    })
    .map(|status| !status.is_empty());
    let _news = news();
    match changed.and_then(|changed| {
        if changed {
            commit(&tree, id, UPGRADER, "", "[]")?;
        }
        Ok(changed)
    }) {
        Ok(true) => {
            info!("ely-configd: proposal {id} upgrades {INPUT}");
            emit(
                Config::proposed(emitter, id, UPGRADER, "", "[]"),
                "Proposed",
            );
            Ok(id)
        }
        Ok(false) => {
            info!("ely-configd: {INPUT} is up to date");
            discard(id);
            Ok(0)
        }
        Err(e) => {
            error!("ely-configd: proposal {id}: {e}");
            discard(id);
            Err(e)
        }
    }
}

fn canonical(path: &str) -> Result<String, String> {
    std::fs::canonicalize(path)
        .map_err(|e| format!("{path}: {e}"))?
        .into_os_string()
        .into_string()
        .map_err(|path| format!("{path:?} is no UTF-8 path"))
}

/// The system a proposal was built as and how it differs from the running one.
struct Built {
    closure_diff: String,
    closure: String,
}

/// Builds the system of proposal `id`, which its worktree's `result` then keeps; a failure names the systems and the step.
fn build_system(id: u64) -> Result<Built, String> {
    let tree = tree(id);
    let previous = canonical(CURRENT)?;
    let host = nix::unistd::gethostname()
        .map_err(|e| format!("the host name: {e}"))?
        .into_string()
        .map_err(|name| format!("the host name {name:?} is no UTF-8"))?;
    let closure = run(
        "building",
        Command::new("nix")
            .arg("build")
            .arg(format!(
                "{}#nixosConfigurations.\"{host}\".config.system.build.toplevel",
                tree.display()
            ))
            .arg("--print-out-paths")
            .arg("--out-link")
            .arg(tree.join("result")),
    )
    .and_then(|out| canonical(out.trim()))
    .map_err(|e| format!("{e}; running {previous}"))?;
    let closure_diff = run(
        "comparing the closures",
        Command::new("nix").args(["store", "diff-closures", &previous, &closure]),
    )
    .map_err(|e| format!("{e}; running {previous}, built {closure}"))?;
    info!("ely-configd: proposal {id} built {closure}");
    Ok(Built {
        closure_diff,
        closure,
    })
}

/// Refuses to apply proposal `id` unless it was built as `closure` and starts from what `main` is now.
fn applicable(id: u64, closure: &str) -> Result<(), Error> {
    known(id)?;
    let commit = |name: &str| {
        run(
            "reading a commit",
            git(Path::new(REPO)).args(["rev-parse", "--verify", name]),
        )
        .map_err(Error::Failed)
    };
    if commit(&format!("{}^", branch(id)))? != commit(MAIN)? {
        return Err(Error::Invalid(format!(
            "main has changed since proposal {id}, which must be proposed again"
        )));
    }
    let result = tree(id).join("result");
    match std::fs::canonicalize(&result) {
        // As text: a `Path` also equals one with further slashes, which the note must not get.
        Ok(built) if built.to_str() == Some(closure) => Ok(()),
        Ok(built) => Err(Error::Invalid(format!(
            "proposal {id} was built as {}, not {closure}",
            built.display()
        ))),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            Err(Error::Invalid(format!("proposal {id} has not been built")))
        }
        Err(e) => Err(Error::Failed(format!("{}: {e}", result.display()))),
    }
}

/// Switches the system to `closure`; a failure names the systems and the step.
fn switch_system(closure: &str) -> Result<(), String> {
    let previous = canonical(CURRENT)?;
    switch(&previous, closure).map_err(|e| format!("{e}; running {previous}, built {closure}"))
}

/// Moves `main` to proposal `id`, as which the system now runs `closure`.
fn move_main(id: u64, closure: &str) -> Result<(), String> {
    let repo = Path::new(REPO);
    run(
        "moving main",
        git(repo).args(["merge", "--ff-only", &branch(id)]),
    )
    .and_then(|_| {
        run(
            "noting the system",
            git(repo).args(["notes", "--ref", NOTES, "add", "-m", closure, MAIN]),
        )
    })
    .map(|_| ())
    .map_err(|e| format!("{e}; the system runs {closure}"))
}

/// Moves `main` to proposal `id` once the system is `switched` to its closure, ends it, gives the turn back and announces `Applied` or `Failed`.
fn finish(emitter: &SignalEmitter<'static>, id: u64, turn: Turn, switched: Result<String, String>) {
    let _news = news();
    let result = switched.and_then(|closure| move_main(id, &closure));
    let ended = end(id);
    sweep();
    drop(turn);
    match result {
        Ok(()) => {
            if let Err(e) = ended {
                error!("ely-configd: proposal {id}: {e}");
            }
            info!("ely-configd: proposal {id} applied");
            emit(Config::applied(emitter, id), "Applied");
        }
        Err(log) => {
            let log = ended.err().map_or(log.clone(), |e| format!("{log}; {e}"));
            error!("ely-configd: proposal {id}: {log}");
            emit(Config::failed(emitter, id, &log), "Failed");
        }
    }
}

/// Activates `closure`, then makes it the boot default; a failed step puts `previous` back.
fn switch(previous: &str, closure: &str) -> Result<(), String> {
    let activate = |system: &str, mode: &str| {
        run(
            &format!("{mode} {system}"),
            Command::new(format!("{system}/bin/switch-to-configuration")).arg(mode),
        )
    };
    let restore = |failed: String, profile_set: bool| {
        let mut log = failed;
        if profile_set
            && let Err(e) = run(
                "restoring the profile",
                Command::new("nix-env").args(["-p", PROFILE, "--rollback"]),
            )
        {
            log = format!("{log}; {e}");
        }
        for mode in ["boot", "test"].iter().skip(usize::from(!profile_set)) {
            if let Err(e) = activate(previous, mode) {
                log = format!("{log}; {e}");
            }
        }
        log
    };
    activate(closure, "test").map_err(|e| restore(e, false))?;
    run(
        "setting the profile",
        Command::new("nix-env").args(["-p", PROFILE, "--set", closure]),
    )
    .map_err(|e| restore(e, false))?;
    activate(closure, "boot").map_err(|e| restore(e, true))?;
    Ok(())
}

/// When the running system is not the one noted on `main` (a new generation failed to boot, TASKS.md T68), moves `main` back to the newest commit noted with it; returns the proposals so gone back on.
fn follow_running_system() -> Result<Vec<(u64, String)>, String> {
    let repo = Path::new(REPO);
    let running = canonical(CURRENT)?;
    let note = |commit: &str| {
        git(repo)
            .args(["notes", "--ref", NOTES, "show", commit])
            .output()
            .map_err(|e| format!("reading the note of {commit}: {e}"))
            .and_then(|output| match output.status.code() {
                Some(0) => Ok(Some(
                    String::from_utf8_lossy(&output.stdout).trim().to_owned(),
                )),
                // git's status when the commit has no note.
                Some(1) => Ok(None),
                _ => Err(format!(
                    "reading the note of {commit}: {}: {}",
                    output.status,
                    String::from_utf8_lossy(&output.stderr).trim()
                )),
            })
    };
    let Some(noted) = note(MAIN)? else {
        info!("ely-configd: main has no system noted; it stays");
        return Ok(Vec::new());
    };
    if noted == running {
        return Ok(Vec::new());
    }
    let commits = run(
        "listing main",
        git(repo).args(["rev-list", "--first-parent", MAIN]),
    )?;
    let mut gone = Vec::new();
    for commit in commits.lines() {
        if note(commit)?.as_deref() == Some(running.as_str()) {
            let log = format!("running {running}, main noted {noted}, main back to {commit}");
            run(
                "moving main back",
                git(repo).args(["reset", "--hard", commit]),
            )?;
            info!("ely-configd: {log}");
            return Ok(gone.into_iter().map(|id| (id, log.clone())).collect());
        }
        let subject = run(
            "reading a commit",
            git(repo).args(["log", "-1", "--format=%s", commit]),
        )?;
        gone.extend(committed_id(&subject));
    }
    error!(
        "ely-configd: running {running}, which no commit of main is noted with; main stays at {noted}"
    );
    Ok(Vec::new())
}
