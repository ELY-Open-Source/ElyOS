//! The local models: elyd copies or links the declared ones into `/ely/models` under their digests, records them, and sizes the vector tables for the embedding model (docs/ely-data.md sections 5 to 7).

use crate::store::{self, VEC};
use log::info;
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{self, File, Permissions};
use std::io::{ErrorKind, Read, Write};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};

/// A model the system declares in `ely.ai.models`.
#[derive(Deserialize)]
pub struct Declared {
    pub name: String,
    pub license: String,
    pub file: PathBuf,
    pub sha256: String,
}

/// The embedding model and the length of its vectors.
#[derive(Deserialize)]
pub struct Embedding {
    #[serde(flatten)]
    pub model: Declared,
    pub dim: u32,
}

/// The chat model and the Hugging Face directory its LoRA adapters are trained on, if declared (TASKS.md D68 (4)).
#[derive(Deserialize)]
pub struct Chat {
    #[serde(flatten)]
    pub model: Declared,
    pub base: Option<PathBuf>,
}

/// When L4 trains an adapter (TASKS.md D68 (4)).
#[derive(Deserialize)]
pub struct Finetune {
    #[serde(rename = "minCases")]
    pub min_cases: usize,
}

/// The contents of `/etc/ely/models.json`.
#[derive(Deserialize)]
pub struct Models {
    pub chat: Chat,
    pub embedding: Embedding,
    pub finetune: Finetune,
    /// Whether `/ely/models` links to the declared files instead of holding copies.
    pub link: bool,
}

/// The inference service's model presets, under `/ely` (TASKS.md D68 (1)).
pub const PRESET: &str = "models/models.ini";

/// Installs and records both models, writes the presets, then sizes the vector tables for the embedding model.
pub fn setup(root: &Path, models: &Models, now: i64) -> Result<(), String> {
    let generation = store::current_generation(root, now)?;
    let mut records = store::MODELS.open(&store::MODELS.path(root, now)?)?;
    for (role, model) in [
        ("chat", &models.chat.model),
        ("embedding", &models.embedding.model),
    ] {
        let (file, bytes) = install(&root.join("models"), model, models.link)?;
        record(&mut records, role, model, &file, bytes, generation, now)?;
    }
    preset(root, models, &records)?;
    for (vec_store, table, sql) in VEC {
        let mut conn = vec_store.open(&vec_store.path(root, now)?)?;
        size_vectors(
            &mut conn,
            table,
            sql,
            &models.embedding.model.sha256,
            models.embedding.dim,
        )?;
    }
    Ok(())
}

/// Puts `model` at `<dir>/<sha256>.<extension>`, as a link to `model.file` or as a copy of it; a copy that is there already stays. On success the entry has that form and the declared digest, on failure it is as it was.
pub fn install(dir: &Path, model: &Declared, link: bool) -> Result<(String, u64), String> {
    let source = model.file.display();
    let extension = model
        .file
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| matches!(*e, "gguf" | "safetensors"))
        .ok_or_else(|| format!("{source}: not a .gguf or .safetensors file"))?;
    let name = format!("{}.{extension}", model.sha256);
    let target = dir.join(&name);
    let there = match fs::symlink_metadata(&target) {
        Ok(meta) if meta.is_file() || meta.is_symlink() => Some(meta.file_type()),
        Ok(_) => return Err(format!("{}: neither a file nor a link", target.display())),
        Err(e) if e.kind() == ErrorKind::NotFound => None,
        Err(e) => return Err(io(&target)(e)),
    };
    // What an interrupted install left goes first: through a link the copy would write to the link's target.
    let partial = dir.join(format!(".{name}.partial"));
    match fs::remove_file(&partial) {
        Err(e) if e.kind() != ErrorKind::NotFound => return Err(io(&partial)(e)),
        _ => {}
    }
    let copied = there.is_some_and(|form| form.is_file());
    let bytes = if link {
        let bytes = verify(&model.file, model)?;
        if there.is_some_and(|form| form.is_symlink())
            && fs::read_link(&target).map_err(io(&target))? == model.file
        {
            return Ok((name, bytes));
        }
        symlink(&model.file, &partial).map_err(io(&partial))?;
        bytes
    } else if copied {
        return Ok((name, verify(&target, model)?));
    } else {
        copy(model, &partial)?
    };
    fs::rename(&partial, &target).map_err(io(&target))?;
    info!(
        "elyd: {} {} ({bytes} bytes) as {}{}",
        if link { "linked" } else { "installed" },
        model.name,
        target.display(),
        match there {
            None => "",
            Some(_) if copied => ", in place of a copy",
            Some(_) => ", in place of a link",
        }
    );
    Ok((name, bytes))
}

