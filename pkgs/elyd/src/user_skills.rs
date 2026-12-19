//! The user layer of Skills (docs/skills.md sections 4 and 5, TASKS.md D62): `Skills.Install` checks a Skill's NAR against its minisign signature from a trusted key and against its `SKILL.md`, then puts it under `/ely/skills/user`; every listing checks it again.

use crate::bus::Error;
use crate::permissions::Permissions;
use crate::store::{self, SKILLS};
use base64::Engine;
use log::{error, info};
use minisign_verify::{PublicKey, Signature};
use nix::errno::Errno;
use nix::fcntl::{AT_FDCWD, RenameFlags, renameat2};
use nix_nar::{Content, Decoder, Encoder, NarError};
use rusqlite::{Connection, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::{File, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom, Write};
use std::os::fd::OwnedFd;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::Path;

/// The official keys of `ely.skills.trustedKeys`.
pub const OFFICIAL: &str = "/etc/ely/skills/trusted";

/// Under `/ely`: the user layer, and the third-party keys the owner trusts (docs/ely-data.md section 7).
const USER: &str = "skills/user";
const THIRD_PARTY: &str = "skills/keys/trusted";

const LARGEST_NAR: u64 = 16 * 1024 * 1024;
const LARGEST_SIGNATURE: u64 = 64 * 1024;

/// A trusted minisign public key and its key ID as `minisign` shows it.
pub struct Key {
    pub id: String,
    key: PublicKey,
}

/// What a signature from a trusted key vouches for.
#[derive(Debug, PartialEq)]
pub struct Vouched {
    pub name: String,
    pub version: String,
    pub permissions: String,
    pub signer: String,
}

/// `(name, layer, state, first_run_confirmed, system)` of `Skills.List`.
pub type Row = (String, String, String, bool, bool);

/// The keys of `official` and the third-party keys under `root`; a missing directory holds none.
pub fn keys(official: &Path, root: &Path) -> Result<Vec<Key>, String> {
    let mut keys = Vec::new();
    for dir in [official.to_owned(), root.join(THIRD_PARTY)] {
        let entries = match std::fs::read_dir(&dir) {
            Ok(entries) => entries,
            Err(e) if e.kind() == ErrorKind::NotFound => continue,
            Err(e) => return Err(format!("reading {}: {e}", dir.display())),
        };
        let mut paths = (entries.map(|entry| entry.map(|entry| entry.path())))
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| format!("reading {}: {e}", dir.display()))?;
        paths.sort();
        for path in paths
            .iter()
            .filter(|path| path.extension() == Some("pub".as_ref()))
        {
            let key = std::fs::read_to_string(path)
                .map_err(|e| e.to_string())
                .and_then(|text| key(&text));
            keys.push(key.map_err(|e| format!("{}: {e}", path.display()))?);
        }
    }
    Ok(keys)
}

/// A public key from the text of a minisign `.pub` file.
pub fn key(text: &str) -> Result<Key, String> {
    let key = PublicKey::decode(text).map_err(|e| format!("not a minisign public key: {e}"))?;
    let bytes = (text.lines().nth(1))
        .map(|line| base64::engine::general_purpose::STANDARD.decode(line.trim()))
        .ok_or("no key line")?
        .map_err(|e| e.to_string())?;
    let id = bytes
        .get(2..10)
        .and_then(|id| <[u8; 8]>::try_from(id).ok())
        .ok_or("a key too short for a key ID")?;
    Ok(Key {
        id: format!("{:016X}", u64::from_le_bytes(id)),
        key,
    })
}

/// Whether `name` is a Skill name of docs/skills.md section 2.
fn valid_name(name: &str) -> bool {
    (1..=64).contains(&name.len())
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        && !name.starts_with('-')
        && !name.ends_with('-')
        && !name.contains("--")
}

