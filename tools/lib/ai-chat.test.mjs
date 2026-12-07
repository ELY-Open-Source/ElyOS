// How the ai-panel reads curl's output (shell/modules/ai-panel/chat.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { ending, newStream, readStream } from "../../shell/modules/ai-panel/chat.mjs";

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
  assert.deepEqual(readCuts(bytes, [], bytes.length - 1, 128), [{ status: 200 }, { overflow: true }]);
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
  assert.deepEqual(readCuts(bytes, [], bytes.length - 1, 128), [{ status: 200 }, { overflow: true }]);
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

// A fixed-seed generator: next(n) is an integer in [0, n).
function generator(seed) {
  let state = seed;
  return (n) => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return Math.floor((state / 2147483648) * n);
  };
}

// A response of random shape: any line end, a header that may not be UTF-8, 1xx and error statuses, a byte order mark, comments that are not UTF-8,
// events of one or more data lines (some not UTF-8), [DONE], finish reasons, error events, data that is not a chunk, other fields, and maybe an unfinished last line.
function randomResponse(next) {
  const eol = ["\n", "\r\n", "\r"][next(3)];
  const pick = (list) => list[next(list.length)];
  const parts = [];
  if (next(4) === 0) parts.push(`HTTP/1.1 100 Continue${eol}${eol}`);
  parts.push(pick([`HTTP/1.1 200 OK${eol}`, `HTTP/1.1 500 Oops${eol}`, `HTTP/2 401${eol}`, `HTTP/1.1 200 OK${eol}`]));
  if (next(2) === 0) parts.push("X-Server: caf", [0xe9], eol);
  parts.push(`Content-Type: text/event-stream${eol}${eol}`);
  if (next(3) === 0) parts.push(BOM);
  for (let i = 0, count = 1 + next(5); i < count; i++) {
    const kind = next(9);
    if (kind === 0) parts.push(": keep", [0xff, 0xe9], eol);
    else if (kind === 1) parts.push(`event: message${eol}id: ${i}${eol}`);
    else if (kind === 2) parts.push(`data: [DONE]${eol}${eol}`);
    else if (kind === 3) parts.push(`data: {"choices":[{"delta":{"content":"坏`, pick([[0xff], [0xe4, 0xb8], [0xed, 0xa0, 0x80]]), `"}}]}${eol}${eol}`);
    else if (kind === 4) parts.push(`data: ${chunk("末", "stop")}${eol}${eol}`);
    else if (kind === 5) parts.push(`data: {"error":{"message":"错误"}}${eol}${eol}`);
    else if (kind === 6) parts.push(pick([`data: {"choices":null}${eol}${eol}`, `data: not json${eol}${eol}`]));
    else {
      const lines = JSON.stringify(JSON.parse(chunk(pick(["第一段", "x", "多字节字符，和更长的一段"]))), null, next(2)).split("\n");
      parts.push(lines.map((line) => `data: ${line}${eol}`).join(""), eol);
    }
  }
  if (next(3) === 0) parts.push(`data: ${chunk("未完")}`);
  return bytesOf(...parts);
}

// What a request reads: everything up to and including the first event it ends at (chat.mjs's ending, as Request.qml uses it).
function untilEnd(events) {
  const at = events.findIndex((event) => ending(event) !== null);
  return at === -1 ? events : events.slice(0, at + 1);
}

// Reads bytes cut at each offset without stopping early and checks, after every read, that everything read so far is what reading the bytes received so far
// in one go reads, and a prefix of what the whole stream reads, both in full and up to the request's end; returns everything read.
function checkPrefixes(bytes, cuts, receiveLimit, eventLimit, label) {
  const once = (end) => readStream(newStream(receiveLimit, eventLimit), bytes.subarray(0, end));
  const whole = once(bytes.length);
  const stream = newStream(receiveLimit, eventLimit);
  const found = [];
  for (const end of [...cuts, bytes.length]) {
    found.push(...readStream(stream, bytes.subarray(0, end)));
    assert.deepEqual(found, once(end), `${label}: after ${end} bytes`);
    assert.deepEqual(found, whole.slice(0, found.length), `${label}: after ${end} bytes, not a prefix of the whole read`);
    assert.deepEqual(untilEnd(found), untilEnd(whole).slice(0, untilEnd(found).length), `${label}: after ${end} bytes, up to the request's end`);
  }
  assert.deepEqual(untilEnd(found), untilEnd(whole), `${label}: up to the request's end`);
  return found;
}

test("what is read depends only on the bytes received, never on how the reads are cut, whatever ends it", () => {
  const ends = { status: 0, overflow: 0, invalid: 0, malformed: 0, error: 0, done: 0, finished: 0, open: 0 };
  for (let seed = 1; seed <= 240; seed++) {
    const next = generator(seed);
    const bytes = randomResponse(next);
    const receiveLimit = [bytes.length, bytes.length - 1 - next(8), 40 + next(bytes.length)][next(3)];
    const eventLimit = [LIMIT, 10 + next(120)][next(2)];
    const label = `seed ${seed}, ${bytes.length} bytes, limits ${receiveLimit}/${eventLimit}`;
    const found = checkPrefixes(bytes, everyByte(bytes), receiveLimit, eventLimit, `${label}, one byte at a time`);
    for (let cut = 1; cut <= 5; cut++) checkPrefixes(bytes, randomCuts(bytes.length, seed * 10 + cut), receiveLimit, eventLimit, `${label}, cut ${cut}`);
    const read = untilEnd(found);
    ends[ending(read.at(-1) ?? {}) ?? "open"]++;
  }
  for (const [end, count] of Object.entries(ends)) assert.ok(count > 0, `no request ended by ${end}: ${JSON.stringify(ends)}`);
});

test("past the receive limit, what lies within it is read before the overflow, however the reads are cut", () => {
  const first = `${ok("\n")}data: ${chunk("first")}\n\n`;
  const bytes = bytesOf(first, ": over\n");
  const limit = bytes.length - 1;
  const expected = [{ status: 200 }, { content: "first", finished: false }, { overflow: true }];
  assert.deepEqual(checkPrefixes(bytes, [], limit, LIMIT, "whole"), expected);
  assert.deepEqual(checkPrefixes(bytes, [Buffer.byteLength(first)], limit, LIMIT, "after the first event"), expected);
  assert.deepEqual(checkPrefixes(bytes, everyByte(bytes), limit, LIMIT, "one byte at a time"), expected);
});

test("a complete data line that is not UTF-8 ends the read at its line end, before any blank line", () => {
  for (const eol of ["\n", "\r\n", "\r"]) {
    const bytes = bytesOf(`${ok(eol)}data: ${chunk("first")}${eol}${eol}data: `, [0xff], eol);
    assert.deepEqual(checkPrefixes(bytes, everyByte(bytes), LIMIT, LIMIT, JSON.stringify(eol)), [{ status: 200 }, { content: "first", finished: false }, { invalid: true }]);
  }
});
