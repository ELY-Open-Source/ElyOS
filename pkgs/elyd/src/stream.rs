//! A reply of a provider or the inference service, streamed as server-sent events or whole, read into text (docs/elyd.md section 3).

use async_openai::types::chat::CreateChatCompletionStreamResponse;
use bytes::Bytes;
use eventsource_stream::{EventStreamError, Eventsource};
use futures::{Stream, StreamExt};
use log::warn;
use reqwest::header::CONTENT_TYPE;
use serde::Deserialize;
use std::fmt::Display;
use std::future::Future;

const BOM: &[u8] = b"\xEF\xBB\xBF";
/// The most bytes elyd reads of one reply (docs/elyd.md section 3).
pub const REPLY_LIMIT: usize = 4 * 1024 * 1024;

/// How a request to a provider ended short of a finished reply: the `error` of `Failed` (docs/elyd.md section 3).
#[derive(Debug, PartialEq)]
pub enum Ended {
    Network,
    Http(u16),
    Stream,
    Interrupted,
    Failed,
}

impl Ended {
    pub fn error(&self) -> String {
        match self {
            Ended::Network => "network".to_owned(),
            Ended::Http(status) => format!("http {status}"),
            Ended::Stream => "stream".to_owned(),
            Ended::Interrupted => "interrupted".to_owned(),
            Ended::Failed => "failed".to_owned(),
        }
    }
}

/// What one server-sent event's data adds to a reply: its text, and whether the provider says it finished; `[DONE]` finishes it too. Never logs the data, which can echo the conversation or the credential.
pub fn read_event(request_id: &str, data: &str) -> Result<(String, bool), Ended> {
    if data == "[DONE]" {
        return Ok((String::new(), true));
    }
    let chunk: CreateChatCompletionStreamResponse = serde_json::from_str(data).map_err(|e| {
        warn!(
            "elyd: chat turn {request_id}: an event that is no chat completion chunk ({:?} at line {} column {})",
            e.classify(),
            e.line(),
            e.column()
        );
        Ended::Stream
    })?;
    Ok(match chunk.choices.into_iter().next() {
        None => (String::new(), false),
        Some(choice) => (
            choice.delta.content.unwrap_or_default(),
            choice.finish_reason.is_some(),
        ),
    })
}

/// Whether a `Content-Type` value names an event stream: its media type, without parameters and in any case; a missing header does not.
pub fn is_event_stream(content_type: Option<&str>) -> bool {
    content_type.is_some_and(|value| {
        value
            .split(';')
            .next()
            .is_some_and(|media| media.trim().eq_ignore_ascii_case("text/event-stream"))
    })
}

/// `bytes` without one leading byte order mark and after a comment line, so eventsource-stream 0.2.3 never sees a byte order mark first (it slices inside one and panics); only whole UTF-8 characters pass, `Stream` at the first byte that cannot be one (eventsource-stream would hold it as an unfinished character until the connection closes); only the first `REPLY_LIMIT` bytes pass, then `Stream`; so where the bytes are cut decides nothing; `Interrupted` when the connection breaks.
pub fn prepare<S, E>(request_id: String, bytes: S) -> impl Stream<Item = Result<Bytes, Ended>>
where
    S: Stream<Item = Result<Bytes, E>> + Unpin,
    E: Display,
{
    let state = Prepared {
        bytes,
        head: Some(Vec::new()),
        tail: Vec::new(),
        room: REPLY_LIMIT,
        stop: None,
        ended: false,
        request_id,
    };
    futures::stream::unfold(state, |mut state| async move {
        if state.ended {
            return None;
        }
        loop {
            if let Some(why) = &state.stop {
                warn!("elyd: chat turn {}: {why}", state.request_id);
                state.ended = true;
                return Some((Err(Ended::Stream), state));
            }
            match state.bytes.next().await {
                None => {
                    state.ended = true;
                    if !state.tail.is_empty() {
                        warn!(
                            "elyd: chat turn {}: the reply ends inside a UTF-8 character",
                            state.request_id
                        );
                        return Some((Err(Ended::Stream), state));
                    }
                    let rest = state.head.take()?;
                    return Some((Ok(after_comment(&rest)), state));
                }
                Some(Err(e)) => {
                    warn!("elyd: chat turn {}: {e}", state.request_id);
                    state.ended = true;
                    return Some((Err(Ended::Interrupted), state));
                }
                Some(Ok(mut chunk)) => {
                    if chunk.len() > state.room {
                        chunk.truncate(state.room);
                        state.stop = Some(format!("the reply passed {REPLY_LIMIT} bytes"));
                    }
                    state.room -= chunk.len();
                    let chunk = match state.head.take() {
                        None => chunk,
                        Some(mut start) => {
                            start.extend_from_slice(&chunk);
                            if start.len() < BOM.len()
                                && BOM.starts_with(&start)
                                && state.stop.is_none()
                            {
                                state.head = Some(start);
                                continue;
                            }
                            after_comment(start.strip_prefix(BOM).unwrap_or(&start))
                        }
                    };
                    let chunk = state.whole_characters(&chunk);
                    if !chunk.is_empty() {
                        return Some((Ok(chunk), state));
                    }
                }
            }
        }
    })
}

