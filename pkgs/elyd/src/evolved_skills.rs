//! The trial part of the evolved layer of Skills (PRD 3 L3, docs/skills.md section 4, TASKS.md D67): a flow of terminal commands repeated at least `TIMES` times is drafted as a Skill under `/ely/skills/evolved/trial`, which `Skills.List` lists and `Skills.Run` runs once checked again.

use crate::bus::Error;
use crate::generations::{self, on};
use crate::permissions::{Access, Permissions};
use crate::store::{self, Logged, SKILLS};
use crate::user_skills::{self, Recorded, Row, Runnable, archive, declared, hex, own, utf8};
use log::{error, info};
use rusqlite::{TransactionBehavior, params};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

/// Under `/ely`: the trial area (docs/ely-data.md section 7).
pub const TRIAL: &str = "skills/evolved/trial";
const STAGING: &str = "skills/evolved";
const VERSION: &str = "0.1.0";
/// A flow is 2 to 5 commands, each at most `GAP` milliseconds after the one before.
const STEPS: std::ops::RangeInclusive<usize> = 2..=5;
const GAP: i64 = 10 * 60 * 1000;
const TIMES: usize = 3;

#[derive(Deserialize)]
struct Step {
    cwd: String,
    command: String,
    exit: i32,
}

/// Whether `part` runs inside `whole`.
fn inside(part: &[String], whole: &[String]) -> bool {
    whole.windows(part.len()).any(|window| window == part)
}

/// The flows `entries` repeat: per application, runs of `STEPS` commands that exit 0 in one working directory, each within `GAP` of the one before, whose texts recur without overlapping at least `TIMES` times; longer flows first, a part of a chosen flow left out.
pub fn flows(entries: &[Logged]) -> Result<Vec<Vec<String>>, Error> {
    let mut apps: BTreeMap<&str, Vec<(i64, Step)>> = BTreeMap::new();
    for entry in entries.iter().filter(|entry| entry.kind == "terminal") {
        let step: Step = serde_json::from_str(&entry.body).map_err(|e| {
            Error::failed(format!(
                "the terminal entry {} is none ({})",
                entry.reference,
                crate::intents::shape(&e)
            ))
        })?;
        apps.entry(&entry.app).or_default().push((entry.ts, step));
    }
    let mut chosen: Vec<Vec<String>> = Vec::new();
    for length in STEPS.rev() {
        let mut counted: BTreeMap<Vec<String>, usize> = BTreeMap::new();
        for steps in apps.values() {
            let mut free: BTreeMap<Vec<String>, usize> = BTreeMap::new();
            for (at, window) in steps.windows(length).enumerate() {
                let flow = window.iter().all(|(_, step)| step.exit == 0)
                    && window.iter().all(|(_, step)| step.cwd == window[0].1.cwd)
                    && window.windows(2).all(|pair| pair[1].0 - pair[0].0 <= GAP);
                if !flow {
                    continue;
                }
                let commands: Vec<String> = window
                    .iter()
                    .map(|(_, step)| step.command.clone())
                    .collect();
                let next = free.entry(commands.clone()).or_default();
                if at >= *next {
                    *next = at + length;
                    *counted.entry(commands).or_default() += 1;
                }
            }
        }
        for (commands, times) in counted {
            if times >= TIMES && !chosen.iter().any(|flow| inside(&commands, flow)) {
                chosen.push(commands);
            }
        }
    }
    Ok(chosen)
}

/// The name of the Skill drafted from `commands`.
pub fn name(commands: &[String]) -> String {
    format!("flow-{}", &hex(&Sha256::digest(commands.join("\n")))[..8])
}

/// The least a flow needs: `sh` and the first word of each part of each command, in `$CWD`, without network, memory or intents.
pub fn manifest(commands: &[String]) -> Permissions {
    let mut programs = BTreeSet::from(["sh".to_owned()]);
    for command in commands {
        let parts = command.replace("&&", ";").replace("||", ";");
        for part in parts.split(['|', ';']) {
            if let Some(word) = part.split_whitespace().next() {
                programs.insert(word.rsplit('/').next().unwrap_or(word).to_owned());
            }
        }
    }
    let cwd = vec!["$CWD".to_owned()];
    Permissions {
        files: Access {
            read: cwd.clone(),
            write: cwd,
        },
        programs: programs.into_iter().collect(),
        ..Permissions::default()
    }
}

