//! The configuration channel's results (docs/elyd.md sections 4 and 6, docs/ely-data.md section 8): elyd follows ely-configd's result signals into `config_proposals` and audits each as its own `config.<result>`, and asks for what it missed whenever it or ely-configd has started.

use crate::answer::with_signals;
use crate::bus::{Caller, Elyd, now_ms};
use crate::store::EVOLUTION;
use futures::StreamExt;
use log::{error, info, warn};
use rusqlite::params;
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};
use tokio::sync::RwLock;
use zbus::fdo::{DBusProxy, NameOwnerChangedStream};
use zbus::message::Type;
use zbus::names::BusName;
use zbus::{MatchRule, MessageStream};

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

/// An open proposal as `Proposals` lists it: its ID, application, reason, patch and when it was made.
type Open = (u64, String, String, String, i64);

/// The status of each proposal in `config_proposals`.
fn statuses(root: &Path, now: i64) -> Result<BTreeMap<u64, String>, String> {
    let path = EVOLUTION.path(root, now)?;
    let conn = EVOLUTION.open(&path)?;
    let context = |e: rusqlite::Error| format!("{}: {e}", path.display());
    let mut rows = conn
        .prepare("SELECT id, status FROM config_proposals")
        .map_err(context)?;
    rows.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
        .and_then(Iterator::collect)
        .map_err(context)
}

/// The `open` proposals that have no row and whose `Proposed` is not among the signals still to be recorded, `told`.
fn unheard(
    open: &[Open],
    rows: &BTreeMap<u64, String>,
    told: &[(u64, Outcome)],
) -> Vec<(u64, i64, Outcome)> {
    let comes = |id: u64| {
        told.iter()
            .any(|(other, outcome)| *other == id && matches!(outcome, Outcome::Proposed { .. }))
    };
    open.iter()
        .filter(|(id, ..)| !rows.contains_key(id) && !comes(*id))
        .cloned()
        .map(|(id, app, reason, patch, created)| {
            (id, created, Outcome::Proposed { app, reason, patch })
        })
        .collect()
}

/// The results whose signals never came, by the channel's answer of what is `open` and `applied`: `before` are the statuses when it was asked, `now` those with every signal it had sent by its answer, and perhaps later ones.
fn missed(
    before: &BTreeMap<u64, String>,
    now: &BTreeMap<u64, String>,
    open: &[Open],
    applied: &[u64],
) -> Vec<(u64, Outcome)> {
    let is_open = |id: &u64| open.iter().any(|(other, ..)| other == id);
    before
        .iter()
        .filter_map(|(id, was)| {
            let outcome = match (was.as_str(), now.get(id)?.as_str(), applied.contains(id)) {
                (_, "pending", true) => Outcome::Applied,
                (_, "pending", false) if !is_open(id) => Outcome::Failed {
                    log: "ended with a result elyd missed; main does not have it".to_owned(),
                },
                // One that only `now` has applied may have been applied after the answer.
                ("applied", "applied", false) => Outcome::RolledBack {
                    log: "main no longer has it".to_owned(),
                },
                _ => return None,
            };
            Some((*id, outcome))
        })
        .collect()
}

/// Records and audits one result; `detail` is the audit row's.
fn take(elyd: &Elyd, at: i64, id: u64, outcome: &Outcome, detail: &str) {
    if let Err(e) = record(&elyd.root, at, id, outcome) {
        error!("elyd: config proposal {id}: {e}");
    }
    if let Err(e) = elyd.audit(&Caller::elyd(), outcome.action(), &id.to_string(), detail) {
        error!("elyd: auditing config proposal {id}: {e:?}");
    }
    info!("elyd: config proposal {id}: {}", outcome.action());
}

/// The result `message` tells; none, with the reason logged, when it tells none.
fn result(message: zbus::Result<zbus::Message>) -> Option<(u64, Outcome)> {
    match message
        .map_err(|e| format!("reading {NAME}'s signals: {e}"))
        .and_then(|message| outcome(&message))
    {
        Ok(Some(result)) => return Some(result),
        Ok(None) => warn!("elyd: a signal of {NAME} that is no result"),
        Err(e) => error!("elyd: {e}"),
    }
    None
}

