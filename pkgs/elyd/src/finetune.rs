//! L4: a LoRA adapter of the chat model, trained on the evaluation cases while the machine is on AC power and idle (TASKS.md D68 (4), (5)).

use crate::bus::Error;
use crate::generations::{Case, on, sql};
use crate::models::{self, Declared, Models};
use crate::store;
use log::info;
use rusqlite::{Connection, OptionalExtension};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::process::Command;

/// Where the kernel lists the power supplies.
pub const POWER: &str = "/sys/class/power_supply";

/// The trainer, on elyd's `PATH` while `ely.ai.models.chat.base` is declared.
const PROGRAM: &str = "ely-finetune";

fn read(path: &Path) -> Result<String, String> {
    fs::read_to_string(path)
        .map(|text| text.trim().to_owned())
        .map_err(|e| format!("{}: {e}", path.display()))
}

/// Whether the machine is on AC power as systemd's `ConditionACPower` decides: a `Mains` supply online, or no `Mains` supply at all.
pub fn on_ac(supplies: &Path) -> Result<bool, String> {
    let listing = |e: std::io::Error| format!("{}: {e}", supplies.display());
    let mut mains = false;
    for entry in fs::read_dir(supplies).map_err(listing)? {
        let supply = entry.map_err(listing)?.path();
        if read(&supply.join("type"))? != "Mains" {
            continue;
        }
        mains = true;
        if read(&supply.join("online"))? == "1" {
            return Ok(true);
        }
    }
    Ok(!mains)
}

/// The first condition for training that does not hold, if any; `idle` is asked only once the ones before it hold.
pub fn unmet(
    conn: &Connection,
    models: &Models,
    supplies: &Path,
    cases: usize,
    idle: impl FnOnce() -> Result<bool, String>,
) -> Result<Option<String>, Error> {
    if !on(conn, "L4")? {
        return Ok(Some("L4 is off".to_owned()));
    }
    if models.chat.base.is_none() {
        return Ok(Some("ely.ai.models.chat.base is not declared".to_owned()));
    }
    if !on_ac(supplies).map_err(Error::failed)? {
        return Ok(Some("not on AC power".to_owned()));
    }
    if !idle().map_err(Error::failed)? {
        return Ok(Some("the sessions are not idle".to_owned()));
    }
    if cases < models.finetune.min_cases {
        return Ok(Some(format!(
            "{cases} evaluation cases, fewer than {}",
            models.finetune.min_cases
        )));
    }
    let pending: i64 = conn
        .query_row(
            "SELECT count(*) FROM proposals WHERE layer = 'L4' AND status = 'pending'",
            [],
            |row| row.get(0),
        )
        .map_err(sql)?;
    if pending > 0 {
        return Ok(Some(format!("{pending} L4 proposals are pending")));
    }
    Ok(None)
}

/// The training data: each case's input and the reply it expects.
pub fn data(cases: &[Case]) -> String {
    cases
        .iter()
        .map(|case| {
            format!(
                "{}\n",
                json!({"prompt": case.input, "reply": case.expected})
            )
        })
        .collect()
}

/// Trains an adapter on `data` from the Hugging Face directory `base`, working in `work`; the adapter's path.
pub fn train(base: &Path, data: &str, work: &Path) -> Result<PathBuf, String> {
    let cases = work.join("cases.jsonl");
    fs::write(&cases, data).map_err(|e| format!("{}: {e}", cases.display()))?;
    let output = work.join("adapter.gguf");
    let status = Command::new(PROGRAM)
        .arg(base)
        .arg(&cases)
        .arg(&output)
        .env("HOME", work)
        .status()
        .map_err(|e| format!("starting {PROGRAM}: {e}"))?;
    if !status.success() {
        return Err(format!("{PROGRAM} ended with {status}"));
    }
    Ok(output)
}

/// Copies the adapter at `trained` into `/ely/models`, records it for the chat model and rewrites the presets; its digest, or `None` when it is recorded already.
pub fn record(
    root: &Path,
    models: &Models,
    trained: &Path,
    now: i64,
) -> Result<Option<String>, String> {
    let mut hasher = Sha256::new();
    File::open(trained)
        .and_then(|mut file| std::io::copy(&mut file, &mut hasher))
        .map_err(|e| format!("{}: {e}", trained.display()))?;
    let chat = &models.chat.model;
    let adapter = Declared {
        name: format!("LoRA on {}", chat.name),
        license: chat.license.clone(),
        file: trained.to_owned(),
        sha256: format!("{:x}", hasher.finalize()),
    };
    let conn = store::MODELS.open(&store::MODELS.path(root, now)?)?;
    let known = conn
        .query_row(
            "SELECT 1 FROM models WHERE sha256 = ?1",
            [&adapter.sha256],
            |_| Ok(()),
        )
        .optional()
        .map_err(|e| format!("looking up {}: {e}", adapter.sha256))?;
    if known.is_some() {
        info!(
            "elyd: the trained LoRA adapter {} is recorded already",
            adapter.sha256
        );
        return Ok(None);
    }
    let installed = models::install(&root.join("models"), &adapter, false)?;
    let generation = store::current_generation(root, now)?;
    models::record_adapter(
        &conn,
        &adapter,
        (&installed.0, installed.1),
        &chat.sha256,
        generation,
        now,
    )?;
    models::preset(root, models, &conn)?;
    Ok(Some(adapter.sha256))
}

/// The pending L4 proposal activating the adapter `sha256` (TASKS.md D68 (2)).
pub fn proposal(sha256: &str) -> serde_json::Value {
    json!({"summary": format!("lora {sha256}"), "changes": [{"target": format!("model:{sha256}"), "after": {"active": true}}]})
}

#[cfg(test)]
#[path = "finetune_tests.rs"]
mod tests;