/// The `SKILL.md` and `scripts/run` of the Skill drafted from `commands`.
pub fn files(commands: &[String]) -> Result<(String, String), Error> {
    let description: String = commands.join("; ").chars().take(1024).collect();
    let ely = serde_json::json!({"version": VERSION, "permissions": manifest(commands)});
    let quoted = |text: &str| {
        serde_json::to_string(text).map_err(|e| Error::failed(format!("quoting {text:?}: {e}")))
    };
    let skill = format!(
        "---\nname: {}\ndescription: {}\nmetadata:\n  ely: {}\n---\n",
        name(commands),
        quoted(&description)?,
        quoted(&ely.to_string())?
    );
    Ok((
        skill,
        format!("#!/bin/sh\nset -e\n{}\n", commands.join("\n")),
    ))
}

fn written(path: &Path, text: &str) -> Result<(), Error> {
    std::fs::write(path, text)
        .map_err(|e| Error::failed(format!("writing {}: {e}", path.display())))
}

/// Puts the Skill drafted from `commands` into the trial area, records it and has `audit` write its row before the record commits.
fn put(
    root: &Path,
    commands: &[String],
    now: i64,
    audit: &impl Fn(&str, &str) -> Result<(), Error>,
) -> Result<(), Error> {
    let name = name(commands);
    let staging = root.join(STAGING).join(format!(".{name}"));
    let trial = root.join(TRIAL).join(&name);
    std::fs::create_dir_all(staging.join("scripts"))
        .map_err(|e| Error::failed(format!("creating {}: {e}", staging.display())))?;
    let (skill, script) = files(commands)?;
    written(&staging.join("SKILL.md"), &skill)?;
    let run = staging.join("scripts/run");
    written(&run, &script)?;
    std::fs::set_permissions(&run, std::fs::Permissions::from_mode(0o700))
        .map_err(|e| Error::failed(format!("setting the mode of {}: {e}", run.display())))?;
    own(&staging).map_err(Error::failed)?;
    let nar = archive(&staging)?;
    let declared = declared(&skill).map_err(Error::failed)?;
    std::fs::create_dir_all(root.join(TRIAL))
        .map_err(|e| Error::failed(format!("creating the trial area: {e}")))?;
    std::fs::rename(&staging, &trial)
        .map_err(|e| Error::failed(format!("moving {} into the trial area: {e}", name)))?;
    let recorded = record(root, &name, &declared.sha256, &nar, now, || {
        let detail = serde_json::json!({"commands": commands, "permissions": declared.permissions});
        audit(&name, &detail.to_string())
    });
    if let Err(e) = recorded {
        std::fs::remove_dir_all(&trial)
            .map_err(|r| Error::failed(format!("removing {} after {e}: {r}", trial.display())))?;
        return Err(e);
    }
    info!(
        "elyd: drafted the Skill {name} from a flow of {} commands",
        commands.len()
    );
    Ok(())
}

fn record(
    root: &Path,
    name: &str,
    permissions: &str,
    nar: &[u8],
    now: i64,
    audit: impl FnOnce() -> Result<(), Error>,
) -> Result<(), Error> {
    let generation = store::current_generation(root, now).map_err(Error::failed)?;
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    let failed =
        |e: rusqlite::Error| Error::failed(format!("{}: recording {name}: {e}", path.display()));
    let mut conn = SKILLS.open(&path).map_err(Error::failed)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(failed)?;
    tx.execute(
        "INSERT INTO skills (name, layer, state, version, nar_sha256, permissions_sha256, signer, first_run_confirmed, installed_at, generation)
         VALUES (?1, 'evolved', 'trial', ?2, ?3, ?4, NULL, 0, ?5, ?6)",
        params![name, VERSION, hex(&Sha256::digest(nar)), permissions, now, generation],
    )
    .map_err(failed)?;
    audit()?;
    tx.commit().map_err(failed)
}