/// What `signature` vouches for when a trusted key made it over `nar`; a key of another ID or algorithm is passed over.
fn verify(keys: &[Key], nar: &[u8], signature: &str) -> Result<Vouched, String> {
    let signature =
        Signature::decode(signature).map_err(|e| format!("the signature does not decode: {e}"))?;
    let signer = (keys.iter())
        .find_map(|key| match key.key.verify(nar, &signature, false) {
            Ok(()) => Some(Ok(key.id.clone())),
            Err(
                minisign_verify::Error::UnexpectedKeyId
                | minisign_verify::Error::UnexpectedAlgorithm,
            ) => None,
            Err(e) => Some(Err(format!("it does not verify with key {}: {e}", key.id))),
        })
        .unwrap_or_else(|| Err("no trusted key signed it".to_owned()))?;
    let comment = signature.trusted_comment();
    let fields: Option<Vec<(&str, &str)>> = comment
        .split(' ')
        .map(|field| field.split_once('='))
        .collect();
    match fields.as_deref() {
        Some(
            [
                ("name", name),
                ("version", version),
                ("permissions", permissions),
            ],
        ) if valid_name(name) => Ok(Vouched {
            name: (*name).to_owned(),
            version: (*version).to_owned(),
            permissions: (*permissions).to_owned(),
            signer,
        }),
        _ => Err(format!(
            "its trusted comment {comment:?} is not name=<name> version=<version> permissions=<sha256>"
        )),
    }
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The frontmatter fields of the Agent Skills specification (docs/skills.md section 2).
const FIELDS: [&str; 6] = [
    "name",
    "description",
    "license",
    "compatibility",
    "metadata",
    "allowed-tools",
];

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Ely {
    version: String,
    #[serde(default = "nothing")]
    permissions: Value,
}

fn nothing() -> Value {
    serde_json::json!({})
}

/// The string `field` of `front`, when present, of at most `longest` characters.
fn text<'a>(
    front: &'a Map<String, Value>,
    field: &str,
    longest: usize,
) -> Result<Option<&'a str>, String> {
    match front.get(field) {
        None => Ok(None),
        Some(Value::String(text)) if (1..=longest).contains(&text.chars().count()) => {
            Ok(Some(text))
        }
        Some(_) => Err(format!(
            "{field} of SKILL.md is not a string of 1 to {longest} characters"
        )),
    }
}

/// `permissions` as a manifest of docs/skills.md section 3, its groups objects as they are written there.
fn manifest(permissions: &Value) -> Result<Permissions, String> {
    let Value::Object(fields) = permissions else {
        return Err("the permissions of SKILL.md are not an object".to_owned());
    };
    for group in ["files", "memory", "intents"] {
        if fields.get(group).is_some_and(|value| !value.is_object()) {
            return Err(format!("permissions.{group} of SKILL.md is not an object"));
        }
    }
    serde_json::from_value::<Permissions>(permissions.clone())
        .map_err(|e| format!("the permissions of SKILL.md: {e}"))
}

/// What a valid `SKILL.md` declares: its name, version, manifest and the manifest's sha256 (TASKS.md D62 (1)).
#[derive(Debug)]
pub struct Declared {
    pub name: String,
    pub version: String,
    pub permissions: Permissions,
    pub sha256: String,
}

