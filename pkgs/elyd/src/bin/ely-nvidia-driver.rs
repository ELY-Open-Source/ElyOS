//! Prints the value of `ely.nvidia.driver` for this machine's graphics cards as JSON (PRD 4.6, TASKS.md D88): run with the directory of PCI devices (`/sys/bus/pci/devices`) and hwdata's `pci.ids`, it names the NVIDIA driver branch for the chip generation of every NVIDIA card, or `null` when there is no such card, one is of no known generation, or they are of generations with different branches. It goes by the generation alone and does not look the card up in the driver's own list.
use std::path::Path;
use std::process::ExitCode;

use log::{error, info, warn};

const NVIDIA: &str = "10de";
/// The PCI base class of display controllers; a card's audio and USB functions have others.
const DISPLAY: &str = "0x03";

/// The chip generations each branch is for, by the start of their name in `pci.ids`: Turing and later, and Maxwell to Volta, read off the "Supported NVIDIA GPU Products" appendix of the README of drivers 580.196.07 and 620.73.04.
const BRANCHES: [(&str, &[&str]); 2] = [
    ("stable", &["TU", "GA", "AD", "GB", "GH", "GR"]),
    ("legacy_580", &["GM", "GP", "GV"]),
];

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [devices, ids] = args.as_slice() else {
        error!("usage: ely-nvidia-driver <directory of PCI devices> <pci.ids>");
        return ExitCode::FAILURE;
    };
    match read(Path::new(ids)).and_then(|ids| driver(Path::new(devices), &ids)) {
        Ok(driver) => {
            println!("{}", serde_json::json!(driver));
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

/// The branch for the generation of every NVIDIA display device under `devices`.
fn driver(devices: &Path, ids: &str) -> Result<Option<&'static str>, String> {
    let failed = |e: std::io::Error| format!("{}: {e}", devices.display());
    let mut branches = Vec::new();
    for entry in std::fs::read_dir(devices).map_err(failed)? {
        let device = entry.map_err(failed)?.path();
        let attribute = |name: &str| read(&device.join(name)).map(|text| text.trim().to_owned());
        if attribute("vendor")? != format!("0x{NVIDIA}")
            || !attribute("class")?.starts_with(DISPLAY)
        {
            continue;
        }
        let id = attribute("device")?;
        let name = chip(ids, id.trim_start_matches("0x"));
        let branch = name.and_then(branch);
        info!(
            "{}: NVIDIA {id}, {}: {}",
            device.display(),
            name.unwrap_or("not in pci.ids"),
            branch.map_or("a generation without a branch here".to_owned(), |branch| {
                format!("its generation's branch is {branch}")
            })
        );
        branches.push(branch);
    }
    let Some(&first) = branches.first() else {
        info!("no NVIDIA graphics card");
        return Ok(None);
    };
    if branches.iter().any(|branch| *branch != first) {
        warn!("the NVIDIA cards are of generations with different branches; none is chosen");
        return Ok(None);
    }
    Ok(first)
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

/// The branch for the generation of the chip `name` starts with: two letters, then its number.
fn branch(name: &str) -> Option<&'static str> {
    let family = name.get(..2)?;
    if !name[2..].starts_with(|c: char| c.is_ascii_digit()) {
        return None;
    }
    BRANCHES
        .iter()
        .find(|(_, families)| families.contains(&family))
        .map(|(branch, _)| *branch)
}

#[cfg(test)]
mod tests {
    use super::*;

    const IDS: &str = "10dd  Another\n\t2684  AD999 of another vendor\n10de  NVIDIA Corporation\n\t1180  GK104 [GeForce GTX 680]\n\t\t10de 2684  A subsystem\n# A comment\n\t1b80  GP104 [GeForce GTX 1080]\n\t1c03  GP106 [GeForce GTX 1060 6GB]\n\t1e04  TU102 [GeForce RTX 2080 Ti]\n\t2684  AD102 [GeForce RTX 4090]\n\t0a65  GT218 [GeForce 210]\n10df  Emulex\n\t2bbd  GB999 of the next vendor\n";
    const VGA: &str = "0x030000";

    /// The driver for a machine with the devices (vendor, class, device).
    fn of(devices: &[(&str, &str, &str)]) -> Option<&'static str> {
        let root = tempfile::tempdir().unwrap();
        for (i, (vendor, class, device)) in devices.iter().enumerate() {
            let dir = root.path().join(format!("0000:0{i}:00.0"));
            std::fs::create_dir(&dir).unwrap();
            for (name, value) in [("vendor", vendor), ("class", class), ("device", device)] {
                std::fs::write(dir.join(name), format!("{value}\n")).unwrap();
            }
        }
        driver(root.path(), IDS).unwrap()
    }

    #[test]
    fn a_card_gets_the_branch_of_its_chip() {
        assert_eq!(of(&[("0x10de", VGA, "0x2684")]), Some("stable"));
        assert_eq!(of(&[("0x10de", VGA, "0x1e04")]), Some("stable"));
        assert_eq!(of(&[("0x10de", VGA, "0x1b80")]), Some("legacy_580"));
        // A laptop's second card is a 3D controller beside another vendor's.
        assert_eq!(
            of(&[
                ("0x8086", VGA, "0x2684"),
                ("0x10de", "0x030200", "0x1c03"),
                ("0x10de", "0x040300", "0x2684"),
            ]),
            Some("legacy_580")
        );
    }

    #[test]
    fn a_card_of_no_known_generation_gets_none() {
        for device in ["0x1180", "0x0a65", "0x2bbd", "0xffff"] {
            assert_eq!(of(&[("0x10de", VGA, device)]), None, "{device}");
        }
    }

    #[test]
    fn without_an_nvidia_display_device_there_is_no_driver() {
        assert_eq!(of(&[]), None);
        assert_eq!(of(&[("0x1002", VGA, "0x2684")]), None);
        assert_eq!(of(&[("0x10de", "0x040300", "0x2684")]), None);
    }

    #[test]
    fn cards_get_a_driver_only_when_their_generations_share_a_branch() {
        let card = |device| ("0x10de", VGA, device);
        assert_eq!(of(&[card("0x2684"), card("0x1e04")]), Some("stable"));
        assert_eq!(of(&[card("0x2684"), card("0x1b80")]), None);
        assert_eq!(of(&[card("0x2684"), card("0x1180")]), None);
    }

    #[test]
    fn an_unreadable_device_is_an_error() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir(root.path().join("0000:00:00.0")).unwrap();
        assert!(driver(root.path(), IDS).is_err());
        assert!(driver(&root.path().join("absent"), IDS).is_err());
    }
}
