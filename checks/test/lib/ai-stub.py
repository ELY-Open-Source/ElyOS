"""An OpenAI-compatible chat completions stub. POST /control/mode sets how the next request is answered:
full; hold (first chunk, then wait for /control/release or the client hanging up); hold-drop (as hold, then reset the connection);
drop (first chunk, then reset); linger (everything and [DONE], then keep the connection open until the client hangs up);
multiline (the first event's JSON over one data line per JSON line); long-hold (sixty paragraphs, then as hold, then sixty more);
401, leak-error and leak-bad (an HTTP 401 body, an error event, a data line that is not JSON, each echoing the Authorization header and the last user message);
crlf-hold (as hold, every line ending in CRLF); auth-sse (HTTP 401 with an event-stream body: an error event, then [DONE]); http-done (HTTP 500 whose body is [DONE]);
cut-done (first chunk, then "data: [DONE]" with no line end, then reset); null (an event whose data is null, then wait for the client to hang up);
bom-hold (as hold, the body starting with a byte order mark); pings (fifty thousand ": ping" comment lines, then as linger);
wide-pings (as pings, with 560000 ": 保活" lines: 5040000 bytes, 2800000 characters);
latin1-long (a header value with the ISO-8859-1 byte E9, the first chunk, then a data value past elyd's 4 MiB reply limit that never ends, until the client hangs up);
bad-line (the first chunk, then a data line whose value is the byte FF, with no blank line after it, until the client hangs up).
"""
import json
import os
import select
import socket
import struct
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FIRST = "第一段"
REST = ["第二段", "。"]
LONG = [f"第{i}行\n\n" for i in range(1, 61)]
LONG_REST = [f"后{i}行\n\n" for i in range(1, 61)]


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.mode = "full"
        self.requests = 0
        self.authorization = []
        self.messages = []
        self.disconnects = 0
        self.release_read, self.release_write = os.pipe()


STATE = State()


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path != "/control/state":
            self.reply(404, "{}")
            return
        with STATE.lock:
            body = json.dumps({"requests": STATE.requests, "authorization": STATE.authorization, "messages": STATE.messages, "disconnects": STATE.disconnects})
        self.reply(200, body)

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if self.path == "/control/mode":
            with STATE.lock:
                STATE.mode = data.decode()
            self.reply(200, "{}")
        elif self.path == "/control/release":
            os.write(STATE.release_write, b"r")
            self.reply(200, "{}")
        elif self.path == "/v1/chat/completions":
            self.chat(json.loads(data))
        else:
            self.reply(404, "{}")

    def chat(self, request):
        authorization = self.headers.get("Authorization")
        with STATE.lock:
            STATE.requests += 1
            STATE.authorization.append(authorization)
            STATE.messages.append(request["messages"])
            mode, STATE.mode = STATE.mode, "full"
        print(f"chat completion #{STATE.requests}: mode {mode}, model {request['model']}, stream {request['stream']}", flush=True)
        echo = f"{authorization} {request['messages'][-1]['content']}"
        if mode == "401":
            self.reply(401, json.dumps({"error": {"message": echo}}))
            return
        self.eol = "\r\n" if mode == "crlf-hold" else "\n"
        self.send_response({"auth-sse": 401, "http-done": 500}.get(mode, 200))
        self.send_header("Content-Type", "text/event-stream")
        if mode == "latin1-long":
            self.send_header("X-Server", "caf\u00e9")
        self.end_headers()
        if mode == "bad-line":
            self.event(FIRST)
            self.wfile.write(b"data: \xff\n")
            self.wfile.flush()
            self.wait_for_hangup()
            return
        if mode == "latin1-long":
            self.event(FIRST)
            self.send("data: " + "a" * (4 * 1024 * 1024 + 1))
            self.wait_for_hangup()
            return
        if mode == "auth-sse":
            self.send(f"data: {json.dumps({'error': {'message': 'invalid key'}})}\n\ndata: [DONE]\n\n")
            return
        if mode == "http-done":
            self.send("data: [DONE]\n\n")
            return
        if mode == "null":
            self.send("data: null\n\n")
            self.wait_for_hangup()
            return
        if mode == "leak-error":
            self.send(f"data: {json.dumps({'error': {'message': echo}})}\n\n")
            self.wait_for_hangup()
            return
        if mode == "leak-bad":
            self.send(f"data: {echo}\n\n")
            self.wait_for_hangup()
            return
        if mode == "pings":
            self.send(": ping\n" * 50000)
        if mode == "wide-pings":
            self.send(": 保活\n" * 560000)
        if mode == "bom-hold":
            self.send("\ufeff")
        if mode == "multiline":
            lines = json.dumps(self.chunk(FIRST), ensure_ascii=False, indent=1).split("\n")
            self.send("".join(f"data: {line}\n" for line in lines) + "\n")
        elif mode == "long-hold":
            self.event("".join(LONG))
        else:
            self.event(FIRST)
        if mode in ("drop", "cut-done"):
            if mode == "cut-done":
                self.send("data: [DONE]")
            self.reset()
            return
        if mode in ("hold", "hold-drop", "long-hold", "crlf-hold", "bom-hold"):
            if not self.wait_for_release():
                return
            if mode == "hold-drop":
                self.reset()
                return
        for part in LONG_REST if mode == "long-hold" else REST:
            self.event(part)
        self.send(f"data: [DONE]{self.eol}{self.eol}")
        if mode in ("linger", "pings", "wide-pings"):
            self.wait_for_hangup()

    def chunk(self, text):
        return {"id": "stub", "object": "chat.completion.chunk", "created": 0, "model": "stub", "choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]}

    def event(self, text):
        self.send(f"data: {json.dumps(self.chunk(text), ensure_ascii=False)}{self.eol}{self.eol}")

    def send(self, text):
        self.wfile.write(text.encode())
        self.wfile.flush()

    # Waits for /control/release (True) or for the client to hang up (False, counted as a disconnect).
    def wait_for_release(self, release=True):
        sources = [self.connection] + ([STATE.release_read] if release else [])
        while True:
            ready, _, _ = select.select(sources, [], [])
            if STATE.release_read in ready:
                os.read(STATE.release_read, 1)
                return True
            if self.connection.recv(1, socket.MSG_PEEK) == b"":
                with STATE.lock:
                    STATE.disconnects += 1
                print("client hung up", flush=True)
                return False

    def wait_for_hangup(self):
        self.wait_for_release(release=False)

    def reset(self):
        # Closing with a zero linger time sends RST: the stream breaks off mid-reply.
        self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        self.close_connection = True


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
