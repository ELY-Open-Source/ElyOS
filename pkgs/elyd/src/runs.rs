//! Skill runs under way and the registered `ely-shell` and `ely-agent` connections (docs/elyd.md sections 2 and 3, TASKS.md D61): `Skills.Run` hands a run to the registered `ely-agent`, whose `RunDone` ends it.

use crate::bus::{Caller, Elyd, Error, now_ms};
use crate::permissions::Permissions;
use crate::store::{self, Entry};
use log::{error, info};
use std::collections::HashMap;
use std::sync::Mutex;
use zbus::message::Header;
use zbus::names::{BusName, OwnedUniqueName};

/// A run handed to `ely-agent`.
pub struct Run {
    pub skill: String,
    /// The connection that asked for it, which `RunFinished` goes to, and its application, which the audit row names.
    pub caller: OwnedUniqueName,
    pub app: String,
    pub agent: OwnedUniqueName,
    pub input: String,
    pub cwd: String,
    pub scopes: Vec<String>,
}

#[derive(Default)]
pub struct Runs {
    under_way: Mutex<HashMap<String, Run>>,
    registered: Mutex<HashMap<String, OwnedUniqueName>>,
}

/// The scopes a run holds under `permissions`: its memory categories and intents, nothing else (TASKS.md D61).
pub fn scopes(permissions: &Permissions) -> Vec<String> {
    let mut scopes: Vec<String> = (permissions.memory.read.iter())
        .map(|category| format!("memory.read:{category}"))
        .chain((permissions.memory.write.iter()).map(|category| format!("memory.write:{category}")))
        .collect();
    if permissions.intents.read {
        scopes.push("intents.read".to_owned());
    }
    if permissions.intents.write {
        scopes.push("intents.write".to_owned());
    }
    scopes
}

impl Runs {
    /// The caller in the unit of `run`: the run's Skill with its scopes, or `unknown` when the run is not under way.
    pub fn caller(&self, run: &str, uid: Option<u32>) -> Caller {
        match self.runs().get(run) {
            Some(under_way) => Caller {
                uid,
                app: format!("skill:{}:{run}", under_way.skill),
                scopes: under_way.scopes.clone(),
            },
            None => {
                info!("elyd: a caller runs in the unit of run {run}, which is not under way");
                Caller::unknown(uid)
            }
        }
    }

    fn runs(&self) -> std::sync::MutexGuard<'_, HashMap<String, Run>> {
        self.under_way
            .lock()
            .expect("no thread panics holding the runs")
    }

    /// Puts `run` under way, unless its `ely-agent` already left the bus: checked under the runs' lock, which ending a departed agent's runs also takes, so the run is either refused here or ended there.
    pub fn start(&self, elyd: &Elyd, id: String, run: Run) -> Result<(), Error> {
        let mut runs = self.runs();
        if !on_bus(elyd, &run.agent)? {
            return Err(Error::failed(format!(
                "ely-agent left the bus before run {id} was handed to it"
            )));
        }
        runs.insert(id, run);
        Ok(())
    }

    /// Takes `id` back when it could not be handed over; `None` when something else already ended it.
    pub fn abandon(&self, id: &str) -> Option<Run> {
        self.runs().remove(id)
    }

    /// The Skill of `id` when `agent` was handed it.
    fn handed(&self, id: &str, agent: &str) -> Option<String> {
        (self.runs().get(id))
            .filter(|run| run.agent.as_str() == agent)
            .map(|run| run.skill.clone())
    }

    /// Takes `id` when `agent` was handed it: whoever takes a run ends it.
    fn take(&self, id: &str, agent: &str) -> Option<Run> {
        let mut runs = self.runs();
        if runs.get(id)?.agent.as_str() != agent {
            return None;
        }
        runs.remove(id)
    }

    /// Takes every run `which` picks.
    fn end(&self, which: impl Fn(&Run) -> bool) -> Vec<(String, Run)> {
        let mut runs = self.runs();
        let ended: Vec<String> = (runs.iter())
            .filter(|(_, run)| which(run))
            .map(|(id, _)| id.clone())
            .collect();
        (ended.into_iter())
            .filter_map(|id| runs.remove(&id).map(|run| (id, run)))
            .collect()
    }

    /// The connection `app` registered last; `start` checks it is still on the bus.
    pub fn registered(&self, app: &str) -> Option<OwnedUniqueName> {
        (self
            .registered
            .lock()
            .expect("no thread panics holding the registrations"))
        .get(app)
        .cloned()
    }
}