/// What the channel answers to `Proposals`: the open proposals and the IDs of those in `main`.
type Listed = (Vec<Open>, Vec<u64>);

/// Takes the results `told` by signals and those the answer `listed` shows were missed, and returns how many were missed; none, with nothing taken, when `/ely` was wiped since `before`, the time of the last wipe and the statuses when the channel was asked.
async fn settle(
    root: &Path,
    (wiped, gate): (&AtomicI64, &RwLock<()>),
    before: &(i64, BTreeMap<u64, String>),
    (listed, told): (Result<Listed, String>, Vec<(u64, Outcome)>),
    take: impl Fn(i64, u64, &Outcome, &str),
) -> Result<Option<usize>, String> {
    let _gate = gate.read().await;
    if wiped.load(Ordering::SeqCst) != before.0 {
        return Ok(None);
    }
    let caught = |outcome: &Outcome| format!("caught up: {}", outcome.detail());
    let listed = listed.and_then(|(open, applied)| {
        let unheard = unheard(&open, &statuses(root, now_ms())?, &told);
        Ok((open, applied, unheard))
    });
    if let Ok((_, _, unheard)) = &listed {
        for (id, created, outcome) in unheard {
            take(*created, *id, outcome, &caught(outcome));
        }
    }
    for (id, outcome) in &told {
        take(now_ms(), *id, outcome, outcome.detail());
    }
    let (open, applied, unheard) = listed?;
    let missed = missed(&before.1, &statuses(root, now_ms())?, &open, &applied);
    for (id, outcome) in &missed {
        take(now_ms(), *id, outcome, &caught(outcome));
    }
    Ok(Some(unheard.len() + missed.len()))
}

/// Asks the channel how its proposals stand and records the results whose signals were missed. ely-configd answers only once it has sent the signals of what it tells, and those are in `signals` before the answer is read; signals of what changed since may be there too. Asks again when `/ely` was wiped meanwhile, as what was read before belongs to what the wipe emptied.
async fn catch_up(
    elyd: &Elyd,
    connection: &zbus::Connection,
    signals: &mut MessageStream,
) -> Result<(), String> {
    loop {
        let before = {
            let _gate = elyd.gate.read().await;
            (
                elyd.wiped.load(Ordering::SeqCst),
                statuses(&elyd.root, now_ms())?,
            )
        };
        let call = connection.call_method(Some(NAME), PATH, Some(NAME), "Proposals", &());
        let (reply, come) = with_signals(call, signals).await;
        let listed = reply
            .and_then(|reply| reply.body().deserialize::<Listed>())
            .map_err(|e| format!("asking {NAME} for its proposals: {e}"));
        let told = come.into_iter().filter_map(result).collect();
        let missed = settle(
            &elyd.root,
            (&elyd.wiped, &elyd.gate),
            &before,
            (listed, told),
            |at, id, outcome, detail| take(elyd, at, id, outcome, detail),
        )
        .await?;
        if let Some(missed) = missed {
            info!("elyd: caught up with {NAME}: {missed} missed");
            return Ok(());
        }
        info!("elyd: asks {NAME} again, as /ely was wiped meanwhile");
    }
}

/// Records the channel's results as they come, and what was missed when it is `running` already or gets a new owner.
async fn attend(
    elyd: &Elyd,
    connection: &zbus::Connection,
    mut signals: MessageStream,
    mut owners: NameOwnerChangedStream,
    running: bool,
) -> String {
    let mut started = running;
    loop {
        if started && let Err(e) = catch_up(elyd, connection, &mut signals).await {
            error!("elyd: {e}");
        }
        started = tokio::select! {
            biased;
            message = signals.next() => {
                let Some(message) = message else {
                    return format!("{NAME}'s signals ended");
                };
                if let Some((id, outcome)) = result(message) {
                    let _gate = elyd.gate.read().await;
                    take(elyd, now_ms(), id, &outcome, outcome.detail());
                }
                false
            }
            change = owners.next() => {
                let Some(change) = change else {
                    return format!("the signals of {NAME}'s owner ended");
                };
                match change.args() {
                    Ok(args) => args.new_owner().is_some(),
                    Err(e) => {
                        error!("elyd: reading {NAME}'s NameOwnerChanged: {e}");
                        false
                    }
                }
            }
        };
    }
}

