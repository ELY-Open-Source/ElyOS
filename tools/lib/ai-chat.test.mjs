// How the ai-panel reads curl's output (shell/modules/ai-panel/chat.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { newStream, readStream } from "../../shell/modules/ai-panel/chat.mjs";

const chunk = (content, reason = null) => JSON.stringify({ choices: [{ index: 0, delta: { content }, finish_reason: reason }] });
const ok = (eol) => `HTTP/1.1 200 OK${eol}Content-Type: text/event-stream${eol}${eol}`;

// Feeds received in pieces cut at each given offset, as curl's reads would arrive, and returns everything read, in order.
function read(received, cuts = []) {
  const stream = newStream();
  const found = [];
  for (const end of [...cuts, received.length]) found.push(...readStream(stream, received.slice(0, end)));
  return found;
}

const every = (text) => Array.from({ length: text.length }, (_, i) => i + 1);

test("two events read the same with CRLF, LF and CR line ends, whole or cut anywhere", () => {
  for (const eol of ["\r\n", "\n", "\r"]) {
    const received = `${ok(eol)}data: ${chunk("第一段")}${eol}${eol}data: ${chunk("第二段")}${eol}${eol}`;
    const expected = [{ status: 200 }, { content: "第一段", finished: false }, { content: "第二段", finished: false }];
    assert.deepEqual(read(received), expected, JSON.stringify(eol));
    assert.deepEqual(read(received, every(received)), expected, `${JSON.stringify(eol)}, one character at a time`);
  }
});

test("an event is read as soon as its blank line arrives, while the stream stays open", () => {
  for (const eol of ["\r\n", "\n"]) {
    const stream = newStream();
    assert.deepEqual(readStream(stream, `${ok(eol)}data: ${chunk("第一段")}${eol}${eol}`), [{ status: 200 }, { content: "第一段", finished: false }]);
  }
});

test("a CRLF cut between its CR and LF is one line end", () => {
  const received = `${ok("\r\n")}data: ${chunk("a")}\r\n\r\ndata: ${chunk("b")}\r\n\r\n`;
  const cuts = [...received.matchAll(/\r/g)].map((match) => match.index + 1);
  assert.deepEqual(read(received, cuts), [{ status: 200 }, { content: "a", finished: false }, { content: "b", finished: false }]);
});

test("the data lines of one event join with a line feed before decoding", () => {
  const lines = JSON.stringify(JSON.parse(chunk("第一段")), null, 1).split("\n");
  const received = `${ok("\n")}${lines.map((line) => `data: ${line}\n`).join("")}\n`;
  assert.deepEqual(read(received), [{ status: 200 }, { content: "第一段", finished: false }]);
});

test("an event the stream ends inside is never read, [DONE] included", () => {
  for (const tail of ["data: [DONE]", "data: [DONE]\n", "data: [DO", `data: ${chunk("x")}\n`]) {
    assert.deepEqual(read(`${ok("\n")}${tail}`), [{ status: 200 }], JSON.stringify(tail));
  }
});

test("[DONE] and a finish_reason end the reply", () => {
  assert.deepEqual(read(`${ok("\n")}data: ${chunk("", "stop")}\n\ndata: [DONE]\n\n`), [{ status: 200 }, { content: "", finished: true }, { done: true }]);
});

test("data that is not a chat completion chunk is malformed, never an exception", () => {
  for (const data of ["null", "1", '"text"', "[]", "{}", '{"choices":null}', '{"choices":[null]}', '{"choices":[{"delta":"x"}]}', '{"choices":[{"delta":{"content":1}}]}', '{"choices":[{"delta":{},"finish_reason":1}]}', "not json"]) {
    assert.deepEqual(read(`${ok("\n")}data: ${data}\n\n`), [{ status: 200 }, { malformed: true }], data);
  }
});

test("an error object is an error event; an empty choices list is no content", () => {
  assert.deepEqual(read(`${ok("\n")}data: {"error":{"message":"x"}}\n\ndata: {"choices":[]}\n\n`), [{ status: 200 }, { error: true }, { content: "", finished: false }]);
});

test("the status is the final response's, after 1xx blocks; nothing of a non-2xx body is read", () => {
  const received = `HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 401 Unauthorized\r\nContent-Type: text/event-stream\r\n\r\ndata: {"error":{}}\n\ndata: [DONE]\n\n`;
  assert.deepEqual(read(received), [{ status: 401 }]);
  assert.deepEqual(read(`HTTP/2 500\r\n\r\ndata: [DONE]\n\n`), [{ status: 500 }]);
});

test("nothing is read before the headers end", () => {
  assert.deepEqual(read(`HTTP/1.1 200 OK\r\ndata: [DONE]\r\n`), []);
});

test("comments and other fields are ignored", () => {
  assert.deepEqual(read(`${ok("\n")}: keep-alive\n\nevent: message\nid: 1\nretry: 10\ndata: ${chunk("x")}\n\n`), [{ status: 200 }, { content: "x", finished: false }]);
});
