//! The process starts and file opens `ely-collect` reports from fanotify, filtered and kept as the journal's `activity` entries (docs/elyd.md section 1, docs/ely-data.md section 4).

use crate::bus::{Elyd, now_ms};
use crate::collect_wire::SOCKET;
use crate::identity::{self, UNKNOWN};
use crate::store::{self, Entry};
use log::{error, info, warn};
use nix::sys::socket::{getsockopt, sockopt::PeerCredentials};
use serde::Deserialize;
use std::collections::HashMap;
use std::io::BufRead;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};
use tokio::sync::RwLock;

/// How long the same event on the same path is not kept again, in milliseconds (docs/elyd.md section 1).
pub const AGAIN_MS: i64 = 60_000;

#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Exec,
    Open,
}

/// One line `ely-collect` sends: the event, the `/proc/<pid>/cgroup` of the process behind it (empty once it is gone), the file's path, and when its fanotify group was made (`collect_wire::clock`).
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Event {
    pub event: Kind,
    pub cgroup: String,
    pub path: String,
    pub group: i64,
}

/// What decides which events become entries: the owner's home, and when each event and path was last kept.
pub struct Filter {
    home: PathBuf,
    kept: HashMap<(Kind, String), i64>,
    pruned: i64,
}

impl Filter {
    pub fn new(home: PathBuf) -> Self {
        Filter {
            home,
            kept: HashMap::new(),
            pruned: 0,
        }
    }

    /// The entry `event` makes at `now`, or `None` when it is `ely-agent`'s, an open outside the owner's home or under a dot folder or file, or kept within `AGAIN_MS`.
    pub fn keep(&mut self, event: &Event, now: i64) -> Option<Entry> {
        let app = identity::app_id(&event.cgroup).unwrap_or_else(|| UNKNOWN.to_owned());
        if app == "ely-agent" {
            return None;
        }
        if event.event == Kind::Open && !visible(&self.home, Path::new(&event.path)) {
            return None;
        }
        if now - self.pruned >= AGAIN_MS {
            self.kept.retain(|_, at| now - *at < AGAIN_MS);
            self.pruned = now;
        }
        let key = (event.event, event.path.clone());
        if self.kept.get(&key).is_some_and(|at| now - at < AGAIN_MS) {
            return None;
        }
        self.kept.insert(key, now);
        let name = match event.event {
            Kind::Exec => "exec",
            Kind::Open => "open",
        };
        Some(Entry {
            ts: now,
            session: String::new(),
            app,
            kind: "activity".to_owned(),
            route: None,
            model: None,
            body: serde_json::json!({"event": name, "path": event.path}).to_string(),
        })
    }
}

/// Whether `path` lies in `home` with no part below it starting with a dot.
fn visible(home: &Path, path: &Path) -> bool {
    match path.strip_prefix(home) {
        Ok(below) => below.components().all(|part| match part {
            Component::Normal(name) => !name.as_encoded_bytes().starts_with(b"."),
            _ => false,
        }),
        Err(_) => false,
    }
}

/// What became of a line.
#[derive(Debug, PartialEq)]
pub enum Step {
    Kept,
    Dropped,
    /// Its fanotify group was made no later than the last wipe: the connection goes with all it still holds.
    Stale,
}

/// The one filter of elyd, emptied after each wipe, and the wipe it was last emptied for.
pub struct Collector {
    filter: Filter,
    cleared: i64,
}

impl Collector {
    pub fn new(home: PathBuf) -> Self {
        Collector {
            filter: Filter::new(home),
            cleared: i64::MIN,
        }
    }