pub fn declared(skill: &str) -> Result<Declared, String> {
    let mut lines = skill.lines();
    if lines.next() != Some("---") {
        return Err("SKILL.md does not start with ---".to_owned());
    }
    let mut yaml = String::new();
    for line in lines {
        if line != "---" {
            yaml.push_str(line);
            yaml.push('\n');
            continue;
        }
        let front: Map<String, Value> = serde_saphyr::from_str(&yaml)
            .map_err(|e| format!("the frontmatter of SKILL.md: {e}"))?;
        if let Some(field) = front.keys().find(|field| !FIELDS.contains(&field.as_str())) {
            return Err(format!("SKILL.md has the unknown field {field}"));
        }
        let name = text(&front, "name", 64)?.ok_or("SKILL.md has no name")?;
        text(&front, "description", 1024)?.ok_or("SKILL.md has no description")?;
        text(&front, "license", usize::MAX)?;
        text(&front, "compatibility", 500)?;
        text(&front, "allowed-tools", usize::MAX)?;
        let metadata = match front.get("metadata") {
            None => Map::new(),
            Some(Value::Object(metadata)) => metadata.clone(),
            Some(_) => return Err("metadata of SKILL.md is not a mapping".to_owned()),
        };
        let ely = match metadata.get("ely") {
            Some(Value::String(ely)) => match serde_json::from_str(ely)
                .map_err(|e| format!("metadata.ely of SKILL.md: {e}"))?
            {
                ely @ Value::Object(_) => serde_json::from_value(ely)
                    .map_err(|e| format!("metadata.ely of SKILL.md: {e}"))?,
                _ => return Err("metadata.ely of SKILL.md is not a JSON object".to_owned()),
            },
            Some(_) => return Err("metadata.ely of SKILL.md is not a string".to_owned()),
            None => Ely {
                version: "0.0.0".to_owned(),
                permissions: nothing(),
            },
        };
        if let Some((key, _)) = metadata.iter().find(|(_, value)| !value.is_string()) {
            return Err(format!("metadata.{key} of SKILL.md is not a string"));
        }
        semver::Version::parse(&ely.version)
            .map_err(|e| format!("the version {} of SKILL.md: {e}", ely.version))?;
        let mut permissions = ely.permissions;
        let parsed = manifest(&permissions)?;
        permissions.sort_all_objects();
        return Ok(Declared {
            name: name.to_owned(),
            version: ely.version,
            permissions: parsed,
            sha256: hex(&Sha256::digest(permissions.to_string())),
        });
    }
    Err("the frontmatter of SKILL.md does not end with ---".to_owned())
}

/// A missing file means the Skill is not what was signed; any other I/O error is elyd's.
fn io(what: String, e: &std::io::Error) -> Error {
    match e.kind() {
        ErrorKind::NotFound => Error::Denied(format!("{what}: {e}")),
        _ => Error::failed(format!("{what}: {e}")),
    }
}

/// The text of the file at `path`; a file that is missing or not UTF-8 is not what was signed.
pub fn utf8(path: &Path) -> Result<String, Error> {
    let bytes = std::fs::read(path).map_err(|e| io(format!("reading {}", path.display()), &e))?;
    String::from_utf8(bytes).map_err(|_| Error::Denied(format!("{} is not UTF-8", path.display())))
}

/// The NAR of `dir`, as `nix-store --dump` writes it.
pub fn archive(dir: &Path) -> Result<Vec<u8>, Error> {
    let mut nar = Vec::new();
    let what = || format!("archiving {}", dir.display());
    Encoder::new(dir)
        .and_then(|mut encoder| Ok(std::io::copy(&mut encoder, &mut nar)?))
        .map_err(|e| match e {
            NarError::IoError(e) => io(what(), &e),
            e => Error::Denied(format!("{}: {e}", what())),
        })?;
    Ok(nar)
}

/// Checks `dir` against `signature`: its NAR verifies with a trusted key, and its `SKILL.md` declares the name, version and manifest the signature vouches for; returns what it vouches for, the manifest and the NAR.
pub fn checked(
    keys: &[Key],
    dir: &Path,
    signature: &str,
) -> Result<(Vouched, Permissions, Vec<u8>), Error> {
    let nar = archive(dir)?;
    let vouched = verify(keys, &nar, signature).map_err(Error::Denied)?;
    let skill = utf8(&dir.join("SKILL.md"))?;
    let Declared {
        name,
        version,
        permissions,
        sha256,
    } = declared(&skill).map_err(Error::Denied)?;
    if (&name, &version, &sha256) != (&vouched.name, &vouched.version, &vouched.permissions) {
        return Err(Error::Denied(format!(
            "its SKILL.md declares name {name}, version {version} and permissions {sha256}, the signature {}, {} and {}",
            vouched.name, vouched.version, vouched.permissions
        )));
    }
    Ok((vouched, permissions, nar))
}

