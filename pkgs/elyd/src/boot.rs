//! The AI generations of the boot menu (docs/elyd.md section 3, TASKS.md D64 (8), D65): elyd publishes the generations a boot entry can go back to, and at start takes `/ely` back to the one the kernel command line names.

use crate::bus::{Caller, Elyd, Error};
use crate::generations;
use log::{error, info};
use std::path::Path;

/// Where `ely-boot-entries` reads the published generations.
pub const PUBLISHED: &str = "/run/elyd/generations.json";
const PARAMETER: &str = "ely.generation=";

/// The `ely.generation` value of the kernel command line `cmdline`, the last one when it has several.
fn named(cmdline: &str) -> Option<&str> {
    cmdline
        .split_ascii_whitespace()
        .rev()
        .find_map(|word| word.strip_prefix(PARAMETER))
}

fn parse(value: &str) -> Result<i64, Error> {
    match value.parse::<i64>() {
        Ok(id) if id > 0 => Ok(id),
        _ => Err(Error::Invalid(format!(
            "{PARAMETER}{value} names no generation"
        ))),
    }
}

/// The boot's choice and what came of it: the `ely.generation` value, and the summary of the generation `/ely` went back to, `None` when it named the current one, or why it could not go back; `None` when the boot chose nothing.
pub fn go_back(root: &Path, cmdline: &str) -> Option<(String, Result<Option<String>, Error>)> {
    let value = named(cmdline)?;
    let outcome = parse(value).and_then(|to| {
        if generations::current(&generations::open(root)?)? == to {
            info!("elyd: the boot chose generation {to}, the current one");
            return Ok(None);
        }
        generations::rollback(root, to).map(Some)
    });
    Some((value.to_owned(), outcome))
}

/// `go_back` with what `cmdline` chose, audited as elyd's own `evolution.rollback` unless it named the current generation.
pub fn at_start(elyd: &Elyd, cmdline: &str) -> Result<(), Error> {
    let Some((value, outcome)) = go_back(&elyd.root, cmdline) else {
        return Ok(());
    };
    let detail = match &outcome {
        Ok(None) => return Ok(()),
        Ok(Some(summary)) => summary.clone(),
        Err(e) => serde_json::json!({"error": e.to_string()}).to_string(),
    };
    let elyd_itself = Caller {
        uid: None,
        app: "elyd".to_owned(),
        scopes: Vec::new(),
    };
    elyd.audit(&elyd_itself, "evolution.rollback", &value, &detail)?;
    outcome.map(drop)
}

/// Writes the generations a rollback can reach, newest first, as `[{"id", "created_at"}]` to `to`: the `past` ones, each an ancestor of the current one.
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
        fn the_last_parameter_names_the_generation(words in proptest::collection::vec("[a-z.=0-9]{0,12}", 0..6), id in 1i64..i64::MAX) {
            let cmdline = format!("{} {PARAMETER}{id}", words.join(" "));
            prop_assert_eq!(named(&cmdline).map(parse).transpose().unwrap(), Some(id));
        }
    }

    #[test]
    fn a_cmdline_without_the_parameter_names_none() {
        assert_eq!(named("quiet ely.generations=2 init=/x"), None);
    }
}
