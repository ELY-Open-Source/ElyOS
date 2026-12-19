//! L1 memory (PRD 3, docs/ely-data.md section 8, TASKS.md D66): memories drawn from the owner's own words after a conversation, and the duplicates found before an evolution, both as pending L1 proposals the evolution evaluates.

use crate::bus::{Error, now_ms};
use crate::generations::{self, memory_sql, on, sql};
use crate::intents::shape;
use crate::memory::{self, Recall};
use log::info;
use rusqlite::{Connection, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::Path;
use std::sync::atomic::Ordering;

const PROMPT: &str = "Read what the owner said below and list the lasting facts it states about them: who they are, what they prefer, the people and the projects in their life. Leave out questions, requests and what only holds for now. Answer only JSON: {\"memories\": [{\"kind\": \"fact\", \"preference\", \"person\" or \"project\", \"text\": one sentence about the owner}]}. Answer {\"memories\": []} when there is none.";
/// The scope of the memories drawn from conversations.
const SCOPE: &str = "personal";
/// Two memories whose vectors are at most this cosine distance apart say the same: a cosine similarity of 0.95.
const DUPLICATE: f64 = 0.05;

/// A memory the model drew: its kind and text.
#[derive(Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Drawn {
    pub kind: String,
    pub text: String,
}

/// What the model answers, validated: an object whose `memories` are objects of a known kind and with a text.
pub fn drawn(answer: &str) -> Result<Vec<Drawn>, String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Answer {
        memories: Vec<Drawn>,
    }
    let value: Value = serde_json::from_str(answer)
        .map_err(|e| format!("the model's answer is not JSON ({})", shape(&e)))?;
    let objects = value
        .get("memories")
        .and_then(Value::as_array)
        .is_some_and(|all| all.iter().all(Value::is_object));
    if !objects {
        return Err("the model's answer has no list of memory objects".to_owned());
    }
    let answer: Answer = serde_json::from_value(value).map_err(|e| {
        format!(
            "the model's answer is not the memories form ({})",
            shape(&e)
        )
    })?;
    for drawn in &answer.memories {
        if !memory::KINDS.contains(&drawn.kind.as_str()) {
            return Err(
                "a memory the model drew has no kind of docs/ely-data.md section 5".to_owned(),
            );
        }
        if drawn.text.trim().is_empty() {
            return Err("a memory the model drew has no text".to_owned());
        }
    }
    Ok(answer.memories)
}

fn normal(text: &str) -> String {
    text.trim().to_lowercase()
}

/// The bodies of the pending proposals.
pub fn pending(conn: &Connection) -> Result<Vec<Value>, Error> {
    let bodies: Vec<String> = conn
        .prepare("SELECT body FROM proposals WHERE status = 'pending'")
        .and_then(|mut statement| statement.query_map([], |row| row.get(0))?.collect())
        .map_err(sql)?;
    // A body that is no JSON changes nothing; the evolution discards it.
    Ok(bodies
        .iter()
        .filter_map(|body| serde_json::from_str(body).ok())
        .collect())
}

/// Each change of `bodies`, as `(target, after)`.
pub fn changes(bodies: &[Value]) -> impl Iterator<Item = (&str, &Value)> {
    bodies
        .iter()
        .filter_map(|body| body.get("changes").and_then(Value::as_array))
        .flatten()
        .filter_map(|change| Some((change.get("target")?.as_str()?, change.get("after")?)))
}

/// Writes a pending proposal of `layer`; its ID.
pub fn insert(conn: &Connection, layer: &str, body: &Value, now: i64) -> Result<i64, Error> {
    conn.query_row(
        "INSERT INTO proposals (created_at, layer, body, status) VALUES (?1, ?2, ?3, 'pending') RETURNING id",
        params![now, layer, body.to_string()],
        |row| row.get(0),
    )
    .map_err(sql)
}

/// Writes one pending L1 proposal for each of `drawn` from the `user` entry `user`, leaving out a text a memory or a pending proposal already has; their IDs, none while L1 is off.
pub fn propose(root: &Path, drawn: &[Drawn], user: &str, now: i64) -> Result<Vec<i64>, Error> {
    let memories = generations::open_memory(root)?;
    let texts: Vec<String> = memories
        .prepare("SELECT text FROM memories")
        .and_then(|mut statement| statement.query_map([], |row| row.get(0))?.collect())
        .map_err(memory_sql)?;
    let mut known: HashSet<String> = texts.iter().map(|text| normal(text)).collect();
    let mut conn = generations::open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    if !on(&tx, "L1")? {
        return Ok(Vec::new());
    }
    let bodies = pending(&tx)?;
    known.extend(
        changes(&bodies)
            .filter(|(target, _)| *target == "memory")
            .filter_map(|(_, after)| after.get("text")?.as_str().map(normal)),
    );
    let mut proposed = Vec::new();
    for drawn in drawn {
        let text = drawn.text.trim();
        if !known.insert(normal(text)) {
            continue;
        }
        let body = json!({"summary": text, "changes": [{"target": "memory", "after": {"kind": drawn.kind, "scope": SCOPE, "text": text, "source_kind": "conversation", "source_ref": user}}]});
        proposed.push(insert(&tx, "L1", &body, now)?);
    }
    tx.commit().map_err(sql)?;
    Ok(proposed)
}