/// Drafts each repeated flow of the journal whose name `skills.sqlite` does not hold yet, while L3 is on; the names drafted. `audit` writes elyd's own row for each.
pub fn draft(
    root: &Path,
    now: i64,
    audit: impl Fn(&str, &str) -> Result<(), Error>,
) -> Result<Vec<String>, Error> {
    if !on(&generations::open(root)?, "L3")? {
        return Ok(Vec::new());
    }
    let entries = store::logged(&root.join("journal")).map_err(Error::failed)?;
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    let known: BTreeSet<String> = SKILLS
        .open(&path)
        .map_err(Error::failed)?
        .prepare("SELECT name FROM skills")
        .and_then(|mut statement| statement.query_map([], |row| row.get(0))?.collect())
        .map_err(|e| Error::failed(format!("{}: reading the Skills: {e}", path.display())))?;
    let mut drafted = Vec::new();
    for commands in flows(&entries)? {
        if known.contains(&name(&commands)) {
            continue;
        }
        put(root, &commands, now, &audit)?;
        drafted.push(name(&commands));
    }
    Ok(drafted)
}

fn dir(root: &Path, name: &str) -> PathBuf {
    root.join(TRIAL).join(name)
}

/// Checks the evolved Skill `recorded` again and returns its manifest and NAR: a trial one's directory packs to the recorded NAR and its `SKILL.md` declares its name and the recorded manifest; an accepted one's also verifies with the local key (docs/skills.md section 5).
pub fn load(root: &Path, recorded: &Recorded) -> Result<(Permissions, Vec<u8>), Error> {
    let (name, nar, permissions, manifest) = if recorded.state == "active" {
        let key = crate::promote::local_key(root)?
            .ok_or_else(|| Error::Denied("there is no local key".to_owned()))?;
        let accepted = root.join(crate::promote::ACCEPTED);
        let signature = utf8(&accepted.join(format!("{}.minisig", recorded.name)))?;
        let (vouched, manifest, nar) =
            user_skills::checked(&[key], &accepted.join(&recorded.name), &signature)?;
        (vouched.name, nar, vouched.permissions, manifest)
    } else {
        let dir = dir(root, &recorded.name);
        let nar = archive(&dir)?;
        let declared = declared(&utf8(&dir.join("SKILL.md"))?).map_err(Error::Denied)?;
        (declared.name, nar, declared.sha256, declared.permissions)
    };
    let measured = hex(&Sha256::digest(&nar));
    if name != recorded.name
        || measured != recorded.nar_sha256
        || permissions != recorded.permissions
    {
        return Err(Error::Denied(format!(
            "it is {name} with NAR sha256 {measured} and permissions {permissions}, not the recorded {}, {} and {}",
            recorded.name, recorded.nar_sha256, recorded.permissions
        )));
    }
    Ok((manifest, nar))
}

/// The recorded evolved Skills on trial or accepted, `name`'s alone when given.
pub fn recorded(root: &Path, now: i64, name: Option<&str>) -> Result<Vec<Recorded>, Error> {
    let mut recorded = user_skills::recorded(root, now, "evolved", name)?;
    recorded.retain(|recorded| ["trial", "active"].contains(&recorded.state.as_str()));
    Ok(recorded)
}

/// `(name, layer, state, first_run_confirmed, system)` of each trial or accepted Skill that checks out again; one that does not is left out, logged and passed to `denied` with the reason.
pub fn list(
    root: &Path,
    now: i64,
    mut denied: impl FnMut(&str, &str) -> Result<(), Error>,
) -> Result<Vec<Row>, Error> {
    let mut listed = Vec::new();
    for recorded in recorded(root, now, None)? {
        match load(root, &recorded) {
            Ok(_) => listed.push((
                recorded.name,
                "evolved".to_owned(),
                recorded.state,
                recorded.confirmed,
                false,
            )),
            Err(Error::Denied(reason)) => {
                error!(
                    "elyd: the evolved Skill {} does not load: {reason}",
                    recorded.name
                );
                denied(&recorded.name, &reason)?;
            }
            Err(e) => return Err(e),
        }
    }
    Ok(listed)
}

/// The trial or accepted Skill `name`, `None` when there is none; one that does not check out again is `Denied`.
pub fn runnable(root: &Path, name: &str, now: i64) -> Result<Option<Runnable>, Error> {
    let Some(recorded) = recorded(root, now, Some(name))?.pop() else {
        return Ok(None);
    };
    let (permissions, nar) = load(root, &recorded)?;
    Ok(Some(Runnable {
        permissions,
        nar,
        confirmed: recorded.confirmed,
        sha256: recorded.permissions,
    }))
}

#[cfg(test)]
#[path = "evolved_skills_tests.rs"]
mod tests;
