//! The configuration channel's results (docs/elyd.md sections 4 and 6, docs/ely-data.md section 8): elyd follows ely-configd's result signals into `config_proposals` and audits each as its own `config.<result>`.

use crate::bus::{Caller, Elyd, now_ms};
use crate::store::EVOLUTION;
use log::{error, info, warn};
use rusqlite::params;
use std::path::Path;
use std::sync::Arc;
use zbus::MatchRule;
use zbus::message::Type;

const NAME: &str = "org.elyos.Config";
const PATH: &str = "/org/elyos/Config";

/// One result signal of a proposal.
#[derive(Debug, PartialEq)]
pub enum Outcome {
    Proposed {
        app: String,
        reason: String,
        patch: String,
    },
    Built {
        closure: String,
    },
    Applied,
    Rejected,
    Failed {
        log: String,
    },
    RolledBack {
        log: String,
    },
}

impl Outcome {
    fn action(&self) -> &'static str {
        match self {
            Outcome::Proposed { .. } => "config.proposed",
            Outcome::Built { .. } => "config.built",
            Outcome::Applied => "config.applied",
            Outcome::Rejected => "config.rejected",
            Outcome::Failed { .. } => "config.failed",
            Outcome::RolledBack { .. } => "config.rolled_back",
        }
    }

    /// The audit row's detail: the patch, the built system or the log.
    fn detail(&self) -> &str {
        match self {
            Outcome::Proposed { patch, .. } => patch,
            Outcome::Built { closure } => closure,
            Outcome::Applied | Outcome::Rejected => "",
            Outcome::Failed { log } | Outcome::RolledBack { log } => log,
        }
    }
}

/// Writes `outcome` of proposal `id` into `config_proposals`: `Proposed` makes its row unless elyd made it, `Built` changes nothing, the others set the status of a row that must be there.
pub fn record(root: &Path, now: i64, id: u64, outcome: &Outcome) -> Result<(), String> {
    let path = EVOLUTION.path(root, now)?;
    let conn = EVOLUTION.open(&path)?;
    let row = i64::try_from(id).map_err(|_| format!("proposal ID {id}"))?;
    let status = match outcome {
        Outcome::Proposed { app, reason, patch } => {
            conn.execute(
                "INSERT INTO config_proposals (id, created_at, app, reason, patch, status) VALUES (?1, ?2, ?3, ?4, ?5, 'pending') ON CONFLICT (id) DO NOTHING",
                params![row, now, app, reason, patch],
            )
            .map_err(|e| format!("{}: {e}", path.display()))?;
            return Ok(());
        }
        Outcome::Built { .. } => return Ok(()),
        Outcome::Applied => "applied",
        Outcome::Rejected => "rejected",
        Outcome::Failed { .. } | Outcome::RolledBack { .. } => "failed",
    };
    let changed = conn
        .execute(
            "UPDATE config_proposals SET status = ?2 WHERE id = ?1",
            params![row, status],
        )
        .map_err(|e| format!("{}: {e}", path.display()))?;
    if changed == 0 {
        return Err(format!("{}: no config proposal {id}", path.display()));
    }
    Ok(())
}

/// The proposal and outcome a signal of `org.elyos.Config` carries; `None` for a member that is no result.
fn outcome(message: &zbus::Message) -> Result<Option<(u64, Outcome)>, String> {
    let header = message.header();
    let member = header.member().map(|m| m.as_str().to_owned());
    let body = message.body();
    let read = |e: zbus::Error| format!("the {member:?} signal: {e}");
    Ok(Some(match member.as_deref() {
        Some("Proposed") => {
            let (id, app, reason, patch) = body
                .deserialize::<(u64, String, String, String)>()
                .map_err(read)?;
            (id, Outcome::Proposed { app, reason, patch })
        }
        Some("Built") => {
            let (id, _settings, _closures, closure) = body
                .deserialize::<(u64, String, String, String)>()
                .map_err(read)?;
            (id, Outcome::Built { closure })
        }
        Some("Applied") => (body.deserialize::<u64>().map_err(read)?, Outcome::Applied),
        Some("Rejected") => (body.deserialize::<u64>().map_err(read)?, Outcome::Rejected),
        Some("Failed") => {
            let (id, log) = body.deserialize::<(u64, String)>().map_err(read)?;
            (id, Outcome::Failed { log })
        }
        Some("RolledBack") => {
            let (id, log) = body.deserialize::<(u64, String)>().map_err(read)?;
            (id, Outcome::RolledBack { log })
        }
        _ => return Ok(None),
    }))
}

