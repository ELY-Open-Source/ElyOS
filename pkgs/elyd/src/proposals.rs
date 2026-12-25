//! The proposals of the system configuration channel (docs/elyd.md section 6), as git and the file system hold them: a branch and a worktree each, and `main` for the ones applied.
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

use log::error;
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const REPO: &str = "/etc/nixos";
const STATE: &str = "/var/lib/ely-configd";
/// The worktrees of the open proposals, by ID.
pub const OPEN: &str = "/var/lib/ely-configd/proposals";
/// Where a proposal's worktree is moved to end the proposal, until it is deleted.
pub const ENDED: &str = "/var/lib/ely-configd/ended";
pub const MAIN: &str = "main";

/// An open proposal as `Proposals` lists it: its ID, the application, reason and patch of its `Propose`, and when that was, in milliseconds since 1970.
pub type Open = (u64, String, String, String, i64);

/// The last line of a proposal's commit message, as JSON.
#[derive(Serialize, Deserialize)]
struct Origin {
    app: String,
    patch: Value,
}

/// Runs `command` for `step`, returning its standard output; a failure names the step, the status and the standard error.
pub fn run(step: &str, command: &mut Command) -> Result<String, String> {
    let output = command.output();
    finished(step, command, output)
}

/// As `run`, with `input` on the standard input: it is neither among the arguments every user can list nor in a failure's text.
fn feed(step: &str, command: &mut Command, input: &str) -> Result<String, String> {
    let mut written = Ok(());
    let output = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .and_then(|mut child| {
            if let Some(mut stdin) = child.stdin.take() {
                written = stdin.write_all(input.as_bytes());
            }
            child.wait_with_output()
        });
    let output = finished(step, command, output)?;
    written.map_err(|e| format!("{step}: {command:?}: its input: {e}"))?;
    Ok(output)
}

/// The standard output of `command`, which ran for `step` and ended with `output`.
fn finished(
    step: &str,
    command: &Command,
    output: std::io::Result<Output>,
) -> Result<String, String> {
    let output = output.map_err(|e| format!("{step}: {command:?}: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "{step}: {command:?}: {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    String::from_utf8(output.stdout).map_err(|e| format!("{step}: {command:?}: {e}"))
}

pub fn git(repo: &Path) -> Command {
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

pub fn tree(id: u64) -> PathBuf {
    Path::new(OPEN).join(id.to_string())
}

pub fn branch(id: u64) -> String {
    format!("proposal/{id}")
}

/// The next proposal ID, counted in `last-id` from 1.
pub fn next_id() -> Result<u64, String> {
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
pub fn in_main(id: u64) -> Result<bool, String> {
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

/// Ends proposal `id` in one step, by moving its worktree out of `OPEN`; `sweep` deletes what is left of it.
pub fn end(id: u64) -> Result<(), String> {
    std::fs::rename(tree(id), Path::new(ENDED).join(id.to_string()))
        .map_err(|e| format!("ending the proposal: {}: {e}", tree(id).display()))
}

/// `end` where nothing waits for the proposal: a failure is logged.
pub fn discard(id: u64) {
    if let Err(e) = end(id) {
        error!("ely-configd: proposal {id}: {e}");
    }
    sweep();
}

/// The ID of the proposal whose worktree `entry` of `OPEN` is.
fn proposal_id(entry: &std::fs::DirEntry) -> Result<u64, String> {
    let name = entry.file_name();
    name.to_str()
        .and_then(|name| name.parse().ok())
        .ok_or_else(|| format!("{name:?} is no proposal ID"))
}

/// The ID in the first line `subject` of a proposal's commit; none for another commit of `main`.
pub fn committed_id(subject: &str) -> Option<u64> {
    subject.trim().strip_prefix("proposal ")?.parse().ok()
}

/// The open proposals, which have their worktree in `OPEN` and are not in `main`, read back from their commits (`commit`), by ID.
pub fn open_proposals() -> Result<Vec<Open>, String> {
    let mut open = Vec::new();
    for entry in std::fs::read_dir(OPEN).map_err(|e| format!("{OPEN}: {e}"))? {
        let id = proposal_id(&entry.map_err(|e| format!("{OPEN}: {e}"))?)?;
        if in_main(id)? {
            continue;
        }
        let text = run(
            "reading the proposal",
            git(Path::new(REPO)).args(["log", "-1", "--format=%at%n%B", &branch(id)]),
        )?;
        let unread = || format!("proposal {id}: its commit is not as ely-configd writes it");
        let (seconds, message) = text.split_once('\n').ok_or_else(unread)?;
        let (reason, origin) = message
            .trim_end()
            .strip_prefix(&format!("proposal {id}\n\n"))
            .and_then(|rest| rest.rsplit_once("\n\n"))
            .ok_or_else(unread)?;
        let seconds: i64 = seconds.parse().map_err(|_| unread())?;
        let Origin { app, patch } =
            serde_json::from_str(origin).map_err(|e| format!("{}: {e}", unread()))?;
        open.push((
            id,
            app,
            reason.to_owned(),
            patch.to_string(),
            seconds * 1000,
        ));
    }
    open.sort_unstable();
    Ok(open)
}

/// The proposals `main` has, the newest first.
pub fn applied_proposals() -> Result<Vec<u64>, String> {
    let subjects = run(
        "listing main",
        git(Path::new(REPO)).args(["log", "--first-parent", "--format=%s", MAIN]),
    )?;
    Ok(subjects.lines().filter_map(committed_id).collect())
}

/// Ends the proposals of `OPEN` that are in `main`, which a stop between applying and ending leaves.
pub fn end_applied() {
    let entries = match std::fs::read_dir(OPEN) {
        Ok(entries) => entries,
        Err(e) => return error!("ely-configd: {OPEN}: {e}"),
    };
    for entry in entries {
        let ended = entry
            .map_err(|e| e.to_string())
            .and_then(|entry| proposal_id(&entry))
            .and_then(|id| if in_main(id)? { end(id) } else { Ok(()) });
        if let Err(e) = ended {
            error!("ely-configd: {OPEN}: {e}");
        }
    }
}

/// Deletes what is left of ended proposals: their directories, git's records of their worktrees and their branches. A failure is logged and left to the next sweep, as the proposals' results stand.
pub fn sweep() {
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
pub fn new_tree(id: u64) -> Result<PathBuf, String> {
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

/// Commits the changes in `tree` as proposal `id`: its number, `reason`, and who proposed it with which patch.
pub fn commit(tree: &Path, id: u64, app: &str, reason: &str, patch: &str) -> Result<(), String> {
    let origin = serde_json::from_str(patch)
        .and_then(|patch| {
            serde_json::to_string(&Origin {
                app: app.to_owned(),
                patch,
            })
        })
        .map_err(|e| format!("the patch: {e}"))?;
    feed(
        "committing the proposal",
        git(tree).args(["commit", "-a", "--cleanup=verbatim", "-F", "-"]),
        &format!("proposal {id}\n\n{reason}\n\n{origin}\n"),
    )
    .map(drop)
}
