//! Promoting a trial Skill (PRD 3 L3, docs/skills.md sections 4 and 5, TASKS.md D67 (6)): a trial Skill with a succeeded run is signed with the local key, moved to `/ely/skills/evolved/accepted` and committed as a generation; rolling that generation back moves it to the trial area again.

use crate::bus::{Error, now_ms};
use crate::evolved_skills::{self, TRIAL};
use crate::generations::{self, on, sql};
use crate::store::{self, Logged, SKILLS};
use crate::user_skills::{self, Key, Vouched, declared, utf8};
use log::{error, info};
use minisign::{KeyPair, PublicKeyBox, SecretKeyBox};
use rusqlite::{TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::io::Cursor;
use std::path::{Path, PathBuf};

/// Under `/ely` (docs/ely-data.md section 7).
pub const ACCEPTED: &str = "skills/evolved/accepted";
const SECRET: &str = "skills/keys/local-skills.key";
const PUBLIC: &str = "skills/keys/local-skills.pub";

/// What a `skill:<name>` change records of the Skill before and after it.
#[derive(Debug, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Promoted {
    pub state: String,
    pub nar_sha256: String,
}

fn io(what: String, e: std::io::Error) -> Error {
    Error::failed(format!("{what}: {e}"))
}

fn minisign(what: &str, e: minisign::PError) -> Error {
    Error::failed(format!("{what}: {e}"))
}

fn private(path: &Path) -> Result<(), Error> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))
        .map_err(|e| io(format!("setting the mode of {}", path.display()), e))
}

fn present(path: &Path) -> Result<bool, Error> {
    path.try_exists()
        .map_err(|e| io(format!("reading {}", path.display()), e))
}

/// The local key pair, made anew unless both halves are there; a Skill signed with a key that is gone needs promoting again (docs/skills.md section 5).
fn pair(root: &Path) -> Result<(minisign::PublicKey, minisign::SecretKey), Error> {
    let (secret, public) = (root.join(SECRET), root.join(PUBLIC));
    if !(present(&secret)? && present(&public)?) {
        let made = KeyPair::generate_unencrypted_keypair(minisign::KeyAlgorithm::Ed25519)
            .map_err(|e| minisign("making the local key pair", e))?;
        let boxed = made
            .sk
            .to_box(None)
            .map_err(|e| minisign("boxing the local secret key", e))?;
        let public_box = made
            .pk
            .to_box()
            .map_err(|e| minisign("boxing the local public key", e))?;
        std::fs::create_dir_all(root.join("skills/keys"))
            .map_err(|e| io("creating the key directory".to_owned(), e))?;
        for (path, text) in [
            (&secret, boxed.to_string()),
            (&public, public_box.to_string()),
        ] {
            let staged = path.with_extension("new");
            std::fs::write(&staged, text)
                .map_err(|e| io(format!("writing {}", staged.display()), e))?;
            private(&staged)?;
            std::fs::rename(&staged, path)
                .map_err(|e| io(format!("writing {}", path.display()), e))?;
        }
        info!("elyd: made a new local Skill key pair");
    }
    let sk = SecretKeyBox::from_string(&utf8(&secret)?)
        .and_then(SecretKeyBox::into_unencrypted_secret_key)
        .map_err(|e| minisign("reading the local secret key", e))?;
    let pk = PublicKeyBox::from_string(&utf8(&public)?)
        .and_then(|boxed| boxed.into_public_key())
        .map_err(|e| minisign("reading the local public key", e))?;
    Ok((pk, sk))
}

/// The local public key accepted Skills are checked with, `None` while there is none.
pub fn local_key(root: &Path) -> Result<Option<Key>, Error> {
    let public = root.join(PUBLIC);
    if !present(&public)? {
        return Ok(None);
    }
    user_skills::key(&utf8(&public)?)
        .map(Some)
        .map_err(|e| Error::failed(format!("{}: {e}", public.display())))
}

