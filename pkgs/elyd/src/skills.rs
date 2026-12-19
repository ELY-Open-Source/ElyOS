//! `org.elyos.Ely.Skills` (docs/elyd.md section 3): the system Skills of `/etc/ely/skills.json`, each loading only when every file under it is sealed with fs-verity and measures the digest recorded at build time (docs/skills.md section 5), and run by `ely-agent` in its sandbox (TASKS.md D61).

use crate::bus::{Caller, Elyd, Error, now_ms};
use crate::permissions::Permissions;
use crate::runs::{self, Run};
use crate::user_skills;
use log::{error, info};
use nix::errno::Errno;
use nix::fcntl::OFlag;
use nix::sys::memfd::{MFdFlags, memfd_create};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{AsFd, AsRawFd};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use zbus::interface;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;

const SYSTEM: &str = "/etc/ely/skills.json";

const FS_VERITY_HASH_ALG_SHA256: u16 = 1;

/// The most `Skills.Run` takes in `input` and `cwd` together, as `Memory` takes in a text.
const LONGEST: usize = 64 * 1024;

/// A system Skill as `ely.skills` builds it: its store path, the fs-verity digest of each file under it as lowercase hex, and its manifest.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Declared {
    path: PathBuf,
    files: BTreeMap<String, String>,
    permissions: Permissions,
}

/// The system Skills `ely.skills` declares.
fn declared() -> Result<BTreeMap<String, Declared>, Error> {
    let text =
        std::fs::read_to_string(SYSTEM).map_err(|e| Error::failed(format!("{SYSTEM}: {e}")))?;
    serde_json::from_str(&text).map_err(|e| Error::failed(format!("{SYSTEM}: {e}")))
}

/// The NAR `write` writes, on a read-only descriptor of a memory file.
fn nar(
    write: impl FnOnce(&mut std::io::BufWriter<&File>) -> Result<(), String>,
) -> Result<File, String> {
    let memory = File::from(
        memfd_create(c"ely-skill", MFdFlags::MFD_CLOEXEC)
            .map_err(|e| format!("creating a memory file: {e}"))?,
    );
    let mut out = std::io::BufWriter::new(&memory);
    write(&mut out)?;
    out.flush().map_err(|e| format!("writing the NAR: {e}"))?;
    drop(out);
    File::open(format!("/proc/self/fd/{}", memory.as_raw_fd()))
        .map_err(|e| format!("reopening the NAR read-only: {e}"))
}

