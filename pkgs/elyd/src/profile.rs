//! L2 profile and route suggestion (PRD 3, docs/ely-data.md section 8, TASKS.md D66 (4)–(5)): counts drawn from the journal before an evolution become pending L2 proposals, and `Chat.Suggest` reads the committed route preference.

use crate::bus::Error;
use crate::generations::{self, on, sql};
use crate::remember::{changes, insert, pending};
use crate::store::Logged;
use chrono::{Local, TimeZone, Timelike};
use log::info;
use rusqlite::{OptionalExtension, TransactionBehavior};
use serde::Deserialize;
use serde_json::json;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;

/// A question longer than this many characters is hard.
const LONG: usize = 400;
const TOOLS: usize = 5;
const HOURS: usize = 3;

/// Whether a question is hard: longer than `LONG` characters or holding a code block.
pub fn hard(text: &str) -> bool {
    text.chars().count() > LONG || text.contains("```")
}

fn difficulty(text: &str) -> &'static str {
    if hard(text) { "hard" } else { "easy" }
}

/// The adopted share of the signalled replies of each difficulty and route, as `profile:route` holds it.
type Rates = BTreeMap<String, BTreeMap<String, f64>>;

#[derive(Deserialize)]
struct Signal {
    entry: String,
    signal: String,
}

#[derive(Deserialize)]
struct Command {
    command: String,
}

/// The keys `n` counts most often, most first and then in key order.
fn most<K: Ord + Clone + ToString>(counts: &BTreeMap<K, usize>, n: usize) -> String {
    let mut ranked: Vec<(&K, &usize)> = counts.iter().collect();
    ranked.sort_by(|a, b| b.1.cmp(a.1).then(a.0.cmp(b.0)));
    ranked
        .into_iter()
        .take(n)
        .map(|(key, _)| key.to_string())
        .collect::<Vec<_>>()
        .join(",")
}

fn mean(lengths: &[usize]) -> f64 {
    lengths.iter().sum::<usize>() as f64 / lengths.len() as f64
}

/// The profile `entries` give, each key with data: `route`, `style`, `tools` and `hours`, the hour of a time in milliseconds by `hour`.
pub fn profile(
    entries: &[Logged],
    hour: impl Fn(i64) -> Option<u32>,
) -> Result<BTreeMap<&'static str, String>, Error> {
    let mut asked: HashMap<(&str, &str), &str> = HashMap::new();
    let mut replies: HashMap<&str, (&Logged, &str)> = HashMap::new();
    let mut signalled: Vec<&str> = Vec::new();
    let mut last: HashMap<&str, String> = HashMap::new();
    let mut tools: BTreeMap<String, usize> = BTreeMap::new();
    let mut hours: BTreeMap<u32, usize> = BTreeMap::new();
    for entry in entries {
        match entry.kind.as_str() {
            "user" => {
                asked.insert((&entry.app, &entry.session), &entry.body);
                if let Some(hour) = hour(entry.ts) {
                    *hours.entry(hour).or_default() += 1;
                }
            }
            "assistant" => {
                if let Some(question) = asked.get(&(entry.app.as_str(), entry.session.as_str())) {
                    replies.insert(&entry.reference, (entry, question));
                }
            }
            "signal" => {
                let signal: Signal = serde_json::from_str(&entry.body).map_err(|e| {
                    Error::failed(format!(
                        "the signal {} is none ({})",
                        entry.reference,
                        crate::intents::shape(&e)
                    ))
                })?;
                if ["adopted", "edited", "rejected"].contains(&signal.signal.as_str())
                    && let Some((&reply, _)) = replies.get_key_value(signal.entry.as_str())
                    && last.insert(reply, signal.signal).is_none()
                {
                    signalled.push(reply);
                }
            }
            "terminal" => {
                let command: Command = serde_json::from_str(&entry.body).map_err(|e| {
                    Error::failed(format!(
                        "the terminal entry {} is none ({})",
                        entry.reference,
                        crate::intents::shape(&e)
                    ))
                })?;
                if let Some(word) = command.command.split_whitespace().next() {
                    let name = word.rsplit('/').next().unwrap_or(word);
                    *tools.entry(name.to_owned()).or_default() += 1;
                }
            }
            _ => {}
        }
    }
    let mut counted: BTreeMap<(&str, String), (usize, usize)> = BTreeMap::new();
    let (mut adopted, mut rejected) = (Vec::new(), Vec::new());
    for reference in signalled {
        let (reply, question) = replies[reference];
        let signal = last[reference].as_str();
        if let Some(route) = &reply.route {
            let count = counted
                .entry((difficulty(question), route.clone()))
                .or_default();
            count.1 += 1;
            if signal == "adopted" {
                count.0 += 1;
            }
        }
        match signal {
            "adopted" => adopted.push(reply.body.chars().count()),
            "rejected" => rejected.push(reply.body.chars().count()),
            _ => {}
        }
    }
    let mut found = BTreeMap::new();
    if !counted.is_empty() {
        let mut rates = Rates::new();
        for ((difficulty, route), (yes, all)) in counted {
            let share = (yes as f64 / all as f64 * 100.0).round() / 100.0;
            rates
                .entry(difficulty.to_owned())
                .or_default()
                .insert(route, share);
        }
        found.insert("route", json!(rates).to_string());
    }
    if !adopted.is_empty() && !rejected.is_empty() {
        let style = if mean(&adopted) < mean(&rejected) {
            "short"
        } else {
            "long"
        };
        found.insert("style", style.to_owned());
    }
    if !tools.is_empty() {
        found.insert("tools", most(&tools, TOOLS));
    }
    if !hours.is_empty() {
        found.insert("hours", most(&hours, HOURS));
    }
    Ok(found)
}