/// The length of the file at `path`; fails when its digest is not the one `model` declares.
fn verify(path: &Path, model: &Declared) -> Result<u64, String> {
    let mut hasher = Sha256::new();
    let mut file = File::open(path).map_err(io(path))?;
    let bytes = std::io::copy(&mut file, &mut hasher).map_err(io(path))?;
    declares(path, model, hasher)?;
    Ok(bytes)
}

fn declares(path: &Path, model: &Declared, hasher: Sha256) -> Result<(), String> {
    let digest = format!("{:x}", hasher.finalize());
    if digest == model.sha256 {
        return Ok(());
    }
    Err(format!(
        "{}: sha256 is {digest}, but {} declares {}",
        path.display(),
        model.name,
        model.sha256
    ))
}

/// Copies `model.file` to the new file `partial`, which it removes again when the digest is not the declared one.
fn copy(model: &Declared, partial: &Path) -> Result<u64, String> {
    let mut input = File::open(&model.file).map_err(io(&model.file))?;
    let mut output = File::create_new(partial).map_err(io(partial))?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; 1 << 20];
    let mut bytes = 0;
    loop {
        let n = input.read(&mut buffer).map_err(io(&model.file))?;
        if n == 0 {
            break;
        }
        hasher.update(&buffer[..n]);
        output.write_all(&buffer[..n]).map_err(io(partial))?;
        bytes += n as u64;
    }
    if let Err(e) = declares(&model.file, model, hasher) {
        fs::remove_file(partial).map_err(io(partial))?;
        return Err(e);
    }
    output
        .set_permissions(Permissions::from_mode(0o640))
        .and_then(|()| output.sync_all())
        .map_err(io(partial))?;
    Ok(bytes)
}

/// Adds `model` to `models` unless it is there, and makes it the active model of `role`.
pub fn record(
    conn: &mut Connection,
    role: &str,
    model: &Declared,
    file: &str,
    bytes: u64,
    generation: i64,
    now: i64,
) -> Result<(), String> {
    let context = |e: rusqlite::Error| format!("recording {}: {e}", model.name);
    let bytes = i64::try_from(bytes).map_err(|e| format!("recording {}: {e}", model.name))?;
    let tx = conn.transaction().map_err(context)?;
    tx.execute(
        "INSERT INTO models (sha256, file, role, name, base, bytes, license, added_at, generation)
         VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?6, ?7, ?8) ON CONFLICT (sha256) DO NOTHING",
        params![
            model.sha256,
            file,
            role,
            model.name,
            bytes,
            model.license,
            now,
            generation
        ],
    )
    .map_err(context)?;
    tx.execute(
        "INSERT INTO active (role, sha256) VALUES (?1, ?2) ON CONFLICT (role) DO UPDATE SET sha256 = excluded.sha256",
        params![role, model.sha256],
    )
    .map_err(context)?;
    tx.commit().map_err(context)
}

/// Adds the LoRA adapter `model` of the chat model `chat`, inactive.
pub fn record_adapter(
    conn: &Connection,
    model: &Declared,
    (file, bytes): (&str, u64),
    chat: &str,
    generation: i64,
    now: i64,
) -> Result<(), String> {
    let context = |e: String| format!("recording {}: {e}", model.name);
    let bytes = i64::try_from(bytes).map_err(|e| context(e.to_string()))?;
    conn.execute(
        "INSERT INTO models (sha256, file, role, name, base, bytes, license, added_at, generation)
         VALUES (?1, ?2, 'lora', ?3, ?4, ?5, ?6, ?7, ?8)",
        params![
            model.sha256,
            file,
            model.name,
            chat,
            bytes,
            model.license,
            now,
            generation
        ],
    )
    .map(drop)
    .map_err(|e| context(e.to_string()))
}

