//! ely-agent's Skill runs (docs/skills.md section 3, TASKS.md D61): each `RunRequested` unpacks the Skill's NAR, starts the unit `ely-skill-<run>.service` that runs the command in bubblewrap under the Skill's manifest, and answers `RunDone` with its exit code and output.

use crate::permissions::Permissions;
use ely_sdk::agent::{AgentProxyBlocking, RunRequestedIterator};
use log::{error, info, warn};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::convert::Infallible;
use std::fs::File;
use std::io::Read;
use std::os::fd::OwnedFd;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// The system PATH programs of a manifest resolve in (docs/skills.md section 3).
const SYSTEM_PATH: &str = "/run/current-system/sw/bin";
/// The most output a run returns (TASKS.md D61).
const OUTPUT: usize = 64 * 1024;
/// A run's exit code when its program is outside the manifest and was not allowed (TASKS.md D61).
const NOT_ALLOWED: i32 = 126;
/// A run's exit code when ely-agent could not start it.
const NOT_STARTED: i32 = 125;
/// Where the Skill's directory, the D-Bus proxy's socket and the programs are inside the sandbox.
const SKILL: &str = "/skill";
const BUS: &str = "/run/ely-bus";
/// The file `ely-skill confine` writes a byte to once the sandbox is set up, just before it runs the program.
const STARTED: &str = "/run/ely-started";
const BIN: &str = "/bin";
const RESOLVER: &str = "/etc/resolv.conf";

/// One `RunRequested`.
struct Request {
    run: String,
    skill: String,
    nar: OwnedFd,
    input: String,
    cwd: String,
    permissions: String,
}

/// Removes what runs of an earlier ely-agent left in `runs`; their units, bound to `ely-agent.service` and ordered with it, stopped before this one started.
pub fn clear(runs: &Path) -> Result<(), String> {
    match std::fs::remove_dir_all(runs) {
        Ok(()) => info!("ely-agent: removed what earlier runs left"),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("removing what earlier runs left: {e}")),
    }
    Ok(())
}

/// Runs each Skill elyd hands this connection, each on its own thread, unpacked under `runs`; returns only when the signals end.
pub fn serve(
    elyd: &AgentProxyBlocking<'static>,
    requests: RunRequestedIterator,
    home: &Path,
    runs: &Path,
) -> Result<Infallible, String> {
    for signal in requests {
        let args = signal
            .args()
            .map_err(|e| format!("reading RunRequested: {e}"))?;
        let nar = (args.nar().try_to_owned())
            .and_then(OwnedFd::try_from)
            .map_err(|e| format!("taking run {}'s NAR: {e}", args.run()))?;
        let request = Request {
            run: (*args.run()).to_owned(),
            skill: (*args.skill()).to_owned(),
            nar,
            input: (*args.input()).to_owned(),
            cwd: (*args.cwd()).to_owned(),
            permissions: (*args.permissions()).to_owned(),
        };
        let (elyd, home, dir) = (elyd.clone(), home.to_owned(), runs.join(&request.run));
        std::thread::spawn(move || answer(&elyd, request, &home, &dir));
    }
    Err("elyd's RunRequested signals ended".to_owned())
}

fn answer(elyd: &AgentProxyBlocking<'static>, request: Request, home: &Path, dir: &Path) {
    let run = request.run.clone();
    info!("ely-agent: run {run} of {}", request.skill);
    let (exit, output) = execute(elyd, request, home, dir).unwrap_or_else(|e| {
        // The reason can name the owner's paths, which the log never holds; RunDone carries it.
        error!("ely-agent: run {run} did not start");
        (NOT_STARTED, bounded(e.as_bytes(), e.len()))
    });
    match std::fs::remove_dir_all(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            error!("ely-agent: removing run {run}'s directory: {e}");
        }
        _ => {}
    }
    info!("ely-agent: run {run} ended with {exit}");
    if let Err(e) = elyd.run_done(&run, exit, &output) {
        error!("ely-agent: elyd's RunDone for run {run} failed: {e}");
    }
}

