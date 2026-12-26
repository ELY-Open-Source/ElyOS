"""A stub of the inference service on its Unix socket (argv[1]). A streamed chat completion answers one chunk; a settings request (one whose response_format is a json_schema) answers the change whose marker its last message holds, or none, waiting while the file argv[2] exists; a memories request (another with response_format whose system message asks for "memories") answers the memories whose marker its last message holds and prints that message's sha256; an intents request (another with response_format) answers the intents whose marker its last message holds (ely-intent-bad: an intent whose due is a string), waiting while the file argv[2] exists; a whole chat completion (an evaluation, docs/ely-data.md section 8) answers as the streamed one does unless its messages hold ely-evolve-bad or both ely-pair-a and ely-pair-b or its model is a line of the file bad-models beside argv[2], waiting while argv[2] exists too; both kinds print the model they name; an embedding is a fixed vector of the test models' dimension, or with argv[3] "hashed" one counting the text's character trigrams, so like texts score near 1."""
import hashlib
import json
import os
import socketserver
import sys
import time
import zlib
from http.server import BaseHTTPRequestHandler

SOCKET, HOLD = sys.argv[1], sys.argv[2]
BAD = os.path.join(os.path.dirname(HOLD), "bad-models")
HASHED = sys.argv[3:] == ["hashed"]
DIM = 384
INTENTS = {
    "ely-intent-chat": {"title": "Plan the trip", "detail": "Book the trains", "due": 0},
    "make release": {"title": "Ship the release", "detail": "", "due": 0},
}
SETTINGS = {
    "ely-draft-lock": {"option": "desktop.lock.idleSeconds", "value": 600},
    "ely-draft-same": {"option": "desktop.lock.idleSeconds", "value": 300},
    "ely-draft-install": {"install": ["blender"]},
    "ely-draft-other": {"option": "storage.device", "value": "ely-secret-device"},
    "ely-draft-nosuch": {"install": ["nosuch"]},
    "ely-draft-long": {"install": ["W" * 93]},
    "ely-draft-over": {"install": ["W" * 94]},
    "ely-draft-remove": {"remove": ["blender"]},
    "十分钟不动就锁屏": {"option": "desktop.lock.idleSeconds", "value": 600},
    "九十秒不动就锁屏": {"option": "desktop.lock.idleSeconds", "value": 90},
    "帮我装 Blender": {"install": ["blender"]},
}
MEMORIES = {
    "ely-remember-tea": [{"kind": "preference", "text": "The user drinks tea"}, {"kind": "preference", "text": " the user DRINKS tea"}],
}


def embedding(text):
    if not HASHED:
        return [0.1] * DIM
    vector = [0.01] * DIM
    padded = f"  {text.lower()}  "
    for at in range(len(padded) - 2):
        vector[zlib.crc32(padded[at:at + 3].encode()) % DIM] += 1.0
    return vector


def evaluated(messages, model):
    said = " ".join(message["content"] for message in messages)
    bad = open(BAD).read().split() if os.path.exists(BAD) else []
    if "ely-evolve-bad" in said or ("ely-pair-a" in said and "ely-pair-b" in said) or model in bad:
        return "a wrong answer"
    return "ok"


def hold(what):
    if os.path.exists(HOLD):
        print(f"holding {what}", flush=True)
    while os.path.exists(HOLD):
        time.sleep(0.1)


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
            self.reply("application/json", json.dumps({"data": [{"embedding": embedding(request["input"])}]}))
        elif self.path == "/v1/chat/completions" and request.get("response_format", {}).get("type") == "json_schema":
            text = request["messages"][-1]["content"]
            hold("a settings request")
            print("answered a settings request", flush=True)
            found = [answer for marker, answer in SETTINGS.items() if marker in text] or [{"none": True}]
            self.reply("application/json", json.dumps({"choices": [{"message": {"content": json.dumps(found[0])}}]}))
        elif self.path == "/v1/chat/completions" and "response_format" in request and '"memories"' in request["messages"][0]["content"]:
            text = request["messages"][-1]["content"]
            found = [memory for marker, memories in MEMORIES.items() if marker in text for memory in memories]
            print(f"answered a memories request for {hashlib.sha256(text.encode()).hexdigest()} with {len(found)}", flush=True)
            self.reply("application/json", json.dumps({"choices": [{"message": {"content": json.dumps({"memories": found})}}]}))
        elif self.path == "/v1/chat/completions" and "response_format" in request:
            text = request["messages"][-1]["content"]
            hold("an intents request")
            found = [intent for marker, intent in INTENTS.items() if marker in text]
            if "ely-intent-bad" in text:
                found = [{"title": "x", "due": "ely-secret-due"}]
            print(f"answered an intents request with {len(found)}", flush=True)
            self.reply("application/json", json.dumps({"choices": [{"message": {"content": json.dumps({"intents": found})}}]}))
        elif self.path == "/v1/chat/completions" and request.get("stream") is False:
            hold("an evaluation request")
            if "ely-evolve-fail" in " ".join(message["content"] for message in request["messages"]):
                self.send_error(500)
                return
            print(f"evaluated with {request['model']}", flush=True)
            answer = {"choices": [{"index": 0, "message": {"role": "assistant", "content": evaluated(request["messages"], request["model"])}, "finish_reason": "stop"}]}
            self.reply("application/json", json.dumps(answer))
        elif self.path == "/v1/chat/completions":
            print(f"streamed a reply with {request['model']}", flush=True)
            chunk = {"id": "stub", "object": "chat.completion.chunk", "created": 0, "model": "stub", "choices": [{"index": 0, "delta": {"content": "ok"}, "finish_reason": None}]}
            self.reply("text/event-stream", f"data: {json.dumps(chunk)}\n\ndata: [DONE]\n\n")
        else:
            self.send_error(404)


if os.path.exists(SOCKET):
    os.unlink(SOCKET)
socketserver.ThreadingUnixStreamServer(SOCKET, Handler).serve_forever()