    /// Takes `line` at `now`: `wiped` is when `/ely` was last wiped, set under `gate` held for writing; `append` keeps an entry under `gate` held for reading. Never logs a path.
    pub fn line(
        &mut self,
        line: &str,
        now: i64,
        (wiped, gate): (&AtomicI64, &RwLock<()>),
        append: impl FnOnce(Entry) -> Result<(), String>,
    ) -> Step {
        let event: Event = match serde_json::from_str(line) {
            Ok(event) => event,
            Err(e) => {
                warn!("elyd: ely-collect sent a line that is not an event: {e}");
                return Step::Dropped;
            }
        };
        let last = wiped.load(Ordering::SeqCst);
        if last != self.cleared {
            self.filter.kept.clear();
            self.cleared = last;
        }
        if event.group <= last {
            return Step::Stale;
        }
        let Some(entry) = self.filter.keep(&event, now) else {
            return Step::Dropped;
        };
        let _gate = gate.blocking_read();
        if event.group <= wiped.load(Ordering::SeqCst) {
            return Step::Stale;
        }
        match append(entry) {
            Ok(()) => Step::Kept,
            Err(e) => {
                error!("elyd: keeping an activity entry: {e}");
                Step::Dropped
            }
        }
    }
}

/// Opens `SOCKET` and keeps the events of each connection from root, one connection at a time, on a thread of its own.
pub fn serve(elyd: Arc<Elyd>, home: PathBuf) -> Result<(), String> {
    match std::fs::remove_file(SOCKET) {
        Ok(()) => info!("elyd: removed the socket {SOCKET} a previous run left"),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("removing {SOCKET}: {e}")),
    }
    let listener = UnixListener::bind(SOCKET).map_err(|e| format!("binding {SOCKET}: {e}"))?;
    // Root holds no CAP_DAC_OVERRIDE to write a 0600 socket; the 0700 folder keeps everyone else out.
    std::fs::set_permissions(SOCKET, std::fs::Permissions::from_mode(0o666))
        .map_err(|e| format!("opening {SOCKET} to root: {e}"))?;
    std::thread::Builder::new()
        .name("collect".to_owned())
        .spawn(move || {
            let mut collector = Collector::new(home);
            for stream in listener.incoming() {
                match stream {
                    Ok(stream) => take(&elyd, &mut collector, stream),
                    Err(e) => error!("elyd: accepting on {SOCKET}: {e}"),
                }
            }
        })
        .map_err(|e| format!("starting the collect thread: {e}"))?;
    info!("elyd: {SOCKET} is open for ely-collect");
    Ok(())
}

