//! ely-agent: runs the Skills elyd hands it in their sandboxes (`skill_run`, TASKS.md D61); with `--index`, it also reads the owner's files for elyd's full local index and the owner's calendar events for elyd's intents (docs/elyd.md section 3). It runs as the owner's user service `ely-agent.service`, scans the home at start and every `EVERY`, and sends each new or changed file's text in chunks; elyd embeds and keeps them, and forgets the files that went. It never logs a file's path or text.
#[path = "../chunk.rs"]
mod chunk;
#[path = "../permissions.rs"]
mod permissions;
#[path = "../skill_run.rs"]
mod skill_run;

use chunk::CHUNK;
use log::{debug, error, info, warn};
use nix::errno::Errno;
use nix::fcntl::{OFlag, OpenHow, ResolveFlag, openat2};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::convert::Infallible;
use std::fs::File;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

#[zbus::proxy(
    interface = "org.elyos.Ely.Agent",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Agent {
    fn index_put(
        &self,
        path: &str,
        kind: &str,
        mtime: i64,
        sha256: &str,
        chunks: &[String],
    ) -> zbus::Result<()>;
    fn index_remove(&self, path: &str) -> zbus::Result<()>;
    fn index_list(&self) -> zbus::Result<Vec<(String, i64, String)>>;
    fn calendar_put(&self, path: &str, uid: &str, ics: &str) -> zbus::Result<()>;
    fn calendar_remove(&self, path: &str, uid: &str) -> zbus::Result<()>;
    fn calendar_list(&self) -> zbus::Result<Vec<(String, String)>>;
    fn register(&self) -> zbus::Result<()>;
    fn run_done(&self, run: &str, exit: i32, output: &str) -> zbus::Result<()>;
    fn request_permission(&self, run: &str, permission: &str) -> zbus::Result<bool>;
    #[zbus(signal)]
    fn run_requested(
        &self,
        run: String,
        skill: String,
        nar: zbus::zvariant::Fd<'_>,
        input: String,
        cwd: String,
        permissions: String,
    ) -> zbus::Result<()>;
}

/// How often the home is scanned (docs/elyd.md section 3).
const EVERY: Duration = Duration::from_secs(15 * 60);
/// The largest file read (docs/elyd.md section 3).
const LARGEST: u64 = 10 * 1024 * 1024;
/// The shells' history files under the home, read though they start with a dot (docs/elyd.md section 3).
const HISTORIES: [&str; 3] = [
    ".bash_history",
    ".zsh_history",
    ".local/share/fish/fish_history",
];
/// The calendars under the home, one folder each with one `.ics` file per event, as vdirsyncer keeps them (D48, TASKS.md D58).
const CALENDARS: &str = ".calendars";
/// The error elyd answers a file it cannot keep with; the scan goes on past it.
const INVALID: &str = "org.elyos.Ely.Error.Invalid";
/// The error elyd answers the removal of a file it no longer holds with, as after a wipe.
const NOT_FOUND: &str = "org.elyos.Ely.Error.NotFound";

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let Err(message) = run();
    error!("ely-agent: {message}");
    ExitCode::FAILURE
}

