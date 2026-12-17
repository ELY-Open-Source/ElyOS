//! `org.elyos.Ely.Terminal`: the shell integration events a terminal forwards, and its ctl requests elyd authorizes (docs/elyd.md section 3).

use crate::bus::{Caller, Elyd, Error, app_of, refusal};
use crate::intents::{Drawing, Job};
use crate::store::{self, Entry};
use log::{info, warn};
use std::os::unix::fs::MetadataExt;
use std::sync::Arc;
use zbus::interface;
use zbus::message::Header;

const CTL_USE: &str = "terminal.ctl.use";

pub struct Terminal(pub Arc<Elyd>, pub Drawing);

/// The process `pid` as an owner check sees it: the UID owning `/proc/<pid>` and the application of its unit.
fn requester(pid: u32) -> Caller {
    let uid = match std::fs::metadata(format!("/proc/{pid}")) {
        Ok(metadata) => Some(metadata.uid()),
        Err(e) => {
            warn!("elyd: /proc/{pid} of a terminal ctl request: {e}");
            None
        }
    };
    let app = app_of(pid, "a terminal ctl requester");
    Caller { uid, app }
}

/// The audit detail of a ctl request: the requester's application ID and the action.
fn ctl_detail(app: &str, action: &str) -> String {
    serde_json::json!({ "app": app, "action": action }).to_string()
}

#[interface(name = "org.elyos.Ely.Terminal")]
impl Terminal {
    async fn event(
        &self,
        cwd: String,
        command: String,
        exit: i32,
        ts: i64,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0
            .authorize(&caller, "terminal.events", "Terminal.Event", "")?;
        let body = serde_json::json!({ "cwd": cwd, "command": command, "exit": exit }).to_string();
        store::append_entries(
            &self.0.root.join("journal"),
            &[Entry {
                ts,
                session: String::new(),
                app: caller.app.clone(),
                kind: "terminal".to_owned(),
                route: None,
                model: None,
                body,
            }],
        )
        .map_err(Error::failed)?;
        self.1.send(Job {
            source: ("terminal", format!("{}@{ts}", caller.app)),
            app: caller.app,
            text: format!("{cwd}$ {command}\nexit {exit}"),
            wiped: self.0.wiped.load(std::sync::atomic::Ordering::SeqCst),
            connection: connection.clone(),
        });
        Ok(())
    }

    async fn authorize_ctl(
        &self,
        pid: u32,
        action: String,
        session: String,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<bool, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        let asking = requester(pid);
        let detail = ctl_detail(&asking.app, &action);
        // The terminal's own refusal names the requester and action too.
        if let Some(reason) = refusal(
            self.0.owner,
            &self.0.apps,
            caller.uid,
            &caller.app,
            "terminal.ctl",
        ) {
            self.0.append(
                &caller,
                "Terminal.AuthorizeCtl",
                &session,
                "denied",
                &detail,
            )?;
            info!(
                "elyd: denied Terminal.AuthorizeCtl to {} (UID {:?}) for {} (PID {pid}): {reason}",
                caller.app, caller.uid, asking.app
            );
            return Err(Error::Denied(reason));
        }
        let refused = refusal(self.0.owner, &self.0.apps, asking.uid, &asking.app, CTL_USE);
        let decision = if refused.is_some() {
            "denied"
        } else {
            "allowed"
        };
        self.0.append(
            &caller,
            "Terminal.AuthorizeCtl",
            &session,
            decision,
            &detail,
        )?;
        info!(
            "elyd: terminal ctl {action} on session {session:?} by {} (PID {pid}) for {}: {}",
            asking.app,
            caller.app,
            refused.as_deref().unwrap_or("allowed")
        );
        Ok(refused.is_none())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    proptest! {
        #[test]
        fn the_ctl_detail_reads_back_as_the_app_and_action(app in "\\PC{0,40}", action in "\\PC{0,40}") {
            let detail: serde_json::Value = serde_json::from_str(&ctl_detail(&app, &action)).unwrap();
            prop_assert_eq!(detail, serde_json::json!({ "app": app, "action": action }));
        }
    }
}
