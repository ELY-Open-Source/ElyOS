use super::*;
use proptest::prelude::*;

fn providers() -> HashMap<String, Provider> {
    let provider = |kind| Provider {
        kind,
        endpoint: "http://127.0.0.1:1/v1".to_owned(),
        model: "m".to_owned(),
    };
    HashMap::from([
        ("near".to_owned(), provider(Kind::Local)),
        ("far".to_owned(), provider(Kind::Cloud)),
    ])
}

proptest! {
    #[test]
    fn a_turn_goes_to_the_cloud_only_to_a_cloud_provider_with_a_credential_while_local_only_is_off_and_it_recalls_no_memory(
        provider in prop::option::of(prop::sample::select(vec!["near", "far", "missing"])),
        credential: bool,
        local_only: bool,
        sensitive: bool,
    ) {
        let providers = providers();
        let routed = route(&providers, provider, credential, local_only, sensitive);
        if let Ok(Route::Provider(_, found)) = &routed
            && found.kind == Kind::Cloud
        {
            prop_assert!(credential && !local_only && !sensitive, "{provider:?} {credential} {local_only} {sensitive}");
        }
        let expected = match (provider, credential, local_only || sensitive) {
            (None, false, _) => Ok(Route::Inference),
            (None, true, _) => Err(Refusal::CredentialForLocal("the inference service".to_owned())),
            (Some("missing"), _, _) => Err(Refusal::NoProvider("missing".to_owned())),
            (Some("near"), false, _) => Ok(Route::Provider("near", &providers["near"])),
            (Some("near"), true, _) => Err(Refusal::CredentialForLocal("near".to_owned())),
            (Some(name), _, true) if sensitive => Err(Refusal::Sensitive(name.to_owned())),
            (Some(name), _, true) => Err(Refusal::LocalOnly(name.to_owned())),
            (Some(name), false, false) => Err(Refusal::NoCredential(name.to_owned())),
            (Some(name), true, false) => Ok(Route::Provider(name, &providers[name])),
        };
        prop_assert_eq!(routed, expected);
    }

    #[test]
    fn a_credential_that_cannot_go_in_a_header_is_invalid(credential in "\\PC*") {
        let options = HashMap::from([("credential".to_owned(), OwnedValue::try_from(zbus::zvariant::Value::from(credential.as_str())).unwrap())]);
        let valid = !credential.is_empty() && credential.bytes().all(|b| b == b'\t' || (0x20..0x7f).contains(&b));
        prop_assert_eq!(self::options(options).is_ok(), valid, "{:?}", credential);
    }
}

#[test]
fn start_takes_two_strings_and_two_booleans_only() {
    let value = |v: zbus::zvariant::Value<'_>| OwnedValue::try_from(v).unwrap();
    let only = |key: &str, v| HashMap::from([(key.to_owned(), value(v))]);
    assert!(matches!(
        options(only("model", "x".into())),
        Err(Error::Invalid(_))
    ));
    assert!(matches!(
        options(only("provider", 1u32.into())),
        Err(Error::Invalid(_))
    ));
    for flag in ["retry", "memory"] {
        assert!(matches!(
            options(only(flag, "yes".into())),
            Err(Error::Invalid(_))
        ));
    }
    let none = || Options {
        provider: None,
        credential: None,
        retry: false,
        memory: false,
    };
    assert_eq!(
        options(only("provider", "far".into())).ok(),
        Some(Options {
            provider: Some("far".to_owned()),
            ..none()
        })
    );
    assert_eq!(
        options(only("retry", true.into())).ok(),
        Some(Options {
            retry: true,
            ..none()
        })
    );
    assert_eq!(
        options(only("memory", true.into())).ok(),
        Some(Options {
            memory: true,
            ..none()
        })
    );
    assert_eq!(options(HashMap::new()).ok(), Some(none()));
}

/// A session of `turns` as the journal holds it: each turn a `user` entry and, when answered, an `assistant` one; a retried turn is followed by the `retried` signal naming its `user` entry.
fn session(turns: &[(bool, bool)]) -> (Vec<store::SessionEntry>, Vec<(String, String)>) {
    let mut entries = Vec::new();
    let mut kept = Vec::new();
    let mut push = |kind: &str, body: String| {
        let reference = format!("2026-12-16/{}", entries.len() + 1);
        entries.push(store::SessionEntry {
            reference: reference.clone(),
            kind: kind.to_owned(),
            route: None,
            body,
        });
        reference
    };
    for (i, &(answered, retried)) in turns.iter().enumerate() {
        let user = push("user", format!("q{i}"));
        if answered {
            push("assistant", format!("a{i}"));
        }
        if retried {
            push(
                "signal",
                serde_json::json!({"entry": user, "signal": "retried"}).to_string(),
            );
        } else {
            kept.push(("user".to_owned(), format!("q{i}")));
            if answered {
                kept.push(("assistant".to_owned(), format!("a{i}")));
            }
        }
    }
    (entries, kept)
}

