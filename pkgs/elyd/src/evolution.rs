//! `org.elyos.Ely.Evolution`: evolving, the generations and their rollback, the layers, and `Wipe`, which empties `/ely` (docs/elyd.md section 3, docs/ely-data.md sections 8 and 9).

use crate::boot;
use crate::bus::{Elyd, Error, now_ms};
use crate::chat::{self, Chat, Turns};
use crate::collect_wire;
use crate::evolve::Evolver;
use crate::generations::{self, Generation};
use crate::intents;
use crate::models::{self, Models};
use crate::store;
use log::{error, info};
use std::collections::HashMap;
use std::sync::Arc;
use tokio::sync::RwLockReadGuard;
use zbus::interface;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;

pub struct Evolution {
    pub elyd: Arc<Elyd>,
    pub turns: Turns,
    pub models: Models,
    pub evolver: Evolver,
}

const SCOPE: &str = "evolution.manage";

impl Evolution {
    /// Decides the call by `SCOPE` and writes its row; the gate, for the call to hold while it uses the stores.
    async fn allow(
        &self,
        header: &Header<'_>,
        action: &str,
        target: &str,
        detail: &str,
    ) -> Result<RwLockReadGuard<'_, ()>, Error> {
        let gate = self.elyd.gate.read().await;
        let caller = self.elyd.caller(header);
        self.elyd.check(&caller, SCOPE, action, target)?;
        self.elyd.audit(&caller, action, target, detail)?;
        Ok(gate)
    }
}

#[interface(name = "org.elyos.Ely.Evolution")]
impl Evolution {
    /// Runs one evolution and returns the new generation's ID, 0 when none was made.
    async fn evolve(&self, #[zbus(header)] header: Header<'_>) -> Result<u64, Error> {
        const ACTION: &str = "Evolution.Evolve";
        let caller = self.elyd.caller(&header);
        {
            let _gate = self.elyd.gate.read().await;
            self.elyd.check(&caller, SCOPE, ACTION, "")?;
        }
        let _running = self.evolver.running.lock().await;
        info!("elyd: {} starts an evolution", caller.app);
        let (evolved, _gate) = self.evolver.evolve().await;
        let cleaned = self.evolver.clean();
        let made = evolved
            .as_ref()
            .ok()
            .and_then(|outcome| outcome.generation.clone());
        let evolved = evolved.and_then(|outcome| cleaned.map(|()| outcome));
        let target = made
            .as_ref()
            .map(|(id, _)| id.to_string())
            .unwrap_or_default();
        let detail = match &evolved {
            Ok(outcome) => {
                serde_json::json!({"cases": outcome.cases, "accepted": outcome.accepted, "discarded": outcome.discarded})
            }
            Err(e) => serde_json::json!({"error": e.to_string()}),
        };
        let mut audited = self
            .elyd
            .audit(&caller, ACTION, &target, &detail.to_string());
        if let Some((id, summary)) = &made {
            audited =
                audited.and(
                    self.elyd
                        .audit(&caller, "evolution.commit", &id.to_string(), summary),
                );
        }
        if made.is_some() {
            boot::announce(&self.elyd.root);
        }
        evolved?;
        audited?;
        let made = made.map_or(0, |(id, _)| id);
        info!(
            "elyd: the evolution {} ends with generation {made}",
            caller.app
        );
        u64::try_from(made).map_err(|_| Error::failed(format!("generation ID {made}")))
    }

