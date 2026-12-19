//! Writes the boot menu's AI generations (docs/elyd.md section 3, TASKS.md D65): run as root with the generations elyd published and the systemd-boot directory, it copies the default entry once for each of the newest generations, with their title and `ely.generation=<id>`, and deletes the entries of generations no longer published.
use std::io::Write;
use std::path::Path;
use std::process::ExitCode;

use log::{error, info};
use serde::Deserialize;

/// `boot.ai_generation.title` (TASKS.md T61b); the firmware's font has ASCII only.
const TITLE: &str = "ElyOS - AI Generation {generation} ({date})";
const PREFIX: &str = "ely-ai-generation-";
/// The most generations the menu shows.
const SHOWN: usize = 5;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Published {
    id: u64,
    created_at: i64,
}

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [published, boot] = args.as_slice() else {
        error!("usage: ely-boot-entries <elyd's published generations> <systemd-boot directory>");
        return ExitCode::FAILURE;
    };
    match write(Path::new(published), Path::new(boot)) {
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

fn write(published: &Path, boot: &Path) -> Result<(), String> {
    let generations = match std::fs::read_to_string(published) {
        Ok(text) => text,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            info!(
                "ely-boot-entries: {} is missing while elyd is not running; the entries stay",
                published.display()
            );
            return Ok(());
        }
        Err(e) => return Err(format!("{}: {e}", published.display())),
    };
    let generations: Vec<Published> =
        serde_json::from_str(&generations).map_err(|e| format!("{}: {e}", published.display()))?;
    let entries = boot.join("loader/entries");
    let default = default_entry(&read(&boot.join("loader/loader.conf"))?)?;
    let template = read(&entries.join(&default))?;
    let mut kept = Vec::new();
    for generation in generations.iter().take(SHOWN) {
        let name = format!("{PREFIX}{}.conf", generation.id);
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
    info!("ely-boot-entries: the menu shows {kept:?} after {default}");
    Ok(())
}

/// The entry `default` names in `loader.conf`; a pattern or a path is refused.
fn default_entry(loader: &str) -> Result<String, String> {
    let name = loader
        .lines()
        .find_map(|line| line.strip_prefix("default "))
        .map(str::trim)
        .ok_or("loader.conf names no default entry")?;
    if name.is_empty() || name.contains(['/', '*', '?', '[']) || !name.ends_with(".conf") {
        return Err(format!("loader.conf's default {name:?} is no entry file"));
    }
    Ok(name.to_owned())
}

/// `template` with the title of `generation`, its sort key after the template's, and `ely.generation=<id>` on its options.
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
    let mut options = false;
    let mut lines = vec![format!("title {title}")];
    for line in template.lines() {
        if line.starts_with("title ") {
            continue;
        }
        lines.push(if let Some(rest) = line.strip_prefix("options ") {
            options = true;
            format!("options {rest} ely.generation={}", generation.id)
        } else if let Some(key) = line.strip_prefix("sort-key ") {
            format!("sort-key {key}-ely-ai")
        } else {
            line.to_owned()
        });
    }
    if !options {
        return Err(std::io::Error::other(
            "the default entry has no options line",
        ));
    }
    Ok(lines.join("\n") + "\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    const NIXOS: &str = "title NixOS\nversion Generation 3 NixOS 26.11\nlinux /EFI/nixos/k.efi\ninitrd /EFI/nixos/i.efi\noptions init=/nix/store/x/init quiet\nmachine-id 1\nsort-key nixos\n";

    #[test]
    fn an_entry_is_the_default_one_with_the_title_sort_key_and_generation() {
        let found = entry(
            NIXOS,
            &Published {
                id: 4,
                created_at: 1_797_465_600_000,
            },
        )
        .unwrap();
        assert_eq!(
            found,
            "title ElyOS - AI Generation 4 (2026-12-17)\nversion Generation 3 NixOS 26.11\nlinux /EFI/nixos/k.efi\ninitrd /EFI/nixos/i.efi\noptions init=/nix/store/x/init quiet ely.generation=4\nmachine-id 1\nsort-key nixos-ely-ai\n"
        );
        assert!(
            entry(
                "linux /k\n",
                &Published {
                    id: 4,
                    created_at: 0
                }
            )
            .is_err()
        );
    }

    #[test]
    fn the_default_entry_is_a_file_name() {
        assert_eq!(
            default_entry("timeout 5\ndefault nixos-generation-3.conf\n").unwrap(),
            "nixos-generation-3.conf"
        );
        for bad in [
            "timeout 5\n",
            "default ../x.conf\n",
            "default nixos-*\n",
            "default x\n",
        ] {
            assert!(default_entry(bad).is_err(), "{bad}");
        }
    }
}
