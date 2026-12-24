use super::*;
use proptest::collection::vec;
use proptest::prelude::*;
use std::os::unix::fs::MetadataExt;
use tempfile::TempDir;

fn declared(dir: &Path, content: &[u8], extension: &str) -> Declared {
    let sha256 = format!("{:x}", Sha256::digest(content));
    let file = dir.join(format!("{sha256}.{extension}"));
    fs::write(&file, content).unwrap();
    Declared {
        name: "probe".into(),
        license: "Apache-2.0".into(),
        file,
        sha256,
    }
}

fn names(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    names
}

fn ely() -> TempDir {
    store::register_vec().unwrap();
    let root = tempfile::tempdir().unwrap();
    for dir in store::DIRS {
        fs::create_dir(root.path().join(dir)).unwrap();
    }
    store::open_all(root.path(), 0).unwrap();
    root
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    #[test]
    fn an_installed_model_is_named_by_the_digest_of_its_content(content in vec(any::<u8>(), 0..2_200_000)) {
        let source = tempfile::tempdir().unwrap();
        let models = tempfile::tempdir().unwrap();
        let model = declared(source.path(), &content, "gguf");
        let (name, bytes) = install(models.path(), &model, false).unwrap();
        let installed = fs::read(models.path().join(&name)).unwrap();
        prop_assert_eq!(&name, &format!("{:x}.gguf", Sha256::digest(&installed)));
        prop_assert_eq!(&installed, &content);
        prop_assert_eq!(bytes, content.len() as u64);
        prop_assert_eq!(fs::metadata(models.path().join(&name)).unwrap().mode() & 0o777, 0o640);
        prop_assert_eq!(install(models.path(), &model, false).unwrap(), (name.clone(), bytes));
        prop_assert_eq!(names(models.path()), vec![name]);
    }

    #[test]
    fn an_installed_model_whose_content_changed_is_refused(content in vec(any::<u8>(), 1..10_000), at in any::<prop::sample::Index>()) {
        let source = tempfile::tempdir().unwrap();
        let models = tempfile::tempdir().unwrap();
        let model = declared(source.path(), &content, "gguf");
        let (name, _) = install(models.path(), &model, false).unwrap();
        let mut changed = content.clone();
        let at = at.index(changed.len());
        changed[at] ^= 1;
        fs::write(models.path().join(&name), &changed).unwrap();
        let error = install(models.path(), &model, false).unwrap_err();
        prop_assert!(error.contains(&name) && error.contains(&model.sha256), "{}", error);
        prop_assert_eq!(fs::read(models.path().join(&name)).unwrap(), changed);
    }

    #[test]
    fn a_model_whose_digest_is_not_the_declared_one_leaves_nothing(content in vec(any::<u8>(), 0..10_000), flip in any::<usize>()) {
        let source = tempfile::tempdir().unwrap();
        let models = tempfile::tempdir().unwrap();
        let mut model = declared(source.path(), &content, "safetensors");
        let mut digest = model.sha256.into_bytes();
        let at = flip % digest.len();
        digest[at] = if digest[at] == b'0' { b'1' } else { b'0' };
        model.sha256 = String::from_utf8(digest).unwrap();
        let error = install(models.path(), &model, false).unwrap_err();
        prop_assert!(error.contains(&model.sha256), "{}", error);
        prop_assert!(names(models.path()).is_empty());
    }
}

/// What a path holds, without following a link.
#[derive(Clone, Debug, PartialEq)]
enum Entry {
    Absent,
    File(Vec<u8>),
    Link(PathBuf),
}

fn entry(path: &Path) -> Entry {
    match fs::symlink_metadata(path) {
        Err(e) => {
            assert_eq!(e.kind(), std::io::ErrorKind::NotFound);
            Entry::Absent
        }
        Ok(meta) if meta.is_symlink() => Entry::Link(fs::read_link(path).unwrap()),
        Ok(_) => Entry::File(fs::read(path).unwrap()),
    }
}

fn put(path: &Path, entry: &Entry) {
    match entry {
        Entry::Absent => {}
        Entry::File(content) => fs::write(path, content).unwrap(),
        Entry::Link(to) => symlink(to, path).unwrap(),
    }
}

