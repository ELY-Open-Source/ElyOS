// How the ai-panel reads curl's output (shell/modules/ai-panel/chat.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { newStream, readStream } from "../../shell/modules/ai-panel/chat.mjs";

const LIMIT = 1 << 20;
const chunk = (content, reason = null) => JSON.stringify({ choices: [{ index: 0, delta: { content }, finish_reason: reason }] });
const ok = (eol) => `HTTP/1.1 200 OK${eol}Content-Type: text/event-stream${eol}${eol}`;

/** Bytes of the parts in order: a string is UTF-8, an array or Uint8Array is raw bytes. */
function bytesOf(...parts) {
  const arrays = parts.map((part) => (typeof part === "string" ? new TextEncoder().encode(part) : Uint8Array.from(part)));
  const out = new Uint8Array(arrays.reduce((sum, array) => sum + array.length, 0));
  let at = 0;
  for (const array of arrays) {
    out.set(array, at);
    at += array.length;
  }
  return out;
}

// Everything curl has written so far, as Quickshell's StdioCollector hands it over on each read.
function feed(stream, received) {
  return readStream(stream, received);
}

// Feeds bytes cut at each byte offset, as curl's reads would arrive, until an overflow or data that is not UTF-8, either of which ends a request.
function readCuts(bytes, cuts = [], receiveLimit = LIMIT, eventLimit = LIMIT) {
  const stream = newStream(receiveLimit, eventLimit);
  const found = [];
  for (const end of [...cuts, bytes.length]) {
    for (const event of feed(stream, bytes.subarray(0, end))) {
      found.push(event);
      if (event.overflow || event.invalid) return found;
    }
  }
  return found;
}

const read = (text, cuts = []) => readCuts(bytesOf(text), cuts);
const everyByte = (bytes) => Array.from({ length: bytes.length - 1 }, (_, i) => i + 1);

// A fixed-seed generator of cut offsets, so a failure reads the same each run.
function randomCuts(length, seed) {
  let state = seed;
  const next = () => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return state;
  };
  return Array.from({ length: 1 + (next() % 12) }, () => next() % length).sort((a, b) => a - b);
}

// The same bytes read whole, one byte at a time and cut at fixed-seed random offsets must read the same; returns the whole read.
function readAnyCut(bytes, receiveLimit, eventLimit, label) {
  const whole = readCuts(bytes, [], receiveLimit, eventLimit);
  assert.deepEqual(readCuts(bytes, everyByte(bytes), receiveLimit, eventLimit), whole, `${label}, one byte at a time`);
  for (let seed = 1; seed <= 50; seed++) assert.deepEqual(readCuts(bytes, randomCuts(bytes.length, seed), receiveLimit, eventLimit), whole, `${label}, seed ${seed}`);
  return whole;
}

test("two events read the same with CRLF, LF and CR line ends, whole or cut at any byte", () => {
  for (const eol of ["\r\n", "\n", "\r"]) {
    const bytes = bytesOf(`${ok(eol)}data: ${chunk("第一段")}${eol}${eol}data: ${chunk("第二段")}${eol}${eol}`);
    const expected = [{ status: 200 }, { content: "第一段", finished: false }, { content: "第二段", finished: false }];
    assert.deepEqual(readAnyCut(bytes, LIMIT, LIMIT, JSON.stringify(eol)), expected, JSON.stringify(eol));
  }
});

test("an event is read as soon as its blank line arrives, while the stream stays open", () => {
  for (const eol of ["\r\n", "\n"]) {
    const stream = newStream(LIMIT, LIMIT);
    assert.deepEqual(feed(stream, bytesOf(`${ok(eol)}data: ${chunk("第一段")}${eol}${eol}`)), [{ status: 200 }, { content: "第一段", finished: false }]);
  }
});

test("a CRLF cut between its CR and LF is one line end", () => {
  const text = `${ok("\r\n")}data: ${chunk("a")}\r\n\r\ndata: ${chunk("b")}\r\n\r\n`;
  const cuts = [...text.matchAll(/\r/g)].map((match) => match.index + 1);
  assert.deepEqual(read(text, cuts), [{ status: 200 }, { content: "a", finished: false }, { content: "b", finished: false }]);
});

