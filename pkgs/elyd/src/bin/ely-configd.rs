//! ely-configd: the system configuration channel (docs/elyd.md section 6). Run as root, it alone changes `/etc/nixos`, builds and switches the system; it serves `org.elyos.Config` on the system bus.
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use log::{error, info, warn};
use zbus::interface;
use zbus::message::Header;
use zbus::names::BusName;
use zbus::object_server::SignalEmitter;

const NAME: &str = "org.elyos.Config";
const PATH: &str = "/org/elyos/Config";
const REPO: &str = "/etc/nixos";
const STATE: &str = "/var/lib/ely-configd";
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
}

struct Config {
    /// Held from an `Upgrade` call until its proposal is applied or has failed.
    busy: Arc<AtomicBool>,
}

#[interface(name = "org.elyos.Config")]
impl Config {
    /// Updates the ElyOS input in a new proposal and returns its ID, then builds and applies it; 0 when the input has not changed.
    async fn upgrade(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<u64, Error> {
        let sender = header
            .sender()
            .ok_or_else(|| Error::Denied("the call came without a sender".to_owned()))?;
        let uid = zbus::fdo::DBusProxy::new(connection)
            .await?
            .get_connection_unix_user(BusName::Unique(sender.to_owned()))
            .await
            .map_err(|e| Error::Denied(format!("the caller's UID: {e}")))?;
        if uid != 0 {
            warn!("ely-configd: Upgrade refused to UID {uid}");
            return Err(Error::Denied(format!("UID {uid} is not root")));
        }
        if self.busy.swap(true, Ordering::SeqCst) {
            return Err(Error::Busy("an upgrade is under way".to_owned()));
        }
        let emitter = SignalEmitter::new(connection, PATH)?.into_owned();
        let busy = Arc::clone(&self.busy);
        let (proposed, id) = futures::channel::oneshot::channel();
        std::thread::spawn(move || {
            let result = propose_upgrade(&emitter);
            let next = result.as_ref().ok().copied();
            if proposed.send(result).is_err() {
                warn!("ely-configd: the Upgrade caller left before its reply");
            }
            if let Some(id) = next.filter(|id| *id != 0) {
                build_and_apply(&emitter, id);
            }
            busy.store(false, Ordering::SeqCst);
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
    let connection = zbus::blocking::connection::Builder::system()
        .and_then(|builder| {
            builder.serve_at(
                PATH,
                Config {
                    busy: Arc::new(AtomicBool::new(false)),
                },
            )
        })
        .and_then(zbus::blocking::connection::Builder::build)
        .map_err(|e| format!("the system bus: {e}"))?;
    let emitter = SignalEmitter::new(connection.inner(), PATH)
        .map_err(|e| format!("the signals: {e}"))?
        .into_owned();
    // Before the name is taken, so no proposal starts from a main that is still to go back.
    let rolled_back = follow_running_system()?;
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
    Path::new(STATE).join("proposals").join(id.to_string())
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

/// Deletes the proposal's worktree and branch; a failure is logged, as the proposal's result stands.
fn remove(id: u64) {
    let repo = Path::new(REPO);
    for (step, command) in [
        (
            "removing the worktree",
            git(repo)
                .args(["worktree", "remove", "--force"])
                .arg(tree(id)),
        ),
        (
            "deleting the branch",
            git(repo).args(["branch", "-D", &branch(id)]),
        ),
    ] {
        if let Err(e) = run(step, command) {
            error!("ely-configd: proposal {id}: {e}");
        }
    }
}

/// A new proposal updating the ElyOS input of `main`, committed and announced; 0 when the input has not changed.
fn propose_upgrade(emitter: &SignalEmitter<'static>) -> Result<u64, String> {
    let id = next_id()?;
    let tree = tree(id);
    run(
        "creating the worktree",
        git(Path::new(REPO))
            .args(["worktree", "add", "-b", &branch(id)])
            .arg(&tree)
            .arg(MAIN),
    )?;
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
            remove(id);
            Ok(0)
        }
        Err(e) => {
            error!("ely-configd: proposal {id}: {e}");
            remove(id);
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

/// Builds proposal `id` and switches the system to it, then moves `main` to it; announces `Built` and `Applied`, or `Failed` with the systems and the step.
fn build_and_apply(emitter: &SignalEmitter<'static>, id: u64) {
    let tree = tree(id);
    let result = canonical(CURRENT).and_then(|previous| {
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
        emit(
            Config::built(emitter, id, "[]", &closure_diff, &closure),
            "Built",
        );
        switch(&previous, &closure)
            .map_err(|e| format!("{e}; running {previous}, built {closure}"))?;
        let repo = Path::new(REPO);
        run(
            "moving main",
            git(repo).args(["merge", "--ff-only", &branch(id)]),
        )
        .and_then(|_| {
            run(
                "noting the system",
                git(repo).args(["notes", "--ref", NOTES, "add", "-m", &closure, MAIN]),
            )
        })
        .map_err(|e| format!("{e}; the system runs {closure}"))
    });
    remove(id);
    match result {
        Ok(_) => {
            info!("ely-configd: proposal {id} applied");
            emit(Config::applied(emitter, id), "Applied");
        }
        Err(log) => {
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