fn run() -> Result<Infallible, String> {
    let index = match std::env::args().nth(1).as_deref() {
        None => false,
        Some("--index") => true,
        Some(other) => {
            return Err(format!(
                "unknown argument {other}; usage: ely-agent [--index]"
            ));
        }
    };
    let home = PathBuf::from(std::env::var_os("HOME").ok_or("HOME is not set")?);
    let runs_dir =
        PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").ok_or("XDG_RUNTIME_DIR is not set")?)
            .join("ely-skills");
    skill_run::clear(&runs_dir)?;
    let bus = zbus::blocking::Connection::system()
        .map_err(|e| format!("connecting to the system bus: {e}"))?;
    let elyd = AgentProxyBlocking::new(&bus).map_err(|e| format!("reaching elyd: {e}"))?;
    let requests = elyd
        .receive_run_requested()
        .map_err(|e| format!("subscribing to RunRequested: {e}"))?;
    let mut owners = zbus::blocking::fdo::DBusProxy::new(&bus)
        .and_then(|names| names.receive_name_owner_changed_with_args(&[(0, "org.elyos.Ely")]))
        .map_err(|e| format!("watching elyd on the bus: {e}"))?;
    elyd.register()
        .map_err(|e| format!("elyd's Register failed: {e}"))?;
    info!("ely-agent: registered with elyd");
    // A restarted elyd has forgotten the registration; systemd starts ely-agent again, which registers anew.
    std::thread::spawn(move || {
        owners.next();
        error!("ely-agent: elyd left or changed on the bus");
        std::process::exit(1);
    });
    let (runs, runs_home) = (elyd.clone(), home.clone());
    let skills =
        std::thread::spawn(move || skill_run::serve(&runs, requests, &runs_home, &runs_dir));
    if !index {
        return match skills.join() {
            Ok(Err(e)) => Err(e),
            Err(_) => Err("the Skill runs panicked".to_owned()),
        };
    }
    std::thread::spawn(move || {
        let failure = match skills.join() {
            Ok(Err(e)) => e,
            Err(_) => "the Skill runs panicked".to_owned(),
        };
        error!("ely-agent: {failure}");
        std::process::exit(1);
    });
    loop {
        scan(&elyd, &home)?;
        calendars(&elyd, &home)?;
        std::thread::sleep(EVERY);
    }
}

/// What a scan did, for its log line.
#[derive(Default)]
struct Tally {
    sent: u64,
    unchanged: u64,
    skipped: u64,
    unparsed: u64,
    removed: u64,
}

/// Sends every new or changed file under `home` and removes the indexed files that are gone or no longer read.
fn scan(elyd: &AgentProxyBlocking, home: &Path) -> Result<(), String> {
    let kept: HashMap<String, (i64, String)> = elyd
        .index_list()
        .map_err(|e| format!("elyd's IndexList failed: {e}"))?
        .into_iter()
        .map(|(path, mtime, sha256)| (path, (mtime, sha256)))
        .collect();
    let root = File::open(home).map_err(|e| format!("opening the home: {e}"))?;
    let mut files = Vec::new();
    walk(home, &mut files);
    files.extend(
        HISTORIES
            .iter()
            .map(|history| home.join(history))
            .filter(|path| regular(path, |meta| meta.is_file())),
    );
    let (mut tally, mut present) = (Tally::default(), HashSet::new());
    for file in files {
        let Some(path) = file.to_str() else {
            debug!("ely-agent: a path that is not UTF-8 stays out");
            tally.skipped += 1;
            continue;
        };
        let Some((opened, mtime, size)) = open(&root, home, &file) else {
            tally.skipped += 1;
            continue;
        };
        if size > LARGEST {
            tally.skipped += 1;
            continue;
        }
        if kept.get(path).is_some_and(|(at, _)| *at == mtime) {
            present.insert(path.to_owned());
            tally.unchanged += 1;
            continue;
        }
        let Some((kind, text, sha256)) = read(home, &file, opened) else {
            tally.skipped += 1;
            continue;
        };
        match elyd.index_put(path, kind, mtime, &sha256, &chunks(&text)) {
            Ok(()) => {
                present.insert(path.to_owned());
                tally.sent += 1;
            }
            Err(zbus::Error::MethodError(name, message, _)) if name.as_str() == INVALID => {
                warn!("ely-agent: elyd refused a {kind} file as invalid: {message:?}");
                tally.skipped += 1;
            }
            Err(e) => return Err(format!("elyd's IndexPut failed: {e}")),
        }
    }
    for path in kept.keys().filter(|path| !present.contains(*path)) {
        match elyd.index_remove(path) {
            Ok(()) => tally.removed += 1,
            Err(zbus::Error::MethodError(name, _, _)) if name.as_str() == NOT_FOUND => {
                debug!("ely-agent: elyd no longer held a file it listed");
                tally.removed += 1;
            }
            Err(e) => return Err(format!("elyd's IndexRemove failed: {e}")),
        }
    }
    info!(
        "ely-agent: scanned the home: {} sent, {} unchanged, {} skipped, {} removed",
        tally.sent, tally.unchanged, tally.skipped, tally.removed
    );
    Ok(())
}

