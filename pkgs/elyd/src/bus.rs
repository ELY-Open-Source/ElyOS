//! `org.elyos.Ely` on the system bus: caller identity, authorization and the audit of every call (docs/elyd.md sections 2 to 4).

use crate::identity::{self, UNKNOWN};
use crate::runs::Runs;
use crate::store::{self, AuditRow};
use log::{error, info, warn};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::sync::RwLock;
use zbus::message::Header;
use zbus::names::BusName;
use zbus::{blocking, interface};

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.elyos.Ely.Error")]
pub enum Error {
    #[zbus(error)]
    ZBus(zbus::Error),
    Denied(String),
    NotFound(String),
    Invalid(String),
    Failed(String),
}

impl Error {
    pub fn failed(message: String) -> Self {
        error!("elyd: {message}");
        Error::Failed(message)
    }
}

/// What every interface shares: `/ely`, its owner's UID, each application's scopes from `/etc/ely/apps.json`, a bus connection of its own for credential lookups, and the gate `Evolution.Wipe` closes.
pub struct Elyd {
    pub root: PathBuf,
    pub owner: u32,
    pub apps: HashMap<String, Vec<String>>,
    pub lookups: blocking::fdo::DBusProxy<'static>,
    /// Held for reading by every call and by a turn writing its reply, for writing by `Evolution.Wipe` while it empties `/ely`.
    pub gate: RwLock<()>,
    /// When `Evolution.Wipe` last emptied `/ely` (`collect_wire::clock`), `i64::MIN` before any; set only while `gate` is held for writing.
    pub wiped: std::sync::atomic::AtomicI64,
    /// The Skill runs under way and the registered `ely-shell` and `ely-agent` connections (TASKS.md D61).
    pub runs: Runs,
    /// The confirmations the registered shell was asked for (TASKS.md D63).
    pub confirmations: crate::confirm::Confirmations,
    /// The finished turns `Chat.Feedback` can name (docs/elyd.md section 3).
    pub answers: crate::chat::Answers,
    /// Held by an evolution, a rollback or a promotion while it makes or undoes generations.
    pub generating: tokio::sync::Mutex<()>,
}

/// A caller as far as the bus and `/proc` tell, with the scopes its application or Skill run holds: a failed lookup leaves the UID unknown or the application `unknown`, and is denied and audited like any refusal.
pub struct Caller {
    pub uid: Option<u32>,
    pub app: String,
    pub scopes: Vec<String>,
}

impl Caller {
    /// elyd itself, for the rows of its own actions (docs/elyd.md section 4).
    pub fn elyd() -> Self {
        Caller {
            uid: None,
            app: "elyd".to_owned(),
            scopes: Vec::new(),
        }
    }

    pub fn unknown(uid: Option<u32>) -> Self {
        Caller {
            uid,
            app: UNKNOWN.to_owned(),
            scopes: Vec::new(),
        }
    }
}

/// Why `caller` may not use `scope` of an `/ely` owned by `owner`, or `None` when it may.
pub fn refusal(owner: u32, caller: &Caller, scope: &str) -> Option<String> {
    match caller.uid {
        None => Some("the bus gave no UID for the caller".to_owned()),
        Some(uid) if uid != owner => Some(format!("UID {uid} is not the owner of /ely")),
        Some(_) if caller.app == UNKNOWN || !caller.scopes.iter().any(|s| s == scope) => {
            Some(format!("{} does not have the scope {scope}", caller.app))
        }
        Some(_) => None,
    }
}

pub fn now_ms() -> i64 {
    let since_epoch = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("the clock is after 1970");
    i64::try_from(since_epoch.as_millis()).expect("milliseconds since 1970 fit in i64")
}

impl Elyd {
    pub fn caller(&self, header: &Header<'_>) -> Caller {
        let Some(sender) = header.sender() else {
            warn!("elyd: a call came without a sender");
            return Caller::unknown(None);
        };
        let credentials = match self
            .lookups
            .get_connection_credentials(BusName::Unique(sender.to_owned()))
        {
            Ok(credentials) => credentials,
            Err(e) => {
                warn!("elyd: credentials of {sender}: {e}");
                return Caller::unknown(None);
            }
        };
        let uid = credentials.unix_user_id();
        match credentials.process_id() {
            None => {
                warn!("elyd: the bus gave no PID for {sender}");
                Caller::unknown(uid)
            }
            Some(pid) => self.process(pid, uid, sender),
        }
    }

