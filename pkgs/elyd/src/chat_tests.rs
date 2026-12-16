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
fn an_event_adds_its_text_and_finishes_on_a_finish_reason_or_done() {
    let chunk = |delta: &str, finish: &str| {
        format!(
            r#"{{"id":"c","object":"chat.completion.chunk","created":0,"model":"m","choices":[{{"index":0,"delta":{delta},"finish_reason":{finish}}}]}}"#
        )
    };
    assert_eq!(
        read_event("r", &chunk(r#"{"content":"Hi"}"#, "null")),
        Ok(("Hi".to_owned(), false))
    );
    assert_eq!(
        read_event("r", &chunk("{}", r#""stop""#)),
        Ok((String::new(), true))
    );
    assert_eq!(read_event("r", "[DONE]"), Ok((String::new(), true)));
    assert_eq!(
        read_event(
            "r",
            r#"{"id":"c","object":"chat.completion.chunk","created":0,"model":"m","choices":[]}"#
        ),
        Ok((String::new(), false))
    );
    for broken in [
        chunk("{}", r#""sk-echoed""#),
        "not json".to_owned(),
        r#"{"error":{"message":"sk-echoed"}}"#.to_owned(),
    ] {
        assert_eq!(read_event("r", &broken), Err(Ended::Stream), "{broken}");
    }
}

#[test]
fn each_end_has_its_error() {
    assert_eq!(
        [
            Ended::Network,
            Ended::Http(401),
            Ended::Stream,
            Ended::Interrupted,
            Ended::Failed
        ]
        .map(|ended| ended.error()),
        ["network", "http 401", "stream", "interrupted", "failed"]
    );
}

fn chunked(bytes: &[u8], cuts: &[usize]) -> Vec<Result<Bytes, String>> {
    let mut points: Vec<usize> = cuts.iter().map(|cut| cut % (bytes.len() + 1)).collect();
    points.extend([0, bytes.len()]);
    points.sort_unstable();
    points
        .windows(2)
        .map(|pair| Ok(Bytes::copy_from_slice(&bytes[pair[0]..pair[1]])))
        .collect()
}

fn whole(bytes: &[u8], cuts: &[usize]) -> Result<String, Ended> {
    let prepared = prepare("r".to_owned(), futures::stream::iter(chunked(bytes, cuts)));
    futures::executor::block_on(read_reply("r", prepared, |_| async { Ok(()) }))
}

proptest! {
    #[test]
    fn prepare_drops_one_leading_byte_order_mark_however_the_bytes_are_cut(
        bom: bool,
        body in ".{0,32}",
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
        let body = body.into_bytes();
        let mut bytes = if bom { b"\xEF\xBB\xBF".to_vec() } else { Vec::new() };
        bytes.extend(&body);
        let prepared = prepare("r".to_owned(), futures::stream::iter(chunked(&bytes, &cuts)));
        let out: Vec<Result<Bytes, Ended>> = futures::executor::block_on(prepared.collect());
        let joined: Vec<u8> = out.into_iter().flat_map(|chunk| chunk.unwrap().to_vec()).collect();
        let rest = if bom { body } else { bytes.strip_prefix(b"\xEF\xBB\xBF").map(<[u8]>::to_vec).unwrap_or(bytes) };
        prop_assert_eq!(joined, [b":\n".as_slice(), &rest].concat());
    }

    #[test]
    fn any_bytes_cut_anyhow_end_a_reply_without_a_panic(
        boms in 0..4usize,
        body in prop::collection::vec(any::<u8>(), 0..256),
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
        let bytes = [b"\xEF\xBB\xBF".repeat(boms), body].concat();
        let _ = whole(&bytes, &cuts);
    }

    #[test]
    fn a_reply_reads_the_same_however_it_is_cut(cuts in prop::collection::vec(any::<usize>(), 0..8)) {
        let event = r#"{"id":"c","object":"chat.completion.chunk","created":0,"model":"m","choices":[{"index":0,"delta":{"content":"Hi"},"finish_reason":"stop"}]}"#;
        let reply = format!("\u{feff}data: {event}\r\n\r\ndata: [DONE]\r\n\r\n");
        prop_assert_eq!(whole(reply.as_bytes(), &cuts), Ok("Hi".to_owned()));
    }
}

#[test]
fn a_connection_that_breaks_during_a_reply_ends_it_as_interrupted() {
    let chunks: Vec<Result<Bytes, String>> = vec![
        Ok(Bytes::from_static(b"data: {\"id\":\"c\",\"object\":\"chat.completion.chunk\",\"created\":0,\"model\":\"m\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hi\"},\"finish_reason\":null}]}\n\n")),
        Err("connection reset".to_owned()),
    ];
    let prepared = prepare("r".to_owned(), futures::stream::iter(chunks));
    let mut pieces = Vec::new();
    let ended = futures::executor::block_on(read_reply("r", prepared, |piece| {
        pieces.push(piece);
        async { Ok(()) }
    }));
    assert_eq!(
        (ended, pieces),
        (Err(Ended::Interrupted), vec!["Hi".to_owned()])
    );
}

fn now(bytes: &[u8], cuts: &[usize]) -> Option<Result<String, Ended>> {
    let held = futures::stream::iter(chunked(bytes, cuts)).chain(futures::stream::pending());
    let prepared = prepare("r".to_owned(), held);
    read_reply("r", prepared, |_| async { Ok(()) }).now_or_never()
}

proptest! {
    #[test]
    fn bytes_that_are_not_utf8_end_a_reply_as_stream_while_the_connection_stays_open(
        before in "[a-z: \n]{0,40}",
        invalid in prop::sample::select(vec![b"\xFF".to_vec(), b"\xC0\x80".to_vec(), b"\xED\xA0\x80".to_vec(), b"\xE4\xB8".to_vec()]),
        after in "[a-z\n]{1,40}",
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
        let bytes = [before.as_bytes(), &invalid, after.as_bytes()].concat();
        prop_assert_eq!(now(&bytes, &cuts), Some(Err(Ended::Stream)));
    }
}

#[test]
fn the_text_before_bytes_that_are_not_utf8_reaches_the_caller() {
    let bytes = [
        FINISH.replace("\"stop\"", "null").as_bytes(),
        b"data: \xFF\n",
    ]
    .concat();
    let held = futures::stream::iter(chunked(&bytes, &[])).chain(futures::stream::pending());
    let mut pieces = Vec::new();
    let ended = read_reply("r", prepare("r".to_owned(), held), |piece| {
        pieces.push(piece);
        async { Ok(()) }
    })
    .now_or_never();
    assert_eq!(
        (ended, pieces),
        (Some(Err(Ended::Stream)), vec!["Hi".to_owned()])
    );
}

#[test]
fn a_second_byte_order_mark_is_no_panic() {
    assert_eq!(
        whole(b"\xEF\xBB\xBF\xEF\xBB\xBF", &[]),
        Err(Ended::Interrupted)
    );
}

const FINISH: &str = r#"data: {"id":"c","object":"chat.completion.chunk","created":0,"model":"m","choices":[{"index":0,"delta":{"content":"Hi"},"finish_reason":"stop"}]}

"#;

fn padded(before: usize, after: &str) -> Vec<u8> {
    [
        format!(":{}\n", "x".repeat(before - 2)),
        FINISH.to_owned(),
        after.to_owned(),
    ]
    .concat()
    .into_bytes()
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(16))]

    #[test]
    fn the_limit_ends_a_reply_the_same_however_it_is_cut(
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
        let within = padded(REPLY_LIMIT - FINISH.len(), "data: [DONE]\n\n");
        prop_assert_eq!(whole(&within, &cuts), Ok("Hi".to_owned()));
        let past = padded(REPLY_LIMIT - FINISH.len() + 1, "");
        prop_assert_eq!(whole(&past, &cuts), Err(Ended::Stream));
    }
}

#[test]
fn only_an_event_stream_media_type_is_an_event_stream() {
    for yes in [
        "text/event-stream",
        "Text/Event-Stream; charset=utf-8",
        " text/event-stream ",
    ] {
        assert!(is_event_stream(Some(yes)), "{yes}");
    }
    for no in ["application/json", "text/event-streams", ""] {
        assert!(!is_event_stream(Some(no)), "{no}");
    }
    assert!(!is_event_stream(None));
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