/// The run's exit code and its output, or why it did not start.
fn execute(
    elyd: &AgentProxyBlocking<'static>,
    request: Request,
    home: &Path,
    dir: &Path,
) -> Result<(i32, String), String> {
    let command: Vec<String> =
        serde_json::from_str(&request.input).map_err(|e| format!("the command line: {e}"))?;
    let mut permissions: Permissions =
        serde_json::from_str(&request.permissions).map_err(|e| format!("the manifest: {e}"))?;
    let cwd = Path::new(&request.cwd);
    let reached = std::fs::metadata(cwd).map_err(|e| format!("{}: {e}", cwd.display()))?;
    if !cwd.is_absolute() || !reached.is_dir() {
        return Err(format!("{} is not a directory", cwd.display()));
    }
    nix::unistd::access(cwd, nix::unistd::AccessFlags::X_OK)
        .map_err(|e| format!("the owner cannot enter {}: {e}", cwd.display()))?;
    std::fs::create_dir_all(dir).map_err(|e| format!("creating {}: {e}", dir.display()))?;
    unpack(request.nar, &dir.join("skill"))?;
    let (first, arguments) = command.split_first().ok_or("the command line is empty")?;
    let program = if let Some(script) = first.strip_prefix("scripts/") {
        let file = std::fs::metadata(dir.join("skill").join(first)).map(|meta| meta.is_file());
        if script
            .split('/')
            .any(|part| part.is_empty() || part == "." || part == "..")
            || !file.map_err(|e| format!("{first}: {e}"))?
        {
            return Err(format!("{first} is not a script of {}", request.skill));
        }
        format!("{SKILL}/{first}")
    } else {
        if !permissions.programs.contains(first) {
            let asked = format!("programs:{first}");
            let allowed = (elyd.request_permission(&request.run, &asked))
                .map_err(|e| format!("elyd's RequestPermission failed: {e}"))?;
            if !allowed {
                let refused = format!(
                    "{first} is not in the programs of {}, and running it was not allowed",
                    request.skill
                );
                return Ok((NOT_ALLOWED, bounded(refused.as_bytes(), refused.len())));
            }
            permissions.programs.push(first.clone());
        }
        format!("{BIN}/{first}")
    };
    let sandbox = Sandbox::new(&request.skill, &permissions, home, cwd, dir)?;
    let started = dir.join("started");
    File::create(&started).map_err(|e| format!("creating {}: {e}", started.display()))?;
    let mut line = sandbox.command(&program, arguments)?;
    let mut unit = Command::new("systemd-run");
    // The command line reaches bubblewrap as it was audited; the run stops after ely-agent, before a new one starts, and its description names no path.
    unit.args([
        "--user",
        "--pipe",
        "--wait",
        "--collect",
        "--quiet",
        "--expand-environment=no",
        "--property=BindsTo=ely-agent.service",
        "--property=Before=ely-agent.service",
    ]);
    unit.arg(format!("--description=Skill run {}", request.run))
        .arg(format!("--unit=ely-skill-{}", request.run))
        .arg("--")
        .args(line.drain(..));
    let (exit, output) = output(unit)?;
    let set_up = std::fs::metadata(&started)
        .map_err(|e| format!("{}: {e}", started.display()))?
        .len()
        > 0;
    Ok((if set_up { exit } else { NOT_STARTED }, output))
}

/// Unpacks the NAR on `nar` into `into`.
fn unpack(nar: OwnedFd, into: &Path) -> Result<(), String> {
    nix_nar::Decoder::new(File::from(nar))
        .and_then(|decoder| decoder.unpack(into))
        .map_err(|e| format!("unpacking the NAR: {e}"))
}

/// The exit code of the run in `started` and its output.
fn output(mut started: Command) -> Result<(i32, String), String> {
    let (mut reader, writer) = std::io::pipe().map_err(|e| format!("creating a pipe: {e}"))?;
    let errors = writer
        .try_clone()
        .map_err(|e| format!("duplicating a pipe: {e}"))?;
    let mut child = started
        .stdin(Stdio::null())
        .stdout(writer)
        .stderr(errors)
        .spawn()
        .map_err(|e| format!("starting systemd-run: {e}"))?;
    drop(started);
    let output = text(&mut reader).map_err(|e| format!("reading the output: {e}"))?;
    let status = child
        .wait()
        .map_err(|e| format!("waiting for systemd-run: {e}"))?;
    let exit = status
        .code()
        .ok_or_else(|| format!("systemd-run ended by {status}"))?;
    Ok((exit, output))
}