/// The exit code of a run elyd ended: its `ely-agent` left the bus, or `Evolution.Wipe` cancelled it (docs/elyd.md section 3).
pub const ENDED: i32 = -1;

fn on_bus(elyd: &Elyd, name: &OwnedUniqueName) -> Result<bool, Error> {
    (elyd.lookups.name_has_owner(BusName::Unique(name.as_ref())))
        .map_err(|e| Error::failed(format!("asking the bus whether {name} is on it: {e}")))
}

/// Ends the runs `which` picks with `ENDED` and `output`, auditing each with its input when `audit` is set, and tells each caller.
pub async fn end(
    elyd: &Elyd,
    connection: &zbus::Connection,
    which: impl Fn(&Run) -> bool,
    output: &str,
    audit: bool,
) {
    for (id, run) in elyd.runs.end(which) {
        info!("elyd: ended run {id} of {}: {output}", run.skill);
        if let Err(e) = conclude(elyd, connection, &id, run, ENDED, output, audit).await {
            error!("elyd: {e:?}");
        }
    }
}

/// Ends `run`, which the caller took: audits its end as the asking application's `Skills.Run` and journals it with its result signal when `audit` is set, and sends `RunFinished` even when that fails, returning the failure.
async fn conclude(
    elyd: &Elyd,
    connection: &zbus::Connection,
    id: &str,
    run: Run,
    exit: i32,
    output: &str,
    audit: bool,
) -> Result<(), Error> {
    let audited = if audit {
        let asking = Caller {
            uid: Some(elyd.owner),
            app: run.app.clone(),
            scopes: Vec::new(),
        };
        let detail =
            serde_json::json!({ "run": id, "input": run.input, "cwd": run.cwd, "exit": exit });
        let entry = Entry {
            ts: now_ms(),
            session: String::new(),
            app: run.app.clone(),
            kind: "skill_run".to_owned(),
            route: None,
            model: None,
            body: serde_json::json!({ "run": id, "skill": run.skill, "input": run.input, "cwd": run.cwd, "exit": exit }).to_string(),
        };
        let signal = if exit == 0 { "succeeded" } else { "failed" };
        elyd.append(
            &asking,
            "Skills.Run",
            &run.skill,
            "allowed",
            &detail.to_string(),
        )
        .map_err(|e| Error::failed(format!("the end of run {id} is not audited: {e:?}")))
        .and_then(|()| {
            store::append_signalled(&elyd.root.join("journal"), &entry, signal)
                .map_err(|e| Error::failed(format!("the end of run {id} is not journaled: {e}")))
        })
    } else {
        Ok(())
    };
    finished(connection, run.caller, id, exit, output).await?;
    audited
}

/// Sends `RunFinished` of `id` to `caller`.
async fn finished(
    connection: &zbus::Connection,
    caller: OwnedUniqueName,
    id: &str,
    exit: i32,
    output: &str,
) -> Result<(), Error> {
    let emitter = zbus::object_server::SignalEmitter::new(connection, crate::chat::PATH)
        .map(|emitter| emitter.set_destination(caller.into()))
        .map_err(|e| Error::failed(format!("addressing RunFinished of run {id}: {e}")))?;
    crate::skills::Skills::run_finished(&emitter, id, exit, output)
        .await
        .map_err(|e| Error::failed(format!("sending RunFinished of run {id}: {e}")))
}

