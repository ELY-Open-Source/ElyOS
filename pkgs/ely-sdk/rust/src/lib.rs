//! Proxies of elyd's interfaces on the system bus (docs/elyd.md section 3), generated from `org.elyos.Ely.xml` (pkgs/ely-sdk/rust/generated.nix); each module has the async proxy and its blocking twin.
#![allow(
    clippy::type_complexity,
    reason = "the generated proxies spell the D-Bus signatures out as tuples"
)]

pub mod agent;
pub mod audit;
pub mod chat;
pub mod evolution;
pub mod intents;
pub mod memory;
pub mod settings;
pub mod skills;
pub mod terminal;