/// What `reader` gives, `bounded`; decoding never shortens, so the first `OUTPUT` bytes of the text come from the first `OUTPUT` bytes read and the rest of a character they start, and the bytes after those are read and dropped.
fn text(mut reader: impl Read) -> std::io::Result<String> {
    let (mut bytes, mut chunk, mut total) = (Vec::new(), [0u8; 8192], 0usize);
    loop {
        let read = reader.read(&mut chunk)?;
        if read == 0 {
            break;
        }
        total += read;
        let room = (OUTPUT + 3).saturating_sub(bytes.len()).min(read);
        bytes.extend_from_slice(&chunk[..room]);
    }
    Ok(bounded(&bytes, total))
}

/// `bytes`, the first of `total`, as a D-Bus string of at most `OUTPUT` bytes: bytes that are not UTF-8 and NULs become U+FFFD, cut at a character.
fn bounded(bytes: &[u8], total: usize) -> String {
    let mut text = String::from_utf8_lossy(bytes).replace('\0', "\u{fffd}");
    if text.len() > OUTPUT {
        let cut = (0..=OUTPUT)
            .rev()
            .find(|at| text.is_char_boundary(*at))
            .unwrap_or(0);
        warn!("ely-agent: cut {total} bytes of output to {cut}");
        text.truncate(cut);
    }
    text
}

/// Where a run may read and write, and what it may run, with the manifest's `$HOME` and `$CWD` resolved.
struct Sandbox {
    uid: u32,
    read: BTreeSet<PathBuf>,
    write: BTreeSet<PathBuf>,
    /// Each program's name and the store path it resolves to.
    programs: Vec<(String, PathBuf)>,
    closure: Vec<PathBuf>,
    /// What may be run: each program's package and the interpreters it starts through.
    execute: BTreeSet<PathBuf>,
    network: bool,
    /// Whether `RESOLVER` is bound: the manifest grants the network and the file is there.
    resolver: bool,
    bus: bool,
    cwd: PathBuf,
    dir: PathBuf,
}

impl Sandbox {
    fn new(
        skill: &str,
        permissions: &Permissions,
        home: &Path,
        cwd: &Path,
        dir: &Path,
    ) -> Result<Self, String> {
        let resolve = |paths: &[String]| -> Result<BTreeSet<PathBuf>, String> {
            paths.iter().map(|path| placed(path, home, cwd)).collect()
        };
        let programs = (permissions.programs.iter())
            .map(|name| which(SYSTEM_PATH, name).map(|path| (name.clone(), path)))
            .collect::<Result<Vec<_>, _>>()?;
        let agent = std::env::current_exe().map_err(|e| format!("finding ely-agent: {e}"))?;
        let roots = std::iter::once(&agent).chain(programs.iter().map(|(_, path)| path));
        let mut execute = BTreeSet::new();
        if present(&dir.join("skill").join("scripts"))? {
            execute.insert(PathBuf::from(SKILL).join("scripts"));
        }
        for (_, path) in &programs {
            execute.insert(package(path));
            interpreters(path, &mut execute, 0)?;
        }
        Ok(Sandbox {
            execute,
            uid: uid(skill),
            read: resolve(&permissions.files.read)?,
            write: resolve(&permissions.files.write)?,
            closure: closure(roots)?,
            programs,
            network: permissions.network,
            resolver: permissions.network && present(Path::new(RESOLVER))?,
            bus: !permissions.memory.read.is_empty()
                || !permissions.memory.write.is_empty()
                || permissions.intents.read
                || permissions.intents.write,
            cwd: cwd.to_owned(),
            dir: dir.to_owned(),
        })
    }

