//! `org.elyos.Ely.Skills` (docs/elyd.md section 3): the system Skills of `/etc/ely/skills.json`, each loading only when every file under it is sealed with fs-verity and measures the digest recorded at build time (docs/skills.md section 5).

use crate::bus::{Elyd, Error};
use log::error;
use nix::errno::Errno;
use nix::fcntl::OFlag;
use serde::Deserialize;
use std::collections::BTreeMap;
use std::fs::File;
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use zbus::interface;
use zbus::message::Header;

const SYSTEM: &str = "/etc/ely/skills.json";

const FS_VERITY_HASH_ALG_SHA256: u16 = 1;

/// A system Skill as `ely.skills` builds it: its store path and the fs-verity digest of each file under it, as lowercase hex.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Declared {
    path: PathBuf,
    files: BTreeMap<String, String>,
}

/// `struct fsverity_digest` with room for a SHA-256 digest.
#[repr(C)]
struct VerityDigest {
    algorithm: u16,
    size: u16,
    digest: [u8; 32],
}

// FS_IOC_MEASURE_VERITY's number encodes the header's size only, without the digest that follows it.
nix::ioctl_readwrite_bad!(
    measure_verity,
    nix::request_code_readwrite!(b'f', 134, 4),
    VerityDigest
);

/// The SHA-256 fs-verity digest of `file` as lowercase hex, or why it has none.
fn measure(file: &File) -> Result<String, String> {
    let mut digest = VerityDigest {
        algorithm: 0,
        size: 32,
        digest: [0; 32],
    };
    // SAFETY: `digest` is a live `struct fsverity_digest` whose `size` bytes of room follow its header.
    unsafe { measure_verity(file.as_raw_fd(), &mut digest) }.map_err(|e| match e {
        Errno::ENODATA => "it is not sealed with fs-verity".to_owned(),
        e => format!("measuring its fs-verity digest: {e}"),
    })?;
    if digest.algorithm != FS_VERITY_HASH_ALG_SHA256 {
        return Err(format!(
            "it is sealed with fs-verity hash algorithm {}, not SHA-256",
            digest.algorithm
        ));
    }
    Ok(digest.digest.iter().map(|b| format!("{b:02x}")).collect())
}

/// Every regular file under `dir`, relative to it; anything that is neither a file nor a directory is an error.
fn walk(dir: &Path, relative: &Path, found: &mut Vec<String>) -> Result<(), String> {
    let entries = std::fs::read_dir(dir).map_err(|e| format!("reading {}: {e}", dir.display()))?;
    for entry in entries {
        let entry = entry.map_err(|e| format!("reading {}: {e}", dir.display()))?;
        let name = relative.join(entry.file_name());
        let kind = entry
            .file_type()
            .map_err(|e| format!("{}: {e}", name.display()))?;
        if kind.is_dir() {
            walk(&entry.path(), &name, found)?;
        } else if kind.is_file() {
            let name = name
                .to_str()
                .ok_or_else(|| format!("{} is not UTF-8", name.display()))?;
            found.push(name.to_owned());
        } else {
            return Err(format!(
                "{} is neither a file nor a directory",
                name.display()
            ));
        }
    }
    Ok(())
}

/// Why `declared` may not load, or `None` when the files under its path are the recorded ones, each sealed with its recorded digest.
fn refusal(declared: &Declared) -> Option<String> {
    let mut found = Vec::new();
    if let Err(e) = walk(&declared.path, Path::new(""), &mut found) {
        return Some(e);
    }
    found.sort();
    let recorded: Vec<&String> = declared.files.keys().collect();
    if found.iter().collect::<Vec<_>>() != recorded {
        return Some(format!(
            "its files are {found:?}, not the recorded {recorded:?}"
        ));
    }
    declared.files.iter().find_map(|(name, recorded)| {
        let measured = File::options()
            .read(true)
            .custom_flags(OFlag::O_NOFOLLOW.bits())
            .open(declared.path.join(name))
            .map_err(|e| format!("opening it: {e}"))
            .and_then(|file| measure(&file));
        match measured {
            Ok(measured) if &measured == recorded => None,
            Ok(measured) => Some(format!(
                "{name} measures fs-verity digest {measured}, not the recorded {recorded}"
            )),
            Err(e) => Some(format!("{name}: {e}")),
        }
    })
}

pub struct Skills(pub Arc<Elyd>);

#[interface(name = "org.elyos.Ely.Skills")]
impl Skills {
    /// `(name, layer, state, first_run_confirmed, system)`; a system Skill that does not load is left out and logged.
    async fn list(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<(String, String, String, bool, bool)>, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0.authorize(&caller, "skills.run", "Skills.List", "")?;
        let text =
            std::fs::read_to_string(SYSTEM).map_err(|e| Error::failed(format!("{SYSTEM}: {e}")))?;
        let declared: BTreeMap<String, Declared> =
            serde_json::from_str(&text).map_err(|e| Error::failed(format!("{SYSTEM}: {e}")))?;
        Ok(declared
            .into_iter()
            .filter_map(|(name, skill)| match refusal(&skill) {
                None => Some((name, "system".to_owned(), "active".to_owned(), true, true)),
                Some(reason) => {
                    error!("elyd: the system Skill {name} does not load: {reason}");
                    None
                }
            })
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn declared(dir: &Path, files: &[&str]) -> Declared {
        Declared {
            path: dir.to_owned(),
            files: files
                .iter()
                .map(|name| ((*name).to_owned(), "00".repeat(32)))
                .collect(),
        }
    }

    #[test]
    fn a_skill_whose_files_differ_from_the_recorded_ones_or_are_not_sealed_does_not_load() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("scripts")).unwrap();
        std::fs::write(dir.path().join("SKILL.md"), "---\n").unwrap();
        std::fs::write(dir.path().join("scripts/run"), "").unwrap();
        let extra = refusal(&declared(dir.path(), &["SKILL.md"])).unwrap();
        assert!(extra.contains("not the recorded"), "{extra}");
        let missing = refusal(&declared(
            dir.path(),
            &["SKILL.md", "scripts/go", "scripts/run"],
        ))
        .unwrap();
        assert!(missing.contains("not the recorded"), "{missing}");
        let unsealed = refusal(&declared(dir.path(), &["SKILL.md", "scripts/run"])).unwrap();
        assert!(unsealed.starts_with("SKILL.md: "), "{unsealed}");
        std::os::unix::fs::symlink("SKILL.md", dir.path().join("link")).unwrap();
        let link = refusal(&declared(dir.path(), &["SKILL.md", "scripts/run"])).unwrap();
        assert_eq!(link, "link is neither a file nor a directory");
    }
}
