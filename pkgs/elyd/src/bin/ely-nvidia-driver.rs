//! Prints the official NVIDIA driver for this machine's graphics cards as JSON (PRD 4.6, TASKS.md D88, D90): run with the directory of PCI devices (`/sys/bus/pci/devices`) and hwdata's `pci.ids`, `driver` is the value of `ely.nvidia.driver`, `null` without a card it is for, and `unsupported` names the NVIDIA cards that driver is not for. It goes by the range of a card's device ID and does not look the card up in the driver's own list.
use std::ops::RangeInclusive;
use std::path::Path;
use std::process::ExitCode;

use log::{error, info, warn};

const NVIDIA: &str = "10de";
/// The PCI base class of display controllers; a card's audio and USB functions have others.
const DISPLAY: &str = "0x03";

/// The device IDs each branch is for, the preferred branch first: from Turing on for 620's open modules, from Maxwell to before Blackwell for 580's proprietary ones. By the "Supported NVIDIA GPU Products" appendix of the README of driver 620.73.04, 0x31c3 is the highest ID; the other bounds lie between two generations: 0x1340 after 0x12ba (Kepler), 0x1e00 between 0x1df6 (Volta) and 0x1e02 (Turing), 0x28ff between 0x28f8 (Ada) and 0x2901 (Blackwell).
const BRANCHES: [(&str, RangeInclusive<u16>); 2] =
    [("stable", 0x1e00..=0x31c3), ("legacy_580", 0x1340..=0x28ff)];

/// An NVIDIA display device: its ID and its name, the ID again when `pci.ids` has none.
struct Card {
    id: u16,
    name: String,
}

#[derive(Debug, PartialEq, serde::Serialize)]
struct Choice {
    driver: Option<&'static str>,
    unsupported: Vec<String>,
}

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [devices, ids] = args.as_slice() else {
        error!("usage: ely-nvidia-driver <directory of PCI devices> <pci.ids>");
        return ExitCode::FAILURE;
    };
    match read(Path::new(ids)).and_then(|ids| cards(Path::new(devices), &ids)) {
        Ok(cards) => {
            println!("{}", serde_json::json!(choose(cards)));
            ExitCode::SUCCESS
        }
        Err(e) => {
            error!("ely-nvidia-driver: {e}");
            ExitCode::FAILURE
        }
    }
}

fn read(path: &Path) -> Result<String, String> {
    std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))
}

/// The NVIDIA display devices under `devices`.
fn cards(devices: &Path, ids: &str) -> Result<Vec<Card>, String> {
    let failed = |e: std::io::Error| format!("{}: {e}", devices.display());
    let mut cards = Vec::new();
    for entry in std::fs::read_dir(devices).map_err(failed)? {
        let device = entry.map_err(failed)?.path();
        let attribute = |name: &str| read(&device.join(name)).map(|text| text.trim().to_owned());
        if attribute("vendor")? != format!("0x{NVIDIA}")
            || !attribute("class")?.starts_with(DISPLAY)
        {
            continue;
        }
        let text = attribute("device")?;
        let digits = text.trim_start_matches("0x");
        let id = u16::from_str_radix(digits, 16)
            .map_err(|e| format!("{}: device {text:?}: {e}", device.display()))?;
        let name = chip(ids, digits).unwrap_or(&text).to_owned();
        info!("{}: NVIDIA {text}, {name}", device.display());
        cards.push(Card { id, name });
    }
    Ok(cards)
}

/// The first branch for all the cards any branch is for; when no branch is for them all, the first one.
fn choose(cards: Vec<Card>) -> Choice {
    let known: Vec<u16> = cards
        .iter()
        .map(|card| card.id)
        .filter(|id| BRANCHES.iter().any(|(_, ids)| ids.contains(id)))
        .collect();
    let branch = BRANCHES
        .iter()
        .find(|(_, ids)| known.iter().all(|id| ids.contains(id)))
        .unwrap_or(&BRANCHES[0]);
    let branch = (!known.is_empty()).then_some(branch);
    let unsupported: Vec<String> = cards
        .into_iter()
        .filter(|card| !branch.is_some_and(|(_, ids)| ids.contains(&card.id)))
        .map(|card| card.name)
        .collect();
    let driver = branch.map(|(name, _)| *name);
    info!("driver: {}", driver.unwrap_or("none"));
    if !unsupported.is_empty() {
        warn!("not for these NVIDIA cards: {}", unsupported.join(", "));
    }
    Choice {
        driver,
        unsupported,
    }
}