/// Has the inference service read the presets again.
pub async fn reload(client: &reqwest::Client) -> Result<(), String> {
    let response = client
        .get("http://localhost/models?reload=1")
        .send()
        .await
        .map_err(|e| format!("reloading the presets: {e}"))?;
    let status = response.status();
    if !status.is_success() {
        return Err(format!("reloading the presets: {status}"));
    }
    info!("elyd: the inference service read the presets again");
    Ok(())
}

/// The model a request names: the chat model `chat`, or its section with the LoRA adapter `adapter`.
pub fn served(chat: &str, adapter: Option<&str>) -> String {
    match adapter {
        Some(adapter) => format!("{chat}-{adapter}"),
        None => chat.to_owned(),
    }
}

/// The file of each LoRA adapter recorded for the chat model `chat`, by digest.
fn adapters(conn: &Connection, chat: &str) -> Result<Vec<(String, String)>, String> {
    let context = |e: rusqlite::Error| format!("listing the LoRA adapters of {chat}: {e}");
    let mut statement = conn
        .prepare(
            "SELECT sha256, file FROM models WHERE role = 'lora' AND base = ?1 ORDER BY sha256",
        )
        .map_err(context)?;
    let rows = statement
        .query_map([chat], |row| Ok((row.get(0)?, row.get(1)?)))
        .map_err(context)?;
    rows.collect::<Result<_, _>>().map_err(context)
}

/// The model a local chat turn names: the chat model `chat` with its active LoRA adapter, if any.
pub fn serving(root: &Path, chat: &str) -> Result<String, String> {
    let conn = store::MODELS.open(&store::MODELS.path(root, crate::bus::now_ms())?)?;
    Ok(served(chat, active_adapter(&conn, chat)?.as_deref()))
}

/// Whether `sha256` is a LoRA adapter recorded for the chat model `chat`.
pub fn adapts(conn: &Connection, sha256: &str, chat: &str) -> Result<bool, String> {
    Ok(adapters(conn, chat)?
        .iter()
        .any(|(found, _)| found == sha256))
}

/// The active LoRA adapter of the chat model `chat`, if any.
pub fn active_adapter(conn: &Connection, chat: &str) -> Result<Option<String>, String> {
    conn.query_row(
        "SELECT active.sha256 FROM active JOIN models USING (sha256) WHERE active.role = 'lora' AND models.base = ?1",
        [chat],
        |row| row.get(0),
    )
    .optional()
    .map_err(|e| format!("reading the active LoRA adapter of {chat}: {e}"))
}

/// What a `model:<sha256>` change records of a LoRA adapter (TASKS.md D68 (2)).
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Active {
    pub active: bool,
}

fn recorded(active: bool) -> Result<String, String> {
    serde_json::to_string(&Active { active }).map_err(|e| format!("a model change: {e}"))
}

/// Makes the LoRA adapter `sha256` the active one or no longer; the changes as `(target, before, after)`, the adapter it replaces first.
pub fn activate(
    conn: &Connection,
    sha256: &str,
    active: bool,
) -> Result<Vec<crate::generations::Undo>, String> {
    let context = |e: rusqlite::Error| format!("activating the LoRA adapter {sha256}: {e}");
    let current: Option<String> = conn
        .query_row("SELECT sha256 FROM active WHERE role = 'lora'", [], |row| {
            row.get(0)
        })
        .optional()
        .map_err(context)?;
    let mut changes = Vec::new();
    if let Some(replaced) = current
        .as_deref()
        .filter(|found| active && *found != sha256)
    {
        changes.push((
            format!("model:{replaced}"),
            Some(recorded(true)?),
            Some(recorded(false)?),
        ));
    }
    put_active(conn, sha256, active)?;
    changes.push((
        format!("model:{sha256}"),
        Some(recorded(current.as_deref() == Some(sha256))?),
        Some(recorded(active)?),
    ));
    Ok(changes)
}