/// The sender of `header`, which the bus always gives a method call.
fn sender(header: &Header<'_>) -> Result<OwnedUniqueName, Error> {
    (header.sender())
        .map(|sender| sender.to_owned().into())
        .ok_or_else(|| Error::failed("a call came without a sender".to_owned()))
}

/// `Agent.Register`: the caller becomes its application's connection, unless a registered one is still on the bus.
pub fn register(elyd: &Elyd, header: &Header<'_>) -> Result<(), Error> {
    const ACTION: &str = "Agent.Register";
    let caller = elyd.caller(header);
    if caller.uid != Some(elyd.owner) || !matches!(caller.app.as_str(), "ely-shell" | "ely-agent") {
        let reason = format!(
            "{} (UID {:?}) is not the owner's ely-shell or ely-agent",
            caller.app, caller.uid
        );
        return Err(elyd.deny(&caller, ACTION, "", reason));
    }
    let name = sender(header)?;
    let mut registered =
        (elyd.runs.registered.lock()).expect("no thread panics holding the registrations");
    if let Some(earlier) = registered.get(&caller.app)
        && on_bus(elyd, earlier)?
    {
        let reason = format!("{} is registered as {earlier}", caller.app);
        return Err(elyd.deny(&caller, ACTION, "", reason));
    }
    elyd.audit(&caller, ACTION, "", name.as_str())?;
    info!("elyd: {} registered as {name}", caller.app);
    registered.insert(caller.app, name);
    Ok(())
}

/// `Agent.RunDone`: takes a run `ely-agent` was handed, audits it and the caller's `Skills.Run`, and tells the caller even when an audit fails.
pub async fn done(
    elyd: &Elyd,
    connection: &zbus::Connection,
    header: &Header<'_>,
    id: &str,
    exit: i32,
    output: &str,
) -> Result<(), Error> {
    const ACTION: &str = "Agent.RunDone";
    let caller = elyd.caller(header);
    let agent = sender(header)?;
    let Some(run) = elyd.runs.take(id, agent.as_str()) else {
        let reason = format!("{agent} was not handed run {id}, or it ended");
        return Err(elyd.deny(&caller, ACTION, id, reason));
    };
    info!("elyd: run {id} of {} ended with {exit}", run.skill);
    let audited = elyd.audit(&caller, ACTION, id, &exit.to_string());
    let concluded = conclude(elyd, connection, id, run, exit, output, true).await;
    audited.and(concluded)
}