/// A random run ID, 32 lowercase hex digits.
pub fn run_id() -> Result<String, String> {
    let mut bytes = [0u8; 16];
    File::open("/dev/urandom")
        .and_then(|mut random| random.read_exact(&mut bytes))
        .map_err(|e| format!("reading /dev/urandom: {e}"))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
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

/// The files under `declared`'s path, opened, when they are the recorded ones and each opened file is sealed with its recorded digest; otherwise why it may not load. A sealed file does not change, so what is read from these is what was measured.
fn opened(declared: &Declared) -> Result<BTreeMap<String, File>, String> {
    let mut found = Vec::new();
    walk(&declared.path, Path::new(""), &mut found)?;
    found.sort();
    let recorded: Vec<&String> = declared.files.keys().collect();
    if found.iter().collect::<Vec<_>>() != recorded {
        return Err(format!(
            "its files are {found:?}, not the recorded {recorded:?}"
        ));
    }
    (declared.files.iter())
        .map(|(name, recorded)| {
            let file = File::options()
                .read(true)
                .custom_flags(OFlag::O_NOFOLLOW.bits())
                .open(declared.path.join(name))
                .map_err(|e| format!("{name}: opening it: {e}"))?;
            match measure(&file) {
                Ok(measured) if &measured == recorded => Ok((name.clone(), file)),
                Ok(measured) => Err(format!(
                    "{name} measures fs-verity digest {measured}, not the recorded {recorded}"
                )),
                Err(e) => Err(format!("{name}: {e}")),
            }
        })
        .collect()
}

pub struct Skills(pub Arc<Elyd>);

#[interface(name = "org.elyos.Ely.Skills")]
impl Skills {
    /// `(name, layer, state, first_run_confirmed, system)`; a Skill that does not load is left out and logged.
    async fn list(
        &self,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<Vec<(String, String, String, bool, bool)>, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0.authorize(&caller, "skills.run", "Skills.List", "")?;
        let mut listed: Vec<_> = declared()?
            .into_iter()
            .filter_map(|(name, skill)| match opened(&skill) {
                Ok(_) => Some((name, "system".to_owned(), "active".to_owned(), true, true)),
                Err(reason) => {
                    error!("elyd: the system Skill {name} does not load: {reason}");
                    None
                }
            })
            .collect();
        let root = &self.0.root;
        let keys =
            user_skills::keys(Path::new(user_skills::OFFICIAL), root).map_err(Error::failed)?;
        let denied = |name: &str, reason: &str| {
            let detail = serde_json::json!({ "error": reason });
            self.0
                .append(&caller, "Skills.List", name, "denied", &detail.to_string())
        };
        listed.extend(user_skills::list(root, &keys, now_ms(), denied)?);
        listed.extend(crate::evolved_skills::list(root, now_ms(), denied)?);
        Ok(listed)
    }

    /// Installs a user Skill from the NAR of its directory and its minisign signature (docs/skills.md section 5, TASKS.md D62).
    async fn install(
        &self,
        nar: zbus::zvariant::OwnedFd,
        signature: zbus::zvariant::OwnedFd,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<String, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0
            .check(&caller, "skills.manage", "Skills.Install", "")?;
        let root = &self.0.root;
        let signed = user_skills::keys(Path::new(user_skills::OFFICIAL), root)
            .map_err(Error::failed)
            .and_then(|keys| {
                let signed = user_skills::signed(&keys, nar.into(), signature.into())?;
                Ok((keys, signed))
            });
        let name = (signed.as_ref())
            .map(|(_, signed)| signed.vouched.name.clone())
            .unwrap_or_default();
        let installed = signed.and_then(|(keys, signed)| {
            user_skills::install(root, &keys, signed, now_ms(), |vouched| {
                let detail = serde_json::json!({ "signer": vouched.signer, "permissions": vouched.permissions });
                self.0
                    .audit(&caller, "Skills.Install", &vouched.name, &detail.to_string())
            })
        });
        match installed {
            Ok(vouched) => Ok(vouched.name),
            Err(e) => {
                let decision = match e {
                    Error::Denied(_) => "denied",
                    _ => "allowed",
                };
                info!(
                    "elyd: did not install the user Skill {name:?} for {}: {e}",
                    caller.app
                );
                let detail = serde_json::json!({ "error": e.to_string() });
                self.0.append(
                    &caller,
                    "Skills.Install",
                    &name,
                    decision,
                    &detail.to_string(),
                )?;
                Err(e)
            }
        }
    }

    /// Promotes the trial Skill `name` once a run of it succeeded: signs it with the local key, moves it to the accepted area and commits it as a generation (TASKS.md D67 (6)).
    async fn promote(&self, name: String, #[zbus(header)] header: Header<'_>) -> Result<(), Error> {
        const ACTION: &str = "Skills.Promote";
        let caller = self.0.caller(&header);
        {
            let _gate = self.0.gate.read().await;
            self.0.check(&caller, "skills.manage", ACTION, &name)?;
        }
        let _generating = self.0.generating.lock().await;
        let _gate = self.0.gate.read().await;
        let promoted = crate::promote::promote(
            &self.0.root,
            &name,
            |generation, summary, vouched| {
                let detail = serde_json::json!({ "signer": vouched.signer, "permissions": vouched.permissions });
                self.0.audit(&caller, ACTION, &name, &detail.to_string())?;
                self.0.audit(
                    &caller,
                    "evolution.commit",
                    &generation.to_string(),
                    summary,
                )
            },
        );
        match promoted {
            Ok(_) => {
                crate::boot::announce(&self.0.root);
                Ok(())
            }
            Err(e) => {
                info!(
                    "elyd: did not promote the Skill {name:?} for {}: {e}",
                    caller.app
                );
                let detail = serde_json::json!({ "error": e.to_string() });
                self.0
                    .append(&caller, ACTION, &name, "allowed", &detail.to_string())?;
                Err(e)
            }
        }
    }

    /// Hands a run of the system Skill `name` to the registered `ely-agent`: `input` is the command line as a JSON string array, `cwd` the manifest's `$CWD`; `RunFinished` tells the caller how it ended (TASKS.md D61).
    async fn run(
        &self,
        name: String,
        input: String,
        cwd: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> Result<String, Error> {
        let _gate = self.0.gate.read().await;
        let caller = self.0.caller(&header);
        self.0.check(&caller, "skills.run", "Skills.Run", &name)?;
        let started = self
            .start(&caller, &header, connection, &name, &input, &cwd)
            .await;
        // A user Skill refused or failing its check is Denied, with the row start wrote.
        if let Some(e) = started
            .as_ref()
            .err()
            .filter(|e| !matches!(e, Error::Denied(_)))
        {
            let detail = serde_json::json!({ "input": input, "cwd": cwd, "error": e.to_string() });
            self.0
                .audit(&caller, "Skills.Run", &name, &detail.to_string())?;
        }
        started
    }

    /// The user's answer to a confirmation this shell was asked for (TASKS.md D63).
    async fn answer(
        &self,
        request: String,
        allow: bool,
        #[zbus(header)] header: Header<'_>,
    ) -> Result<(), Error> {
        crate::confirm::answer(&self.0, &header, &request, allow).await
    }

    /// Asks the registered shell to confirm `permissions` of `skill`: its first run, or a permission beyond its manifest; elyd refuses it itself after `seconds` (TASKS.md D63).
    #[zbus(signal)]
    pub async fn confirm_requested(
        emitter: &SignalEmitter<'_>,
        request: &str,
        skill: &str,
        kind: &str,
        permissions: &[String],
        seconds: u32,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    pub async fn run_finished(
        emitter: &SignalEmitter<'_>,
        run: &str,
        exit: i32,
        output: &str,
    ) -> zbus::Result<()>;
}

impl Skills {
    async fn start(
        &self,
        caller: &Caller,
        header: &Header<'_>,
        connection: &zbus::Connection,
        name: &str,
        input: &str,
        cwd: &str,
    ) -> Result<String, Error> {
        if input.len() + cwd.len() > LONGEST {
            return Err(Error::Invalid(format!(
                "input and cwd are longer than {LONGEST} bytes"
            )));
        }
        let command: Vec<String> = serde_json::from_str(input)
            .map_err(|e| Error::Invalid(format!("input is not a JSON string array: {e}")))?;
        if command.first().is_none_or(String::is_empty) {
            return Err(Error::Invalid("input names no program".to_owned()));
        }
        if !Path::new(cwd).is_absolute() || cwd.contains('\0') {
            return Err(Error::Invalid(format!(
                "cwd {cwd:?} is not an absolute path"
            )));
        }
        let (nar, manifest) = match declared()?.remove(name) {
            Some(skill) => {
                let files = opened(&skill).map_err(|reason| {
                    Error::failed(format!("the system Skill {name} does not load: {reason}"))
                })?;
                let nar = nar(|out| crate::nar::write(files, out)).map_err(Error::failed)?;
                (nar, skill.permissions)
            }
            None => self.user(caller, connection, name, input, cwd).await?,
        };
        let agent = (self.0.runs.registered("ely-agent"))
            .ok_or_else(|| Error::failed("no ely-agent is registered".to_owned()))?;
        let id = run_id().map_err(Error::failed)?;
        let permissions = serde_json::to_string(&manifest)
            .map_err(|e| Error::failed(format!("the manifest of {name}: {e}")))?;
        let asking = header
            .sender()
            .ok_or_else(|| Error::failed("a call came without a sender".to_owned()))?;
        let detail = serde_json::json!({ "run": id, "input": input, "cwd": cwd });
        self.0
            .audit(caller, "Skills.Run", name, &detail.to_string())?;
        self.0.runs.start(
            &self.0,
            id.clone(),
            Run {
                skill: name.to_owned(),
                caller: asking.to_owned().into(),
                app: caller.app.clone(),
                agent: agent.clone(),
                input: input.to_owned(),
                cwd: cwd.to_owned(),
                scopes: runs::scopes(&manifest),
            },
        )?;
        let sent = match SignalEmitter::new(connection, crate::chat::PATH)
            .map(|emitter| emitter.set_destination(agent.into()))
        {
            Ok(emitter) => {
                crate::index::Agent::run_requested(
                    &emitter,
                    &id,
                    name,
                    nar.as_fd().into(),
                    input,
                    cwd,
                    &permissions,
                )
                .await
            }
            Err(e) => Err(e),
        };
        match sent {
            Ok(()) => info!("elyd: run {id} of {name} handed to ely-agent"),
            Err(e) => match self.0.runs.abandon(&id) {
                Some(_) => {
                    return Err(Error::failed(format!("handing run {id} to ely-agent: {e}")));
                }
                // Whoever took the run from the runs ended it and told the caller.
                None => info!("elyd: run {id} of {name} ended while it was handed over: {e}"),
            },
        }
        Ok(id)
    }

    /// The NAR and manifest of the user or evolved Skill `name`, once the user allowed its first run (TASKS.md D63 (3), D67 (5)).
    async fn user(
        &self,
        caller: &Caller,
        connection: &zbus::Connection,
        name: &str,
        input: &str,
        cwd: &str,
    ) -> Result<(File, Permissions), Error> {
        let root = &self.0.root;
        let keys =
            user_skills::keys(Path::new(user_skills::OFFICIAL), root).map_err(Error::failed)?;
        let (found, layer) = match user_skills::runnable(root, &keys, name, now_ms()) {
            Ok(None) => (
                crate::evolved_skills::runnable(root, name, now_ms()),
                "evolved",
            ),
            found => (found, "user"),
        };
        let skill = match found {
            Ok(Some(skill)) => skill,
            Ok(None) => return Err(Error::NotFound(format!("no Skill {name}"))),
            Err(Error::Denied(reason)) => {
                let error = format!("the {layer} Skill {name} does not load: {reason}");
                error!("elyd: {error}");
                let detail = serde_json::json!({ "input": input, "cwd": cwd, "error": error });
                self.0
                    .append(caller, "Skills.Run", name, "denied", &detail.to_string())?;
                return Err(Error::Denied(error));
            }
            Err(e) => return Err(e),
        };
        if !skill.confirmed {
            let permissions = crate::confirm::listed(&skill.permissions);
            let allowed =
                crate::confirm::ask(&self.0, connection, name, "first-run", &permissions).await?;
            let detail =
                serde_json::json!({ "input": input, "cwd": cwd, "permissions": permissions });
            let decision = crate::confirm::decision(allowed);
            self.0
                .append(caller, "Skills.Run", name, decision, &detail.to_string())?;
            if !allowed {
                info!("elyd: the first run of the {layer} Skill {name} is refused");
                return Err(Error::Denied(format!(
                    "the user did not allow the first run of {name}"
                )));
            }
            user_skills::confirm_first_run(root, layer, name, &skill.sha256, now_ms())?;
        }
        let nar = nar(|out| {
            out.write_all(&skill.nar)
                .map_err(|e| format!("writing the NAR: {e}"))
        })
        .map_err(Error::failed)?;
        Ok((nar, skill.permissions))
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
            permissions: Permissions::default(),
        }
    }

    #[test]
    fn a_skill_whose_files_differ_from_the_recorded_ones_or_are_not_sealed_does_not_load() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join("scripts")).unwrap();
        std::fs::write(dir.path().join("SKILL.md"), "---\n").unwrap();
        std::fs::write(dir.path().join("scripts/run"), "").unwrap();
        let extra = opened(&declared(dir.path(), &["SKILL.md"])).unwrap_err();
        assert!(extra.contains("not the recorded"), "{extra}");
        let missing = opened(&declared(
            dir.path(),
            &["SKILL.md", "scripts/go", "scripts/run"],
        ))
        .unwrap_err();
        assert!(missing.contains("not the recorded"), "{missing}");
        let unsealed = opened(&declared(dir.path(), &["SKILL.md", "scripts/run"])).unwrap_err();
        assert!(unsealed.starts_with("SKILL.md: "), "{unsealed}");
        std::os::unix::fs::symlink("SKILL.md", dir.path().join("link")).unwrap();
        let link = opened(&declared(dir.path(), &["SKILL.md", "scripts/run"])).unwrap_err();
        assert_eq!(link, "link is neither a file nor a directory");
    }
}