    /// The caller running as process `pid` with `uid`: an application of `/etc/ely/apps.json`, or a Skill run with its manifest's scopes; `who` names the process in the log.
    pub fn process(&self, pid: u32, uid: Option<u32>, who: &str) -> Caller {
        let cgroup = match std::fs::read_to_string(format!("/proc/{pid}/cgroup")) {
            Ok(cgroup) => cgroup,
            Err(e) => {
                warn!("elyd: /proc/{pid}/cgroup of {who}: {e}");
                return Caller::unknown(uid);
            }
        };
        if let Some(run) = identity::run_id(&cgroup) {
            return self.runs.caller(&run, uid);
        }
        match identity::app_id(&cgroup) {
            Some(app) => Caller {
                uid,
                scopes: self.apps.get(&app).cloned().unwrap_or_default(),
                app,
            },
            None => {
                info!(
                    "elyd: {who} (PID {pid}) runs in a unit naming no application: {}",
                    cgroup.trim()
                );
                Caller::unknown(uid)
            }
        }
    }

    /// Decides the call by the owner's UID and `scope`, writes its audit row, and fails it when denied.
    pub fn authorize(
        &self,
        caller: &Caller,
        scope: &str,
        action: &str,
        target: &str,
    ) -> Result<(), Error> {
        self.check(caller, scope, action, target)?;
        self.audit(caller, action, target, "")
    }

    /// Decides the call by the owner's UID and `scope`; a refusal is audited and fails the call, an allowed call writes its own row with `audit` once it knows its target.
    pub fn check(
        &self,
        caller: &Caller,
        scope: &str,
        action: &str,
        target: &str,
    ) -> Result<(), Error> {
        refusal(self.owner, caller, scope).map_or(Ok(()), |reason| {
            Err(self.deny(caller, action, target, reason))
        })
    }

    /// Audits a refusal for `reason` and returns the error that fails the call.
    pub fn deny(&self, caller: &Caller, action: &str, target: &str, reason: String) -> Error {
        if let Err(e) = self.append(caller, action, target, "denied", "") {
            return e;
        }
        info!(
            "elyd: denied {action} to {} (UID {:?}): {reason}",
            caller.app, caller.uid
        );
        Error::Denied(reason)
    }

    /// Writes the audit row of an allowed call.
    pub fn audit(
        &self,
        caller: &Caller,
        action: &str,
        target: &str,
        detail: &str,
    ) -> Result<(), Error> {
        self.append(caller, action, target, "allowed", detail)
    }

    /// Writes an audit row with any decision.
    pub fn append(
        &self,
        caller: &Caller,
        action: &str,
        target: &str,
        decision: &str,
        detail: &str,
    ) -> Result<(), Error> {
        let row: AuditRow = (
            now_ms(),
            caller.app.clone(),
            action.to_owned(),
            target.to_owned(),
            decision.to_owned(),
            detail.to_owned(),
        );
        store::append_audit(&self.root.join("journal"), &row).map_err(Error::failed)
    }
}

pub struct Audit(pub Arc<Elyd>);

#[interface(name = "org.elyos.Ely.Audit")]
impl Audit {
    async fn query(
        &self,
        since: i64,
        until: i64,
        app: String,
        action: String,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<AuditRow>, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0.authorize(&caller, "audit.read", "Audit.Query", "")?;
        store::query_audit(
            &self.0.root.join("journal"),
            since,
            until,
            &app,
            &action,
            limit,
        )
        .map_err(Error::failed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn caller(uid: Option<u32>, app: &str, scopes: &[&str]) -> Caller {
        Caller {
            uid,
            app: app.to_owned(),
            scopes: scopes.iter().map(|scope| (*scope).to_owned()).collect(),
        }
    }

    #[test]
    fn only_the_owner_running_an_app_with_the_scope_is_allowed() {
        assert_eq!(
            refusal(
                1000,
                &caller(Some(1000), "org.example.A", &["audit.read"]),
                "audit.read"
            ),
            None
        );
        for (uid, app, scopes, scope) in [
            (None, "org.example.A", ["audit.read"], "audit.read"),
            (Some(1001), "org.example.A", ["audit.read"], "audit.read"),
            (Some(1000), "org.example.A", ["audit.read"], "chat"),
            (Some(1000), "org.example.B", ["chat"], "audit.read"),
            (Some(1000), UNKNOWN, ["audit.read"], "audit.read"),
        ] {
            assert!(
                refusal(1000, &caller(uid, app, &scopes), scope).is_some(),
                "{uid:?} {app} {scope}"
            );
        }
    }
}