    /// The command line `ely-skill-<run>.service` runs: bubblewrap, behind the D-Bus proxy when the manifest grants memory or intents.
    fn command(&self, program: &str, arguments: &[String]) -> Result<Vec<String>, String> {
        let bwrap = which_on_path("bwrap")?;
        let ely_skill = std::env::current_exe()
            .map_err(|e| format!("finding ely-agent: {e}"))?
            .with_file_name("ely-skill");
        let text = |path: &Path| path.to_string_lossy().into_owned();
        let owned = |words: &[&str]| {
            words
                .iter()
                .map(|word| (*word).to_owned())
                .collect::<Vec<_>>()
        };
        let mut line: Vec<String> = Vec::new();
        let socket = self.dir.join("bus");
        if self.bus {
            let proxy = which_on_path("xdg-dbus-proxy")?;
            line.extend([
                text(&ely_skill),
                "proxy".to_owned(),
                text(&proxy),
                text(&socket),
            ]);
        }
        line.push(text(&bwrap));
        line.extend(owned(&[
            "--unshare-all",
            "--unshare-user",
            "--die-with-parent",
            "--new-session",
            "--clearenv",
        ]));
        if self.network {
            line.push("--share-net".to_owned());
        }
        let uid = self.uid.to_string();
        line.extend(owned(&[
            "--uid", &uid, "--gid", &uid, "--setenv", "PATH", BIN, "--setenv", "HOME", "/tmp",
        ]));
        for path in &self.closure {
            line.extend(["--ro-bind".to_owned(), text(path), text(path)]);
        }
        line.extend(["--dir".to_owned(), BIN.to_owned()]);
        for (name, path) in &self.programs {
            line.extend(["--symlink".to_owned(), text(path), format!("{BIN}/{name}")]);
        }
        line.extend([
            "--ro-bind".to_owned(),
            text(&self.dir.join("skill")),
            SKILL.to_owned(),
        ]);
        // Mounted before the granted paths, so a granted path under /tmp is not covered.
        line.extend(owned(&[
            "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp",
        ]));
        if self.resolver {
            line.extend(owned(&["--ro-bind", RESOLVER, RESOLVER]));
        }
        let mut granted: Vec<(&PathBuf, &str)> = (self.read.iter().map(|path| (path, "--ro-bind")))
            .chain(self.write.iter().map(|path| (path, "--bind")))
            .collect();
        granted.sort_by_key(|(path, _)| path.components().count());
        for (path, how) in granted {
            line.extend([how.to_owned(), text(path), text(path)]);
        }
        if self.bus {
            line.extend(["--bind".to_owned(), text(&socket), BUS.to_owned()]);
            line.extend(owned(&[
                "--setenv",
                "DBUS_SYSTEM_BUS_ADDRESS",
                &format!("unix:path={BUS}"),
            ]));
        }
        line.extend([
            "--bind".to_owned(),
            text(&self.dir.join("started")),
            STARTED.to_owned(),
        ]);
        let granted_cwd =
            (self.read.iter().chain(&self.write)).any(|path| self.cwd.starts_with(path));
        line.extend([
            "--chdir".to_owned(),
            if granted_cwd {
                text(&self.cwd)
            } else {
                "/tmp".to_owned()
            },
            "--".to_owned(),
            text(&ely_skill),
            "confine".to_owned(),
            STARTED.to_owned(),
        ]);
        let mut read = owned(&["/nix/store", SKILL, BIN, "/proc", "/dev"]);
        read.extend(self.read.iter().map(|path| text(path)));
        if self.resolver {
            read.push(RESOLVER.to_owned());
        }
        let mut write = owned(&["/tmp", "/dev/null"]);
        write.extend(self.write.iter().map(|path| text(path)));
        let execute: Vec<String> = self.execute.iter().map(|path| text(path)).collect();
        let json = |paths: &[String]| serde_json::to_string(paths).map_err(|e| e.to_string());
        line.extend([
            json(&read)?,
            json(&write)?,
            json(&execute)?,
            program.to_owned(),
        ]);
        line.extend(arguments.iter().cloned());
        Ok(line)
    }
}

/// The store path, the package, that `file` is in.
fn package(file: &Path) -> PathBuf {
    file.components().take(4).collect()
}

