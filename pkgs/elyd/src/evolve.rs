//! One evolution of `/ely` and rollbacks of its generations (docs/ely-data.md section 8, docs/elyd.md section 3, TASKS.md D64).

use crate::bus::{Caller, Elyd, Error, now_ms};
use crate::chat::RECALLED;
use crate::finetune;
use crate::generations::{
    Applied, Case, Edit, Passing, apply_memory, cases, commit, cosine, current, discard, edits,
    mean, on, open, open_memory, pending, scan, snapshot, sourced, sql,
};
use crate::memory::{self, Recall, Row};
use crate::models::{self, Models};
use crate::remember;
use crate::store::{MEMORY, MODELS};
use log::{info, warn};
use rusqlite::{TransactionBehavior, params};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::Ordering;
use tokio::sync::RwLockReadGuard;

/// The copy of `memory.sqlite` a proposal is evaluated on (docs/ely-data.md section 8).
const COPY: &str = "evolution/eval.sqlite";

fn remove_copy(root: &Path) -> Result<(), Error> {
    for suffix in ["", "-wal", "-shm"] {
        let path = PathBuf::from(format!("{}{suffix}", root.join(COPY).display()));
        match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                return Err(Error::failed(format!("{}: {e}", path.display())));
            }
            _ => {}
        }
    }
    Ok(())
}

/// A fresh copy of `memory.sqlite` with `edits` applied, for evaluation, and the memories it was copied with.
fn copy(
    root: &Path,
    edits: &[Applied],
    generation: i64,
) -> Result<(PathBuf, Vec<(i64, Row)>), Error> {
    remove_copy(root)?;
    let path = root.join(COPY);
    let target = path
        .to_str()
        .ok_or_else(|| Error::failed(format!("{} is not UTF-8", path.display())))?;
    open_memory(root)?
        .execute("VACUUM INTO ?1", [target])
        .map_err(|e| Error::failed(format!("copying memory.sqlite: {e}")))?;
    let mut conn = MEMORY.open(&path).map_err(Error::failed)?;
    let base = snapshot(&conn)?;
    let failed = |e| Error::failed(format!("{COPY}: {e}"));
    let tx = conn.transaction().map_err(failed)?;
    for (edits, vectors) in edits {
        apply_memory(&tx, edits, vectors, (now_ms(), generation)).map_err(|e| match e {
            Error::Failed(reason) => Error::Failed(format!("{COPY}: {reason}")),
            other => other,
        })?;
    }
    tx.commit().map_err(failed)?;
    Ok((path, base))
}

/// What one evolution did, for its audit row.
#[derive(Default)]
pub struct Outcome {
    pub generation: Option<(i64, String)>,
    pub cases: usize,
    pub accepted: Vec<i64>,
    pub discarded: Vec<i64>,
}

/// Evolves `/ely` and rolls its generations back; one at a time.
pub struct Evolver {
    pub elyd: Arc<Elyd>,
    pub recall: Recall,
    pub models: Models,
}

/// The active LoRA adapter after `edits`, starting from `adapter` (TASKS.md D68 (3)).
fn adapted<'a>(
    mut adapter: Option<String>,
    edits: impl IntoIterator<Item = &'a Edit>,
) -> Option<String> {
    for edit in edits {
        match edit {
            Edit::Model(sha256, true) => adapter = Some(sha256.clone()),
            Edit::Model(sha256, false) if adapter.as_ref() == Some(sha256) => adapter = None,
            _ => {}
        }
    }
    adapter
}