/// Sends every event file under `CALENDARS` and removes the kept events that are gone or no longer read.
fn calendars(elyd: &AgentProxyBlocking, home: &Path) -> Result<(), String> {
    let kept: HashSet<(String, String)> = elyd
        .calendar_list()
        .map_err(|e| format!("elyd's CalendarList failed: {e}"))?
        .into_iter()
        .collect();
    let root = File::open(home).map_err(|e| format!("opening the home: {e}"))?;
    let folder = home.join(CALENDARS);
    let mut files = Vec::new();
    if regular(&folder, |meta| meta.is_dir()) {
        walk(&folder, &mut files);
    }
    let (mut tally, mut present) = (Tally::default(), HashSet::new());
    for file in files
        .iter()
        .filter(|file| file.extension() == Some("ics".as_ref()))
    {
        let Some((path, text)) = file.to_str().zip(open(&root, home, file).and_then(ics)) else {
            tally.skipped += 1;
            continue;
        };
        let Ok(found) = uid(&text) else {
            tally.unparsed += 1;
            continue;
        };
        let Some(uid) = found else {
            debug!("ely-agent: an event file whose first event has no UID stays out");
            tally.skipped += 1;
            continue;
        };
        match elyd.calendar_put(path, &uid, &text) {
            Ok(()) => {
                present.insert((path.to_owned(), uid));
                tally.sent += 1;
            }
            Err(zbus::Error::MethodError(name, message, _)) if name.as_str() == INVALID => {
                warn!("ely-agent: elyd refused an event as invalid: {message:?}");
                tally.skipped += 1;
            }
            Err(e) => return Err(format!("elyd's CalendarPut failed: {e}")),
        }
    }
    for (path, uid) in kept.difference(&present) {
        match elyd.calendar_remove(path, uid) {
            Ok(()) => tally.removed += 1,
            Err(zbus::Error::MethodError(name, _, _)) if name.as_str() == NOT_FOUND => {
                debug!("ely-agent: elyd no longer held an event it listed");
                tally.removed += 1;
            }
            Err(e) => return Err(format!("elyd's CalendarRemove failed: {e}")),
        }
    }
    info!(
        "ely-agent: scanned the calendars: {} sent, {} skipped, {} unparsed, {} removed",
        tally.sent, tally.skipped, tally.unparsed, tally.removed
    );
    Ok(())
}

/// The text of an opened event file, or `None` when it is too large, not UTF-8 or holds NUL.
fn ics((opened, _, size): (File, i64, u64)) -> Option<String> {
    if size > LARGEST {
        return None;
    }
    let mut text = String::new();
    opened
        .take(LARGEST + 1)
        .read_to_string(&mut text)
        .map_err(|e| warn!("ely-agent: an event file could not be read: {e}"))
        .ok()?;
    (text.len() as u64 <= LARGEST && !text.contains('\0')).then_some(text)
}

/// The UID of the first event in `text`, `None` when it has none; `Err` when `text` does not parse.
fn uid(text: &str) -> Result<Option<String>, ()> {
    use icalendar::Component;
    let calendar: icalendar::Calendar = text.parse().map_err(|_: String| ())?;
    Ok(calendar
        .events()
        .next()
        .and_then(|event| event.get_uid().map(str::to_owned)))
}

