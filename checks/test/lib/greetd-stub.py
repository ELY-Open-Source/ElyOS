"""A scripted stand-in for greetd 0.10.3's IPC (greetd_ipc: native-endian u32 length, then JSON) for test-greeter.

The scenario in /run/ely-greetd-stub/scenario is read at start; every request is appended to /run/ely-greetd-stub/log as JSON;
held replies wait for a line written to the FIFO /run/ely-greetd-stub/release.
"""
import json
import os
import socket
import struct
import threading
import time

DIR = "/run/ely-greetd-stub"
SOCKET = f"{DIR}/greetd.sock"
RELEASE = f"{DIR}/release"
RIGHT = "stub-right"
ALREADY = "a session is already being configured"
SCHEDULED = "a session is already scheduled"

with open(f"{DIR}/scenario") as file:
    SCENARIO = file.read().strip()
SCENARIOS = {"normal", "session-fails-once", "rebuild", "drop-auth", "hold-auth", "hold-start", "start-unknown", "start-in-flight", "late-auth", "bad-utf8", "flood"}
assert SCENARIO in SCENARIOS, SCENARIO

lock = threading.Lock()
counts = {"create_session": 0, "post_auth_message_response": 0, "start_session": 0}
# The session start-unknown (at once) or start-in-flight (LATE seconds on) scheduled without replying.
scheduled = []


# PAM messages each well under the reply limit that the first attempt of flood sends without end.
INFO = {"type": "auth_message", "auth_message_type": "info", "auth_message": "x" * 2000}


# Three of the stub host's 5-second request deadlines: how long late-auth takes to answer and start-in-flight to schedule.
LATE = 15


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
    send_raw(conn, json.dumps(message).encode())


def send_raw(conn, body):
    conn.sendall(struct.pack("=I", len(body)) + body)


def error(kind, description):
    return {"type": "error", "error_type": kind, "description": description}


def hold(what):
    log({"held": what})
    with open(RELEASE) as fifo:
        fifo.readline()
    log({"released": what})


def drop(conn):
    """Close the connection that carries the authentication, still listening for new ones."""
    log({"dropped": True})
    conn.shutdown(socket.SHUT_RDWR)


def schedule(cmd):
    """What greetd does once its session worker answers: the session start-in-flight took is scheduled."""
    scheduled.append(cmd)
    log({"scheduled": True})


def reply(conn, request):
    kind = request["type"]
    with lock:
        if kind in counts:
            counts[kind] += 1
        count = counts.get(kind, 0)
    if kind == "create_session":
        if scheduled:
            return error("error", SCHEDULED)
        if SCENARIO == "bad-utf8" and count == 1:
            log({"sent": "an encoded surrogate"})
            return b'{"type":"auth_message","auth_message_type":"info","auth_message":"\xed\xa0\x80"}'
        if SCENARIO == "flood" and count == 1:
            return INFO
        if SCENARIO == "rebuild" and count == 1:
            return error("error", ALREADY)
        return {"type": "auth_message", "auth_message_type": "secret", "auth_message": "Password: "}
    if kind == "post_auth_message_response":
        if SCENARIO == "flood" and counts["create_session"] == 1:
            return INFO
        if SCENARIO == "drop-auth" and count == 1:
            drop(conn)
            return None
        if SCENARIO == "hold-auth":
            hold(kind)
        if SCENARIO == "late-auth":
            log({"late": kind})
            time.sleep(LATE)
            log({"answered late": kind})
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
        if SCENARIO == "start-in-flight" and count == 1:
            log({"start": "in flight"})
            threading.Timer(LATE, schedule, [request["cmd"]]).start()
            drop(conn)
            return None
        if SCENARIO == "start-unknown" and count == 1:
            scheduled.append(request["cmd"])
            drop(conn)
            return None
        return {"type": "success"}
    raise ValueError(kind)


def serve(conn):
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
        message = reply(conn, request)
        if message is None:
            return
        if isinstance(message, bytes):
            send_raw(conn, message)
        else:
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
        threading.Thread(target=serve, args=(conn,), daemon=True).start()


main()