/// Draws memories from `asked`, the owner's words of a conversation turn whose `user` entry is `user`, with the local chat model, and proposes them; `wiped` is `Elyd::wiped` when the turn was written.
pub async fn draw(
    recall: &Recall,
    chat_model: &str,
    (asked, user): (&str, &str),
    wiped: i64,
) -> Result<(), String> {
    let elyd = &recall.elyd;
    if !generations::open(&elyd.root)
        .and_then(|conn| on(&conn, "L1"))
        .map_err(|e| e.to_string())?
    {
        info!("elyd: L1 is off; no memories are drawn");
        return Ok(());
    }
    let body = json!({
        "model": chat_model,
        "messages": [{"role": "system", "content": PROMPT}, {"role": "user", "content": asked}],
        "response_format": {"type": "json_object"},
        "stream": false,
    });
    let drawn = drawn(&crate::stream::complete(&recall.inference, &body).await?)?;
    if drawn.is_empty() {
        info!("elyd: no memory in a conversation turn");
        return Ok(());
    }
    let _gate = elyd.gate.read().await;
    // Drawn from what Wipe emptied, so it stays out of the new store.
    if elyd.wiped.load(Ordering::SeqCst) != wiped {
        info!("elyd: dropped memories drawn before /ely was wiped");
        return Ok(());
    }
    let proposed = propose(&elyd.root, &drawn, user, now_ms()).map_err(|e| e.to_string())?;
    info!(
        "elyd: proposed memories {proposed:?} of {} drawn from a conversation turn",
        drawn.len()
    );
    Ok(())
}

/// Proposes deleting the newer of every two memories that say the same, with equal texts or vectors at most `DUPLICATE` apart, unless a pending proposal already changes it; the proposals' IDs, none while L1 is off.
pub fn duplicates(root: &Path, now: i64) -> Result<Vec<i64>, Error> {
    let memories = generations::open_memory(root)?;
    let rows: Vec<(i64, String)> = memories
        .prepare("SELECT id, text FROM memories ORDER BY created_at, id")
        .and_then(|mut statement| {
            statement
                .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect()
        })
        .map_err(memory_sql)?;
    let age: HashMap<i64, usize> = rows
        .iter()
        .enumerate()
        .map(|(at, (id, _))| (*id, at))
        .collect();
    let mut first: HashMap<String, i64> = HashMap::new();
    let mut newer: BTreeSet<i64> = BTreeSet::new();
    for (id, text) in &rows {
        if *first.entry(normal(text)).or_insert(*id) != *id {
            newer.insert(*id);
        }
    }
    let close: Vec<(i64, i64)> = memories
        .prepare("SELECT a.rowid, b.rowid FROM memories_vec a JOIN memories_vec b ON b.rowid < a.rowid WHERE vec_distance_cosine(a.embedding, b.embedding) <= ?1")
        .and_then(|mut statement| {
            statement
                .query_map([DUPLICATE], |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect()
        })
        .map_err(memory_sql)?;
    for (a, b) in close {
        newer.insert(if age[&a] > age[&b] { a } else { b });
    }
    let texts: HashMap<i64, &str> = rows.iter().map(|(id, text)| (*id, text.as_str())).collect();
    let mut conn = generations::open(root)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(sql)?;
    if !on(&tx, "L1")? {
        return Ok(Vec::new());
    }
    let bodies = pending(&tx)?;
    let changed: HashSet<&str> = changes(&bodies).map(|(target, _)| target).collect();
    let mut proposed = Vec::new();
    for id in newer {
        let target = format!("memory:{id}");
        if changed.contains(target.as_str()) {
            continue;
        }
        let body = json!({"summary": texts[&id], "changes": [{"target": target, "after": null}]});
        proposed.push(insert(&tx, "L1", &body, now)?);
    }
    tx.commit().map_err(sql)?;
    if !proposed.is_empty() {
        info!(
            "elyd: proposed deleting {} duplicate memories",
            proposed.len()
        );
    }
    Ok(proposed)
}

#[cfg(test)]
#[path = "remember_tests.rs"]
mod tests;