/// `Agent.RequestPermission`: a permission outside a run's manifest needs the user's confirmation in the registered shell; the answer is audited (docs/elyd.md section 3, TASKS.md D63).
pub async fn request(
    elyd: &std::sync::Arc<Elyd>,
    connection: &zbus::Connection,
    header: &Header<'_>,
    id: &str,
    permission: &str,
) -> Result<bool, Error> {
    let caller = elyd.caller(header);
    let agent = sender(header)?;
    let Some(skill) = elyd.runs.handed(id, agent.as_str()) else {
        let reason = format!("{agent} was not handed run {id}");
        return Err(elyd.deny(&caller, "Agent.RequestPermission", id, reason));
    };
    let permissions = [permission.to_owned()];
    let allowed = match crate::confirm::ask(elyd, connection, &skill, "beyond", &permissions).await
    {
        Ok(allowed) => allowed,
        Err(e) => {
            let detail =
                serde_json::json!({ "run": id, "permission": permission, "error": e.to_string() });
            elyd.audit(
                &caller,
                "Agent.RequestPermission",
                &skill,
                &detail.to_string(),
            )?;
            return Err(e);
        }
    };
    let detail = serde_json::json!({ "run": id, "permission": permission });
    let decision = crate::confirm::decision(allowed);
    elyd.append(
        &caller,
        "Agent.RequestPermission",
        &skill,
        decision,
        &detail.to_string(),
    )?;
    info!("elyd: {decision} {permission} to run {id} of {skill}");
    Ok(allowed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bus::refusal;
    use crate::permissions::{Access, Flags};
    use proptest::prelude::*;

    const CATEGORIES: [&str; 3] = ["terminal", "chat", "files"];

    fn categories() -> impl Strategy<Value = Vec<String>> {
        proptest::sample::subsequence(CATEGORIES.to_vec(), 0..=3)
            .prop_map(|chosen| chosen.into_iter().map(str::to_owned).collect())
    }

    #[derive(Clone, Debug)]
    enum Step {
        Done(usize, usize),
        Left(usize),
        Abandoned(usize),
    }

    fn step() -> impl Strategy<Value = Step> {
        prop_oneof![
            (0..4usize, 0..2usize).prop_map(|(run, agent)| Step::Done(run, agent)),
            (0..2usize).prop_map(Step::Left),
            (0..4usize).prop_map(Step::Abandoned),
        ]
    }

    fn agent(index: usize) -> OwnedUniqueName {
        OwnedUniqueName::try_from(format!(":1.{}", index + 10)).unwrap()
    }

    proptest! {
        #[test]
        fn each_run_is_taken_once_whatever_order_its_ends_come_in(steps in proptest::collection::vec(step(), 0..24)) {
            let runs = Runs::default();
            for index in 0..4 {
                let run = Run {
                    skill: "s".to_owned(),
                    caller: agent(9),
                    app: "a".to_owned(),
                    agent: agent(index % 2),
                    input: String::new(),
                    cwd: String::new(),
                    scopes: Vec::new(),
                };
                runs.runs().insert(index.to_string(), run);
            }
            let mut taken = [0; 4];
            for step in steps {
                let took: Vec<String> = match step {
                    Step::Done(index, by) => {
                        let run = runs.take(&index.to_string(), agent(by).as_str());
                        prop_assert!(run.as_ref().is_none_or(|run| run.agent == agent(by)));
                        run.map(|_| index.to_string()).into_iter().collect()
                    }
                    Step::Left(by) => runs.end(|run| run.agent == agent(by)).into_iter().map(|(id, _)| id).collect(),
                    Step::Abandoned(index) => runs.abandon(&index.to_string()).map(|_| index.to_string()).into_iter().collect(),
                };
                for id in took {
                    taken[id.parse::<usize>().unwrap()] += 1;
                }
            }
            for (id, _) in runs.end(|_| true) {
                taken[id.parse::<usize>().unwrap()] += 1;
            }
            prop_assert_eq!(taken, [1; 4]);
        }

        #[test]
        fn a_run_holds_only_the_memory_categories_and_intents_of_its_manifest(
            read in categories(),
            write in categories(),
            intents_read: bool,
            intents_write: bool,
            network: bool,
        ) {
            let permissions = Permissions {
                files: Access { read: vec!["$CWD".to_owned()], write: vec!["$HOME".to_owned()] },
                programs: vec!["bash".to_owned()],
                network,
                memory: Access { read: read.clone(), write: write.clone() },
                intents: Flags { read: intents_read, write: intents_write },
            };
            let run = Caller { uid: Some(1000), app: "skill:s:r".to_owned(), scopes: scopes(&permissions) };
            let mut asked: Vec<(String, bool)> = CATEGORIES
                .iter()
                .flat_map(|category| [
                    (format!("memory.read:{category}"), read.iter().any(|c| c == category)),
                    (format!("memory.write:{category}"), write.iter().any(|c| c == category)),
                ])
                .collect();
            asked.push(("intents.read".to_owned(), intents_read));
            asked.push(("intents.write".to_owned(), intents_write));
            for other in ["index.write", "skills.run", "terminal.write", "chat", "files.read", "network"] {
                asked.push((other.to_owned(), false));
            }
            for (scope, held) in asked {
                prop_assert_eq!(refusal(1000, &run, &scope).is_none(), held, "{}", scope);
            }
        }
    }
}