/// Adds the interpreters `file` starts through, in the store, to `found`: a script's `#!` line, an ELF file's `PT_INTERP`.
fn interpreters(file: &Path, found: &mut BTreeSet<PathBuf>, depth: usize) -> Result<(), String> {
    if depth > 4 {
        return Err(format!(
            "{} starts through more than four interpreters",
            file.display()
        ));
    }
    let opened = File::open(file).map_err(|e| format!("{}: {e}", file.display()))?;
    let mut head = Vec::new();
    (&opened)
        .take(4096)
        .read_to_end(&mut head)
        .map_err(|e| format!("{}: {e}", file.display()))?;
    let interpreter = if let Some(line) = head.strip_prefix(b"#!") {
        let line = line.split(|b| *b == b'\n').next().unwrap_or_default();
        let line = std::str::from_utf8(line)
            .map_err(|_| format!("{}'s #! line is not UTF-8", file.display()))?;
        line.split_whitespace().next().map(PathBuf::from)
    } else if head.starts_with(b"\x7fELF") {
        elf_interpreter(&opened).map_err(|e| format!("{}: {e}", file.display()))?
    } else {
        None
    };
    let Some(interpreter) = interpreter else {
        return Ok(());
    };
    let resolved = interpreter.canonicalize().map_err(|e| {
        format!(
            "{}'s interpreter {}: {e}",
            file.display(),
            interpreter.display()
        )
    })?;
    if !resolved.starts_with("/nix/store") {
        return Err(format!(
            "{}'s interpreter {} is not in the Nix store",
            file.display(),
            resolved.display()
        ));
    }
    if found.insert(resolved.clone()) {
        interpreters(&resolved, found, depth + 1)?;
    }
    Ok(())
}

/// The `PT_INTERP` path of the ELF file `file`, `None` when it has none; only 64-bit little-endian files are read.
fn elf_interpreter(file: &File) -> Result<Option<PathBuf>, String> {
    let bytes = |at: u64, size: usize| -> Result<Vec<u8>, String> {
        let mut read = vec![0; size];
        file.read_exact_at(&mut read, at)
            .map_err(|e| format!("reading its ELF headers: {e}"))?;
        Ok(read)
    };
    let number = |at: u64, size: usize| -> Result<u64, String> {
        Ok(bytes(at, size)?
            .iter()
            .rev()
            .fold(0, |value, byte| value << 8 | u64::from(*byte)))
    };
    if bytes(0, 6)? != b"\x7fELF\x02\x01" {
        return Err("it is not a 64-bit little-endian ELF file".to_owned());
    }
    let (offset, size, count) = (number(0x20, 8)?, number(0x36, 2)?, number(0x38, 2)?);
    for header in (0..count).map(|n| offset + n * size) {
        if number(header, 4)? == 3 {
            let (at, length) = (number(header + 8, 8)?, number(header + 32, 8)?);
            let length = usize::try_from(length).map_err(|e| e.to_string())?;
            let path = bytes(at, length)?;
            let path = path.strip_suffix(b"\0").unwrap_or(&path);
            let path = std::str::from_utf8(path).map_err(|_| "the ELF interpreter is not UTF-8")?;
            return Ok(Some(PathBuf::from(path)));
        }
    }
    Ok(None)
}

/// A manifest path with `$HOME` and `$CWD` resolved; it must then be absolute.
fn placed(path: &str, home: &Path, cwd: &Path) -> Result<PathBuf, String> {
    let under = |token: &str| {
        path.strip_prefix(token)
            .filter(|rest| rest.is_empty() || rest.starts_with('/'))
    };
    let resolved = if let Some(rest) = under("$HOME") {
        PathBuf::from(format!("{}{rest}", home.display()))
    } else if let Some(rest) = under("$CWD") {
        PathBuf::from(format!("{}{rest}", cwd.display()))
    } else {
        PathBuf::from(path)
    };
    if !resolved.is_absolute() || resolved.components().any(|part| part.as_os_str() == "..") {
        return Err(format!("the manifest path {path} is not absolute"));
    }
    Ok(resolved)
}

/// The Skill's UID in its user namespace: 100000 plus the first four bytes of its name's SHA-256, big-endian, modulo 900000 (TASKS.md D61).
fn uid(skill: &str) -> u32 {
    let digest = Sha256::digest(skill.as_bytes());
    100_000 + u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 900_000
}

/// The store path `name` in `dir` resolves to.
fn which(dir: &str, name: &str) -> Result<PathBuf, String> {
    if name.is_empty() || name.contains('/') {
        return Err(format!("the program {name:?} is not a name"));
    }
    let path = Path::new(dir).join(name);
    let resolved = path
        .canonicalize()
        .map_err(|e| format!("{}: {e}", path.display()))?;
    if !resolved.starts_with("/nix/store") {
        return Err(format!("{} is not in the Nix store", resolved.display()));
    }
    Ok(resolved)
}