/// Follows the result signals the owner of `org.elyos.Config` sends, on a thread of its own.
pub fn follow(elyd: Arc<Elyd>, connection: &zbus::blocking::Connection) -> Result<(), String> {
    let rule = MatchRule::builder()
        .msg_type(Type::Signal)
        .sender(NAME)
        .and_then(|rule| rule.interface(NAME))
        .and_then(|rule| rule.path(PATH))
        .map(|rule| rule.build())
        .map_err(|e| format!("the rule for {NAME}'s signals: {e}"))?;
    let signals = zbus::blocking::MessageIterator::for_match_rule(rule, connection, None)
        .map_err(|e| format!("following {NAME}'s signals: {e}"))?;
    std::thread::spawn(move || {
        for message in signals {
            match message
                .map_err(|e| format!("reading {NAME}'s signals: {e}"))
                .and_then(|message| outcome(&message))
            {
                Ok(Some((id, outcome))) => zbus::block_on(async {
                    let _gate = elyd.gate.read().await;
                    if let Err(e) = record(&elyd.root, now_ms(), id, &outcome) {
                        error!("elyd: config proposal {id}: {e}");
                    }
                    if let Err(e) = elyd.audit(
                        &Caller::elyd(),
                        outcome.action(),
                        &id.to_string(),
                        outcome.detail(),
                    ) {
                        error!("elyd: auditing config proposal {id}: {e:?}");
                    }
                    info!("elyd: config proposal {id}: {}", outcome.action());
                }),
                Ok(None) => warn!("elyd: a signal of {NAME} that is no result"),
                Err(e) => error!("elyd: {e}"),
            }
        }
        error!("elyd: {NAME}'s signals ended");
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn status(root: &Path, id: i64) -> Option<String> {
        EVOLUTION
            .open(&root.join("evolution/evolution.sqlite"))
            .unwrap()
            .query_row(
                "SELECT status FROM config_proposals WHERE id = ?1",
                [id],
                |row| row.get(0),
            )
            .ok()
    }

    #[test]
    fn a_proposal_is_made_by_its_signal_and_follows_its_results() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("evolution")).unwrap();
        let proposed = Outcome::Proposed {
            app: "ely-upgrade".to_owned(),
            reason: String::new(),
            patch: "[]".to_owned(),
        };
        record(dir.path(), 5, 2, &proposed).unwrap();
        record(dir.path(), 6, 2, &proposed).unwrap();
        assert_eq!(status(dir.path(), 2).as_deref(), Some("pending"));
        record(
            dir.path(),
            7,
            2,
            &Outcome::Built {
                closure: "/nix/store/x".to_owned(),
            },
        )
        .unwrap();
        assert_eq!(status(dir.path(), 2).as_deref(), Some("pending"));
        record(dir.path(), 8, 2, &Outcome::Applied).unwrap();
        assert_eq!(status(dir.path(), 2).as_deref(), Some("applied"));
        record(
            dir.path(),
            9,
            2,
            &Outcome::RolledBack {
                log: "back".to_owned(),
            },
        )
        .unwrap();
        assert_eq!(status(dir.path(), 2).as_deref(), Some("failed"));
        assert!(
            record(
                dir.path(),
                9,
                3,
                &Outcome::Failed {
                    log: "x".to_owned()
                }
            )
            .is_err()
        );
        assert_eq!(status(dir.path(), 3), None);
    }
}