/// Installs over one entry and one leftover of an interrupted install, from a source that is the declared one or not.
fn install_over(before: usize, leftover: usize, link: bool, good: bool) {
    let source = tempfile::tempdir().unwrap();
    let models = tempfile::tempdir().unwrap();
    let model = declared(source.path(), b"model", "gguf");
    let [twin, other, gone] =
        ["twin.gguf", "other.gguf", "gone.gguf"].map(|n| source.path().join(n));
    fs::write(&twin, b"model").unwrap();
    fs::write(&other, b"other").unwrap();
    if !good {
        fs::write(&model.file, b"wrong").unwrap();
    }
    let sources = || [&model.file, &twin, &other, &gone].map(|path| entry(path));
    let untouched = sources();
    let before = [
        Entry::Absent,
        Entry::File(b"model".into()),
        Entry::File(b"broken".into()),
        Entry::Link(model.file.clone()),
        Entry::Link(twin.clone()),
        Entry::Link(other.clone()),
        Entry::Link(gone.clone()),
    ][before]
        .clone();
    let leftover = [
        Entry::Absent,
        Entry::File(b"mod".into()),
        Entry::Link(model.file.clone()),
        Entry::Link(gone.clone()),
    ][leftover]
        .clone();
    let name = format!("{}.gguf", model.sha256);
    let target = models.path().join(&name);
    put(&target, &before);
    put(&models.path().join(format!(".{name}.partial")), &leftover);

    let case = format!("{before:?}, {leftover:?}, link {link}, good source {good}");
    let result = install(models.path(), &model, link);
    let after = entry(&target);
    let succeeds = match &before {
        Entry::File(content) if !link => content == b"model",
        _ => good,
    };
    if succeeds {
        assert_eq!(result, Ok((name, 5)), "{case}");
        let form = if link {
            Entry::Link(model.file.clone())
        } else {
            Entry::File(b"model".into())
        };
        assert_eq!(after, form, "{case}");
    } else {
        assert!(result.unwrap_err().contains(&model.sha256), "{case}");
        assert_eq!(after, before, "{case}");
    }
    let left = usize::from(after != Entry::Absent);
    assert_eq!(names(models.path()).len(), left, "{case}");
    assert_eq!(sources(), untouched, "{case}");
}

#[test]
fn an_install_leaves_the_declared_form_or_what_was_there() {
    for before in 0..7 {
        for leftover in 0..4 {
            for (link, good) in [(true, true), (true, false), (false, true), (false, false)] {
                install_over(before, leftover, link, good);
            }
        }
    }
}

#[test]
fn a_dangling_link_gives_way_to_the_declared_file() {
    install_over(6, 0, true, true);
}

#[test]
fn a_link_to_the_same_content_elsewhere_gives_way_to_the_declared_file() {
    install_over(4, 0, true, true);
}

#[test]
fn a_file_that_is_not_the_declared_one_is_not_linked() {
    install_over(0, 0, true, false);
}

#[test]
fn a_leftover_link_does_not_let_a_copy_write_to_its_target() {
    install_over(0, 2, false, true);
}

#[test]
fn a_directory_in_a_models_place_is_an_error() {
    let source = tempfile::tempdir().unwrap();
    let models = tempfile::tempdir().unwrap();
    let model = declared(source.path(), b"model", "gguf");
    let target = models.path().join(format!("{}.gguf", model.sha256));
    fs::create_dir(&target).unwrap();
    for link in [true, false] {
        let error = install(models.path(), &model, link).unwrap_err();
        assert!(error.ends_with("neither a file nor a link"), "{error}");
        assert!(fs::symlink_metadata(&target).unwrap().is_dir());
    }
}

#[test]
fn only_gguf_and_safetensors_files_install() {
    let source = tempfile::tempdir().unwrap();
    let models = tempfile::tempdir().unwrap();
    let error = install(models.path(), &declared(source.path(), b"x", "bin"), false).unwrap_err();
    assert!(
        error.ends_with("not a .gguf or .safetensors file"),
        "{error}"
    );
    assert!(names(models.path()).is_empty());
}