    async fn generations(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<Generation>, Error> {
        let _gate = self.allow(&header, "Evolution.Generations", "", "").await?;
        generations::generations(&generations::open(&self.elyd.root)?)
    }

    /// Takes `/ely` back to `generation`, an ancestor of the current one.
    async fn rollback(
        &self,
        generation: u64,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        const ACTION: &str = "Evolution.Rollback";
        let target = generation.to_string();
        let caller = self.elyd.caller(&header);
        {
            let _gate = self.elyd.gate.read().await;
            self.elyd.check(&caller, SCOPE, ACTION, &target)?;
        }
        let _running = self.evolver.running.lock().await;
        let _gate = self.elyd.gate.read().await;
        let to = i64::try_from(generation)
            .map_err(|_| Error::NotFound(format!("no generation {generation}")));
        let rolled = match to {
            Ok(to) => generations::rollback(&self.elyd.root, to),
            Err(e) => Err(e),
        };
        let detail = match &rolled {
            Ok(summary) => summary.clone(),
            Err(e) => serde_json::json!({"error": e.to_string()}).to_string(),
        };
        if rolled.is_ok() {
            boot::announce(&self.elyd.root);
        }
        self.elyd.audit(&caller, ACTION, &target, &detail)?;
        rolled.map(drop)
    }

    async fn set_layer(
        &self,
        layer: String,
        enabled: bool,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        let _gate = self
            .allow(&header, "Evolution.SetLayer", &layer, &enabled.to_string())
            .await?;
        generations::set_layer(&generations::open(&self.elyd.root)?, &layer, enabled)?;
        info!(
            "elyd: layer {layer} is {}",
            if enabled { "on" } else { "off" }
        );
        Ok(())
    }

    async fn layers(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<HashMap<String, bool>, Error> {
        let _gate = self.allow(&header, "Evolution.Layers", "", "").await?;
        Ok(generations::layers(&generations::open(&self.elyd.root)?)?
            .into_iter()
            .collect())
    }

    /// Stops taking calls, ends every turn, deletes everything in `/ely`, rebuilds the empty stores and the models with "local only" as it was (D55), audits itself in the new journal, then announces "local only" and the current intent.
    async fn wipe(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<(), Error> {
        let caller = self.elyd.caller(&header);
        {
            let _gate = self.elyd.gate.read().await;
            self.elyd
                .check(&caller, "evolution.manage", "Evolution.Wipe", "/ely")?;
        }
        let _gate = self.elyd.gate.write().await;
        let at = collect_wire::clock().map_err(Error::failed)?;
        self.elyd
            .wiped
            .store(at, std::sync::atomic::Ordering::SeqCst);
        let root = &self.elyd.root;
        let local_only = store::local_only(root, now_ms()).map_err(Error::failed)?;
        chat::end_all(&self.turns).await;
        self.elyd.answers.clear();
        // Their input and directory stay out of the new audit (docs/ely-data.md section 9).
        crate::runs::end(&self.elyd, connection, |_| true, "cancelled", false).await;
        info!("elyd: {} wipes /ely", caller.app);
        let now = now_ms();
        let wiped = store::wipe(root)
            .and_then(|()| store::open_all(root, now))
            .and_then(|()| models::setup(root, &self.models, now))
            .and_then(|()| store::set_local_only(root, now, local_only))
            .map_err(Error::failed);
        if wiped.is_ok() {
            boot::announce(root);
        }
        let detail = wiped
            .as_ref()
            .err()
            .map(ToString::to_string)
            .unwrap_or_default();
        let audited = self.elyd.audit(&caller, "Evolution.Wipe", "/ely", &detail);
        if let Err(e) = &audited {
            error!("elyd: the wipe by {} is not audited: {e:?}", caller.app);
        }
        let announced = match store::local_only(root, now_ms()) {
            Ok(enabled) => Chat::local_only_changed(&emitter, enabled)
                .await
                .map_err(|e| Error::failed(format!("announcing local only after the wipe: {e}"))),
            Err(e) => Err(Error::failed(format!("local only after the wipe: {e}"))),
        };
        // The emptied store has no current intent.
        let intent = intents::announce(&self.elyd, connection).await;
        let announced = announced.and(intent).map_err(intents::stands);
        let noted = match &announced {
            Ok(()) => Ok(()),
            Err(e) => self
                .elyd
                .audit(&caller, "Evolution.Wipe", "/ely", &e.to_string()),
        };
        wiped.and(audited).and(noted).and(announced)?;
        info!("elyd: {} wiped /ely", caller.app);
        Ok(())
    }
}
