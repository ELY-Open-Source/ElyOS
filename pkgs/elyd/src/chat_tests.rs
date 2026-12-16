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
    fn a_turn_goes_to_the_cloud_only_to_a_cloud_provider_with_a_credential_while_local_only_is_off(
        provider in prop::option::of(prop::sample::select(vec!["near", "far", "missing"])),
        credential: bool,
        local_only: bool,
    ) {
        let providers = providers();
        let routed = route(&providers, provider, credential, local_only);
        if let Ok(Route::Provider(_, found)) = &routed
            && found.kind == Kind::Cloud
        {
            prop_assert!(credential && !local_only, "{provider:?} {credential} {local_only}");
        }
        let expected = match (provider, credential, local_only) {
            (None, false, _) => Ok(Route::Inference),
            (None, true, _) => Err(Refusal::CredentialForLocal("the inference service".to_owned())),
            (Some("missing"), _, _) => Err(Refusal::NoProvider("missing".to_owned())),
            (Some("near"), false, _) => Ok(Route::Provider("near", &providers["near"])),
            (Some("near"), true, _) => Err(Refusal::CredentialForLocal("near".to_owned())),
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
fn start_takes_no_other_option_and_only_strings() {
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
    assert_eq!(
        options(only("provider", "far".into())).ok(),
        Some((Some("far".to_owned()), None))
    );
    assert_eq!(options(HashMap::new()).ok(), Some((None, None)));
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
        body in prop::collection::vec(any::<u8>(), 0..64),
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
        let mut bytes = if bom { b"\xEF\xBB\xBF".to_vec() } else { Vec::new() };
        bytes.extend(&body);
        let prepared = prepare("r".to_owned(), futures::stream::iter(chunked(&bytes, &cuts)));
        let out: Vec<Result<Bytes, Ended>> = futures::executor::block_on(prepared.collect());
        let joined: Vec<u8> = out.into_iter().flat_map(|chunk| chunk.unwrap().to_vec()).collect();
        let expected = if bom { body } else { bytes.strip_prefix(b"\xEF\xBB\xBF").map(<[u8]>::to_vec).unwrap_or(bytes) };
        prop_assert_eq!(joined, expected);
    }

    #[test]
    fn any_bytes_cut_anyhow_end_a_reply_without_a_panic(
        bytes in prop::collection::vec(any::<u8>(), 0..256),
        cuts in prop::collection::vec(any::<usize>(), 0..8),
    ) {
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
fn a_reply_past_the_limit_ends_as_stream() {
    let comment = format!(": {}\n", "x".repeat(REPLY_LIMIT));
    assert_eq!(whole(comment.as_bytes(), &[]), Err(Ended::Stream));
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
fn a_reply_that_panics_ends_its_turn_as_failed() {
    let turns = Mutex::new(HashMap::from([("r".to_owned(), ())]));
    let (_stop, stopped) = oneshot::channel();
    let ended = futures::executor::block_on(finish(&turns, "r", stopped, async {
        panic!("a provider's bytes")
    }));
    assert_eq!(ended, Some(Err(Ended::Failed)));
    assert!(turns.lock().unwrap().is_empty());
}

#[test]
fn a_turn_a_canceller_took_or_stopped_sends_nothing() {
    let taken: Mutex<HashMap<String, ()>> = Mutex::new(HashMap::new());
    let (_stop, stopped) = oneshot::channel();
    let ended =
        futures::executor::block_on(finish(&taken, "r", stopped, async { Ok("Hi".to_owned()) }));
    assert_eq!(ended, None);
    let turns = Mutex::new(HashMap::from([("r".to_owned(), ())]));
    let (stop, stopped) = oneshot::channel();
    stop.send(()).unwrap();
    let ended = futures::executor::block_on(finish(
        &turns,
        "r",
        stopped,
        std::future::pending::<Result<String, Ended>>(),
    ));
    assert_eq!(ended, None);
    assert_eq!(turns.lock().unwrap().len(), 1);
}
