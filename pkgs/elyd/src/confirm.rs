//! Confirmations the user gives in the registered shell (docs/elyd.md section 3, TASKS.md D63): a first run of a user Skill, or a permission outside a run's manifest. Whoever takes a pending confirmation from the table ends it: `Skills.Answer`, the 60-second wait running out, or the shell leaving the bus.

use crate::bus::{Elyd, Error};
use crate::permissions::Permissions;
use futures::channel::oneshot;
use log::{error, info};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use zbus::message::Header;
use zbus::names::{BusName, OwnedUniqueName};
use zbus::object_server::SignalEmitter;

/// How long elyd waits for the user's answer.
pub const WAIT: Duration = Duration::from_secs(60);

struct Pending {
    skill: String,
    kind: String,
    permissions: Vec<String>,
    shell: OwnedUniqueName,
    answer: oneshot::Sender<bool>,
}

#[derive(Default)]
pub struct Confirmations(Mutex<HashMap<String, Pending>>);

impl Confirmations {
    fn pending(&self) -> std::sync::MutexGuard<'_, HashMap<String, Pending>> {
        self.0
            .lock()
            .expect("no thread panics holding the confirmations")
    }

    /// Ends every confirmation `shell` was asked for, as refused: it left the bus.
    pub fn left(&self, shell: &str) {
        let mut pending = self.pending();
        let gone: Vec<String> = (pending.iter())
            .filter(|(_, asked)| asked.shell.as_str() == shell)
            .map(|(id, _)| id.clone())
            .collect();
        for id in gone {
            if let Some(asked) = pending.remove(&id) {
                info!(
                    "elyd: confirmation {id} for {} is refused: the shell left the bus",
                    asked.skill
                );
                // The asking call may itself have ended; nothing waits then.
                let _ = asked.answer.send(false);
            }
        }
    }
}

/// The manifest item by item, as `ConfirmRequested` lists it for a first run.
pub fn listed(permissions: &Permissions) -> Vec<String> {
    let each = |kind: &str, items: &[String]| {
        items
            .iter()
            .map(|item| format!("{kind}:{item}"))
            .collect::<Vec<_>>()
    };
    let mut listed = [
        each("files.read", &permissions.files.read),
        each("files.write", &permissions.files.write),
        each("programs", &permissions.programs),
    ]
    .concat();
    if permissions.network {
        listed.push("network".to_owned());
    }
    listed.extend(each("memory.read", &permissions.memory.read));
    listed.extend(each("memory.write", &permissions.memory.write));
    if permissions.intents.read {
        listed.push("intents.read".to_owned());
    }
    if permissions.intents.write {
        listed.push("intents.write".to_owned());
    }
    listed
}

/// Asks the registered shell to confirm `permissions` of `skill`; false when the user refused, did not answer within `WAIT`, or no shell is registered on the bus.
pub async fn ask(
    elyd: &Arc<Elyd>,
    connection: &zbus::Connection,
    skill: &str,
    kind: &str,
    permissions: &[String],
) -> Result<bool, Error> {
    let Some(shell) = elyd.runs.registered("ely-shell") else {
        info!("elyd: no shell confirms the {kind} of {skill}");
        return Ok(false);
    };
    let id = crate::skills::run_id().map_err(Error::failed)?;
    let (answer, answered) = oneshot::channel();
    {
        // Under the lock the shell's leaving takes, so it is refused here or ended there.
        let mut pending = elyd.confirmations.pending();
        let on_bus = (elyd.lookups.name_has_owner(BusName::Unique(shell.as_ref())))
            .map_err(|e| Error::failed(format!("asking the bus whether {shell} is on it: {e}")))?;
        if !on_bus {
            info!("elyd: no shell confirms the {kind} of {skill}: {shell} left the bus");
            return Ok(false);
        }
        pending.insert(
            id.clone(),
            Pending {
                skill: skill.to_owned(),
                kind: kind.to_owned(),
                permissions: permissions.to_vec(),
                shell: shell.clone(),
                answer,
            },
        );
    }
    let sent = match SignalEmitter::new(connection, crate::chat::PATH)
        .map(|emitter| emitter.set_destination(shell.into()))
    {
        Ok(emitter) => {
            let seconds = u32::try_from(WAIT.as_secs()).expect("the wait fits in seconds");
            crate::skills::Skills::confirm_requested(
                &emitter,
                &id,
                skill,
                kind,
                permissions,
                seconds,
            )
            .await
        }
        Err(e) => Err(e),
    };
    if let Err(e) = sent {
        elyd.confirmations.pending().remove(&id);
        return Err(Error::failed(format!(
            "asking the shell to confirm the {kind} of {skill}: {e}"
        )));
    }
    info!("elyd: asked the shell to confirm {id}, the {kind} of {skill}");
    let waiting = Arc::clone(elyd);
    let timed = id.clone();
    std::thread::spawn(move || {
        std::thread::sleep(WAIT);
        if let Some(asked) = waiting.confirmations.pending().remove(&timed) {
            info!(
                "elyd: confirmation {timed} for {} is refused: no answer in {} s",
                asked.skill,
                WAIT.as_secs()
            );
            let _ = asked.answer.send(false);
        }
    });
    answered.await.map_err(|_| {
        Error::failed(format!(
            "confirmation {id} ended without an answer being sent"
        ))
    })
}

