//! ely-configd: the system configuration channel (docs/elyd.md section 6). Run as root, it alone changes `/etc/nixos`, builds and switches the system; it serves `org.elyos.Config` on the system bus.
#[path = "../identity.rs"]
mod identity;
#[path = "../settings.rs"]
mod settings;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use log::{error, info, warn};
use serde_json::Value;
use zbus::interface;
use zbus::message::Header;
use zbus::names::BusName;
use zbus::object_server::SignalEmitter;

const NAME: &str = "org.elyos.Config";
const PATH: &str = "/org/elyos/Config";
const REPO: &str = "/etc/nixos";
/// The host flake's settings, which a proposal's patch changes.
const SETTINGS: &str = "ely-settings.json";
/// The JSON Schema of `SETTINGS`, generated from the `ely.*` options.
const SCHEMA: &str = "/etc/ely/settings-schema.json";
/// The polkit action of `Apply`.
const APPLY: &str = "org.elyos.config.apply";
const STATE: &str = "/var/lib/ely-configd";
/// The worktrees of the open proposals, by ID.
const OPEN: &str = "/var/lib/ely-configd/proposals";
/// Where a proposal's worktree is moved to end the proposal, until it is deleted.
const ENDED: &str = "/var/lib/ely-configd/ended";
const MAIN: &str = "main";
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
            let result = apply_system(id, &closure);
            finish(&emitter, id, turn, result);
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
            end(id).map_err(Error::Failed)?;
            sweep();
            drop(turn);
            info!("ely-configd: proposal {id} rejected");
            emit(Config::rejected(&emitter, id), "Rejected");
            Ok(())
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
                let result = build_system(id).and_then(|built| {
                    emit(
                        Config::built(&emitter, id, "[]", &built.closure_diff, &built.closure),
                        "Built",
                    );
                    apply_system(id, &built.closure)
                });
                finish(&emitter, id, turn, result);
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
    connection
        .request_name(NAME)
        .map_err(|e| format!("taking {NAME}: {e}"))?;
    info!("ely-configd: serving {NAME}");
    for (id, log) in rolled_back {
        emit(Config::rolled_back(&emitter, id, &log), "RolledBack");
    }
    loop {
        std::thread::park();
    }
}

fn emit(signal: impl std::future::Future<Output = zbus::Result<()>>, name: &str) {
    if let Err(e) = zbus::block_on(signal) {
        error!("ely-configd: emitting {name}: {e}");
    }
}