/// The name of NVIDIA's device `id` in `ids`: a vendor's devices follow it, each behind one tab, their subsystems behind two.
fn chip<'a>(ids: &'a str, id: &str) -> Option<&'a str> {
    ids.lines()
        .skip_while(|line| !line.starts_with(&format!("{NVIDIA} ")))
        .skip(1)
        .take_while(|line| line.starts_with('\t') || line.starts_with('#') || line.is_empty())
        .find_map(|line| {
            line.strip_prefix('\t')?
                .strip_prefix(id)?
                .strip_prefix("  ")
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    const IDS: &str = "10dd  Another\n\t2684  AD999 of another vendor\n10de  NVIDIA Corporation\n\t1180  GK104 [GeForce GTX 680]\n\t\t10de 2684  A subsystem\n# A comment\n\t1b80  GP104 [GeForce GTX 1080]\n\t1c03  GP106 [GeForce GTX 1060 6GB]\n\t1e04  TU102 [GeForce RTX 2080 Ti]\n\t2331  GH100 [H100 PCIe]\n\t2684  AD102 [GeForce RTX 4090]\n\t2c02  GB203 [GeForce RTX 5080]\n\t0a65  GT218 [GeForce 210]\n10df  Emulex\n\t2bbd  GB999 of the next vendor\n";
    const VGA: &str = "0x030000";

    /// The choice for a machine with the devices (vendor, class, device).
    fn of(devices: &[(&str, &str, &str)]) -> (Option<&'static str>, Vec<String>) {
        let root = tempfile::tempdir().unwrap();
        for (i, (vendor, class, device)) in devices.iter().enumerate() {
            let dir = root.path().join(format!("0000:0{i}:00.0"));
            std::fs::create_dir(&dir).unwrap();
            for (name, value) in [("vendor", vendor), ("class", class), ("device", device)] {
                std::fs::write(dir.join(name), format!("{value}\n")).unwrap();
            }
        }
        let Choice {
            driver,
            unsupported,
        } = choose(cards(root.path(), IDS).unwrap());
        (driver, unsupported)
    }

    fn nvidia<'a>(devices: &[&'a str]) -> Vec<(&'a str, &'a str, &'a str)> {
        devices.iter().map(|id| ("0x10de", VGA, *id)).collect()
    }

    #[test]
    fn a_card_gets_the_branch_for_its_id() {
        for (device, branch) in [
            ("0x2c02", "stable"),
            // In NVIDIA's list but not in pci.ids.
            ("0x2bbd", "stable"),
            ("0x31c3", "stable"),
            ("0x1e00", "stable"),
            ("0x2684", "stable"),
            ("0x1e04", "stable"),
            ("0x1b80", "legacy_580"),
            ("0x1dff", "legacy_580"),
            ("0x1340", "legacy_580"),
        ] {
            assert_eq!(of(&nvidia(&[device])), (Some(branch), vec![]), "{device}");
        }
        // A laptop's second card is a 3D controller beside another vendor's.
        assert_eq!(
            of(&[
                ("0x8086", VGA, "0x2684"),
                ("0x10de", "0x030200", "0x1c03"),
                ("0x10de", "0x040300", "0x2684"),
            ]),
            (Some("legacy_580"), vec![])
        );
    }

    #[test]
    fn a_card_older_than_both_branches_or_unknown_is_named_as_unsupported() {
        for (device, name) in [
            ("0x1180", "GK104 [GeForce GTX 680]"),
            ("0x0a65", "GT218 [GeForce 210]"),
            ("0x133f", "0x133f"),
            ("0x31c4", "0x31c4"),
            ("0xffff", "0xffff"),
        ] {
            assert_eq!(
                of(&nvidia(&[device])),
                (None, vec![name.to_owned()]),
                "{device}"
            );
            assert_eq!(
                of(&nvidia(&["0x2684", device])),
                (Some("stable"), vec![name.to_owned()]),
                "{device}"
            );
        }
    }

    #[test]
    fn without_an_nvidia_display_device_there_is_no_driver() {
        for devices in [
            &[][..],
            &[("0x1002", VGA, "0x2684")],
            &[("0x10de", "0x040300", "0x2684")],
        ] {
            assert_eq!(of(devices), (None, vec![]));
        }
    }

    #[test]
    fn mixed_cards_share_a_branch_and_the_newest_wins_when_none_is_for_all() {
        assert_eq!(of(&nvidia(&["0x2684", "0x1e04"])), (Some("stable"), vec![]));
        assert_eq!(
            of(&nvidia(&["0x2684", "0x1b80"])),
            (Some("legacy_580"), vec![])
        );
        assert_eq!(
            of(&nvidia(&["0x2331", "0x1b80"])),
            (Some("legacy_580"), vec![])
        );
        assert_eq!(
            of(&nvidia(&["0x28ff", "0x1b80"])),
            (Some("legacy_580"), vec![])
        );
        assert_eq!(
            of(&nvidia(&["0x2900", "0x1b80"])),
            (Some("stable"), vec!["GP104 [GeForce GTX 1080]".to_owned()])
        );
        assert_eq!(
            of(&nvidia(&["0x2c02", "0x1b80"])),
            (Some("stable"), vec!["GP104 [GeForce GTX 1080]".to_owned()])
        );
    }

    #[test]
    fn an_unreadable_device_is_an_error() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir(root.path().join("0000:00:00.0")).unwrap();
        assert!(cards(root.path(), IDS).is_err());
        assert!(cards(&root.path().join("absent"), IDS).is_err());
    }
}
