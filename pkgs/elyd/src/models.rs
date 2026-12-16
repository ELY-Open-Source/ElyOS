//! The local models: elyd copies the declared ones into `/ely/models` under their digests, records them, and sizes the vector tables for the embedding model (docs/ely-data.md sections 5 to 7).

use crate::store::{self, VEC};
use log::info;
use rusqlite::{Connection, OptionalExtension, params};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions, Permissions};
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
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

/// The contents of `/etc/ely/models.json`.
#[derive(Deserialize)]
pub struct Models {
    pub chat: Declared,
    pub embedding: Embedding,
}

/// Installs and records both models, then sizes the vector tables for the embedding model.
pub fn setup(root: &Path, models: &Models, now: i64) -> Result<(), String> {
    let generation: i64 = store::EVOLUTION
        .open(&store::EVOLUTION.path(root, now)?)?
        .query_row(
            "SELECT id FROM generations WHERE state = 'current'",
            [],
            |row| row.get(0),
        )
        .map_err(|e| format!("reading the current generation: {e}"))?;
    let mut records = store::MODELS.open(&store::MODELS.path(root, now)?)?;
    for (role, model) in [
        ("chat", &models.chat),
        ("embedding", &models.embedding.model),
    ] {
        let (file, bytes) = install(&root.join("models"), model)?;
        record(&mut records, role, model, &file, bytes, generation, now)?;
    }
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

/// Copies `model.file` to `<dir>/<sha256>.<extension>` unless it is there; fails when the source's or the installed file's digest is not the declared one.
pub fn install(dir: &Path, model: &Declared) -> Result<(String, u64), String> {
    let source = model.file.display();
    let extension = model
        .file
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| matches!(*e, "gguf" | "safetensors"))
        .ok_or_else(|| format!("{source}: not a .gguf or .safetensors file"))?;
    let name = format!("{}.{extension}", model.sha256);
    let target = dir.join(&name);
    if target.try_exists().map_err(io(&target))? {
        let mut hasher = Sha256::new();
        let bytes = std::io::copy(&mut File::open(&target).map_err(io(&target))?, &mut hasher)
            .map_err(io(&target))?;
        let digest = format!("{:x}", hasher.finalize());
        if digest != model.sha256 {
            return Err(format!(
                "{}: sha256 is {digest}, but {} declares {}",
                target.display(),
                model.name,
                model.sha256
            ));
        }
        return Ok((name, bytes));
    }
    let partial = dir.join(format!(".{name}.partial"));
    let mut input = File::open(&model.file).map_err(io(&model.file))?;
    let mut output = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .open(&partial)
        .map_err(io(&partial))?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; 1 << 20];
    let mut bytes = 0;
    loop {
        let n = input.read(&mut buffer).map_err(io(&model.file))?;
        if n == 0 {
            break;
        }
        hasher.update(&buffer[..n]);
        output.write_all(&buffer[..n]).map_err(io(&partial))?;
        bytes += n as u64;
    }
    let digest = format!("{:x}", hasher.finalize());
    if digest != model.sha256 {
        fs::remove_file(&partial).map_err(io(&partial))?;
        return Err(format!(
            "{source}: sha256 is {digest}, but {} declares {}",
            model.name, model.sha256
        ));
    }
    output
        .set_permissions(Permissions::from_mode(0o640))
        .and_then(|()| output.sync_all())
        .map_err(io(&partial))?;
    fs::rename(&partial, &target).map_err(io(&target))?;
    info!(
        "elyd: installed {} ({bytes} bytes) as {}",
        model.name,
        target.display()
    );
    Ok((name, bytes))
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
