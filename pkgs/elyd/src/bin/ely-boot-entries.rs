//! Writes the boot menu's AI generations (docs/elyd.md section 3, TASKS.md D65, D85): run as root with bootctl, the generations elyd published, the EFI system partition and the directory of the boot entries, it gives each of the newest generations an entry that boots what the menu's default would, and deletes the entries of generations no longer published.
#[path = "../boot_entry.rs"]
mod boot_entry;

use boot_entry::{PREFIX, SUFFIX};
use std::io::Write;
use std::path::Path;
use std::process::ExitCode;

use log::{error, info};
use serde::Deserialize;

/// `boot.ai_generation.title` (TASKS.md T61b); the firmware's font has ASCII only.
const TITLE: &str = "ElyOS - AI Generation {generation} ({date})";
/// The most generations the menu shows.
const SHOWN: usize = 5;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Published {
    id: u64,
    created_at: i64,
}

/// An entry of `bootctl list`, which has them in the menu's order, those out of tries last.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Listed {
    #[serde(rename = "type")]
    kind: String,
    id: Option<String>,
    path: Option<String>,
    root: Option<String>,
    sort_key: Option<String>,
    tries_left: Option<u32>,
}

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [bootctl, published, esp, boot] = args.as_slice() else {
        error!(
            "usage: ely-boot-entries <bootctl> <elyd's published generations> <EFI system partition> <boot entry partition>"
        );
        return ExitCode::FAILURE;
    };
    match write(bootctl, Path::new(published), esp, Path::new(boot)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            error!("ely-boot-entries: {e}");
            ExitCode::FAILURE
        }
    }
}

fn read(path: &Path) -> Result<String, String> {
    std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))
}

fn write(bootctl: &str, published: &Path, esp: &str, boot: &Path) -> Result<(), String> {
    // Before anything is read: installing the boot loader runs this beside the service, and the last to write must have read the latest.
    let partition = std::fs::File::open(esp).map_err(|e| format!("{esp}: {e}"))?;
    partition
        .lock()
        .map_err(|e| format!("locking {esp}: {e}"))?;
    let generations = match std::fs::read_to_string(published) {
        Ok(text) => text,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            info!(
                "ely-boot-entries: {} is missing, elyd has not published in this boot; the entries stay",
                published.display()
            );
            return Ok(());
        }
        Err(e) => return Err(format!("{}: {e}", published.display())),
    };
    let generations: Vec<Published> =
        serde_json::from_str(&generations).map_err(|e| format!("{}: {e}", published.display()))?;
    let listed = list(bootctl, esp)?;
    let default = default_entry(&read(&Path::new(esp).join("loader/loader.conf"))?, &listed)?;
    let template = template(default)?;
    let entries = boot.join("loader/entries");
    // lanzaboote, whose entries are images, makes no directory for entry files.
    std::fs::create_dir_all(&entries).map_err(|e| format!("{}: {e}", entries.display()))?;
    let mut kept = Vec::new();
    for generation in generations.iter().take(SHOWN) {
        let name = format!("{PREFIX}{}{SUFFIX}", generation.id);
        let path = entries.join(&name);
        let temporary = entries.join(format!("{name}.tmp"));
        std::fs::File::create(&temporary)
            .and_then(|mut file| {
                file.write_all(entry(&template, generation)?.as_bytes())?;
                file.sync_all()
            })
            .and_then(|()| std::fs::rename(&temporary, &path))
            .map_err(|e| format!("{}: {e}", path.display()))?;
        kept.push(name);
    }
    for found in std::fs::read_dir(&entries).map_err(|e| format!("{}: {e}", entries.display()))? {
        let found = found.map_err(|e| format!("{}: {e}", entries.display()))?;
        let name = found.file_name().to_string_lossy().into_owned();
        if name.starts_with(PREFIX) && !kept.contains(&name) {
            std::fs::remove_file(found.path())
                .map_err(|e| format!("{}: {e}", found.path().display()))?;
            info!("ely-boot-entries: removed {name}");
        }
    }
    info!(
        "ely-boot-entries: the menu shows {kept:?}, which boot {}",
        default.id.as_deref().unwrap_or_default()
    );
    Ok(())
}

fn list(bootctl: &str, esp: &str) -> Result<Vec<Listed>, String> {
    let output = std::process::Command::new(bootctl)
        .args(["--esp-path", esp, "--json=short", "list"])
        .output()
        .map_err(|e| format!("{bootctl}: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "{bootctl} list: {}: {}",
            output.status,
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    serde_json::from_slice(&output.stdout).map_err(|e| format!("{bootctl} list: {e}"))
}

/// The entry of `listed` the menu starts without a choice, as systemd-boot takes it from `loader.conf`: `preferred`, which NixOS writes with boot counting, unless it is out of tries, else the first that `default` matches; only an entry or `<prefix>*` is known.
fn default_entry<'a>(loader: &str, listed: &'a [Listed]) -> Result<&'a Listed, String> {
    let first = |key: &str, counted: bool| -> Result<Option<&'a Listed>, String> {
        let Some(pattern) = loader
            .lines()
            .find_map(|line| line.strip_prefix(key))
            .map(str::trim)
        else {
            return Ok(None);
        };
        let prefix = pattern.strip_suffix('*');
        let name = prefix.unwrap_or(pattern);
        if name.is_empty() || name.contains(['/', '*', '?', '[', '@']) {
            return Err(format!("loader.conf's {key}{pattern:?} is not understood"));
        }
        Ok(listed.iter().find(|entry| {
            let id = entry.id.as_deref().unwrap_or_default();
            (id == name || prefix.is_some() && id.starts_with(name))
                && !(counted && entry.tries_left == Some(0))
        }))
    };
    match first("preferred ", true)? {
        Some(entry) => Ok(entry),
        None => first("default ", false)?.ok_or_else(|| {
            "no entry is loader.conf's preferred, with tries left, or its default".to_owned()
        }),
    }
}

