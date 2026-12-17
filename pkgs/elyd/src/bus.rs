//! `org.elyos.Ely` on the system bus: caller identity, authorization and the audit of every call (docs/elyd.md sections 2 to 4).

use crate::identity::{self, UNKNOWN};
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
}

/// A caller as far as the bus and `/proc` tell: a failed lookup leaves the UID unknown or the application `unknown`, and is denied and audited like any refusal.
pub struct Caller {
    pub uid: Option<u32>,
    pub app: String,
}

/// Why `uid` running `app` may not use `scope`, or `None` when it may.
pub fn refusal(
    owner: u32,
    apps: &HashMap<String, Vec<String>>,
    uid: Option<u32>,
    app: &str,
    scope: &str,
) -> Option<String> {
    match uid {
        None => Some("the bus gave no UID for the caller".to_owned()),
        Some(uid) if uid != owner => Some(format!("UID {uid} is not the owner of /ely")),
        Some(_)
            if app == UNKNOWN
                || !apps
                    .get(app)
                    .is_some_and(|scopes| scopes.iter().any(|s| s == scope)) =>
        {
            Some(format!("{app} does not have the scope {scope}"))
        }
        Some(_) => None,
    }
}

/// The application of the unit `pid` runs in, or `unknown` when `/proc` does not tell; `who` names the process in the log.
pub fn app_of(pid: u32, who: &str) -> String {
    match std::fs::read_to_string(format!("/proc/{pid}/cgroup")) {
        Ok(cgroup) => identity::app_id(&cgroup).unwrap_or_else(|| {
            info!(
                "elyd: {who} (PID {pid}) runs in a unit naming no application: {}",
                cgroup.trim()
            );
            UNKNOWN.to_owned()
        }),
        Err(e) => {
            warn!("elyd: /proc/{pid}/cgroup of {who}: {e}");
            UNKNOWN.to_owned()
        }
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
            return Caller {
                uid: None,
                app: UNKNOWN.to_owned(),
            };
        };
        let credentials = match self
            .lookups
            .get_connection_credentials(BusName::Unique(sender.to_owned()))
        {
            Ok(credentials) => credentials,
            Err(e) => {
                warn!("elyd: credentials of {sender}: {e}");
                return Caller {
                    uid: None,
                    app: UNKNOWN.to_owned(),
                };
            }
        };
        let uid = credentials.unix_user_id();
        let app = match credentials.process_id() {
            None => {
                warn!("elyd: the bus gave no PID for {sender}");
                UNKNOWN.to_owned()
            }
            Some(pid) => app_of(pid, sender),
        };
        Caller { uid, app }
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
        refusal(self.owner, &self.apps, caller.uid, &caller.app, scope).map_or(Ok(()), |reason| {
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

    #[test]
    fn only_the_owner_running_an_app_with_the_scope_is_allowed() {
        let apps = HashMap::from([
            ("org.example.A".to_owned(), vec!["audit.read".to_owned()]),
            (UNKNOWN.to_owned(), vec!["audit.read".to_owned()]),
        ]);
        assert_eq!(
            refusal(1000, &apps, Some(1000), "org.example.A", "audit.read"),
            None
        );
        for (uid, app, scope) in [
            (None, "org.example.A", "audit.read"),
            (Some(1001), "org.example.A", "audit.read"),
            (Some(1000), "org.example.A", "chat"),
            (Some(1000), "org.example.B", "audit.read"),
            (Some(1000), UNKNOWN, "audit.read"),
        ] {
            assert!(
                refusal(1000, &apps, uid, app, scope).is_some(),
                "{uid:?} {app} {scope}"
            );
        }
    }
}