/// `name` on ely-agent's own PATH.
fn which_on_path(name: &str) -> Result<PathBuf, String> {
    let path = std::env::var("PATH").map_err(|_| "PATH is not set".to_owned())?;
    path.split(':')
        .map(|dir| Path::new(dir).join(name))
        .map(|candidate| present(&candidate).map(|found| found.then_some(candidate)))
        .find_map(Result::transpose)
        .ok_or_else(|| format!("{name} is not on PATH"))?
}

/// Whether `path` is there; any error but its absence is returned.
fn present(path: &Path) -> Result<bool, String> {
    match std::fs::metadata(path) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

/// Every store path the store paths of `files` need.
fn closure<'a>(files: impl Iterator<Item = &'a PathBuf>) -> Result<Vec<PathBuf>, String> {
    let roots: Vec<PathBuf> = files.map(|file| package(file)).collect();
    let queried = Command::new("nix-store")
        .args(["--query", "--requisites"])
        .args(&roots)
        .output()
        .map_err(|e| format!("starting nix-store: {e}"))?;
    if !queried.status.success() {
        return Err(format!(
            "nix-store --query --requisites failed: {}",
            String::from_utf8_lossy(&queried.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&queried.stdout)
        .lines()
        .map(PathBuf::from)
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn manifest_paths_resolve_home_and_cwd_and_must_be_absolute() {
        let (home, cwd) = (Path::new("/home/alice"), Path::new("/home/alice/work"));
        assert_eq!(
            placed("$CWD", home, cwd),
            Ok(PathBuf::from("/home/alice/work"))
        );
        assert_eq!(
            placed("$HOME/notes", home, cwd),
            Ok(PathBuf::from("/home/alice/notes"))
        );
        assert_eq!(
            placed("/etc/hosts", home, cwd),
            Ok(PathBuf::from("/etc/hosts"))
        );
        for path in ["notes", "$CWD/../secret", "$HOMEx"] {
            assert!(placed(path, home, cwd).is_err(), "{path}");
        }
    }

    #[test]
    fn an_elf_file_names_its_interpreter_and_a_short_file_is_an_error() {
        let exe = File::open(std::env::current_exe().expect("the test binary")).expect("it opens");
        let interpreter = elf_interpreter(&exe)
            .expect("its headers")
            .expect("an interpreter");
        assert!(
            std::fs::metadata(&interpreter).is_ok(),
            "{}",
            interpreter.display()
        );
        let dir = tempfile::tempdir().expect("a temporary directory");
        std::fs::write(dir.path().join("short"), b"\x7fELF\x02\x01").expect("a short file");
        let short = File::open(dir.path().join("short")).expect("it opens");
        assert!(elf_interpreter(&short).is_err());
    }

    proptest::proptest! {
        #[test]
        fn output_is_the_longest_prefix_of_the_decoded_bytes_that_fits_in_64_kib(
            bytes in proptest::collection::vec(proptest::prelude::any::<u8>(), 0..OUTPUT + 16),
            tail in "\\PC{0,4}",
        ) {
            let mut bytes = bytes;
            bytes.extend_from_slice(tail.as_bytes());
            let whole = String::from_utf8_lossy(&bytes).replace('\0', "\u{fffd}");
            let cut = (0..=OUTPUT.min(whole.len())).rev().find(|at| whole.is_char_boundary(*at)).unwrap();
            proptest::prop_assert_eq!(text(&bytes[..]).unwrap(), &whole[..cut]);
        }
    }

    #[test]
    fn a_character_across_the_limit_is_left_out_whole() {
        for before in [OUTPUT - 3, OUTPUT - 4] {
            let mut bytes = vec![b'a'; before];
            bytes.extend_from_slice("\u{1f600}".as_bytes());
            bytes.push(b'b');
            let kept = if before + 4 <= OUTPUT {
                format!("{}\u{1f600}", "a".repeat(before))
            } else {
                "a".repeat(before)
            };
            assert_eq!(text(&bytes[..]).unwrap(), kept);
        }
    }

    #[test]
    fn a_skill_keeps_its_uid_within_the_range() {
        assert_eq!(uid("git-workflow"), uid("git-workflow"));
        for skill in ["git-workflow", "office-report", "a", "z-z"] {
            assert!((100_000..1_000_000).contains(&uid(skill)), "{skill}");
        }
    }
}