/// Up to `largest` bytes of the regular file `fd`, from its start.
fn read(fd: OwnedFd, what: &str, largest: u64) -> Result<Vec<u8>, Error> {
    let mut file = File::from(fd);
    // The descriptor is the caller's, so failing to read it is the caller's error.
    let failed = |e: std::io::Error| Error::Invalid(format!("reading the {what}: {e}"));
    if !file.metadata().map_err(failed)?.is_file() {
        return Err(Error::Invalid(format!("the {what} is not a regular file")));
    }
    let mut bytes = Vec::new();
    file.seek(SeekFrom::Start(0))
        .and_then(|_| file.take(largest + 1).read_to_end(&mut bytes))
        .map_err(failed)?;
    if bytes.len() as u64 > largest {
        return Err(Error::Invalid(format!(
            "the {what} is longer than {largest} bytes"
        )));
    }
    Ok(bytes)
}

/// A Skill's NAR and signature as `Install` read them, and what the signature vouches for.
pub struct Signed {
    pub vouched: Vouched,
    nar: Vec<u8>,
    signature: String,
}

/// Reads the NAR and signature `Install` takes and verifies the signature with `keys`.
pub fn signed(keys: &[Key], nar: OwnedFd, signature: OwnedFd) -> Result<Signed, Error> {
    let nar = read(nar, "NAR", LARGEST_NAR)?;
    let signature = String::from_utf8(read(signature, "signature", LARGEST_SIGNATURE)?)
        .map_err(|_| Error::Invalid("the signature is not UTF-8".to_owned()))?;
    let vouched = verify(keys, &nar, &signature).map_err(Error::Denied)?;
    Ok(Signed {
        vouched,
        nar,
        signature,
    })
}

/// Installs the signed Skill under `root` when its NAR unpacks to the files it vouches for (TASKS.md D62 (3)): `audited` writes the audit row before the record is committed, and a failure after the Skill was moved in moves the old one back.
pub fn install(
    root: &Path,
    keys: &[Key],
    signed: Signed,
    now: i64,
    audited: impl FnOnce(&Vouched) -> Result<(), Error>,
) -> Result<Vouched, Error> {
    let name = &signed.vouched.name;
    let user = root.join(USER);
    match std::fs::DirBuilder::new().mode(0o700).create(&user) {
        Err(e) if e.kind() != ErrorKind::AlreadyExists => {
            return Err(Error::failed(format!("creating {}: {e}", user.display())));
        }
        _ => {}
    }
    let id = crate::skills::run_id().map_err(Error::failed)?;
    let staging = user.join(format!(".{name}-{id}"));
    let written = user.join(format!(".{name}-{id}.minisig"));
    let mut stranded = false;
    let installed = stage(keys, &signed.nar, &signed.signature, &staging).and_then(|vouched| {
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&written)
            .and_then(|mut file| file.write_all(signed.signature.as_bytes()))
            .map_err(|e| Error::failed(format!("writing {}: {e}", written.display())))?;
        let path = SKILLS.path(root, now).map_err(Error::failed)?;
        let recording = |e: String| {
            Error::failed(format!(
                "{}: recording the user Skill {name}: {e}",
                path.display()
            ))
        };
        let mut conn = SKILLS.open(&path).map_err(Error::failed)?;
        let transaction = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|e| recording(e.to_string()))?;
        record(&transaction, root, &vouched, &signed.nar, now).map_err(recording)?;
        let moves = [
            (staging.as_path(), user.join(name)),
            (written.as_path(), user.join(format!("{name}.minisig"))),
        ];
        let mut done = Vec::new();
        let placed = moves.iter().try_for_each(|(from, to)| {
            done.push((from, to, swap(from, to)?));
            Ok::<(), String>(())
        });
        let committed = placed.map_err(Error::failed).and_then(|()| {
            audited(&vouched)?;
            transaction.commit().map_err(|e| recording(e.to_string()))
        });
        if let Err(e) = committed {
            for (from, to, exchanged) in done.into_iter().rev() {
                if let Err(undone) = unswap(from, to, exchanged) {
                    error!("elyd: putting back the user Skill {name}: {undone}");
                    stranded = true;
                }
            }
            return Err(e);
        }
        info!(
            "elyd: installed the user Skill {name} {} signed by {}",
            vouched.version, vouched.signer
        );
        Ok(vouched)
    });
    if stranded {
        error!(
            "elyd: kept {} and {}, which may hold the user Skill {name} as it was before",
            staging.display(),
            written.display()
        );
        return installed;
    }
    let removed = [
        std::fs::remove_dir_all(&staging).map_err(|e| (&staging, e)),
        std::fs::remove_file(&written).map_err(|e| (&written, e)),
    ];
    for (path, e) in removed.into_iter().filter_map(Result::err) {
        if e.kind() != ErrorKind::NotFound {
            error!("elyd: removing {}: {e}", path.display());
        }
    }
    installed
}