/// `Skills.Answer`: the user's answer to confirmation `id`, only from the owner's registered shell that was asked; an answer whose audit fails counts as a refusal.
pub async fn answer(elyd: &Elyd, header: &Header<'_>, id: &str, allow: bool) -> Result<(), Error> {
    const ACTION: &str = "Skills.Answer";
    let caller = elyd.caller(header);
    let sender = header.sender().map(|sender| sender.as_str().to_owned());
    let shell = elyd.runs.registered("ely-shell");
    let taken = if caller.uid != Some(elyd.owner) || caller.app != "ely-shell" {
        Err(format!(
            "{} (UID {:?}) is not the owner's ely-shell",
            caller.app, caller.uid
        ))
    } else if sender.is_none() || shell.as_ref().map(|shell| shell.as_str()) != sender.as_deref() {
        Err(format!("{sender:?} is not the registered ely-shell"))
    } else {
        let mut pending = elyd.confirmations.pending();
        match pending.get(id) {
            Some(asked) if Some(asked.shell.as_str()) != sender.as_deref() => {
                Err(format!("{sender:?} was not asked to confirm {id}"))
            }
            _ => Ok(pending.remove(id)),
        }
    };
    let asked = match taken {
        // An answer from anyone else names no Skill (docs/elyd.md section 4).
        Err(reason) => {
            let _gate = elyd.gate.read().await;
            return Err(elyd.deny(&caller, ACTION, "", reason));
        }
        Ok(None) => {
            let _gate = elyd.gate.read().await;
            let detail = serde_json::json!({ "request": id, "error": "no such confirmation" });
            elyd.append(&caller, ACTION, "", "allowed", &detail.to_string())?;
            return Err(Error::NotFound(format!(
                "no confirmation {id} is pending, or it ended"
            )));
        }
        Ok(Some(asked)) => asked,
    };
    // Its asker holds the gate until this answer arrives, so no wipe runs meanwhile; taking the gate here would queue behind a waiting wipe.
    let detail = serde_json::json!({ "request": id, "kind": asked.kind, "permissions": asked.permissions, "allow": allow });
    let audited = elyd.audit(&caller, ACTION, &asked.skill, &detail.to_string());
    let allowed = allow && audited.is_ok();
    info!(
        "elyd: confirmation {id}, the {} of {}, is {}",
        asked.kind,
        asked.skill,
        if allowed { "allowed" } else { "refused" }
    );
    if asked.answer.send(allowed).is_err() {
        error!("elyd: confirmation {id} was answered after its asker ended");
    }
    audited
}

/// The decision a confirmation's audit row records.
pub fn decision(allowed: bool) -> &'static str {
    if allowed { "confirmed" } else { "refused" }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{Access, Flags};

    #[test]
    fn a_first_run_lists_every_permission_of_the_manifest_in_order() {
        let permissions = Permissions {
            files: Access {
                read: vec!["$CWD".into()],
                write: vec!["$HOME/out".into()],
            },
            programs: vec!["git".into(), "bash".into()],
            network: true,
            memory: Access {
                read: vec!["terminal".into()],
                write: vec!["documents".into()],
            },
            intents: Flags {
                read: true,
                write: true,
            },
        };
        assert_eq!(
            listed(&permissions),
            [
                "files.read:$CWD",
                "files.write:$HOME/out",
                "programs:git",
                "programs:bash",
                "network",
                "memory.read:terminal",
                "memory.write:documents",
                "intents.read",
                "intents.write",
            ]
        );
        assert!(listed(&Permissions::default()).is_empty());
    }

    #[test]
    fn a_shell_leaving_refuses_only_what_it_was_asked() {
        let confirmations = Confirmations::default();
        let mut answered = Vec::new();
        for (id, shell) in [("a", ":1.7"), ("b", ":1.8"), ("c", ":1.7")] {
            let (answer, waiting) = oneshot::channel();
            confirmations.pending().insert(
                id.to_owned(),
                Pending {
                    skill: "notes".into(),
                    kind: "beyond".into(),
                    permissions: vec!["programs:curl".into()],
                    shell: OwnedUniqueName::try_from(shell).unwrap(),
                    answer,
                },
            );
            answered.push((id, waiting));
        }
        confirmations.left(":1.7");
        let mut kept: Vec<String> = confirmations.pending().keys().cloned().collect();
        kept.sort();
        assert_eq!(kept, ["b"]);
        let told: Vec<(&str, Option<bool>)> = (answered.iter_mut())
            .map(|(id, waiting)| (*id, waiting.try_recv().unwrap()))
            .collect();
        assert_eq!(told, [("a", Some(false)), ("b", None), ("c", Some(false))]);
    }
}
