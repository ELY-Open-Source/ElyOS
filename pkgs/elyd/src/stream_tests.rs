use super::*;
use futures::FutureExt;
use proptest::prelude::*;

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