/// Whether a run of the Skill `name` ended `succeeded` (docs/ely-data.md section 4).
pub fn tested(entries: &[Logged], name: &str) -> Result<bool, Error> {
    #[derive(Deserialize)]
    struct Run {
        skill: String,
    }
    #[derive(Deserialize)]
    struct Signal {
        entry: String,
        signal: String,
    }
    let shape = |reference: &str, e: serde_json::Error| {
        Error::failed(format!(
            "the entry {reference} is none ({})",
            crate::intents::shape(&e)
        ))
    };
    let mut runs = std::collections::HashSet::new();
    for entry in entries {
        match entry.kind.as_str() {
            "skill_run" => {
                let run: Run =
                    serde_json::from_str(&entry.body).map_err(|e| shape(&entry.reference, e))?;
                if run.skill == name {
                    runs.insert(entry.reference.as_str());
                }
            }
            "signal" => {
                let signal: Signal =
                    serde_json::from_str(&entry.body).map_err(|e| shape(&entry.reference, e))?;
                if signal.signal == "succeeded" && runs.contains(signal.entry.as_str()) {
                    return Ok(true);
                }
            }
            _ => {}
        }
    }
    Ok(false)
}

fn places(root: &Path, name: &str) -> (PathBuf, PathBuf, PathBuf) {
    (
        root.join(TRIAL).join(name),
        root.join(ACCEPTED).join(name),
        root.join(ACCEPTED).join(format!("{name}.minisig")),
    )
}

fn moved(from: &Path, to: &Path) -> Result<(), Error> {
    std::fs::rename(from, to)
        .map_err(|e| io(format!("moving {} to {}", from.display(), to.display()), e))
}

/// Promotes the trial Skill `name` once it checks out again and has a succeeded run, while L3 is on: signs it, moves it to the accepted area and commits it as a generation, `audit` writing its rows with the generation, its summary and what the signature vouches for before anything commits; the generation.
pub fn promote(
    root: &Path,
    name: &str,
    audit: impl FnOnce(i64, &str, &Vouched) -> Result<(), Error>,
) -> Result<i64, Error> {
    let now = now_ms();
    if !on(&generations::open(root)?, "L3")? {
        return Err(Error::Invalid("L3 is off".to_owned()));
    }
    let recorded = evolved_skills::recorded(root, now, Some(name))?
        .into_iter()
        .find(|recorded| recorded.state == "trial")
        .ok_or_else(|| Error::NotFound(format!("no trial Skill {name}")))?;
    let (_, nar) = evolved_skills::load(root, &recorded)?;
    if !tested(
        &store::logged(&root.join("journal")).map_err(Error::failed)?,
        name,
    )? {
        return Err(Error::Invalid(format!("{name} has no succeeded run")));
    }
    let (trial, accepted, signature) = places(root, name);
    let skill = declared(&utf8(&trial.join("SKILL.md"))?).map_err(Error::Denied)?;
    let (pk, sk) = pair(root)?;
    let comment = format!(
        "name={name} version={} permissions={}",
        skill.version, skill.sha256
    );
    let signed = minisign::sign(
        Some(&pk),
        &sk,
        Cursor::new(&nar),
        Some(&comment),
        Some("ElyOS local Skill"),
    )
    .map_err(|e| minisign(&format!("signing {name}"), e))?;
    let vouched = Vouched {
        name: name.to_owned(),
        version: skill.version,
        permissions: skill.sha256,
        signer: local_key(root)?
            .ok_or_else(|| Error::failed("the local public key is gone".to_owned()))?
            .id,
    };
    std::fs::create_dir_all(root.join(ACCEPTED))
        .map_err(|e| io("creating the accepted area".to_owned(), e))?;
    let committed = std::fs::write(&signature, signed.to_string())
        .map_err(|e| io(format!("writing {}", signature.display()), e))
        .and_then(|()| private(&signature))
        .and_then(|()| moved(&trial, &accepted))
        .and_then(|()| commit(root, &vouched, &recorded.nar_sha256, now, audit));
    if let Err(e) = &committed {
        error!("elyd: promoting the Skill {name} failed, putting it back on trial: {e}");
        if !present(&trial)? {
            moved(&accepted, &trial)?;
        }
        if present(&signature)? {
            std::fs::remove_file(&signature)
                .map_err(|e| io(format!("removing {}", signature.display()), e))?;
        }
    }
    let generation = committed?;
    info!("elyd: promoted the Skill {name} as generation {generation}");
    Ok(generation)
}