proptest! {
    #[test]
    fn a_retried_turn_is_no_part_of_the_history(turns in prop::collection::vec(any::<(bool, bool)>(), 0..8)) {
        let (entries, kept) = session(&turns);
        prop_assert_eq!(history(&entries), Ok(kept));
    }
}

proptest! {
    #[test]
    fn a_session_holds_one_turn_at_a_time(steps in prop::collection::vec((any::<bool>(), 0..4usize), 0..24)) {
        let keys = [("a", "s"), ("a", "t"), ("b", "s"), ("b", "t")];
        let sessions: Sessions = Arc::new(Mutex::new(HashSet::new()));
        let mut held: Vec<Option<Occupied>> = (0..keys.len()).map(|_| None).collect();
        for (take, at) in steps {
            let key = (keys[at].0.to_owned(), keys[at].1.to_owned());
            if take {
                let taken = Occupied::take(&sessions, key);
                prop_assert_eq!(taken.is_some(), held[at].is_none());
                if let Some(taken) = taken {
                    held[at] = Some(taken);
                }
            } else {
                held[at] = None;
            }
            prop_assert_eq!(sessions.lock().unwrap().len(), held.iter().flatten().count());
        }
    }
}

#[test]
fn a_signal_other_than_retried_changes_no_history_and_one_that_is_not_json_is_an_error() {
    let (mut entries, kept) = session(&[(true, false)]);
    entries.push(store::SessionEntry {
        reference: "2026-12-16/9".to_owned(),
        kind: "signal".to_owned(),
        route: None,
        body: r#"{"entry":"2026-12-16/1","signal":"adopted"}"#.to_owned(),
    });
    assert_eq!(history(&entries), Ok(kept));
    entries.push(store::SessionEntry {
        reference: "2026-12-16/10".to_owned(),
        kind: "signal".to_owned(),
        route: None,
        body: "retried".to_owned(),
    });
    assert!(history(&entries).is_err());
}

#[test]
fn a_session_that_recalled_memories_once_stays_recalled() {
    let entry = |kind: &str, route: Option<&str>| store::SessionEntry {
        reference: String::new(),
        kind: kind.to_owned(),
        route: route.map(str::to_owned),
        body: String::new(),
    };
    let mut entries = vec![entry("user", None), entry("assistant", Some("local"))];
    assert!(!recalled(&entries));
    entries.push(entry("user", Some("local")));
    entries.push(entry("user", None));
    assert!(recalled(&entries));
}

#[test]
fn a_reply_that_panics_ends_its_turn_as_failed() {
    let turns = Mutex::new(HashMap::from([("r".to_owned(), ())]));
    let gate = RwLock::new(());
    let (_stop, stopped) = oneshot::channel();
    let ended = futures::executor::block_on(finish(&turns, &gate, "r", stopped, async {
        panic!("a provider's bytes")
    }));
    assert_eq!(ended.map(|(ended, _)| ended), Some(Err(Ended::Failed)));
    assert!(turns.lock().unwrap().is_empty());
}

#[test]
fn a_turn_a_canceller_took_or_stopped_sends_nothing() {
    let gate = RwLock::new(());
    let taken: Mutex<HashMap<String, ()>> = Mutex::new(HashMap::new());
    let (_stop, stopped) = oneshot::channel();
    let ended = futures::executor::block_on(finish(&taken, &gate, "r", stopped, async {
        Ok("Hi".to_owned())
    }));
    assert!(ended.is_none());
    let turns = Mutex::new(HashMap::from([("r".to_owned(), ())]));
    let (stop, stopped) = oneshot::channel();
    stop.send(()).unwrap();
    let ended = futures::executor::block_on(finish(
        &turns,
        &gate,
        "r",
        stopped,
        std::future::pending::<Result<String, Ended>>(),
    ));
    assert!(ended.is_none());
    assert_eq!(turns.lock().unwrap().len(), 1);
}

#[test]
fn a_finished_reply_leaves_its_turn_to_a_wipe_holding_the_gate() {
    let turns = Mutex::new(HashMap::from([("r".to_owned(), ())]));
    let gate = RwLock::new(());
    let wipe = gate.try_write().unwrap();
    let (stop, stopped) = oneshot::channel();
    let mut ended = Box::pin(finish(&turns, &gate, "r", stopped, async {
        Ok("Hi".to_owned())
    }));
    assert!((&mut ended).now_or_never().is_none());
    assert_eq!(turns.lock().unwrap().len(), 1);
    stop.send(()).unwrap();
    assert!(futures::executor::block_on(ended).is_none());
    drop(wipe);
}