/// The regular files under `folder`, leaving out every entry whose name starts with a dot; symbolic links are not followed.
fn walk(folder: &Path, files: &mut Vec<PathBuf>) {
    let entries = match std::fs::read_dir(folder) {
        Ok(entries) => entries,
        Err(e) => {
            warn!("ely-agent: a folder in the home could not be read: {e}");
            return;
        }
    };
    for entry in entries {
        let entry = match entry {
            Ok(entry) => entry,
            Err(e) => {
                warn!("ely-agent: an entry in the home could not be read: {e}");
                continue;
            }
        };
        if entry.file_name().as_encoded_bytes().starts_with(b".") {
            continue;
        }
        match entry.file_type() {
            Ok(kind) if kind.is_dir() => walk(&entry.path(), files),
            Ok(kind) if kind.is_file() => files.push(entry.path()),
            Ok(_) => {}
            Err(e) => warn!("ely-agent: the type of an entry in the home: {e}"),
        }
    }
}

/// `file` opened below `root`, the `home` folder, through no symbolic link, with its modification time in milliseconds and its size; `None` when it is no regular file there.
fn open(root: &File, home: &Path, file: &Path) -> Option<(File, i64, u64)> {
    let below = file.strip_prefix(home).ok()?;
    let how = OpenHow::new()
        .flags(OFlag::O_RDONLY | OFlag::O_CLOEXEC | OFlag::O_NOCTTY | OFlag::O_NONBLOCK)
        .resolve(ResolveFlag::RESOLVE_BENEATH | ResolveFlag::RESOLVE_NO_SYMLINKS);
    let opened = match openat2(root, below, how) {
        Ok(fd) => File::from(fd),
        Err(Errno::ELOOP | Errno::EXDEV) => {
            debug!("ely-agent: a path through a symbolic link stays out");
            return None;
        }
        Err(Errno::ENOENT) => {
            debug!("ely-agent: a file went before it was read");
            return None;
        }
        Err(e) => {
            warn!("ely-agent: a file in the home could not be opened: {e}");
            return None;
        }
    };
    let meta = opened
        .metadata()
        .map_err(|e| warn!("ely-agent: a file in the home could not be read: {e}"))
        .ok()?;
    if !meta.is_file() {
        return None;
    }
    let mtime = meta.mtime().saturating_mul(1000) + meta.mtime_nsec() / 1_000_000;
    Some((opened, mtime, meta.len()))
}

/// The kind, text and sha256 of `file`, read from `opened`, or `None` when it holds no text this agent reads.
fn read(home: &Path, file: &Path, opened: File) -> Option<(&'static str, String, String)> {
    let mut bytes = Vec::new();
    opened
        .take(LARGEST + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| warn!("ely-agent: a file in the home could not be read: {e}"))
        .ok()?;
    if bytes.len() as u64 > LARGEST {
        return None;
    }
    let sha256 = format!("{:x}", Sha256::digest(&bytes));
    let below = file.strip_prefix(home).ok()?;
    let extension = file
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    let (kind, text) = if HISTORIES.iter().any(|history| below == Path::new(history)) {
        let bytes = if below == Path::new(".zsh_history") {
            unmetafy(&bytes)
        } else {
            bytes
        };
        ("terminal_history", String::from_utf8(bytes).ok()?)
    } else if maildir(file) {
        ("mail", mail(&bytes)?)
    } else if OFFICE.iter().any(|(ext, _, _)| *ext == extension) {
        ("document", office(&bytes, extension)?)
    } else {
        ("document", String::from_utf8(bytes).ok()?)
    };
    // A D-Bus string holds no NUL.
    (!text.contains('\0')).then_some(())?;
    Some((kind, text, sha256))
}

/// zsh's history writes the bytes 0x83 to 0x9f and NUL as 0x83 followed by the byte XOR 0x20.
fn unmetafy(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len());
    let mut bytes = bytes.iter();
    while let Some(&byte) = bytes.next() {
        match byte {
            0x83 => out.extend(bytes.next().map(|next| next ^ 0x20)),
            _ => out.push(byte),
        }
    }
    out
}