#[test]
fn the_declared_model_becomes_active_and_earlier_ones_stay_recorded() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let mut conn = store::MODELS
        .open(&store::MODELS.path(root.path(), 0).unwrap())
        .unwrap();
    let first = declared(source.path(), b"first", "gguf");
    let second = declared(source.path(), b"second", "gguf");
    for (model, now) in [(&first, 1), (&first, 2), (&second, 3)] {
        record(&mut conn, "chat", model, "f.gguf", 5, 1, now).unwrap();
    }
    let active: String = conn
        .query_row("SELECT sha256 FROM active WHERE role = 'chat'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(active, second.sha256);
    let added: Vec<(String, i64)> = conn
        .prepare("SELECT sha256, added_at FROM models ORDER BY added_at")
        .unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(added, vec![(first.sha256, 1), (second.sha256, 3)]);
}

#[test]
fn the_vector_tables_take_the_embedding_models_dimensions() {
    let root = ely();
    for (vec_store, table, sql) in VEC {
        let mut conn = vec_store
            .open(&vec_store.path(root.path(), 0).unwrap())
            .unwrap();
        let insert = |conn: &Connection, dim: usize| {
            let vector = format!("[{}]", vec!["0.5"; dim].join(","));
            conn.execute(
                &format!("INSERT INTO {table} (embedding) VALUES (?1)"),
                [vector],
            )
        };
        let count = |conn: &Connection| -> i64 {
            conn.query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get(0))
                .unwrap()
        };
        assert!(size_vectors(&mut conn, table, sql, "a", 4).unwrap());
        insert(&conn, 4).unwrap();
        assert!(insert(&conn, 5).is_err());
        assert!(!size_vectors(&mut conn, table, sql, "a", 4).unwrap());
        assert_eq!(count(&conn), 1);
        assert!(size_vectors(&mut conn, table, sql, "b", 4).unwrap());
        assert_eq!(count(&conn), 0);
        assert!(size_vectors(&mut conn, table, sql, "b", 6).unwrap());
        insert(&conn, 6).unwrap();
        let meta: Vec<String> = conn
            .prepare("SELECT value FROM meta WHERE key IN ('embedding_model', 'embedding_dim') ORDER BY key")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(meta, ["6", "b"]);
    }
}

#[test]
fn setup_installs_records_and_sizes_for_the_declared_models() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let models = Models {
        chat: Chat {
            model: declared(source.path(), b"chat", "gguf"),
            base: None,
        },
        embedding: Embedding {
            model: declared(source.path(), b"embedding", "gguf"),
            dim: 3,
        },
        finetune: Finetune { min_cases: 1 },
        link: false,
    };
    setup(root.path(), &models, 7).unwrap();
    let conn = store::MODELS
        .open(&store::MODELS.path(root.path(), 0).unwrap())
        .unwrap();
    let active: Vec<(String, String, String, i64)> = conn
        .prepare("SELECT active.role, sha256, file, generation FROM active JOIN models USING (sha256) ORDER BY active.role")
        .unwrap()
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    let chat = &models.chat.model.sha256;
    let embedding = &models.embedding.model.sha256;
    assert_eq!(
        active,
        vec![
            ("chat".into(), chat.clone(), format!("{chat}.gguf"), 1),
            (
                "embedding".into(),
                embedding.clone(),
                format!("{embedding}.gguf"),
                1
            ),
        ]
    );
    for (vec_store, _, _) in VEC {
        let dim: String = vec_store
            .open(&vec_store.path(root.path(), 0).unwrap())
            .unwrap()
            .query_row(
                "SELECT value FROM meta WHERE key = 'embedding_dim'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(dim, "3");
    }
}