test("the data lines of one event join with a line feed before decoding", () => {
  const lines = JSON.stringify(JSON.parse(chunk("第一段")), null, 1).split("\n");
  assert.deepEqual(read(`${ok("\n")}${lines.map((line) => `data: ${line}\n`).join("")}\n`), [{ status: 200 }, { content: "第一段", finished: false }]);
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
  assert.deepEqual(read(`HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 401 Unauthorized\r\nContent-Type: text/event-stream\r\n\r\ndata: {"error":{}}\n\ndata: [DONE]\n\n`), [{ status: 401 }]);
  assert.deepEqual(read(`HTTP/2 500\r\n\r\ndata: [DONE]\n\n`), [{ status: 500 }]);
});

test("nothing is read before the headers end", () => {
  assert.deepEqual(read(`HTTP/1.1 200 OK\r\ndata: [DONE]\r\n`), []);
});

test("comments and other fields are ignored", () => {
  assert.deepEqual(read(`${ok("\n")}: keep-alive\n\nevent: message\nid: 1\nretry: 10\ndata: ${chunk("x")}\n\n`), [{ status: 200 }, { content: "x", finished: false }]);
});

const BOM = [0xef, 0xbb, 0xbf];

test("one byte order mark (EF BB BF) at the start of the body is dropped, whole or cut at any byte", () => {
  const bytes = bytesOf(ok("\n"), BOM, `data: ${chunk("第一段")}\n\ndata: [DONE]\n\n`);
  assert.deepEqual(readAnyCut(bytes, LIMIT, LIMIT, "BOM"), [{ status: 200 }, { content: "第一段", finished: false }, { done: true }]);
});

test("a byte order mark anywhere else is content, or makes a field name that is not data", () => {
  assert.deepEqual(read(`${ok("\n")}data: ${chunk("a﻿b")}\n\n﻿data: ${chunk("lost")}\n\n`), [{ status: 200 }, { content: "a﻿b", finished: false }]);
  assert.deepEqual(readCuts(bytesOf(ok("\n"), BOM, BOM, `data: ${chunk("x")}\n\n`)), [{ status: 200 }]);
});

test("an event past the event limit overflows, whether in complete data lines or one unfinished line", () => {
  const big = "x".repeat(100);
  assert.deepEqual(readCuts(bytesOf(`${ok("\n")}data: ${big}\ndata: ${big}\n`), [], LIMIT, 150), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readCuts(bytesOf(`${ok("\n")}data: ${big}${big}`), [], LIMIT, 150), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readCuts(bytesOf(`${ok("\n")}data: ${big}\n\ndata: ${big}\n\n`), [], LIMIT, 150).length, 1 + 2);
});

test("comments count against the receive limit only", () => {
  const bytes = bytesOf(`${ok("\n")}${": ping\n".repeat(30000)}data: ${chunk("x")}\n\n`);
  assert.deepEqual(readCuts(bytes, [], bytes.length, 128), [{ status: 200 }, { content: "x", finished: false }]);
  assert.deepEqual(readCuts(bytes, [], bytes.length - 1, 128), [{ overflow: true }]);
});

test("an event that has ended does not count toward the next one, however the reads are cut", () => {
  const a = `data: ${chunk("a".repeat(69))}\n`;
  const bytes = bytesOf(`${ok("\n")}${a}\ndata: ${chunk("b".repeat(69))}\n\n`);
  const head = ok("\n").length;
  const expected = [{ status: 200 }, { content: "a".repeat(69), finished: false }, { content: "b".repeat(69), finished: false }];
  assert.deepEqual(readCuts(bytes, [head + a.length, head + a.length + 1 + 100], LIMIT, 220), expected);
  assert.deepEqual(readAnyCut(bytes, LIMIT, 220, "two events"), expected);
});

test("the receive limit counts every byte received", () => {
  const bytes = bytesOf(`${ok("\n")}${": 保活\n".repeat(1000)}data: ${chunk("x")}\n\n`);
  assert.deepEqual(readCuts(bytes, [], bytes.length, 128), [{ status: 200 }, { content: "x", finished: false }]);
  assert.deepEqual(readCuts(bytes, [], bytes.length - 1, 128), [{ overflow: true }]);
});

