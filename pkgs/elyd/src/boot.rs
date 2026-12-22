//! The AI generations of the boot menu (docs/elyd.md section 3, TASKS.md D64 (8), D65, D85): elyd publishes the generations a boot entry can go back to, and at its first start in a boot takes `/ely` back to the one the chosen entry names.

use crate::boot_entry::{PREFIX, SUFFIX};
use crate::bus::{Caller, Elyd, Error};
use crate::generations;
use log::{error, info};
use std::path::Path;

/// Where `ely-boot-entries` reads the published generations.
pub const PUBLISHED: &str = "/run/elyd/generations.json";
/// Where systemd-boot leaves the id of the entry it started, whose image under Secure Boot takes no parameter of ours.
const SELECTED: &str =
    "/sys/firmware/efi/efivars/LoaderEntrySelected-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
/// Exists once elyd took up the boot's choice; elyd's runtime directory lasts until the next boot.
pub const CHOSEN: &str = "/run/elyd/boot-choice";

/// The text of an EFI variable's file: its attributes, then UTF-16 ending in a zero.
fn text(variable: &[u8]) -> Option<String> {
    let units: Vec<u16> = variable
        .get(4..)?
        .chunks(2)
        .map(|pair| pair.try_into().map(u16::from_le_bytes))
        .collect::<Result<_, _>>()
        .ok()?;
    String::from_utf16(units.strip_suffix(&[0])?).ok()
}

/// The id of the entry systemd-boot started, `None` when another loader started the system.
fn selected() -> Result<Option<String>, Error> {
    match std::fs::read(SELECTED) {
        Ok(variable) => text(&variable)
            .map(Some)
            .ok_or_else(|| Error::failed(format!("{SELECTED} is no text"))),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(Error::failed(format!("{SELECTED}: {e}"))),
    }
}

/// The generation the entry `id` names, `None` for an entry that is none of ours.
fn named(id: &str) -> Option<&str> {
    id.strip_prefix(PREFIX)?.strip_suffix(SUFFIX)
}

fn parse(value: &str) -> Result<i64, Error> {
    match value.parse::<i64>() {
        Ok(id) if id > 0 => Ok(id),
        _ => Err(Error::Invalid(format!(
            "the boot entry {PREFIX}{value}{SUFFIX} names no generation"
        ))),
    }
}

/// Takes `/ely` back to generation `value`: the summary of that generation, `None` when it names the current one.
pub fn go_back(root: &Path, value: &str) -> Result<Option<String>, Error> {
    let to = parse(value)?;
    if generations::current(&generations::open(root)?)? == to {
        info!("elyd: the boot chose generation {to}, the current one");
        return Ok(None);
    }
    generations::rollback(root, to).map(Some)
}

/// Whether this is elyd's first start in the boot, noted in `chosen` before the choice is carried out: noted after, a failure to note it would let a later start undo the generations made since.
pub fn first_start(chosen: &Path) -> Result<bool, Error> {
    match std::fs::File::create_new(chosen) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Ok(false),
        Err(e) => Err(Error::failed(format!("{}: {e}", chosen.display()))),
    }
}

/// `go_back` with what the boot chose, audited as elyd's own `evolution.rollback` unless it named the current generation.
pub fn carry_out(elyd: &Elyd) -> Result<(), Error> {
    let selected = selected()?;
    let Some(value) = selected.as_deref().and_then(named) else {
        return Ok(());
    };
    let outcome = go_back(&elyd.root, value);
    let detail = match &outcome {
        Ok(None) => return Ok(()),
        Ok(Some(summary)) => summary.clone(),
        Err(e) => serde_json::json!({"error": e.to_string()}).to_string(),
    };
    if let Err(e) = elyd.audit(&Caller::elyd(), "evolution.rollback", value, &detail) {
        error!("elyd: the audit row of the boot's choice of generation {value}: {e}");
    }
    outcome.map(drop)
}

/// Writes the generations a rollback can reach, newest first, as `[{"id", "created_at"}]` to `to`: the `past` ones, each an ancestor of the current one; then leaves `<to>.changed`, which starts `ely-boot-entries` even when it is running.
pub fn publish(root: &Path, to: &Path) -> Result<(), Error> {
    let past: Vec<serde_json::Value> = generations::generations(&generations::open(root)?)?
        .into_iter()
        .rev()
        .filter(|generation| generation.6 == "past")
        .map(|(id, _, created_at, ..)| serde_json::json!({"id": id, "created_at": created_at}))
        .collect();
    let temporary = to.with_extension("json.tmp");
    std::fs::write(&temporary, serde_json::Value::from(past).to_string())
        .and_then(|()| std::fs::rename(&temporary, to))
        .and_then(|()| std::fs::File::create(to.with_extension("changed")).map(drop))
        .map_err(|e| Error::failed(format!("{}: {e}", to.display())))
}

/// `publish` to `PUBLISHED` after the generations changed; a failure leaves the boot menu behind and is logged.
pub fn announce(root: &Path) {
    match publish(root, Path::new(PUBLISHED)) {
        Ok(()) => info!("elyd: published the generations for the boot menu"),
        Err(e) => error!("elyd: the boot menu's generations are not published: {e}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    proptest! {
        #[test]
        fn the_chosen_entry_names_its_generation(id in 1i64..i64::MAX) {
            let variable: Vec<u8> = [6, 0, 0, 0]
                .into_iter()
                .chain(format!("{PREFIX}{id}{SUFFIX}\0").encode_utf16().flat_map(u16::to_le_bytes))
                .collect();
            let selected = text(&variable).unwrap();
            prop_assert_eq!(named(&selected).map(parse).transpose().unwrap(), Some(id));
            for end in 0..variable.len() {
                prop_assert_eq!(text(&variable[..end]), None);
            }
        }
    }

    #[test]
    fn only_a_noted_first_start_is_the_first() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("missing/boot-choice");
        assert!(matches!(first_start(&missing), Err(Error::Failed(_))));
        let chosen = dir.path().join("boot-choice");
        assert!(first_start(&chosen).unwrap());
        assert!(!first_start(&chosen).unwrap());
    }

    #[test]
    fn another_entry_names_none() {
        assert_eq!(named("nixos-abc.conf"), None);
        assert_eq!(named("nixos-generation-1-abc.efi"), None);
    }
}