fn commit(
    root: &Path,
    vouched: &Vouched,
    nar_sha256: &str,
    now: i64,
    audit: impl FnOnce(i64, &str, &Vouched) -> Result<(), Error>,
) -> Result<i64, Error> {
    let name = &vouched.name;
    let mut conn = generations::open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    let current = generations::current(&tx)?;
    let next: i64 = tx
        .query_row(
            "SELECT COALESCE(MAX(id), 0) + 1 FROM generations",
            [],
            |row| row.get(0),
        )
        .map_err(sql)?;
    let summary = format!("skill {name}");
    let json = |state: &str| {
        serde_json::to_string(&Promoted {
            state: state.to_owned(),
            nar_sha256: nar_sha256.to_owned(),
        })
        .map_err(|e| Error::failed(format!("the change of skill:{name}: {e}")))
    };
    tx.execute(
        "UPDATE generations SET state = 'past' WHERE state = 'current'",
        [],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (?1, ?2, ?3, ?4, NULL, 'current')",
        params![next, current, now, summary],
    )
    .map_err(sql)?;
    tx.execute(
        "INSERT INTO changes (generation, layer, target, before, after) VALUES (?1, 'L3', ?2, ?3, ?4)",
        params![next, format!("skill:{name}"), json("trial")?, json("active")?],
    )
    .map_err(sql)?;
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    let failed =
        |e: rusqlite::Error| Error::failed(format!("{}: promoting {name}: {e}", path.display()));
    let mut skills = SKILLS.open(&path).map_err(Error::failed)?;
    let promoted = skills
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(failed)?;
    let drafted: i64 = promoted
        .query_row(
            "SELECT generation FROM skills WHERE layer = 'evolved' AND name = ?1 AND state = 'trial'",
            [name],
            |row| row.get(0),
        )
        .map_err(failed)?;
    promoted
        .execute(
            "UPDATE skills SET state = 'active', signer = ?2, generation = ?3 WHERE layer = 'evolved' AND name = ?1",
            params![name, vouched.signer, next],
        )
        .map_err(failed)?;
    audit(next, &summary, vouched)?;
    promoted.commit().map_err(failed)?;
    if let Err(e) = tx.commit() {
        error!(
            "elyd: committing generation {next} for the Skill {name} failed, putting its row back on trial: {e}"
        );
        skills
            .execute(
                "UPDATE skills SET state = 'trial', signer = NULL, generation = ?2 WHERE layer = 'evolved' AND name = ?1",
                params![name, drafted],
            )
            .map_err(failed)?;
        return Err(sql(e));
    }
    Ok(next)
}

/// Puts the Skill `name` back as a `skill:<name>` change's `before` records it, in a rollback to `to`: a promoted one back into the trial area, unsigned.
pub fn restore(root: &Path, name: &str, before: Option<&str>, to: i64) -> Result<(), Error> {
    let before: Promoted = before
        .map(serde_json::from_str)
        .transpose()
        .map_err(|e| Error::failed(format!("the change of skill:{name}: {e}")))?
        .ok_or_else(|| {
            Error::failed(format!("the change of skill:{name} has no state before it"))
        })?;
    if before.state != "trial" {
        return Err(Error::failed(format!(
            "skill:{name} was {} before, not trial",
            before.state
        )));
    }
    let (trial, accepted, signature) = places(root, name);
    let now = now_ms();
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    let mut skills = SKILLS.open(&path).map_err(Error::failed)?;
    let failed =
        |e: rusqlite::Error| Error::failed(format!("{}: demoting {name}: {e}", path.display()));
    let tx = skills
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(failed)?;
    tx.execute(
        "UPDATE skills SET state = 'trial', signer = NULL, nar_sha256 = ?2, generation = ?3 WHERE layer = 'evolved' AND name = ?1",
        params![name, before.nar_sha256, to],
    )
    .map_err(failed)?;
    moved(&accepted, &trial)?;
    std::fs::remove_file(&signature)
        .map_err(|e| io(format!("removing {}", signature.display()), e))?;
    tx.commit().map_err(failed)?;
    info!("elyd: the Skill {name} is back in the trial area");
    Ok(())
}

#[cfg(test)]
#[path = "promote_tests.rs"]
mod tests;