/// What boots `default`, as the lines of an entry: its own, or, for a unified kernel image, which is signed with its command line, one that names it.
fn template(default: &Listed) -> Result<String, String> {
    let path = default
        .path
        .as_deref()
        .ok_or("the default entry has no path")?;
    match default.kind.as_str() {
        "type1" => read(Path::new(path)),
        "type2" => {
            let uki = default
                .root
                .as_deref()
                .and_then(|root| path.strip_prefix(root))
                .ok_or_else(|| format!("{path} is not under its partition"))?;
            let sort_key = default
                .sort_key
                .as_deref()
                .ok_or_else(|| format!("{path} has no sort key"))?;
            Ok(format!(
                "sort-key {sort_key}\nuki /{}\n",
                uki.trim_start_matches('/')
            ))
        }
        kind => Err(format!("the default entry is of type {kind}")),
    }
}

/// `template` with the title of `generation` and its sort key after the template's.
fn entry(template: &str, generation: &Published) -> std::io::Result<String> {
    let date = time::OffsetDateTime::from_unix_timestamp_nanos(
        i128::from(generation.created_at) * 1_000_000,
    )
    .map_err(|e| std::io::Error::other(format!("generation {}: {e}", generation.id)))?
    .date();
    let title = TITLE
        .replace("{generation}", &generation.id.to_string())
        .replace(
            "{date}",
            &format!(
                "{:04}-{:02}-{:02}",
                date.year(),
                u8::from(date.month()),
                date.day()
            ),
        );
    let mut lines = vec![format!("title {title}")];
    for line in template.lines() {
        if line.starts_with("title ") {
            continue;
        }
        lines.push(
            line.strip_prefix("sort-key ")
                .map_or_else(|| line.to_owned(), |key| format!("sort-key {key}-ely-ai")),
        );
    }
    Ok(lines.join("\n") + "\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    const NIXOS: &str = "title ElyOS\nversion Generation 3 ElyOS 26.11\nlinux /EFI/nixos/k.efi\ninitrd /EFI/nixos/i.efi\noptions init=/nix/store/x/init quiet\nmachine-id 1\nsort-key nixos\n";
    const LIST: &str = r#"[
        {"type": "type1", "source": "esp", "id": "ely-ai-generation-1.conf", "path": "/boot/loader/entries/ely-ai-generation-1.conf", "root": "/boot"},
        {"type": "type1", "id": "nixos-b.conf", "path": "/boot/loader/entries/nixos-b.conf", "root": "/boot", "triesLeft": 2, "triesDone": 1},
        {"type": "type1", "id": "nixos-a.conf", "path": "/boot/loader/entries/nixos-a.conf", "root": "/boot"},
        {"type": "type1", "id": "nixos-c.conf", "path": "/boot/loader/entries/nixos-c+0-3.conf", "root": "/boot", "triesLeft": 0, "triesDone": 3},
        {"type": "auto", "id": "auto-reboot-to-firmware-setup"}
    ]"#;

    fn default(loader: &str) -> Result<String, String> {
        let listed: Vec<Listed> = serde_json::from_str(LIST).unwrap();
        default_entry(loader, &listed).map(|entry| entry.id.clone().unwrap())
    }

    #[test]
    fn an_entry_is_the_default_one_with_the_title_and_sort_key() {
        let generation = Published {
            id: 4,
            created_at: 1_797_465_600_000,
        };
        assert_eq!(
            entry(NIXOS, &generation).unwrap(),
            "title ElyOS - AI Generation 4 (2026-12-17)\nversion Generation 3 ElyOS 26.11\nlinux /EFI/nixos/k.efi\ninitrd /EFI/nixos/i.efi\noptions init=/nix/store/x/init quiet\nmachine-id 1\nsort-key nixos-ely-ai\n"
        );
    }

    #[test]
    fn an_entry_of_a_unified_kernel_image_names_it() {
        let listed: Listed = serde_json::from_str(r#"{"type": "type2", "id": "nixos-generation-1-x.efi", "path": "/boot//EFI/Linux/nixos-generation-1-x+3.efi", "root": "/boot", "sortKey": "lanza", "triesLeft": 3}"#).unwrap();
        assert_eq!(
            template(&listed).unwrap(),
            "sort-key lanza\nuki /EFI/Linux/nixos-generation-1-x+3.efi\n"
        );
    }

    #[test]
    fn the_default_entry_is_the_one_that_would_boot() {
        assert_eq!(
            default("timeout 5\npreferred nixos-a.conf\ndefault nixos-*\n").unwrap(),
            "nixos-a.conf"
        );
        assert_eq!(
            default("preferred nixos-c.conf\ndefault nixos-*\n").unwrap(),
            "nixos-b.conf"
        );
        assert_eq!(default("default nixos-*\n").unwrap(), "nixos-b.conf");
        assert_eq!(default("default nixos-c.conf\n").unwrap(), "nixos-c.conf");
        for bad in [
            "timeout 5\n",
            "default ../x.conf\n",
            "default *\n",
            "default n*s\n",
            "default @saved\n",
            "default x-*\n",
        ] {
            assert!(default(bad).is_err(), "{bad}");
        }
    }
}