/// Runs `command` for `step`, returning its standard output; a failure names the step, the status and the standard error.
fn run(step: &str, command: &mut Command) -> Result<String, String> {
    let output = command
        .output()
        .map_err(|e| format!("{step}: {command:?}: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "{step}: {command:?}: {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    String::from_utf8(output.stdout).map_err(|e| format!("{step}: {command:?}: {e}"))
}

fn git(repo: &Path) -> Command {
    let mut command = Command::new("git");
    command
        .args([
            "-c",
            "user.name=ely-configd",
            "-c",
            "user.email=ely-configd@localhost",
            "-C",
        ])
        .arg(repo);
    command
}

fn tree(id: u64) -> PathBuf {
    Path::new(OPEN).join(id.to_string())
}

fn branch(id: u64) -> String {
    format!("proposal/{id}")
}

/// The next proposal ID, counted in `last-id` from 1.
fn next_id() -> Result<u64, String> {
    let path = Path::new(STATE).join("last-id");
    let last = match std::fs::read_to_string(&path) {
        Ok(text) => text
            .trim()
            .parse::<u64>()
            .map_err(|e| format!("{}: {e}", path.display()))?,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => 0,
        Err(e) => return Err(format!("{}: {e}", path.display())),
    };
    let id = last + 1;
    let temporary = path.with_extension("tmp");
    std::fs::write(&temporary, id.to_string())
        .and_then(|()| std::fs::rename(&temporary, &path))
        .map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(id)
}

/// Whether `main` has the newest commit of proposal `id`: it was applied, or nothing was ever committed to it.
fn in_main(id: u64) -> Result<bool, String> {
    let output = git(Path::new(REPO))
        .args(["merge-base", "--is-ancestor", &branch(id), MAIN])
        .output()
        .map_err(|e| format!("comparing proposal {id} with main: {e}"))?;
    match output.status.code() {
        Some(0) => Ok(true),
        Some(1) => Ok(false),
        _ => Err(format!(
            "comparing proposal {id} with main: {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        )),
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

/// Ends proposal `id` in one step, by moving its worktree out of `OPEN`; `sweep` deletes what is left of it.
fn end(id: u64) -> Result<(), String> {
    std::fs::rename(tree(id), Path::new(ENDED).join(id.to_string()))
        .map_err(|e| format!("ending the proposal: {}: {e}", tree(id).display()))
}

/// `end` where nothing waits for the proposal: a failure is logged.
fn discard(id: u64) {
    if let Err(e) = end(id) {
        error!("ely-configd: proposal {id}: {e}");
    }
    sweep();
}

/// Ends the proposals of `OPEN` that are in `main`, which a stop between applying and ending leaves.
fn end_applied() {
    let entries = match std::fs::read_dir(OPEN) {
        Ok(entries) => entries,
        Err(e) => return error!("ely-configd: {OPEN}: {e}"),
    };
    for entry in entries {
        let ended = entry.map_err(|e| e.to_string()).and_then(|entry| {
            let name = entry.file_name();
            let id = name
                .to_str()
                .and_then(|name| name.parse::<u64>().ok())
                .ok_or_else(|| format!("{name:?} is no proposal ID"))?;
            if in_main(id)? { end(id) } else { Ok(()) }
        });
        if let Err(e) = ended {
            error!("ely-configd: {OPEN}: {e}");
        }
    }
}

/// Deletes what is left of ended proposals: their directories, git's records of their worktrees and their branches. A failure is logged and left to the next sweep, as the proposals' results stand.
fn sweep() {
    let repo = Path::new(REPO);
    let check = |swept: Result<(), String>| {
        if let Err(e) = swept {
            error!("ely-configd: clearing ended proposals: {e}");
        }
    };
    match std::fs::read_dir(ENDED) {
        Ok(entries) => {
            for entry in entries {
                check(
                    entry
                        .and_then(|entry| std::fs::remove_dir_all(entry.path()))
                        .map_err(|e| format!("{ENDED}: {e}")),
                );
            }
        }
        Err(e) => check(Err(format!("{ENDED}: {e}"))),
    }
    check(
        run(
            "forgetting the worktrees",
            git(repo).args(["worktree", "prune"]),
        )
        .map(drop),
    );
    let branches = run(
        "listing the branches",
        git(repo).args([
            "for-each-ref",
            "--format=%(refname:lstrip=3)",
            "refs/heads/proposal",
        ]),
    )
    .unwrap_or_else(|e| {
        check(Err(e));
        String::new()
    });
    for id in branches.lines().filter_map(|id| id.parse::<u64>().ok()) {
        check(
            tree(id)
                .try_exists()
                .map_err(|e| format!("{}: {e}", tree(id).display()))
                .and_then(|open| {
                    if open {
                        return Ok(());
                    }
                    run(
                        "deleting the branch",
                        git(repo).args(["branch", "-D", &branch(id)]),
                    )
                    .map(drop)
                }),
        );
    }
}

/// The worktree of a new proposal `id`, on its branch from `main`.
fn new_tree(id: u64) -> Result<PathBuf, String> {
    let tree = tree(id);
    run(
        "creating the worktree",
        git(Path::new(REPO))
            .args(["worktree", "add", "-b", &branch(id)])
            .arg(&tree)
            .arg(MAIN),
    )?;
    Ok(tree)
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
        .and_then(|()| {
            run(
                "committing the settings",
                git(&tree).args(["commit", "-a", "-m", &format!("proposal {id}\n\n{reason}")]),
            )
        });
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
    let tree = new_tree(id)?;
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
    .and_then(|status| {
        if status.is_empty() {
            return Ok(false);
        }
        run(
            "committing the lock",
            git(&tree).args(["commit", "-a", "-m", &format!("proposal {id}\n\nupgrade")]),
        )
        .map(|_| true)
    });
    match changed {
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

/// Switches the system to `closure`, which proposal `id` was built as, then moves `main` to the proposal; a failure names the systems and the step.
fn apply_system(id: u64, closure: &str) -> Result<(), String> {
    let previous = canonical(CURRENT)?;
    switch(&previous, closure).map_err(|e| format!("{e}; running {previous}, built {closure}"))?;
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

/// Ends proposal `id`, gives the turn back and announces `Applied` or `Failed`.
fn finish(emitter: &SignalEmitter<'static>, id: u64, turn: Turn, result: Result<(), String>) {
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
        if let Some(id) = subject
            .trim()
            .strip_prefix("proposal ")
            .and_then(|id| id.parse::<u64>().ok())
        {
            gone.push(id);
        }
    }
    error!(
        "ely-configd: running {running}, which no commit of main is noted with; main stays at {noted}"
    );
    Ok(Vec::new())
}