/// Subscribes to the channel's results and to its owners, and tells whether it has one. The results come last: nobody reads them yet, and once their queue is full zbus reads no answer either.
async fn subscribe(
    connection: &zbus::Connection,
) -> zbus::Result<(MessageStream, NameOwnerChangedStream, bool)> {
    let bus = DBusProxy::new(connection).await?;
    let owners = bus
        .receive_name_owner_changed_with_args(&[(0, NAME)])
        .await?;
    let running = bus.name_has_owner(BusName::try_from(NAME)?).await?;
    let rule = MatchRule::builder()
        .msg_type(Type::Signal)
        .sender(NAME)?
        .interface(NAME)?
        .path(PATH)?
        .build();
    let signals = MessageStream::for_match_rule(rule, connection, None).await?;
    Ok((signals, owners, running))
}

/// Follows the results of the owner of `org.elyos.Config`, on a thread of its own.
pub fn follow(elyd: Arc<Elyd>, connection: &zbus::blocking::Connection) -> Result<(), String> {
    let connection = connection.inner().clone();
    let (signals, owners, running) =
        zbus::block_on(subscribe(&connection)).map_err(|e| format!("following {NAME}: {e}"))?;
    std::thread::spawn(move || {
        let ended = zbus::block_on(attend(&elyd, &connection, signals, owners, running));
        error!("elyd: {ended}");
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::net::UnixStream;
    use std::time::Duration;
    use zbus::connection::Builder;

    /// A connection to a peer standing in for the bus, which sends 65 results, one more than a queue holds, before each answer.
    async fn flooding() -> (zbus::Connection, impl Future<Output = ()>) {
        let (one, other) = UnixStream::pair().unwrap();
        let (connection, peer) = futures::try_join!(
            Builder::async_io_unix_stream(one).p2p().build(),
            Builder::async_io_unix_stream(other)
                .server(zbus::Guid::generate())
                .unwrap()
                .p2p()
                .build(),
        )
        .unwrap();
        let answering = async move {
            let mut calls = MessageStream::from(&peer);
            while let Some(Ok(call)) = calls.next().await {
                for id in 0..65_u64 {
                    peer.emit_signal(None::<&str>, PATH, NAME, "RolledBack", &(id, ""))
                        .await
                        .unwrap();
                }
                let header = call.header();
                match header.member().unwrap().as_str() {
                    "GetNameOwner" => peer.reply(&header, &":1.0").await.unwrap(),
                    "NameHasOwner" => peer.reply(&header, &true).await.unwrap(),
                    other => panic!("{other} is called"),
                }
            }
        };
        (connection, answering)
    }

    #[test]
    fn subscribing_waits_for_no_answer_behind_results_nobody_reads() {
        let (done, subscribed) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            zbus::block_on(async {
                let (connection, answering) = flooding().await;
                tokio::select! {
                    () = answering => panic!("the peer left"),
                    subscribed = subscribe(&connection) => done.send(subscribed.unwrap().2).unwrap(),
                }
            });
        });
        assert_eq!(
            subscribed.recv_timeout(Duration::from_secs(20)),
            Ok(true),
            "the answers never come"
        );
    }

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

    fn listed(id: u64) -> Open {
        let text = || format!("of {id}");
        (id, text(), text(), text(), 7)
    }

    fn proposed(id: u64) -> Outcome {
        let (_, app, reason, patch, _) = listed(id);
        Outcome::Proposed { app, reason, patch }
    }

    fn rows(rows: &[(u64, &str)]) -> BTreeMap<u64, String> {
        rows.iter()
            .map(|(id, status)| (*id, (*status).to_owned()))
            .collect()
    }

    #[test]
    fn a_missed_result_is_what_the_status_and_the_channel_differ_by() {
        for (status, is_open, in_main, action) in [
            ("pending", true, false, None),
            ("pending", false, true, Some("config.applied")),
            ("pending", false, false, Some("config.failed")),
            ("applied", true, false, Some("config.rolled_back")),
            ("applied", false, true, None),
            ("applied", false, false, Some("config.rolled_back")),
            ("rejected", true, false, None),
            ("rejected", false, true, None),
            ("rejected", false, false, None),
            ("failed", true, false, None),
            ("failed", false, true, None),
            ("failed", false, false, None),
        ] {
            let rows = rows(&[(4, status)]);
            let open: Vec<Open> = is_open.then(|| listed(4)).into_iter().collect();
            let applied: &[u64] = if in_main { &[9, 4] } else { &[9] };
            let found: Vec<_> = missed(&rows, &rows, &open, applied)
                .iter()
                .map(|(id, outcome)| (*id, outcome.action()))
                .collect();
            let expected: Vec<_> = action.map(|action| (4, action)).into_iter().collect();
            assert_eq!(
                found, expected,
                "{status}, open {is_open}, in main {in_main}"
            );
        }
    }

    #[test]
    fn a_proposal_made_after_the_channel_was_asked_has_missed_nothing() {
        assert_eq!(missed(&rows(&[]), &rows(&[(4, "pending")]), &[], &[]), []);
    }

    #[test]
    fn a_proposal_applied_after_the_channel_answered_has_not_gone_back() {
        let (before, now) = (rows(&[(4, "pending")]), rows(&[(4, "applied")]));
        assert_eq!(missed(&before, &now, &[listed(4)], &[]), []);
    }

    /// What `settle` takes for a proposal that is open, was not heard of and was then rejected, with the last wipe at `wiped` though it was asked at 0.
    fn settled(wiped: i64) -> (Option<usize>, Vec<(u64, &'static str)>) {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("evolution")).unwrap();
        let taken = std::cell::RefCell::new(Vec::new());
        let missed = futures::executor::block_on(settle(
            dir.path(),
            (&AtomicI64::new(wiped), &RwLock::new(())),
            &(0, rows(&[])),
            (
                Ok((vec![listed(4)], Vec::new())),
                vec![(4, Outcome::Rejected)],
            ),
            |_, id, outcome, _| taken.borrow_mut().push((id, outcome.action())),
        ))
        .unwrap();
        (missed, taken.into_inner())
    }

    #[test]
    fn what_the_channel_told_before_a_wipe_is_not_written_after_it() {
        assert_eq!(
            settled(0),
            (
                Some(1),
                vec![(4, "config.proposed"), (4, "config.rejected")]
            )
        );
        assert_eq!(settled(1), (None, Vec::new()));
    }

    #[test]
    fn results_told_while_the_channel_fails_to_answer_are_taken() {
        let dir = tempfile::tempdir().unwrap();
        let taken = std::cell::RefCell::new(Vec::new());
        let failed = futures::executor::block_on(settle(
            dir.path(),
            (&AtomicI64::new(0), &RwLock::new(())),
            &(0, rows(&[])),
            (Err("gone".to_owned()), vec![(4, Outcome::Rejected)]),
            |_, id, outcome, _| taken.borrow_mut().push((id, outcome.action())),
        ));
        assert_eq!(failed, Err("gone".to_owned()));
        assert_eq!(taken.into_inner(), [(4, "config.rejected")]);
    }

    #[test]
    fn an_open_proposal_gets_its_row_unless_it_has_one_or_its_signal_is_there() {
        let open = [listed(3), listed(4), listed(5), listed(6)];
        let told = [(5, proposed(5)), (6, Outcome::Rejected)];
        assert_eq!(
            unheard(&open, &rows(&[(3, "pending")]), &told),
            [(4, 7, proposed(4)), (6, 7, proposed(6))]
        );
    }
}