struct Prepared<S> {
    bytes: S,
    head: Option<Vec<u8>>,
    // The start of a UTF-8 character whose other bytes have not come yet.
    tail: Vec<u8>,
    room: usize,
    stop: Option<String>,
    ended: bool,
    request_id: String,
}

impl<S> Prepared<S> {
    /// The whole UTF-8 characters of the held tail and `chunk`, holding back an unfinished last one; at a byte that cannot be UTF-8, those before it and a stop.
    fn whole_characters(&mut self, chunk: &[u8]) -> Bytes {
        let mut bytes = std::mem::take(&mut self.tail);
        bytes.extend_from_slice(chunk);
        if let Err(e) = std::str::from_utf8(&bytes) {
            let valid = e.valid_up_to();
            if e.error_len().is_some() {
                self.stop
                    .get_or_insert_with(|| "the reply is not UTF-8".to_owned());
            } else {
                self.tail = bytes[valid..].to_vec();
            }
            bytes.truncate(valid);
        }
        Bytes::from(bytes)
    }
}

fn after_comment(rest: &[u8]) -> Bytes {
    Bytes::from([b":\n".as_slice(), rest].concat())
}

/// Reads a reply's event stream, handing each piece of text to `delta`; its whole text once the provider says it finished.
pub async fn read_reply<S, F, Fut>(
    request_id: &str,
    bytes: S,
    mut delta: F,
) -> Result<String, Ended>
where
    S: Stream<Item = Result<Bytes, Ended>>,
    F: FnMut(String) -> Fut,
    Fut: Future<Output = Result<(), Ended>>,
{
    let mut events = std::pin::pin!(bytes.eventsource());
    let mut text = String::new();
    while let Some(event) = events.next().await {
        let event = event.map_err(|e| match e {
            EventStreamError::Transport(ended) => ended,
            EventStreamError::Utf8(_) => {
                warn!("elyd: chat turn {request_id}: the reply is not UTF-8");
                Ended::Stream
            }
            EventStreamError::Parser(_) => {
                warn!("elyd: chat turn {request_id}: the reply is no event stream");
                Ended::Stream
            }
        })?;
        let (piece, finished) = read_event(request_id, &event.data)?;
        if !piece.is_empty() {
            text.push_str(&piece);
            delta(piece).await?;
        }
        if finished {
            return Ok(text);
        }
    }
    Err(Ended::Interrupted)
}

/// The text of a whole (not streamed) chat completion of `body` from the inference service behind `client`. Never logs the text.
pub async fn complete(
    client: &reqwest::Client,
    body: &serde_json::Value,
) -> Result<String, String> {
    #[derive(Deserialize)]
    struct Message {
        content: String,
    }
    #[derive(Deserialize)]
    struct Choice {
        message: Message,
    }
    #[derive(Deserialize)]
    struct Completion {
        choices: Vec<Choice>,
    }
    let response = client
        .post("http://localhost/v1/chat/completions")
        .header(CONTENT_TYPE, "application/json")
        .body(body.to_string())
        .send()
        .await
        .map_err(|e| format!("asking the inference service: {e}"))?;
    let status = response.status();
    if !status.is_success() {
        return Err(format!("the inference service answered with {status}"));
    }
    let bytes = response
        .bytes()
        .await
        .map_err(|e| format!("the inference service's answer: {e}"))?;
    let completion: Completion = serde_json::from_slice(&bytes).map_err(|e| {
        format!(
            "the inference service's answer ({})",
            crate::intents::shape(&e)
        )
    })?;
    completion
        .choices
        .into_iter()
        .next()
        .map(|choice| choice.message.content)
        .ok_or_else(|| "the inference service answered no choice".to_owned())
}

#[cfg(test)]
#[path = "stream_tests.rs"]
mod tests;