/// Unpacks `nar` into `staging` with the modes of docs/ely-data.md section 1 and checks what it unpacked to.
fn stage(keys: &[Key], nar: &[u8], signature: &str, staging: &Path) -> Result<Vouched, Error> {
    let denied = |e: NarError| Error::Denied(format!("the NAR: {e}"));
    let decoder = Decoder::new(nar).map_err(denied)?;
    let mut seen = HashSet::new();
    let mut directories = HashSet::from([String::new()]);
    for entry in decoder.entries().map_err(denied)? {
        let entry = entry.map_err(denied)?;
        if let Some(path) = &entry.path {
            let path = path.as_str();
            let parent = path.rsplit_once('/').map_or("", |(parent, _)| parent);
            if !directories.contains(parent) {
                return Err(Error::Denied(format!(
                    "the NAR names {path:?} outside its directories"
                )));
            }
            if matches!(entry.content, Content::Directory) {
                directories.insert(path.to_owned());
            }
            let bad = |part: &str| {
                part.is_empty()
                    || part == "."
                    || part == ".."
                    || part.len() > 255
                    || part.contains('\0')
            };
            if path.split('/').any(bad) {
                return Err(Error::Denied(format!("the NAR names the entry {path:?}")));
            }
            if !seen.insert(path.to_owned()) {
                return Err(Error::Denied(format!("the NAR names {path:?} twice")));
            }
        }
        match (&entry.path, &entry.content) {
            (_, Content::Symlink { .. }) => {
                return Err(Error::Denied("the NAR holds a symbolic link".to_owned()));
            }
            (None, Content::File { .. }) => {
                return Err(Error::Denied(
                    "the NAR is a file, not a directory".to_owned(),
                ));
            }
            _ => {}
        }
    }
    (Decoder::new(nar).and_then(|decoder| decoder.unpack(staging))).map_err(|e| {
        let what = format!("unpacking the NAR into {}", staging.display());
        match e {
            NarError::IoError(e) => Error::failed(format!("{what}: {e}")),
            e => Error::Denied(format!("{what}: {e}")),
        }
    })?;
    own(staging).map_err(Error::failed)?;
    let (vouched, _, unpacked) = checked(keys, staging, signature)?;
    if unpacked != nar {
        return Err(Error::Denied(
            "the NAR is not the one its files archive to".to_owned(),
        ));
    }
    Ok(vouched)
}