impl Evolver {
    /// The gate for the next step, unless `/ely` was wiped since `since`.
    async fn step(&self, since: i64) -> Result<RwLockReadGuard<'_, ()>, Error> {
        let gate = self.elyd.gate.read().await;
        if self.elyd.wiped.load(Ordering::SeqCst) != since {
            info!("elyd: an evolution stops: /ely was wiped");
            return Err(Error::Failed("cancelled".to_owned()));
        }
        Ok(gate)
    }

    /// The chat model's active LoRA adapter; refuses as `Invalid` a model edit of `edits` that names no adapter of the chat model.
    fn adapter(&self, edits: &[Edit]) -> Result<Option<String>, Error> {
        let conn = MODELS
            .path(&self.elyd.root, now_ms())
            .and_then(|path| MODELS.open(&path))
            .map_err(Error::failed)?;
        for edit in edits {
            if let Edit::Model(sha256, _) = edit
                && !models::adapts(&conn, sha256, &self.models.chat.model.sha256)
                    .map_err(Error::failed)?
            {
                return Err(Error::Invalid(format!(
                    "model:{sha256} is no LoRA adapter of the chat model"
                )));
            }
        }
        models::active_adapter(&conn, &self.models.chat.model.sha256).map_err(Error::failed)
    }

    /// Has the inference service read the presets again.
    async fn reload(&self) -> Result<(), Error> {
        let client = self.recall.inference.clone();
        self.recall
            .runtime
            .spawn(async move { models::reload(&client).await })
            .await
            .map_err(|e| Error::failed(format!("reloading the presets ended abnormally: {e}")))?
            .map_err(Error::failed)
    }

    /// Whether logind counts every session idle.
    fn idle(&self) -> Result<bool, String> {
        zbus::blocking::Proxy::new(
            self.elyd.lookups.inner().connection(),
            "org.freedesktop.login1",
            "/org/freedesktop/login1",
            "org.freedesktop.login1.Manager",
        )
        .and_then(|logind| logind.get_property("IdleHint"))
        .map_err(|e| format!("reading logind's IdleHint: {e}"))
    }

    /// Trains a LoRA adapter on `cases`, records it and proposes activating it, when TASKS.md D68 (4) allows; without the gate while it trains.
    async fn finetune(&self, since: i64, cases: &[Case]) -> Result<(), Error> {
        let root = &self.elyd.root;
        let base = {
            let _gate = self.step(since).await?;
            let unmet = finetune::unmet(
                &open(root)?,
                &self.models,
                Path::new(finetune::POWER),
                cases.len(),
                || self.idle(),
            )?;
            match (unmet, &self.models.chat.base) {
                (None, Some(base)) => base.clone(),
                (unmet, _) => {
                    info!(
                        "elyd: no LoRA adapter is trained: {}",
                        unmet.unwrap_or_default()
                    );
                    return Ok(());
                }
            }
        };
        let work = std::env::temp_dir().join(format!("ely-finetune-{}", now_ms()));
        std::fs::create_dir(&work)
            .map_err(|e| Error::failed(format!("{}: {e}", work.display())))?;
        info!(
            "elyd: training a LoRA adapter on {} cases in {}",
            cases.len(),
            work.display()
        );
        let (data, dir) = (finetune::data(cases), work.clone());
        let trained = self
            .recall
            .runtime
            .spawn_blocking(move || finetune::train(&base, &data, &dir))
            .await
            .map_err(|e| Error::failed(format!("training ended abnormally: {e}")))
            .and_then(|trained| trained.map_err(Error::failed));
        let recorded = match trained {
            Ok(path) => match self.step(since).await {
                Ok(_gate) => finetune::record(root, &self.models, &path, now_ms())
                    .map_err(Error::failed)
                    .map(|sha256| (sha256, _gate)),
                Err(cancelled) => Err(cancelled),
            },
            Err(e) => Err(e),
        };
        std::fs::remove_dir_all(&work)
            .map_err(|e| Error::failed(format!("{}: {e}", work.display())))?;
        let (sha256, gate) = recorded?;
        let Some(sha256) = sha256 else {
            return Ok(());
        };
        let id = remember::insert(&open(root)?, "L4", &finetune::proposal(&sha256), now_ms())?;
        drop(gate);
        self.reload().await?;
        info!("elyd: trained the LoRA adapter {sha256}; proposal {id} activates it");
        Ok(())
    }

    async fn layer_on(&self, since: i64, layer: &str) -> Result<bool, Error> {
        let _gate = self.step(since).await?;
        on(&open(&self.elyd.root)?, layer)
    }

    /// The vectors of the texts the memory edits of `edits` write.
    async fn vectors(&self, edits: &[Edit]) -> Result<Vec<Option<Vec<f32>>>, Error> {
        let mut vectors = Vec::with_capacity(edits.len());
        for edit in edits {
            vectors.push(match edit {
                Edit::Memory(_, Some(written)) => Some(self.recall.vector(&written.text).await?),
                _ => None,
            });
        }
        Ok(vectors)
    }

    /// How close the local chat model `model`, recalling from the memory store at `memories`, answers `case` to its expected reply.
    async fn score(
        &self,
        since: i64,
        (memories, model): (&Path, &str),
        case: &Case,
    ) -> Result<f64, Error> {
        let caller = Caller {
            uid: Some(self.elyd.owner),
            app: case.app.clone(),
            scopes: self.elyd.apps.get(&case.app).cloned().unwrap_or_default(),
        };
        // An application that reads no memory gets none, as its turns do.
        let scopes = memory::held(self.elyd.owner, &caller, "read");
        let hits = if scopes.is_empty() {
            Vec::new()
        } else {
            let vector = self.recall.vector(&case.input).await?;
            let _gate = self.step(since).await?;
            let conn = MEMORY.open(memories).map_err(Error::failed)?;
            memory::search(&conn, &case.input, &vector, &scopes, RECALLED)?
        };
        let body = serde_json::json!({
            "model": model,
            "messages": [
                {"role": "system", "content": crate::chat::memories(hits)},
                {"role": "user", "content": case.input},
            ],
            "temperature": 0,
            "stream": false,
        });
        let client = self.recall.inference.clone();
        let answer = self
            .recall
            .runtime
            .spawn(async move { crate::stream::complete(&client, &body).await })
            .await
            .map_err(|e| Error::failed(format!("an evaluation request ended abnormally: {e}")))?
            .map_err(Error::failed)?;
        let (answered, expected) = (
            self.recall.vector(&answer).await?,
            self.recall.vector(&case.expected).await?,
        );
        cosine(&answered, &expected).map_err(Error::failed)
    }

    async fn scores(
        &self,
        since: i64,
        evaluated: (&Path, &str),
        cases: &[&Case],
    ) -> Result<Vec<f64>, Error> {
        let mut scores = Vec::with_capacity(cases.len());
        for case in cases {
            scores.push(self.score(since, evaluated, case).await?);
        }
        Ok(scores)
    }

    /// Evolves `/ely` once; the outcome, `cancelled` whatever it was if `/ely` was wiped meanwhile, with the gate held so no wipe comes between it and its audit.
    pub async fn evolve(&self) -> (Result<Outcome, Error>, RwLockReadGuard<'_, ()>) {
        let since = self.elyd.wiped.load(Ordering::SeqCst);
        let outcome = self.run(since).await;
        match self.step(since).await {
            Ok(gate) => (outcome, gate),
            Err(cancelled) => (Err(cancelled), self.elyd.gate.read().await),
        }
    }

    /// Draws the cases, evaluates the pending proposals, and commits those that pass as a new generation if it scores no lower than the current one.
    async fn run(&self, since: i64) -> Result<Outcome, Error> {
        let root = &self.elyd.root;
        let journal = root.join("journal");
        // The copies then hold a vector for every memory, as the store a turn recalls from does, and duplicates are found by them.
        {
            let _gate = self.step(since).await?;
            self.recall.revector_all().await?;
        }
        let (cases, current, known, adapter) = {
            let _gate = self.step(since).await?;
            remember::duplicates(root, now_ms())?;
            crate::profile::propose(root, now_ms())?;
            crate::evolved_skills::draft(root, now_ms(), |name, detail| {
                self.elyd
                    .audit(&Caller::elyd(), "skills.draft", name, detail)
            })?;
            let mut conn = open(root)?;
            scan(&journal, &mut conn)?;
            let current = current(&conn)?;
            let known: HashMap<i64, f64> = conn
                .prepare("SELECT eval_case, score FROM eval_results WHERE generation = ?1")
                .and_then(|mut statement| {
                    statement
                        .query_map([current], |row| Ok((row.get(0)?, row.get(1)?)))?
                        .collect()
                })
                .map_err(sql)?;
            let adapter = self.adapter(&[])?;
            (cases(&journal, &conn)?, current, known, adapter)
        };
        self.finetune(since, &cases).await?;
        let proposals = {
            let _gate = self.step(since).await?;
            pending(&open(root)?)?
        };
        let serving = |edits: Vec<&Edit>| {
            models::served(
                &self.models.chat.model.sha256,
                adapted(adapter.clone(), edits).as_deref(),
            )
        };
        let mut outcome = Outcome {
            cases: cases.len(),
            ..Outcome::default()
        };
        if cases.is_empty() || proposals.is_empty() {
            info!(
                "elyd: nothing to evolve: {} cases, {} proposals",
                cases.len(),
                proposals.len()
            );
            return Ok(outcome);
        }
        let missing: Vec<&Case> = cases
            .iter()
            .filter(|case| !known.contains_key(&case.id))
            .collect();
        let mut baseline = known;
        if !missing.is_empty() {
            let (path, _) = {
                let _gate = self.step(since).await?;
                copy(root, &[], current)?
            };
            let scores = self
                .scores(since, (&path, &serving(Vec::new())), &missing)
                .await?;
            let _gate = self.step(since).await?;
            let conn = open(root)?;
            for (case, score) in missing.iter().zip(scores) {
                conn.execute(
                    "INSERT INTO eval_results (generation, eval_case, score) VALUES (?1, ?2, ?3)",
                    params![current, case.id, score],
                )
                .map_err(sql)?;
                baseline.insert(case.id, score);
            }
        }
        let all: Vec<&Case> = cases.iter().collect();
        let base = mean(
            &all.iter()
                .map(|case| baseline[&case.id])
                .collect::<Vec<_>>(),
        );
        let mut passing: Vec<Passing> = Vec::new();
        for (id, layer, body) in proposals {
            if !self.layer_on(since, &layer).await? {
                info!("elyd: layer {layer} of proposal {id} is off now; it stays pending");
                continue;
            }
            let checked = match edits(&body) {
                Ok((summary, edits)) => {
                    let _gate = self.step(since).await?;
                    sourced(&journal, &edits)
                        .and_then(|()| self.adapter(&edits))
                        .map(|_| (summary, edits))
                }
                Err(reason) => Err(Error::Invalid(reason)),
            };
            let (summary, edits) = match checked {
                Ok(found) => found,
                Err(Error::Invalid(reason)) => {
                    warn!("elyd: proposal {id} is discarded: {reason}");
                    let _gate = self.step(since).await?;
                    discard(&open(root)?, &[id])?;
                    outcome.discarded.push(id);
                    continue;
                }
                Err(e) => return Err(e),
            };
            let vectors = self.vectors(&edits).await?;
            let path = {
                let _gate = self.step(since).await?;
                copy(root, &[(&edits, &vectors)], current)
            };
            let path = match path {
                Ok((path, _)) => path,
                Err(Error::NotFound(reason)) => {
                    warn!("elyd: proposal {id} is discarded: {reason}");
                    let _gate = self.step(since).await?;
                    discard(&open(root)?, &[id])?;
                    outcome.discarded.push(id);
                    continue;
                }
                Err(e) => return Err(e),
            };
            let scores = self
                .scores(since, (&path, &serving(edits.iter().collect())), &all)
                .await?;
            let score = mean(&scores);
            let _gate = self.step(since).await?;
            let mut conn = open(root)?;
            let conn = conn
                .transaction_with_behavior(TransactionBehavior::Immediate)
                .map_err(sql)?;
            if !on(&conn, &layer)? {
                info!(
                    "elyd: layer {layer} of proposal {id} went off during its evaluation; it stays pending"
                );
                continue;
            }
            for (case, score) in all.iter().zip(&scores) {
                conn.execute(
                    "INSERT INTO proposal_evals (proposal, eval_case, score) VALUES (?1, ?2, ?3) ON CONFLICT (proposal, eval_case) DO UPDATE SET score = excluded.score",
                    params![id, case.id, score],
                )
                .map_err(sql)?;
            }
            conn.execute(
                "UPDATE proposals SET score = ?2 WHERE id = ?1",
                params![id, score],
            )
            .map_err(sql)?;
            info!("elyd: proposal {id} scores {score} against {base}");
            if score < base {
                discard(&conn, &[id])?;
                outcome.discarded.push(id);
            } else {
                passing.push((id, layer, summary, edits, vectors));
            }
            conn.commit().map_err(sql)?;
        }
        if passing.is_empty() {
            return Ok(outcome);
        }
        let ids: Vec<i64> = passing.iter().map(|passed| passed.0).collect();
        let together: Vec<Applied> = passing
            .iter()
            .map(|passed| (passed.3.as_slice(), passed.4.as_slice()))
            .collect();
        let path = {
            let _gate = self.step(since).await?;
            copy(root, &together, current)
        };
        let (base_memories, scores) = match path {
            Ok((path, base)) => {
                let model = serving(passing.iter().flat_map(|passed| &passed.3).collect());
                (base, Some(self.scores(since, (&path, &model), &all).await?))
            }
            Err(Error::NotFound(reason)) => {
                warn!("elyd: proposals {ids:?} do not apply together: {reason}");
                (Vec::new(), None)
            }
            Err(e) => return Err(e),
        };
        let whole = scores.as_deref().map(mean);
        let _gate = self.step(since).await?;
        match (scores, whole) {
            (Some(scores), Some(whole)) if whole >= base => {
                let made = commit(
                    root,
                    current,
                    &passing,
                    &base_memories,
                    (&all, &scores, whole),
                )?;
                if let Some(made) = made {
                    info!("elyd: generation {} scores {whole} against {base}", made.0);
                    outcome.generation = Some(made);
                    outcome.accepted = ids;
                }
            }
            _ => {
                info!("elyd: proposals {ids:?} together score {whole:?} against {base}");
                let mut conn = open(root)?;
                let conn = conn
                    .transaction_with_behavior(TransactionBehavior::Immediate)
                    .map_err(sql)?;
                for (id, layer, ..) in &passing {
                    if !on(&conn, layer)? {
                        info!(
                            "elyd: layer {layer} of proposal {id} is off now; the proposals stay pending"
                        );
                        return Ok(outcome);
                    }
                }
                discard(&conn, &ids)?;
                conn.commit().map_err(sql)?;
                outcome.discarded.extend(ids);
            }
        }
        Ok(outcome)
    }

    /// Deletes the copy an evolution leaves.
    pub fn clean(&self) -> Result<(), Error> {
        remove_copy(&self.elyd.root)
    }
}