test("an unfinished line counts toward the event limit only once it is known to be a data line", () => {
  const head = ok("\n");
  assert.deepEqual(readCuts(bytesOf(`${head}dat`), [], LIMIT, 0), [{ status: 200 }]);
  assert.deepEqual(readCuts(bytesOf(`${head}data: `), [head.length + 5], LIMIT, 0), [{ status: 200 }]);
  assert.deepEqual(readCuts(bytesOf(`${head}data: x`), [], LIMIT, 0), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readCuts(bytesOf(`${head}: ${"x".repeat(100)}`), [], LIMIT, 10), [{ status: 200 }]);
  assert.deepEqual(readCuts(bytesOf(head, BOM, "data: xx"), [], LIMIT, 2), [{ status: 200 }]);
  assert.deepEqual(readCuts(bytesOf(head, BOM, "data: xxx"), [], LIMIT, 2), [{ status: 200 }, { overflow: true }]);
});

// A header value of ISO-8859-1 text (RFC 9110 section 5.5 allows obs-text), and a comment that is not UTF-8 either.
const LATIN1_HEADER = (eol) => bytesOf(`HTTP/1.1 200 OK${eol}X-Server: caf`, [0xe9], `${eol}Content-Type: text/event-stream${eol}${eol}`);

test("the event limit counts the bytes of data values only, so how the reads are cut never changes what is read", () => {
  for (const eol of ["\n", "\r\n", "\r"]) {
    const pretty = JSON.stringify(JSON.parse(chunk("第二段，多行")), null, 1).split("\n");
    const events = [[chunk("第一段，含多字节字符")], pretty, [chunk("x")]];
    const body = events.map((values) => `: comment${eol}event: message${eol}${values.map((value) => `data: ${value}${eol}`).join("")}${eol}`).join("");
    const largest = Math.max(...events.map((values) => values.reduce((sum, value) => sum + Buffer.byteLength(value), 0)));
    for (const [name, head] of [
      ["UTF-8 header", bytesOf(ok(eol))],
      ["ISO-8859-1 header", LATIN1_HEADER(eol)],
    ]) {
      const bytes = bytesOf(head, BOM, `: `, [0xff, 0xfe], eol, body);
      const label = `${JSON.stringify(eol)}, ${name}`;
      const passing = readAnyCut(bytes, LIMIT, largest, `${label}, limit ${largest}`);
      assert.deepEqual(passing, [{ status: 200 }, { content: "第一段，含多字节字符", finished: false }, { content: "第二段，多行", finished: false }, { content: "x", finished: false }], label);
      assert.deepEqual(readAnyCut(bytes, LIMIT, largest - 1, `${label}, limit ${largest - 1}`).at(-1), { overflow: true }, label);
    }
  }
});

test("a data value that is not UTF-8 is invalid however the reads are cut; one in a header or comment is not", () => {
  for (const eol of ["\n", "\r\n"]) {
    for (const bad of [[0xe9], [0xe4, 0xb8], [0xc0, 0xaf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xff]]) {
      const bytes = bytesOf(LATIN1_HEADER(eol), `data: ${chunk("前")}${eol}${eol}data: {"choices":[{"delta":{"content":"`, bad, `"}}]}${eol}${eol}`);
      assert.deepEqual(readAnyCut(bytes, LIMIT, LIMIT, `${JSON.stringify(eol)} ${bad}`), [{ status: 200 }, { content: "前", finished: false }, { invalid: true }], `${bad}`);
    }
  }
});

test("a header that is not UTF-8, then an unfinished data value one byte past the limit, overflows like an ASCII header", () => {
  for (const head of [bytesOf(ok("\r\n")), LATIN1_HEADER("\r\n")]) {
    const bytes = bytesOf(head, `data: ${chunk("第一段")}\n\ndata: `, new Uint8Array(LIMIT + 1).fill(0x61));
    const first = head.length + Buffer.byteLength(`data: ${chunk("第一段")}\n\ndata: `);
    assert.deepEqual(readCuts(bytes, [first, first + LIMIT], 4 * LIMIT, LIMIT), [{ status: 200 }, { content: "第一段", finished: false }, { overflow: true }]);
    assert.deepEqual(readCuts(bytes.subarray(0, bytes.length - 1), [first], 4 * LIMIT, LIMIT), [{ status: 200 }, { content: "第一段", finished: false }]);
  }
});