/// Gives `dir` and everything under it elyd's modes: 0700 for directories and executables, 0600 for other files.
pub fn own(dir: &Path) -> Result<(), String> {
    let set = |path: &Path, mode| {
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode))
            .map_err(|e| format!("setting the mode of {}: {e}", path.display()))
    };
    set(dir, 0o700)?;
    let entries = std::fs::read_dir(dir).map_err(|e| format!("reading {}: {e}", dir.display()))?;
    for entry in entries {
        let path = entry
            .map_err(|e| format!("reading {}: {e}", dir.display()))?
            .path();
        let metadata = std::fs::symlink_metadata(&path)
            .map_err(|e| format!("reading {}: {e}", path.display()))?;
        if metadata.is_dir() {
            own(&path)?;
        } else if metadata.permissions().mode() & 0o111 != 0 {
            set(&path, 0o700)?;
        } else {
            set(&path, 0o600)?;
        }
    }
    Ok(())
}

/// Moves `from` to `to`, or exchanges them when `to` exists; true when it exchanged.
fn swap(from: &Path, to: &Path) -> Result<bool, String> {
    let rename = |flags| renameat2(AT_FDCWD, from, AT_FDCWD, to, flags);
    match rename(RenameFlags::RENAME_NOREPLACE) {
        Ok(()) => Ok(false),
        Err(Errno::EEXIST) => rename(RenameFlags::RENAME_EXCHANGE).map(|()| true),
        Err(e) => Err(e),
    }
    .map_err(|e| format!("moving {} to {}: {e}", from.display(), to.display()))
}

/// Undoes `swap`.
fn unswap(from: &Path, to: &Path, exchanged: bool) -> Result<(), String> {
    if exchanged {
        renameat2(AT_FDCWD, from, AT_FDCWD, to, RenameFlags::RENAME_EXCHANGE)
    } else {
        renameat2(AT_FDCWD, to, AT_FDCWD, from, RenameFlags::RENAME_NOREPLACE)
    }
    .map_err(|e| format!("moving {} back from {}: {e}", from.display(), to.display()))
}

/// Records an installed user Skill; a reinstall keeps `first_run_confirmed` only for the same manifest.
fn record(
    transaction: &Connection,
    root: &Path,
    vouched: &Vouched,
    nar: &[u8],
    now: i64,
) -> Result<(), String> {
    let generation = store::current_generation(root, now)?;
    transaction.execute(
        "INSERT INTO skills (name, layer, state, version, nar_sha256, permissions_sha256, signer, first_run_confirmed, installed_at, generation)
         VALUES (?1, 'user', 'active', ?2, ?3, ?4, ?5, 0, ?6, ?7)
         ON CONFLICT (name, layer) DO UPDATE SET state = 'active', version = excluded.version, nar_sha256 = excluded.nar_sha256,
           first_run_confirmed = first_run_confirmed AND permissions_sha256 = excluded.permissions_sha256,
           permissions_sha256 = excluded.permissions_sha256, signer = excluded.signer, installed_at = excluded.installed_at,
           generation = excluded.generation",
        params![
            vouched.name,
            vouched.version,
            hex(&Sha256::digest(nar)),
            vouched.permissions,
            vouched.signer,
            now,
            generation
        ],
    )
    .map(|_| ())
    .map_err(|e| e.to_string())
}

/// A Skill of the user or evolved layer as `skills.sqlite` records it.
pub struct Recorded {
    pub name: String,
    pub state: String,
    pub confirmed: bool,
    pub nar_sha256: String,
    pub permissions: String,
}

/// The recorded Skills of `layer`, `name`'s alone when given.
pub fn recorded(
    root: &Path,
    now: i64,
    layer: &str,
    name: Option<&str>,
) -> Result<Vec<Recorded>, Error> {
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    let failed = |e: rusqlite::Error| {
        Error::failed(format!(
            "{}: reading the {layer} Skills: {e}",
            path.display()
        ))
    };
    let conn = SKILLS.open(&path).map_err(Error::failed)?;
    let mut statement = conn
        .prepare("SELECT name, state, first_run_confirmed, nar_sha256, permissions_sha256 FROM skills WHERE layer = ?1 AND (?2 IS NULL OR name = ?2) ORDER BY name")
        .map_err(failed)?;
    statement
        .query_map(params![layer, name], |row| {
            Ok(Recorded {
                name: row.get(0)?,
                state: row.get(1)?,
                confirmed: row.get(2)?,
                nar_sha256: row.get(3)?,
                permissions: row.get(4)?,
            })
        })
        .and_then(Iterator::collect::<Result<Vec<_>, _>>)
        .map_err(failed)
}

