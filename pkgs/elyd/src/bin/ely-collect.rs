//! ely-collect: watches process starts and file opens with fanotify and sends the owner's to elyd, which filters and keeps them (docs/elyd.md section 1). It runs as root with only `CAP_SYS_ADMIN` and `CAP_DAC_READ_SEARCH`, keeps nothing and never logs a path.
#[path = "../collect_wire.rs"]
mod collect_wire;

use collect_wire::SOCKET;
use log::{debug, error, info, warn};
use nix::sys::fanotify::{EventFFlags, Fanotify, InitFlags, MarkFlags, MaskFlags};
use std::convert::Infallible;
use std::io::Write;
use std::os::fd::AsRawFd;
use std::os::unix::fs::MetadataExt;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::process::ExitCode;

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let Err(message) = run();
    error!("ely-collect: {message}");
    ExitCode::FAILURE
}

fn run() -> Result<Infallible, String> {
    let name = std::env::args()
        .nth(1)
        .ok_or("usage: ely-collect <owner's user name>")?;
    let owner = nix::unistd::User::from_name(&name)
        .map_err(|e| format!("looking up {name}: {e}"))?
        .ok_or_else(|| format!("no user {name}"))?;
    // Taken before the group is made, so none of its events predates it (docs/elyd.md section 1).
    let group = collect_wire::clock()?;
    let fanotify = Fanotify::init(
        InitFlags::FAN_CLASS_NOTIF | InitFlags::FAN_CLOEXEC,
        EventFFlags::O_RDONLY | EventFFlags::O_LARGEFILE | EventFFlags::O_CLOEXEC,
    )
    .map_err(|e| format!("fanotify_init: {e}"))?;
    let root = std::fs::File::open("/").map_err(|e| format!("opening /: {e}"))?;
    // A filesystem mark sees every mount of it, in every mount namespace.
    for place in [Path::new("/"), Path::new("/nix/store"), owner.dir.as_path()] {
        fanotify
            .mark(
                MarkFlags::FAN_MARK_ADD | MarkFlags::FAN_MARK_FILESYSTEM,
                MaskFlags::FAN_OPEN | MaskFlags::FAN_OPEN_EXEC,
                &root,
                Some(place),
            )
            .map_err(|e| format!("marking the filesystem of {}: {e}", place.display()))?;
    }
    let mut elyd =
        UnixStream::connect(SOCKET).map_err(|e| format!("connecting to {SOCKET}: {e}"))?;
    info!(
        "ely-collect: sending UID {}'s process starts and file opens on the filesystems of /, /nix/store and its home to elyd",
        owner.uid
    );
    loop {
        let events = fanotify
            .read_events()
            .map_err(|e| format!("reading fanotify events: {e}"))?;
        for event in events {
            if event.mask().contains(MaskFlags::FAN_Q_OVERFLOW) {
                warn!("ely-collect: the kernel's event queue overflowed and dropped events");
                continue;
            }
            let Some(fd) = event.fd() else {
                continue;
            };
            let pid = event.pid();
            match std::fs::metadata(format!("/proc/{pid}")) {
                Ok(process) if process.uid() == owner.uid.as_raw() => {}
                Ok(_) => continue,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                    debug!("ely-collect: process {pid} is gone");
                    continue;
                }
                Err(e) => {
                    warn!("ely-collect: the owner of process {pid}: {e}");
                    continue;
                }
            }
            let file = format!("/proc/self/fd/{}", fd.as_raw_fd());
            match std::fs::metadata(&file) {
                Ok(meta) if meta.is_file() => {}
                Ok(_) => continue,
                Err(e) => {
                    warn!("ely-collect: an opened file could not be read: {e}");
                    continue;
                }
            }
            let path =
                match std::fs::read_link(&file).map(|path| path.into_os_string().into_string()) {
                    Ok(Ok(path)) => path,
                    Ok(Err(_)) => {
                        debug!("ely-collect: a path that is not UTF-8 stays out");
                        continue;
                    }
                    Err(e) => {
                        warn!("ely-collect: the path of an opened file: {e}");
                        continue;
                    }
                };
            let cgroup = match std::fs::read_to_string(format!("/proc/{pid}/cgroup")) {
                Ok(cgroup) => cgroup,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                    debug!("ely-collect: process {pid} went before its cgroup was read");
                    String::new()
                }
                Err(e) => {
                    warn!("ely-collect: the cgroup of process {pid}: {e}");
                    String::new()
                }
            };
            let kind = if event.mask().contains(MaskFlags::FAN_OPEN_EXEC) {
                "exec"
            } else {
                "open"
            };
            let line =
                serde_json::json!({"event": kind, "cgroup": cgroup, "path": path, "group": group});
            writeln!(elyd, "{line}").map_err(|e| format!("writing to {SOCKET}: {e}"))?;
        }
    }
}
