//! A Skill's permission manifest, the `permissions` of its `metadata.ely` (docs/skills.md section 3); an omitted field grants nothing.

use serde::{Deserialize, Serialize};

#[derive(Debug, Default, Clone, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields, default)]
pub struct Permissions {
    pub files: Access,
    pub programs: Vec<String>,
    pub network: bool,
    pub memory: Access,
    pub intents: Flags,
}

/// Paths or memory categories to read and to write.
#[derive(Debug, Default, Clone, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields, default)]
pub struct Access {
    pub read: Vec<String>,
    pub write: Vec<String>,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields, default)]
pub struct Flags {
    pub read: bool,
    pub write: bool,
}
