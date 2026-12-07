"""A scripted stand-in for greetd 0.10.3's IPC (greetd_ipc: native-endian u32 length, then JSON) for test-greeter.

The scenario in /run/ely-greetd-stub/scenario is read at start; every request is appended to /run/ely-greetd-stub/log as JSON;
held replies wait for a line written to the FIFO /run/ely-greetd-stub/release.
"""
import json
import os
import socket
import struct
import threading

DIR = "/run/ely-greetd-stub"
SOCKET = f"{DIR}/greetd.sock"
RELEASE = f"{DIR}/release"
RIGHT = "stub-right"
ALREADY = "a session is already being configured"

with open(f"{DIR}/scenario") as file:
    SCENARIO = file.read().strip()
SCENARIOS = {"normal", "session-fails-once", "rebuild", "disconnect", "hold-auth", "hold-start"}
assert SCENARIO in SCENARIOS, SCENARIO

lock = threading.Lock()
clients = []
counts = {"create_session": 0, "start_session": 0}


def log(entry):
    with lock, open(f"{DIR}/log", "a") as file:
        file.write(json.dumps(entry) + "\n")


def receive(conn, size):
    data = b""
    while len(data) < size:
        chunk = conn.recv(size - len(data))
        if not chunk:
            return None
        data += chunk
    return data


def read(conn):
    head = receive(conn, 4)
    if head is None:
        return None
    return json.loads(receive(conn, struct.unpack("=I", head)[0]))


def send(conn, message):
    body = json.dumps(message).encode()
    conn.sendall(struct.pack("=I", len(body)) + body)


def error(kind, description):
    return {"type": "error", "error_type": kind, "description": description}


def hold(what):
    log({"held": what})
    with open(RELEASE) as fifo:
        fifo.readline()
    log({"released": what})


def drop(listener):
    """Stop listening and close every connection, as greetd going away would."""
    log({"dropped": True})
    os.unlink(SOCKET)
    listener.shutdown(socket.SHUT_RDWR)
    with lock:
        for conn in clients:
            conn.shutdown(socket.SHUT_RDWR)


def reply(conn, request, listener):
    kind = request["type"]
    with lock:
        if kind in counts:
            counts[kind] += 1
        count = counts.get(kind, 0)
    if kind == "create_session":
        if SCENARIO == "rebuild" and count == 1:
            return error("error", ALREADY)
        return {"type": "auth_message", "auth_message_type": "secret", "auth_message": "Password: "}
    if kind == "post_auth_message_response":
        if SCENARIO == "disconnect":
            drop(listener)
            return None
        if SCENARIO == "hold-auth":
            hold(kind)
        if request.get("response") == RIGHT:
            return {"type": "success"}
        return error("auth_error", "Authentication failure")
    if kind == "cancel_session":
        return {"type": "success"}
    if kind == "start_session":
        if SCENARIO == "session-fails-once" and count == 1:
            return error("error", "ely-test: the session did not start")
        if SCENARIO == "hold-start":
            hold(kind)
        return {"type": "success"}
    raise ValueError(kind)


def serve(conn, listener):
    while True:
        try:
            request = read(conn)
        except OSError:
            request = None
        if request is None:
            log({"closed": True})
            return
        entry = {"request": request["type"]}
        if "response" in request:
            entry["response"] = request["response"]
        if "cmd" in request:
            entry["cmd"] = request["cmd"]
        log(entry)
        message = reply(conn, request, listener)
        if message is None:
            return
        send(conn, message)


def main():
    if os.path.exists(RELEASE):
        os.unlink(RELEASE)
    os.mkfifo(RELEASE, 0o600)
    with open(f"{DIR}/log", "w"):
        pass
    if os.path.exists(SOCKET):
        os.unlink(SOCKET)
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(SOCKET)
    os.chmod(SOCKET, 0o777)
    listener.listen()
    log({"listening": SCENARIO})
    while True:
        try:
            conn, _ = listener.accept()
        except OSError:
            return
        with lock:
            clients.append(conn)
        threading.Thread(target=serve, args=(conn, listener), daemon=True).start()


main()
