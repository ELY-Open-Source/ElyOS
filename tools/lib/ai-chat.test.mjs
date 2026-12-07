// How the ai-panel reads curl's output (shell/modules/ai-panel/chat.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { newStream, readStream } from "../../shell/modules/ai-panel/chat.mjs";

const LIMIT = 1 << 20;
const chunk = (content, reason = null) => JSON.stringify({ choices: [{ index: 0, delta: { content }, finish_reason: reason }] });
const ok = (eol) => `HTTP/1.1 200 OK${eol}Content-Type: text/event-stream${eol}${eol}`;

// Feeds received in pieces cut at each given offset, as curl's reads would arrive, and returns everything read, in order.
function read(received, cuts = []) {
  const stream = newStream(LIMIT, LIMIT);
  const found = [];
  for (const end of [...cuts, received.length]) found.push(...readStream(stream, received.slice(0, end), Buffer.byteLength(received.slice(0, end))));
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
    const stream = newStream(LIMIT, LIMIT);
    const received = `${ok(eol)}data: ${chunk("第一段")}${eol}${eol}`;
    assert.deepEqual(readStream(stream, received, Buffer.byteLength(received)), [{ status: 200 }, { content: "第一段", finished: false }]);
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

// Feeds each snapshot in turn: everything received so far, as Quickshell's StdioCollector hands it over, as text and its count of bytes (given, or the text's in UTF-8).
function readSnapshots(snapshots, receiveLimit = LIMIT, eventLimit = LIMIT) {
  const stream = newStream(receiveLimit, eventLimit);
  return snapshots.flatMap((snapshot) => (typeof snapshot === "string" ? readStream(stream, snapshot, Buffer.byteLength(snapshot)) : readStream(stream, snapshot.text, snapshot.bytes)));
}

const BOM = String.fromCharCode(0xfeff);

test("one byte order mark at the start of the body is dropped, whole or in a read of its own", () => {
  const received = `${ok("\n")}${BOM}data: ${chunk("第一段")}\n\ndata: [DONE]\n\n`;
  const expected = [{ status: 200 }, { content: "第一段", finished: false }, { done: true }];
  assert.deepEqual(read(received), expected);
  const head = ok("\n").length;
  assert.deepEqual(read(received, [head, head + 1, head + 2]), expected);
  assert.deepEqual(read(received, every(received)), expected);
});

test("a byte order mark anywhere else is content, or makes a field name that is not data", () => {
  assert.deepEqual(read(`${ok("\n")}data: ${chunk(`a${BOM}b`)}\n\n${BOM}data: ${chunk("lost")}\n\n`), [{ status: 200 }, { content: `a${BOM}b`, finished: false }]);
  assert.deepEqual(read(`${ok("\n")}${BOM}${BOM}data: ${chunk("x")}\n\n`), [{ status: 200 }]);
});

test("a multi-byte character cut between reads is read once whole", () => {
  const full = `${ok("\n")}data: ${chunk("第一段")}\n\n`;
  const cut = full.indexOf("一");
  // Until the rest of its bytes arrive, Qt decodes the cut character as U+FFFD, at the end of an unfinished line.
  const before = Buffer.byteLength(full.slice(0, cut));
  const snapshots = [{ text: `${full.slice(0, cut)}�`, bytes: before + 1 }, { text: `${full.slice(0, cut)}��`, bytes: before + 2 }, full];
  assert.deepEqual(readSnapshots(snapshots), [{ status: 200 }, { content: "第一段", finished: false }]);
});

test("an event past the event limit overflows, whether in complete data lines or one unfinished line", () => {
  const big = "x".repeat(100);
  assert.deepEqual(readSnapshots([`${ok("\n")}data: ${big}\ndata: ${big}\n`], LIMIT, 150), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readSnapshots([`${ok("\n")}data: ${big}${big}`], LIMIT, 150), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readSnapshots([`${ok("\n")}data: ${big}\n\ndata: ${big}\n\n`], LIMIT, 150).length, 1 + 2);
});

test("comments count against the receive limit only", () => {
  const pings = ": ping\n".repeat(30000);
  const received = `${ok("\n")}${pings}data: ${chunk("x")}\n\n`;
  assert.deepEqual(readSnapshots([received], received.length, 128), [{ status: 200 }, { content: "x", finished: false }]);
  assert.deepEqual(readSnapshots([received], received.length - 1, 128), [{ overflow: true }]);
});

test("an event that has ended does not count toward the next one, however the reads are cut", () => {
  const a = `data: ${chunk("a".repeat(69))}\n`;
  const b = `data: ${chunk("b".repeat(69))}\n`;
  const received = `${ok("\n")}${a}\n${b}\n`;
  const head = ok("\n").length;
  const expected = [{ status: 200 }, { content: "a".repeat(69), finished: false }, { content: "b".repeat(69), finished: false }];
  const stream = newStream(LIMIT, 220);
  const found = [];
  for (const end of [head + a.length, head + a.length + 1 + 100, received.length]) found.push(...readStream(stream, received.slice(0, end), Buffer.byteLength(received.slice(0, end))));
  assert.deepEqual(found, expected);
  const one = newStream(LIMIT, 220);
  assert.deepEqual(every(received).flatMap((end) => readStream(one, received.slice(0, end), Buffer.byteLength(received.slice(0, end)))), expected);
});

test("both limits count bytes in UTF-8, not characters", () => {
  const received = `${ok("\n")}${": 保活\n".repeat(1000)}data: ${chunk("x")}\n\n`;
  const bytes = Buffer.byteLength(received);
  assert.ok(received.length < bytes - 1, "the text is shorter than the byte limit");
  assert.deepEqual(readSnapshots([received], bytes, 128), [{ status: 200 }, { content: "x", finished: false }]);
  assert.deepEqual(readSnapshots([received], bytes - 1, 128), [{ overflow: true }]);
  const wide = `data: ${chunk("段".repeat(60))}\n\n`;
  assert.deepEqual(readSnapshots([`${ok("\n")}${wide}`], LIMIT, 200), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readSnapshots([`${ok("\n")}${wide.slice(0, -2)}`], LIMIT, 200), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readSnapshots([`${ok("\n")}${wide}`], LIMIT, 300).length, 2);
});

// Feeds bytes cut at each offset, decoded as Qt does (a character cut at the end reads as U+FFFD), until the first overflow, which ends a request.
function readBytes(bytes, cuts, eventLimit) {
  const stream = newStream(LIMIT, eventLimit);
  const decoder = new TextDecoder();
  const found = [];
  for (const end of [...cuts, bytes.length]) {
    for (const event of readStream(stream, decoder.decode(bytes.subarray(0, end)), end)) {
      found.push(event);
      if (event.overflow) return found;
    }
  }
  return found;
}

// A fixed-seed generator of cut offsets, so a failure reads the same each run.
function randomCuts(length, seed) {
  let state = seed;
  const next = () => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return state;
  };
  return Array.from({ length: 1 + (next() % 12) }, () => next() % length).sort((a, b) => a - b);
}

