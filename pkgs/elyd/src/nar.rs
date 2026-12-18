//! The NAR of a system Skill written from the files elyd opened and measured, so what `ely-agent` unpacks is what was verified (TASKS.md D61 (4)).

use std::collections::BTreeMap;
use std::fs::File;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;

/// A directory of opened files, by name.
#[derive(Default)]
struct Directory(BTreeMap<String, Node>);

enum Node {
    File(File),
    Directory(Directory),
}

/// Writes the NAR of `files`, keyed by their paths relative to the Skill's directory, to `out`.
pub fn write(files: BTreeMap<String, File>, out: &mut impl Write) -> Result<(), String> {
    let mut root = Directory::default();
    for (path, file) in files {
        let mut parts: Vec<&str> = path.split('/').collect();
        let name = parts.pop().ok_or("an empty path")?.to_owned();
        let mut directory = &mut root;
        for part in parts {
            let node = (directory.0)
                .entry(part.to_owned())
                .or_insert_with(|| Node::Directory(Directory::default()));
            directory = match node {
                Node::Directory(inner) => inner,
                Node::File(_) => return Err(format!("{path} is under a file")),
            };
        }
        directory.0.insert(name, Node::File(file));
    }
    text(out, "nix-archive-1")?;
    node(out, Node::Directory(root))
}

fn node(out: &mut impl Write, this: Node) -> Result<(), String> {
    text(out, "(")?;
    match this {
        Node::File(mut file) => {
            let meta = file
                .metadata()
                .map_err(|e| format!("reading a file's mode: {e}"))?;
            text(out, "type")?;
            text(out, "regular")?;
            if meta.permissions().mode() & 0o100 != 0 {
                text(out, "executable")?;
                text(out, "")?;
            }
            text(out, "contents")?;
            let length = meta.len();
            put(out, &length.to_le_bytes())?;
            let copied =
                std::io::copy(&mut file, out).map_err(|e| format!("copying a file: {e}"))?;
            if copied != length {
                return Err(format!("a file of {length} bytes gave {copied}"));
            }
            pad(out, length)?;
        }
        Node::Directory(directory) => {
            text(out, "type")?;
            text(out, "directory")?;
            for (name, inner) in directory.0 {
                text(out, "entry")?;
                text(out, "(")?;
                text(out, "name")?;
                text(out, &name)?;
                text(out, "node")?;
                node(out, inner)?;
                text(out, ")")?;
            }
        }
    }
    text(out, ")")
}

fn text(out: &mut impl Write, text: &str) -> Result<(), String> {
    let length = text.len() as u64;
    put(out, &length.to_le_bytes())?;
    put(out, text.as_bytes())?;
    pad(out, length)
}

fn pad(out: &mut impl Write, length: u64) -> Result<(), String> {
    let padding = (8 - length % 8) % 8;
    put(out, &[0; 8][..padding as usize])
}

fn put(out: &mut impl Write, bytes: &[u8]) -> Result<(), String> {
    out.write_all(bytes)
        .map_err(|e| format!("writing the NAR: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn the_nar_unpacks_to_the_files_it_was_written_from() {
        let dir = tempfile::tempdir().expect("a temporary directory");
        let source = dir.path().join("source");
        std::fs::create_dir_all(source.join("scripts/inner")).expect("the source tree");
        let files = [
            ("SKILL.md", "manifest\n", 0o644),
            ("a.txt", "seven b", 0o644),
            ("scripts/inner/x", "", 0o644),
            ("scripts/run", "#!/bin/bash\necho\n", 0o755),
        ];
        for (name, contents, mode) in files {
            let path = source.join(name);
            std::fs::write(&path, contents).expect("a source file");
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode))
                .expect("its mode");
        }
        let opened = files
            .iter()
            .map(|(name, _, _)| {
                (
                    (*name).to_owned(),
                    File::open(source.join(name)).expect("an opened file"),
                )
            })
            .collect();
        let mut archive = Vec::new();
        write(opened, &mut archive).expect("the NAR");
        let unpacked = dir.path().join("unpacked");
        nix_nar::Decoder::new(archive.as_slice())
            .and_then(|decoder| decoder.unpack(&unpacked))
            .expect("the NAR unpacks");
        for (name, contents, mode) in files {
            let path: &Path = &unpacked.join(name);
            assert_eq!(
                std::fs::read_to_string(path).expect("an unpacked file"),
                contents,
                "{name}"
            );
            let executable = std::fs::metadata(path)
                .expect("its mode")
                .permissions()
                .mode()
                & 0o100
                != 0;
            assert_eq!(executable, mode & 0o100 != 0, "{name}");
        }
    }
}