/// Keeps the events `stream` sends until it closes or turns out to come from before the last wipe; a peer other than root is refused.
fn take(elyd: &Elyd, collector: &mut Collector, stream: UnixStream) {
    match getsockopt(&stream, PeerCredentials) {
        Ok(peer) if peer.uid() == 0 => {}
        Ok(peer) => {
            warn!("elyd: refused a collect connection from UID {}", peer.uid());
            return;
        }
        Err(e) => {
            warn!("elyd: the peer of a collect connection: {e}");
            return;
        }
    }
    info!("elyd: ely-collect connected");
    let journal = elyd.root.join("journal");
    let (mut kept, mut dropped) = (0u64, 0u64);
    for line in std::io::BufReader::new(stream).lines() {
        let line = match line {
            Ok(line) => line,
            Err(e) => {
                error!("elyd: reading from ely-collect: {e}");
                break;
            }
        };
        let step = collector.line(&line, now_ms(), (&elyd.wiped, &elyd.gate), |entry| {
            store::append_entries(&journal, &[entry]).map(drop)
        });
        match step {
            Step::Kept => kept += 1,
            Step::Dropped => dropped += 1,
            Step::Stale => {
                info!(
                    "elyd: dropped ely-collect's connection, its events from before /ely was wiped, after {kept} kept"
                );
                return;
            }
        }
    }
    info!("elyd: ely-collect disconnected after {kept} kept and {dropped} dropped events");
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;
    use std::sync::atomic::AtomicI64;
    use tokio::sync::RwLock;

    const HOME: &str = "/home/alice";
    const AGENT: &str =
        "0::/user.slice/user-1000.slice/user@1000.service/app.slice/ely-agent.service\n";
    const SHELL: &str = "0::/user.slice/user-1000.slice/session-2.scope\n";

    fn event(event: Kind, cgroup: &str, path: &str) -> Event {
        Event {
            event,
            cgroup: cgroup.to_owned(),
            path: path.to_owned(),
            group: 1,
        }
    }

    fn line(group: i64, path: &str) -> String {
        serde_json::json!({"event": "open", "cgroup": SHELL, "path": path, "group": group})
            .to_string()
    }

    #[test]
    fn a_connection_from_before_a_wipe_keeps_nothing_and_the_filter_starts_over() {
        let (wiped, gate) = (AtomicI64::new(i64::MIN), RwLock::new(()));
        let mut collector = Collector::new(PathBuf::from(HOME));
        let mut kept = Vec::new();
        let mut take = |collector: &mut Collector, text: String, now| {
            collector.line(&text, now, (&wiped, &gate), |entry| {
                kept.push(entry.body);
                Ok(())
            })
        };
        assert_eq!(
            take(&mut collector, line(5, "/home/alice/a.md"), 0),
            Step::Kept
        );
        wiped.store(10, Ordering::SeqCst);
        // Stale before filtering: a line the filter would drop ends the connection too.
        assert_eq!(
            take(&mut collector, line(5, "/home/alice/.cache/x"), 1),
            Step::Stale
        );
        assert_eq!(
            take(&mut collector, line(10, "/home/alice/b.md"), 2),
            Step::Stale
        );
        assert_eq!(
            take(&mut collector, line(11, "/home/alice/a.md"), 3),
            Step::Kept
        );
        assert_eq!(
            take(&mut collector, line(11, "/home/alice/a.md"), 4),
            Step::Dropped
        );
        assert_eq!(kept.len(), 2);
    }

    #[test]
    fn a_wipe_while_a_line_waits_for_the_gate_keeps_it_out() {
        let (wiped, gate) = (AtomicI64::new(i64::MIN), RwLock::new(()));
        let mut collector = Collector::new(PathBuf::from(HOME));
        let held = gate.try_write().unwrap();
        let step = std::thread::scope(|scope| {
            let waiting = scope.spawn(|| {
                collector.line(&line(5, "/home/alice/a.md"), 0, (&wiped, &gate), |_| {
                    panic!("kept a line from before the wipe")
                })
            });
            wiped.store(10, Ordering::SeqCst);
            drop(held);
            waiting.join().unwrap()
        });
        assert_eq!(step, Step::Stale);
    }

    #[test]
    fn opens_count_in_the_home_outside_dot_folders_and_execs_anywhere() {
        let mut filter = Filter::new(PathBuf::from(HOME));
        for (kind, path, kept) in [
            (Kind::Open, "/home/alice/Documents/plan.md", true),
            (Kind::Open, "/home/alice/.cache/x", false),
            (Kind::Open, "/home/alice/Documents/.notes.md", false),
            (Kind::Open, "/home/alicebob/plan.md", false),
            (Kind::Open, "/etc/passwd", false),
            (Kind::Open, "/home/alice/../bob/plan.md", false),
            (Kind::Exec, "/nix/store/x-coreutils/bin/coreutils", true),
        ] {
            let entry = filter.keep(&event(kind, SHELL, path), 0);
            assert_eq!(entry.is_some(), kept, "{kind:?} {path}");
            if let Some(entry) = entry {
                let body: serde_json::Value = serde_json::from_str(&entry.body).unwrap();
                assert_eq!(body["path"], path);
                assert_eq!(
                    (entry.kind.as_str(), entry.app.as_str()),
                    ("activity", UNKNOWN)
                );
            }
        }
        assert!(
            filter
                .keep(&event(Kind::Open, AGENT, "/home/alice/plan.md"), 0)
                .is_none()
        );
    }

    proptest! {
        #[test]
        fn an_event_on_a_path_is_kept_once_per_window(times in proptest::collection::vec(0i64..300_000, 1..40)) {
            let mut times = times;
            times.sort_unstable();
            let mut filter = Filter::new(PathBuf::from(HOME));
            let mut last: Option<i64> = None;
            for now in times {
                let kept = filter.keep(&event(Kind::Exec, SHELL, "/bin/true"), now).is_some();
                let expected = last.is_none_or(|at| now - at >= AGAIN_MS);
                prop_assert_eq!(kept, expected, "at {}", now);
                if kept {
                    last = Some(now);
                }
            }
        }
    }
}