/// Whether `file` is a message of a Maildir: in its `cur` or `new`, beside its `tmp`.
fn maildir(file: &Path) -> bool {
    let Some(folder) = file.parent() else {
        return false;
    };
    matches!(
        folder.file_name().and_then(|n| n.to_str()),
        Some("cur" | "new")
    ) && folder
        .parent()
        .is_some_and(|mail| regular(&mail.join("tmp"), |meta| meta.is_dir()))
}

/// Whether `path` is there and `is` holds for it, not following a symbolic link; a failure other than its absence is logged.
fn regular(path: &Path, is: impl FnOnce(&std::fs::Metadata) -> bool) -> bool {
    match path.symlink_metadata() {
        Ok(meta) => is(&meta),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
        Err(e) => {
            warn!("ely-agent: an entry in the home could not be read: {e}");
            false
        }
    }
}

/// A message's subject, sender, date and first text body.
fn mail(bytes: &[u8]) -> Option<String> {
    let message = mail_parser::MessageParser::default().parse(bytes)?;
    let from = message
        .from()
        .and_then(|from| from.first())
        .map(|sender| match (sender.name(), sender.address()) {
            (Some(name), Some(address)) => format!("{name} <{address}>"),
            (name, address) => name.or(address).unwrap_or_default().to_owned(),
        })
        .unwrap_or_default();
    let date = message
        .date()
        .map(|date| date.to_rfc3339())
        .unwrap_or_default();
    let body = message.body_text(0).unwrap_or_default();
    Some(format!(
        "Subject: {}\nFrom: {from}\nDate: {date}\n\n{body}",
        message.subject().unwrap_or_default()
    ))
}

/// Whether a part of the archive holds text.
type Holds = fn(&str) -> bool;

/// The office formats read, which of their parts hold the text, and whether the text lies only in `t` elements, as in Office Open XML.
const OFFICE: [(&str, Holds, bool); 6] = [
    ("docx", |part| part == "word/document.xml", true),
    (
        "xlsx",
        |part| {
            part == "xl/sharedStrings.xml"
                || (part.starts_with("xl/worksheets/sheet") && part.ends_with(".xml"))
        },
        true,
    ),
    (
        "pptx",
        |part| part.starts_with("ppt/slides/slide") && part.ends_with(".xml"),
        true,
    ),
    ("odt", |part| part == "content.xml", false),
    ("ods", |part| part == "content.xml", false),
    ("odp", |part| part == "content.xml", false),
];

/// The text of an Office Open XML or OpenDocument file: its text parts' character data, a line per paragraph.
fn office(bytes: &[u8], extension: &str) -> Option<String> {
    let (_, holds, only_t) = OFFICE.iter().find(|(ext, _, _)| *ext == extension)?;
    let mut archive = zip::ZipArchive::new(std::io::Cursor::new(bytes))
        .map_err(|e| warn!("ely-agent: an office file is not a zip archive: {e}"))
        .ok()?;
    let mut parts: Vec<String> = archive
        .file_names()
        .filter_map(|name| {
            name.map_err(|e| warn!("ely-agent: a part's name in an office file: {e}"))
                .ok()
        })
        .filter(|name| holds(name))
        .map(|name| name.into_owned())
        .collect();
    parts.sort();
    let mut text = String::new();
    for part in parts {
        let mut xml = String::new();
        archive
            .by_name(&part)
            .map_err(|e| e.to_string())
            .and_then(|mut file| file.read_to_string(&mut xml).map_err(|e| e.to_string()))
            .map_err(|e| warn!("ely-agent: a part of an office file: {e}"))
            .ok()?;
        text.push_str(&xml_text(&xml, *only_t)?);
    }
    Some(text)
}