/// Checks the installed `recorded` again: its signature with `keys`, its `SKILL.md` and what `skills.sqlite` records; returns its manifest and NAR.
fn load(root: &Path, keys: &[Key], recorded: &Recorded) -> Result<(Permissions, Vec<u8>), Error> {
    let user = root.join(USER);
    let name = &recorded.name;
    let signature = utf8(&user.join(format!("{name}.minisig")))?;
    let (vouched, permissions, nar) = checked(keys, &user.join(name), &signature)?;
    let measured = hex(&Sha256::digest(&nar));
    if vouched.name != *name
        || measured != recorded.nar_sha256
        || vouched.permissions != recorded.permissions
    {
        return Err(Error::Denied(format!(
            "it is {} with NAR sha256 {measured} and permissions {}, not the recorded {name}, {} and {}",
            vouched.name, vouched.permissions, recorded.nar_sha256, recorded.permissions
        )));
    }
    Ok((permissions, nar))
}

/// `(name, layer, state, first_run_confirmed, system)` of each user Skill that checks out again with `keys`; one that does not is left out, logged and passed to `denied` with the reason.
pub fn list(
    root: &Path,
    keys: &[Key],
    now: i64,
    mut denied: impl FnMut(&str, &str) -> Result<(), Error>,
) -> Result<Vec<Row>, Error> {
    let mut listed = Vec::new();
    for recorded in recorded(root, now, "user", None)? {
        match load(root, keys, &recorded) {
            Ok(_) => listed.push((
                recorded.name,
                "user".to_owned(),
                recorded.state,
                recorded.confirmed,
                false,
            )),
            Err(Error::Denied(reason)) => {
                error!(
                    "elyd: the user Skill {} does not load: {reason}",
                    recorded.name
                );
                denied(&recorded.name, &reason)?;
            }
            Err(e) => return Err(e),
        }
    }
    Ok(listed)
}

/// A user or evolved Skill `Skills.Run` may run: checked again as `list` does.
pub struct Runnable {
    pub permissions: Permissions,
    pub nar: Vec<u8>,
    pub confirmed: bool,
    /// The manifest sha256 its first run was asked for.
    pub sha256: String,
}

/// The user Skill `name`, `None` when none is installed; one that does not check out again is `Denied`.
pub fn runnable(
    root: &Path,
    keys: &[Key],
    name: &str,
    now: i64,
) -> Result<Option<Runnable>, Error> {
    let Some(recorded) = recorded(root, now, "user", Some(name))?.pop() else {
        return Ok(None);
    };
    let (permissions, nar) = load(root, keys, &recorded)?;
    Ok(Some(Runnable {
        permissions,
        nar,
        confirmed: recorded.confirmed,
        sha256: recorded.permissions,
    }))
}

/// Records that the user allowed the first run of `name` of `layer` with the manifest `sha256`; a reinstall with another manifest meanwhile keeps it unconfirmed.
pub fn confirm_first_run(
    root: &Path,
    layer: &str,
    name: &str,
    sha256: &str,
    now: i64,
) -> Result<(), Error> {
    let path = SKILLS.path(root, now).map_err(Error::failed)?;
    SKILLS
        .open(&path)
        .map_err(Error::failed)?
        .execute(
            "UPDATE skills SET first_run_confirmed = 1 WHERE layer = ?1 AND name = ?2 AND permissions_sha256 = ?3",
            params![layer, name, sha256],
        )
        .map(|_| ())
        .map_err(|e| {
            Error::failed(format!(
                "{}: confirming the first run of {name}: {e}",
                path.display()
            ))
        })
}

#[cfg(test)]
#[path = "user_skills_tests.rs"]
mod tests;