/// Makes the LoRA adapter `sha256` the active one, or not the active one.
pub fn put_active(conn: &Connection, sha256: &str, active: bool) -> Result<(), String> {
    let context = |e: rusqlite::Error| format!("activating the LoRA adapter {sha256}: {e}");
    if active {
        conn.execute(
            "INSERT INTO active (role, sha256) VALUES ('lora', ?1) ON CONFLICT (role) DO UPDATE SET sha256 = excluded.sha256",
            [sha256],
        )
    } else {
        conn.execute(
            "DELETE FROM active WHERE role = 'lora' AND sha256 = ?1",
            [sha256],
        )
    }
    .map(drop)
    .map_err(context)
}

/// Writes the presets: half of the CPUs for every model, as inference with a thread on each CPU stalls beside any busy program (TASKS.md T82b); the chat and embedding models; and a section for the chat model with each of its LoRA adapters.
pub fn preset(root: &Path, models: &Models, conn: &Connection) -> Result<(), String> {
    let dir = root.join("models");
    let (chat, embedding) = (&models.chat.model.sha256, &models.embedding.model.sha256);
    let path = |sha256: &str| dir.join(format!("{sha256}.gguf"));
    let cpus = std::thread::available_parallelism()
        .map_err(|e| format!("counting the CPUs: {e}"))?
        .get();
    let mut text = format!(
        "version = 1\n\n[*]\nthreads = {}\n\n[{chat}]\nmodel = {}\n\n[{embedding}]\nmodel = {}\nembeddings = true\n",
        cpus.div_ceil(2),
        path(chat).display(),
        path(embedding).display()
    );
    for (adapter, file) in adapters(conn, chat)? {
        text.push_str(&format!(
            "\n[{}]\nmodel = {}\nlora = {}\n",
            served(chat, Some(&adapter)),
            path(chat).display(),
            dir.join(file).display()
        ));
    }
    let target = root.join(PRESET);
    let partial = dir.join(".models.ini.partial");
    fs::write(&partial, text)
        .and_then(|()| fs::set_permissions(&partial, Permissions::from_mode(0o640)))
        .map_err(io(&partial))?;
    fs::rename(&partial, &target).map_err(io(&target))
}

/// Recreates `table` from `sql` with `dim` dimensions unless `meta` already names the model `sha256` and `dim`; returns whether it did.
pub fn size_vectors(
    conn: &mut Connection,
    table: &str,
    sql: &str,
    sha256: &str,
    dim: u32,
) -> Result<bool, String> {
    let context = |e: rusqlite::Error| format!("sizing {table}: {e}");
    let meta = |key: &str| {
        conn.query_row("SELECT value FROM meta WHERE key = ?1", [key], |row| {
            row.get::<_, String>(0)
        })
        .optional()
    };
    if meta("embedding_model").map_err(context)?.as_deref() == Some(sha256)
        && meta("embedding_dim").map_err(context)? == Some(dim.to_string())
    {
        return Ok(false);
    }
    let tx = conn.transaction().map_err(context)?;
    tx.execute_batch(&format!("DROP TABLE IF EXISTS {table};"))
        .map_err(context)?;
    tx.execute_batch(&sql.replace("{dim}", &dim.to_string()))
        .map_err(context)?;
    for (key, value) in [
        ("embedding_model", sha256.to_string()),
        ("embedding_dim", dim.to_string()),
    ] {
        tx.execute(
            "INSERT INTO meta (key, value) VALUES (?1, ?2) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )
        .map_err(context)?;
    }
    tx.commit().map_err(context)?;
    info!("elyd: sized {table} for {sha256} with {dim} dimensions");
    Ok(true)
}

fn io(path: &Path) -> impl Fn(std::io::Error) -> String + '_ {
    move |e| format!("{}: {e}", path.display())
}

#[cfg(test)]
#[path = "models_tests.rs"]
mod tests;