/// The character data of `xml`, only that inside `t` elements when `only_t`, with a line break after each paragraph, heading or shared or inline string. Its errors are logged by position, as they quote the file.
fn xml_text(xml: &str, only_t: bool) -> Option<String> {
    use quick_xml::events::Event;
    let mut reader = quick_xml::Reader::from_str(xml);
    let (mut text, mut inside) = (String::new(), 0usize);
    loop {
        let kept = !only_t || inside > 0;
        match reader.read_event() {
            Ok(Event::Start(start)) if start.local_name().as_ref() == "t" => inside += 1,
            Ok(Event::Text(data)) if kept => text.push_str(&data.xml10_content()),
            Ok(Event::CData(data)) if kept => text.push_str(&data.xml10_content()),
            Ok(Event::GeneralRef(entity)) if kept => match entity.resolve_char_ref() {
                Ok(Some(c)) => text.push(c),
                Ok(None) => match AsRef::<str>::as_ref(&entity) {
                    "lt" => text.push('<'),
                    "gt" => text.push('>'),
                    "amp" => text.push('&'),
                    "apos" => text.push('\''),
                    "quot" => text.push('"'),
                    _ => {}
                },
                Err(_) => {
                    warn!(
                        "ely-agent: an office file has an invalid character reference at byte {}",
                        reader.buffer_position()
                    );
                    return None;
                }
            },
            Ok(Event::End(end)) => match end.local_name().as_ref() {
                "t" => inside = inside.saturating_sub(1),
                "p" | "h" | "si" | "is" => text.push('\n'),
                _ => {}
            },
            Ok(Event::Eof) => return Some(text),
            Ok(_) => {}
            Err(_) => {
                warn!(
                    "ely-agent: an office file's XML is malformed at byte {}",
                    reader.error_position()
                );
                return None;
            }
        }
    }
}