/// The hour of `ts`, in milliseconds, in elyd's local time zone.
fn local_hour(ts: i64) -> Option<u32> {
    Local.timestamp_millis_opt(ts).single().map(|at| at.hour())
}

/// Proposes each profile key the journal gives a value other than the committed one, unless a pending proposal already changes it; the proposals' IDs, none while L2 is off.
pub fn propose(root: &Path, now: i64) -> Result<Vec<i64>, Error> {
    let entries = crate::store::logged(&root.join("journal")).map_err(Error::failed)?;
    let found = profile(&entries, local_hour)?;
    let mut conn = generations::open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    if !on(&tx, "L2")? {
        return Ok(Vec::new());
    }
    let bodies = pending(&tx)?;
    let changed: HashSet<&str> = changes(&bodies).map(|(target, _)| target).collect();
    let mut proposed = Vec::new();
    for (key, value) in found {
        let target = format!("profile:{key}");
        if changed.contains(target.as_str()) || value_of(&tx, key)?.as_deref() == Some(&value) {
            continue;
        }
        let body = json!({"summary": format!("{key}: {value}"), "changes": [{"target": target, "after": {"value": value}}]});
        proposed.push(insert(&tx, "L2", &body, now)?);
    }
    tx.commit().map_err(sql)?;
    if !proposed.is_empty() {
        info!("elyd: proposed {} profile changes", proposed.len());
    }
    Ok(proposed)
}

/// The committed value of the profile key `key`.
pub fn value_of(conn: &rusqlite::Connection, key: &str) -> Result<Option<String>, Error> {
    conn.query_row("SELECT value FROM profile WHERE key = ?1", [key], |row| {
        row.get(0)
    })
    .optional()
    .map_err(sql)
}

/// Where a turn of `text` had better go: `local` while it must stay local or no cloud provider is declared, an easy one `local`, a hard one `cloud` unless `route`, the committed `profile:route`, adopts local replies to hard questions at least as often as cloud ones.
pub fn suggest(
    text: &str,
    local: bool,
    cloud: bool,
    route: Option<&str>,
) -> Result<&'static str, Error> {
    if local || !cloud || !hard(text) {
        return Ok("local");
    }
    let rates: Rates = route
        .map(serde_json::from_str)
        .transpose()
        .map_err(|e| {
            Error::failed(format!(
                "the profile's route is none ({})",
                crate::intents::shape(&e)
            ))
        })?
        .unwrap_or_default();
    let shares = rates.get("hard");
    match (
        shares.and_then(|shares| shares.get("local")),
        shares.and_then(|shares| shares.get("cloud")),
    ) {
        (Some(local), Some(cloud)) if local >= cloud => Ok("local"),
        _ => Ok("cloud"),
    }
}

#[cfg(test)]
#[path = "profile_tests.rs"]
mod tests;
