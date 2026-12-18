//! `org.elyos.Ely.Evolution`: so far its `Wipe`, which empties `/ely` (docs/elyd.md section 3, docs/ely-data.md section 9).

use crate::bus::{Elyd, Error, now_ms};
use crate::chat::{self, Chat, Turns};
use crate::collect_wire;
use crate::intents;
use crate::models::{self, Models};
use crate::store;
use log::{error, info};
use std::sync::Arc;
use zbus::interface;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;

pub struct Evolution {
    pub elyd: Arc<Elyd>,
    pub turns: Turns,
    pub models: Models,
}

#[interface(name = "org.elyos.Ely.Evolution")]
impl Evolution {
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
        // Their input and directory stay out of the new audit (docs/ely-data.md section 9).
        crate::runs::end(&self.elyd, connection, |_| true, "cancelled", false).await;
        info!("elyd: {} wipes /ely", caller.app);
        let now = now_ms();
        let wiped = store::wipe(root)
            .and_then(|()| store::open_all(root, now))
            .and_then(|()| models::setup(root, &self.models, now))
            .and_then(|()| store::set_local_only(root, now, local_only))
            .map_err(Error::failed);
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