/// `text` in chunks of whole lines, each at most `CHUNK` characters; a longer line is cut at character boundaries, and blank chunks are left out.
fn chunks(text: &str) -> Vec<String> {
    let mut chunks = Vec::new();
    let (mut current, mut count) = (String::new(), 0);
    for line in text.lines() {
        let chars: Vec<char> = line.chars().collect();
        for piece in chars.chunks(CHUNK) {
            if count > 0 && count + 1 + piece.len() > CHUNK {
                chunks.push(std::mem::take(&mut current));
                count = 0;
            } else if count > 0 {
                current.push('\n');
                count += 1;
            }
            current.extend(piece);
            count += piece.len();
        }
    }
    chunks.push(current);
    chunks.retain(|chunk| !chunk.trim().is_empty());
    chunks
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    proptest! {
        #[test]
        fn chunks_keep_every_line_in_order_within_the_limit(
            lines in prop::collection::vec("[a-z字 ]{0,900}", 0..12),
        ) {
            let text = lines.join("\n");
            let chunks = chunks(&text);
            for chunk in &chunks {
                prop_assert!(chunk.chars().count() <= CHUNK && !chunk.trim().is_empty());
            }
            let kept: String = chunks.concat().chars().filter(|c| !c.is_whitespace()).collect();
            let given: String = text.chars().filter(|c| !c.is_whitespace()).collect();
            prop_assert_eq!(kept, given);
        }

        #[test]
        fn unmetafying_undoes_zsh_s_metafication(text in "\\PC{0,40}") {
            let metafied: Vec<u8> = text
                .bytes()
                .flat_map(|byte| match byte {
                    0 | 0x83..=0x9f => vec![0x83, byte ^ 0x20],
                    _ => vec![byte],
                })
                .collect();
            prop_assert_eq!(unmetafy(&metafied), text.into_bytes());
        }
    }

    #[test]
    fn office_parts_give_their_paragraphs_as_lines() {
        let xml = r#"<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>Plan &amp; </w:t></w:r><w:r><w:t>budget</w:t></w:r></w:p><w:p><w:r><w:t>&#20320;好<![CDATA[预算 <1>]]></w:t></w:r></w:p></w:body></w:document>"#;
        assert_eq!(
            xml_text(xml, true).as_deref(),
            Some("Plan & budget\n你好预算 <1>\n")
        );
        assert_eq!(xml_text("<a><b></a>", false), None);
        let odf = "<office:text><text:h>Plan</text:h><text:p>a <text:span>b</text:span></text:p></office:text>";
        assert_eq!(xml_text(odf, false).as_deref(), Some("Plan\na b\n"));
    }

    #[test]
    fn a_worksheet_gives_its_inline_strings_but_not_its_values_or_formulas() {
        let sheet = r#"<worksheet><sheetData><row><c t="inlineStr"><is><t>Budget</t></is></c><c><f>SUM(A1)</f><v>42</v></c><c t="inlineStr"><is><r><t>Q</t></r><r><t>4</t></r></is></c></row></sheetData></worksheet>"#;
        assert_eq!(xml_text(sheet, true).as_deref(), Some("Budget\nQ4\n"));
    }

    #[test]
    fn an_event_file_gives_its_first_event_s_uid() {
        let event = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTODO\r\nUID:t\r\nEND:VTODO\r\nBEGIN:VEVENT\r\nUID:a@b\r\nSUMMARY:x\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
        assert_eq!(uid(event), Ok(Some("a@b".to_owned())));
        let todo = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTODO\r\nUID:t\r\nEND:VTODO\r\nEND:VCALENDAR\r\n";
        assert_eq!(uid(todo), Ok(None));
        let unnamed = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nSUMMARY:x\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nUID:a@b\r\nSUMMARY:y\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
        assert_eq!(uid(unnamed), Ok(None));
        assert_eq!(uid("BEGIN:"), Err(()));
    }

    fn home() -> (tempfile::TempDir, File) {
        let dir = tempfile::tempdir().unwrap();
        let root = File::open(dir.path()).unwrap();
        (dir, root)
    }

    #[test]
    fn a_file_reached_through_a_symbolic_link_is_not_opened() {
        let (dir, root) = home();
        let (outside, _) = home();
        std::fs::write(outside.path().join("fish_history"), "- cmd: ls\n").unwrap();
        std::fs::create_dir_all(dir.path().join(".local/share")).unwrap();
        std::os::unix::fs::symlink(outside.path(), dir.path().join(".local/share/fish")).unwrap();
        std::os::unix::fs::symlink(
            outside.path().join("fish_history"),
            dir.path().join("link.md"),
        )
        .unwrap();
        std::fs::write(dir.path().join("plan.md"), "plan").unwrap();
        for (below, opened) in [
            (".local/share/fish/fish_history", false),
            ("link.md", false),
            ("plan.md", true),
        ] {
            assert_eq!(
                open(&root, dir.path(), &dir.path().join(below)).is_some(),
                opened,
                "{below}"
            );
        }
    }

    #[test]
    fn a_file_from_before_1970_keeps_its_modification_time() {
        let (dir, root) = home();
        let file = dir.path().join("old.md");
        std::fs::write(&file, "old").unwrap();
        File::options()
            .write(true)
            .open(&file)
            .unwrap()
            .set_modified(std::time::UNIX_EPOCH - Duration::from_millis(86_400_500))
            .unwrap();
        let (_, mtime, size) = open(&root, dir.path(), &file).unwrap();
        assert_eq!((mtime, size), (-86_400_500, 3));
    }

    #[test]
    fn a_history_holding_nul_is_not_read() {
        let (dir, root) = home();
        let file = dir.path().join(".bash_history");
        std::fs::write(&file, "ls\0\n").unwrap();
        let (opened, _, _) = open(&root, dir.path(), &file).unwrap();
        assert_eq!(read(dir.path(), &file, opened), None);
    }

    #[test]
    fn a_message_gives_its_subject_sender_date_and_text() {
        let message = b"From: Bob <bob@example.org>\r\nSubject: =?UTF-8?B?5L2g5aW9?=\r\nDate: Thu, 17 Dec 2026 10:00:00 +0000\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nSee you at noon.\r\n";
        let text = mail(message).unwrap();
        assert!(
            text.starts_with(
                "Subject: 你好\nFrom: Bob <bob@example.org>\nDate: 2026-12-17T10:00:00Z\n\n"
            ),
            "{text}"
        );
        assert!(text.contains("See you at noon."), "{text}");
    }
}