test("the event limit counts the UTF-8 bytes of data values only, so how the reads are cut never changes what is read", () => {
  for (const eol of ["\n", "\r\n"]) {
    const pretty = JSON.stringify(JSON.parse(chunk("第二段，多行")), null, 1).split("\n");
    const events = [[chunk("第一段，含多字节字符")], pretty, [chunk("x")]];
    const body = events.map((values) => `: comment${eol}event: message${eol}${values.map((value) => `data: ${value}${eol}`).join("")}${eol}`).join("");
    const bytes = new TextEncoder().encode(`${ok(eol)}${body}`);
    const largest = Math.max(...events.map((values) => values.reduce((sum, value) => sum + Buffer.byteLength(value), 0)));
    for (const [eventLimit, overflows] of [
      [largest, false],
      [largest - 1, true],
    ]) {
      const whole = readBytes(bytes, [], eventLimit);
      assert.equal(whole.at(-1).overflow === true, overflows, `${JSON.stringify(eol)} limit ${eventLimit}: ${JSON.stringify(whole)}`);
      if (!overflows) assert.deepEqual(whole.slice(1).map((event) => event.content), ["第一段，含多字节字符", "第二段，多行", "x"]);
      const label = `${JSON.stringify(eol)}, limit ${eventLimit}`;
      assert.deepEqual(readBytes(bytes, Array.from({ length: bytes.length - 1 }, (_, i) => i + 1), eventLimit), whole, `${label}, one byte at a time`);
      for (let seed = 1; seed <= 50; seed++) assert.deepEqual(readBytes(bytes, randomCuts(bytes.length, seed), eventLimit), whole, `${label}, seed ${seed}`);
    }
  }
});

test("an unfinished line counts toward the event limit only once it is known to be a data line", () => {
  const head = ok("\n");
  assert.deepEqual(readSnapshots([`${head}dat`], LIMIT, 0), [{ status: 200 }]);
  assert.deepEqual(readSnapshots([`${head}data:`, `${head}data: `], LIMIT, 0), [{ status: 200 }]);
  assert.deepEqual(readSnapshots([`${head}data: x`], LIMIT, 0), [{ status: 200 }, { overflow: true }]);
  assert.deepEqual(readSnapshots([`${head}: ${"x".repeat(100)}`], LIMIT, 10), [{ status: 200 }]);
  assert.deepEqual(readSnapshots([`${head}${BOM}data: xx`], LIMIT, 2), [{ status: 200 }]);
  assert.deepEqual(readSnapshots([`${head}${BOM}data: xxx`], LIMIT, 2), [{ status: 200 }, { overflow: true }]);
});
