"""A stub of the inference service on its Unix socket (argv[1]). A streamed chat completion answers one chunk; an intents request (one with response_format) answers the intents whose marker its last message holds (ely-intent-bad: an intent whose due is a string), waiting while the file argv[2] exists; an embedding is a fixed vector of the test models' dimension."""
import json
import os
import socketserver
import sys
import time
from http.server import BaseHTTPRequestHandler

SOCKET, HOLD = sys.argv[1], sys.argv[2]
DIM = 384
INTENTS = {
    "ely-intent-chat": {"title": "Plan the trip", "detail": "Book the trains", "due": 0},
    "make release": {"title": "Ship the release", "detail": "", "due": 0},
}


class Handler(BaseHTTPRequestHandler):
    def address_string(self):
        return "unix"

    def reply(self, kind, body):
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/v1/embeddings":
            self.reply("application/json", json.dumps({"data": [{"embedding": [0.1] * DIM}]}))
        elif self.path == "/v1/chat/completions" and "response_format" in request:
            text = request["messages"][-1]["content"]
            if os.path.exists(HOLD):
                print("holding an intents request", flush=True)
            while os.path.exists(HOLD):
                time.sleep(0.1)
            found = [intent for marker, intent in INTENTS.items() if marker in text]
            if "ely-intent-bad" in text:
                found = [{"title": "x", "due": "ely-secret-due"}]
            print(f"answered an intents request with {len(found)}", flush=True)
            self.reply("application/json", json.dumps({"choices": [{"message": {"content": json.dumps({"intents": found})}}]}))
        elif self.path == "/v1/chat/completions":
            chunk = {"id": "stub", "object": "chat.completion.chunk", "created": 0, "model": "stub", "choices": [{"index": 0, "delta": {"content": "ok"}, "finish_reason": None}]}
            self.reply("text/event-stream", f"data: {json.dumps(chunk)}\n\ndata: [DONE]\n\n")
        else:
            self.send_error(404)


if os.path.exists(SOCKET):
    os.unlink(SOCKET)
socketserver.ThreadingUnixStreamServer(SOCKET, Handler).serve_forever()