#[test]
fn setup_gives_the_models_the_declared_form_after_a_wipe_and_when_it_changes() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let mut models = Models {
        chat: Chat {
            model: declared(source.path(), b"chat", "gguf"),
            base: None,
        },
        embedding: Embedding {
            model: declared(source.path(), b"embedding", "gguf"),
            dim: 3,
        },
        finetune: Finetune { min_cases: 1 },
        link: true,
    };
    let chat = root
        .path()
        .join("models")
        .join(format!("{}.gguf", models.chat.model.sha256));
    symlink(source.path().join("gone"), &chat).unwrap();
    for (now, link) in [(1, true), (2, false), (3, true)] {
        models.link = link;
        for wiped in [false, true] {
            if wiped {
                store::wipe(root.path()).unwrap();
                store::open_all(root.path(), now).unwrap();
            }
            setup(root.path(), &models, now).unwrap();
            let form = if link {
                Entry::Link(models.chat.model.file.clone())
            } else {
                Entry::File(b"chat".into())
            };
            assert_eq!(entry(&chat), form, "link {link}, wiped {wiped}");
        }
    }
    assert_eq!(fs::read(&models.chat.model.file).unwrap(), b"chat");
}

#[test]
fn the_presets_hold_both_models_and_the_chat_models_adapters_and_a_turn_names_the_active_one() {
    let root = ely();
    let source = tempfile::tempdir().unwrap();
    let models = Models {
        chat: Chat {
            model: declared(source.path(), b"chat", "gguf"),
            base: None,
        },
        embedding: Embedding {
            model: declared(source.path(), b"embedding", "gguf"),
            dim: 3,
        },
        finetune: Finetune { min_cases: 1 },
        link: false,
    };
    setup(root.path(), &models, 7).unwrap();
    let (chat, embedding) = (&models.chat.model.sha256, &models.embedding.model.sha256);
    let dir = root.path().join("models");
    let path = |sha256: &str| dir.join(format!("{sha256}.gguf")).display().to_string();
    let cpus = std::thread::available_parallelism().unwrap().get();
    let both = format!(
        "version = 1\n\n[*]\nthreads = {}\n\n[{chat}]\nmodel = {}\n\n[{embedding}]\nmodel = {}\nembeddings = true\n",
        cpus - cpus / 2,
        path(chat),
        path(embedding)
    );
    let preset_path = root.path().join(PRESET);
    assert_eq!(fs::read_to_string(&preset_path).unwrap(), both);
    assert_eq!(fs::metadata(&preset_path).unwrap().mode() & 0o777, 0o640);
    let conn = store::MODELS
        .open(&store::MODELS.path(root.path(), 0).unwrap())
        .unwrap();
    for (sha256, base) in [("a1", chat.as_str()), ("a2", chat), ("b1", embedding)] {
        conn.execute(
            "INSERT INTO models VALUES (?1, ?1 || '.gguf', 'lora', 'l', ?2, 1, 'MIT', 0, 1)",
            [sha256, base],
        )
        .unwrap();
    }
    preset(root.path(), &models, &conn).unwrap();
    let section = |adapter: &str| {
        format!(
            "\n[{chat}-{adapter}]\nmodel = {}\nlora = {}\n",
            path(chat),
            dir.join(format!("{adapter}.gguf")).display()
        )
    };
    assert_eq!(
        fs::read_to_string(&preset_path).unwrap(),
        both + &section("a1") + &section("a2")
    );
    assert_eq!(serving(root.path(), chat).unwrap(), *chat);
    assert!(adapts(&conn, "a1", chat).unwrap() && !adapts(&conn, "b1", chat).unwrap());
    let state = |active: bool| Some(format!("{{\"active\":{active}}}"));
    assert_eq!(
        activate(&conn, "a1", true).unwrap(),
        vec![("model:a1".to_owned(), state(false), state(true))]
    );
    assert_eq!(serving(root.path(), chat).unwrap(), format!("{chat}-a1"));
    assert_eq!(
        activate(&conn, "a2", true).unwrap(),
        vec![
            ("model:a1".to_owned(), state(true), state(false)),
            ("model:a2".to_owned(), state(false), state(true))
        ]
    );
    assert_eq!(
        activate(&conn, "a1", false).unwrap(),
        vec![("model:a1".to_owned(), state(false), state(false))]
    );
    assert_eq!(serving(root.path(), chat).unwrap(), format!("{chat}-a2"));
    activate(&conn, "a2", false).unwrap();
    assert_eq!(serving(root.path(), chat).unwrap(), *chat);
    activate(&conn, "b1", true).unwrap();
    assert_eq!(serving(root.path(), chat).unwrap(), *chat);
}
