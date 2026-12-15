# Boots ely.desktop with two local providers and a cloud one served by loopback stubs and checks the ai-panel: streaming, destination labels, the keyring key,
# errors and retry, "local only" on every path, `ask`, scrolling, no exclusive zone, and that neither the key nor the conversation reaches a log.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  ports = {
    local = 8401;
    remote = 8402;
  };
  key = "ely-test-key-5c1e9a7d";
  keyFile = pkgs.writeText "ai-panel-test-key" key;
  # An OpenAI-compatible chat completions stub. POST /control/mode sets how the next request is answered:
  # full; hold (first chunk, then wait for /control/release or the client hanging up); hold-drop (as hold, then reset the connection);
  # drop (first chunk, then reset); linger (everything and [DONE], then keep the connection open until the client hangs up);
  # multiline (the first event's JSON over one data line per JSON line); long-hold (sixty paragraphs, then as hold, then sixty more);
  # 401, leak-error and leak-bad (an HTTP 401 body, an error event, a data line that is not JSON, each echoing the Authorization header and the last user message);
  # crlf-hold (as hold, every line ending in CRLF); auth-sse (HTTP 401 with an event-stream body: an error event, then [DONE]); http-done (HTTP 500 whose body is [DONE]);
  # cut-done (first chunk, then "data: [DONE]" with no line end, then reset); null (an event whose data is null, then wait for the client to hang up);
  # bom-hold (as hold, the body starting with a byte order mark); pings (fifty thousand ": ping" comment lines, then as linger);
  # wide-pings (as pings, with 560000 ": 保活" lines: 5040000 bytes, 2800000 characters);
  # latin1-long (a header value with the ISO-8859-1 byte E9, the first chunk, then a data value of 1048577 bytes that never ends, until the client hangs up);
  # bad-line (the first chunk, then a data line whose value is the byte FF, with no blank line after it, until the client hangs up).
  stub = pkgs.writers.writePython3 "ai-stub" { flakeIgnore = [ "E501" ]; } ''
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
            self.curlrc = []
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
                body = json.dumps({"requests": STATE.requests, "authorization": STATE.authorization, "curlrc": STATE.curlrc, "messages": STATE.messages, "disconnects": STATE.disconnects})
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
                STATE.curlrc.append(self.headers.get("X-Ely-Curlrc"))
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
                self.send("data: " + "a" * 1048577)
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
            return {"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]}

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
  '';
  # A user curlrc that would change every request it reaches: an extra header, and a trace of the whole exchange including the Authorization header.
  curlrc = pkgs.writeText "curlrc" ''
    header = "X-Ely-Curlrc: loaded"
    trace-ascii = "/tmp/ely-curl-trace"
  '';
  # A curl that is slow to exit: on SIGTERM it stops the real curl, then holds its own exit until a line is written to /tmp/ely-curl-gate.
  gatedCurl = "${pkgs.writeShellScript "curl-gated" ''
    trap 'kill -TERM "$pid"; wait "$pid"; read -r _ < /tmp/ely-curl-gate; exit 143' TERM
    ${lib.getExe pkgs.curl} "$@" 0<&0 &
    pid=$!
    wait "$pid"
  ''}";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ai-panel";
    nodes.machine = {
      imports = [ desktop.node ];
      ely.desktop.ai = {
        enable = true;
        # llama comes first in name order, ollama is the default: "local only" must select the first local provider, not the default.
        defaultProvider = "ollama";
        providers = {
          llama = {
            kind = "local";
            endpoint = "http://127.0.0.1:${toString ports.local}/v1";
            model = "llama3";
          };
          ollama = {
            kind = "local";
            endpoint = "http://127.0.0.1:${toString ports.local}/v1";
            model = "qwen2.5";
          };
          remote = {
            kind = "cloud";
            endpoint = "http://127.0.0.1:${toString ports.remote}/v1/";
            model = "cloud-large";
          };
        };
      };
      specialisation = {
        keyringHangs.configuration.ely.desktop.ai.secretTool =
          "${pkgs.writeShellScript "secret-tool-hangs" "exec sleep 600"}";
        keyringMissing.configuration.ely.desktop.ai.secretTool = "/nonexistent/secret-tool";
        # The gated curl, with a small receive limit: replies here are a few hundred characters, the pings mode is far more.
        curlGated.configuration.ely.desktop.ai.receiveLimit = 4096;
        curlGated.configuration.ely.desktop.ai.curl = gatedCurl;
        # The gated curl with the cloud provider alone, so "local only" leaves no provider to send to.
        cloudOnlyGated.configuration.ely.desktop.ai = {
          curl = gatedCurl;
          defaultProvider = lib.mkForce "remote";
          providers = lib.mkForce {
            remote = {
              kind = "cloud";
              endpoint = "http://127.0.0.1:${toString ports.remote}/v1/";
              model = "cloud-large";
            };
          };
        };
      };
      systemd.services = lib.mapAttrs' (
        name: port:
        lib.nameValuePair "ai-stub-${name}" {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${stub} ${toString port}";
        }
      ) ports;
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import time

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}
      ${desktop.motionHelpers (lib.getExe pkgs.nodejs)}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      TOKENS = json.load(open("${../../design/tokens.json}"))
      FRAME = TOKENS["size"]["frame"]["thickness"]
      RADIUS = TOKENS["radius"]["frame"]
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      CURL = "${lib.getExe pkgs.curl}"
      KEY = "${key}"
      KEY_FILE = "${keyFile}"
      CURLRC = "${curlrc}"
      PORTS = {"local": ${toString ports.local}, "remote": ${toString ports.remote}}
      FIRST = "第一段"
      FULL = "第一段第二段。"
      LONG = "".join(f"第{i}行\n\n" for i in range(1, 61))
      LONG_FULL = LONG + "".join(f"后{i}行\n\n" for i in range(1, 61))
      # Appears in every question whose handling could leak it into a log.
      SECRET_TOPIC = "zebra-7781"
      LOCAL = STRINGS["common.ai.mode.local"]
      CLOUD = STRINGS["common.ai.mode.cloud"]

      def fill(key, **args):
          text = STRINGS[key]
          for name, value in args.items():
              text = text.replace("{" + name + "}", value)
          return text

      def via(mode, model):
          return fill("ai.message.via", mode=mode, model=model)

      def ai_command(*args):
          return ipc_command("ai-panel", *args)

      def ai_void(*args):
          ipc_void("ai-panel", *args)

      def state():
          return json.loads(ipc("ai-panel", "state"))

      def shell_log():
          return machine.succeed(user_shell(f"{QS} log 2>&1"))

      # On a timeout the shell's log and the stubs' journals show what happened in between.
      def wait_state(predicate, timeout=60):
          try:
              output = wait_for_output(machine, ai_command("state"), lambda output: predicate(json.loads(one_line(output))), timeout)
          except AssertionError:
              machine.log(machine.execute(user_shell(f"{QS} log 2>&1"))[1])
              machine.log(machine.execute("journalctl --no-pager -o cat -u ai-stub-local -u ai-stub-remote")[1])
              raise
          found = json.loads(one_line(output))
          machine.log(f"ai-panel state: {json.dumps({**found, 'trace': found['trace'][-6:]}, ensure_ascii=False)[:3000]}")
          return found

      def last(found):
          return found["messages"][-1]

      def stub(name, method, path, body=None):
          data = "" if body is None else f" --data-raw {shlex.quote(body)}"
          return machine.succeed(f"{CURL} -sSf -X {method}{data} http://127.0.0.1:{PORTS[name]}{path}")

      def stub_state(name):
          return json.loads(stub(name, "GET", "/control/state"))

      def answer_next(name, mode):
          stub(name, "POST", "/control/mode", mode)

      def wait_stub(name, predicate):
          return json.loads(wait_for_output(machine, f"{CURL} -sSf http://127.0.0.1:{PORTS[name]}/control/state", lambda output: predicate(json.loads(output))))

      def hypr(command):
          return machine.succeed(user_shell(f"hyprctl -i 0 {command}"))

      ${builtins.readFile ./lib/ai-panel-popout.py}

      def type_line(text):
          click("input")
          wait_state(lambda found: found["inputFocused"])
          machine.send_chars(text + "\n")

      def reserved():
          return [monitor["reserved"] for monitor in json.loads(hypr("-j monitors"))]

      def cmdline(pid):
          return machine.succeed(f"cat /proc/{pid}/cmdline").replace("\0", " ")

      def restart_shell(specialisation, selected="ollama"):
          machine.succeed(f"{BASE}/specialisation/{specialisation}/bin/switch-to-configuration test")
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          reply = hypr(f"dispatch {shlex.quote('hl.dsp.exec_cmd(\"/run/current-system/sw/bin/ely-shell\")')}").strip()
          assert reply == "ok", reply
          wait_state(lambda found: found["selected"] == selected)

      start_all()
      for name in PORTS:
          machine.wait_for_unit(f"ai-stub-{name}.service")
          machine.wait_until_succeeds(f"{CURL} -sSf http://127.0.0.1:{PORTS[name]}/control/state", timeout=60)
      wait_for_shell(machine)
      BASE = machine.succeed("readlink -f /run/current-system").strip()
      machine.succeed(f"install -o alice -m 600 {CURLRC} /home/alice/.curlrc")

      with subtest("Opening through IPC sets PanelState.aiPanelOpen and shows the ai-panel in the bar's popout under the AI entry, pinned, reserving no screen space (T34)"):
          before = reserved()
          found = state()
          assert found["aiPanelOpen"] is False and found["selected"] == "ollama" and found["mode"] == "local", found
          assert bar_state()["popout"]["item"] == "", bar_state()["popout"]
          ai_void("open")
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])
          found = bar_state()
          check_placed(found["popout"], found["rects"]["ai"])
          assert reserved() == before, (before, reserved())

      with subtest("Hovering the AI entry opens nothing; clicking it grows the ai-panel from the bar in one motion, never drawing back; clicking it again closes it (T34, D26)"):
          ai_void("close")
          wait_state(lambda found: not found["aiPanelOpen"])
          wait_bar(lambda found: found["popout"]["item"] == "")
          entry = bar_state()["rects"]["ai"]
          pointer_at(round(entry["x"] + entry["width"] / 2), round(entry["y"] + entry["height"] / 2))
          time.sleep((TOKENS["motion"]["duration"]["tooltipDelay"] + 500) / 1000)
          popout = bar_state()["popout"]
          assert (popout["shown"], popout["engaged"], popout["item"]) == (False, False, ""), popout
          start = len(shell_log())
          machine.send_monitor_command("mouse_button 1")
          machine.send_monitor_command("mouse_button 0")
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])
          found = bar_state()
          check_placed(found["popout"], found["rects"]["ai"])
          log = shell_log()[start:]
          motions = popout_motions(log)
          machine.log(f"popout motions after the click: {motions}")
          # One motion from the click until settled: no interruption, no close or second open.
          assert [motion[:2] for motion in motions] == [("open", "ended")], motions
          starts = re.findall(r"bar: popout open motion starts from (\{[^}]*\})", log)
          assert len(starts) == 1, starts
          frames = motions[0][2]
          rect = found["popout"]["rect"]
          assert json.loads(starts[0])["reach"] == 0 and all(frame[2:] == [rect["x"], rect["x"] + rect["width"]] for frame in frames), (starts, frames)
          assert frames[-1][1] == rect["height"], (frames[-1], rect)
          check_growth([frame[1] for frame in frames], 0, rect["height"])
          machine.send_monitor_command("mouse_button 1")
          machine.send_monitor_command("mouse_button 0")
          wait_state(lambda found: not found["aiPanelOpen"])
          wait_bar(lambda found: not found["popout"]["shown"])
          ai_void("open")
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])

      with subtest("A local reply streams: the first chunk shows with the local label while the stub holds, then the whole text; the user's curlrc is not read"):
          answer_next("local", "hold")
          type_line("hello")
          found = wait_state(lambda found: len(found["messages"]) == 2 and last(found)["body"] == FIRST)
          assert found["messages"][0]["author"] == "user" and found["messages"][0]["body"] == "hello", found
          reply = last(found)
          assert reply["phase"] == "streaming" and reply["mode"] == "local" and reply["via"] == via(LOCAL, "qwen2.5"), reply
          assert found["busy"] is True, found
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert last(found)["body"] == FULL and last(found)["via"] == via(LOCAL, "qwen2.5") and found["busy"] is False, found
          seen = stub_state("local")
          assert seen["requests"] == 1 and seen["authorization"] == [None] and seen["curlrc"] == [None], seen
          assert seen["messages"][-1] == [{"role": "user", "content": "hello"}], seen
          machine.fail("test -e /tmp/ely-curl-trace")

      with subtest("The reply ends at [DONE] even when the server keeps the connection open"):
          answer_next("local", "linger")
          ai_void("ask", "linger")
          found = wait_state(lambda found: last(found)["phase"] == "done" and not found["busy"])
          assert last(found)["body"] == FULL, last(found)
          wait_stub("local", lambda seen: seen["disconnects"] == 1)

      with subtest("An event whose JSON spans several data lines is one chunk"):
          answer_next("local", "multiline")
          ai_void("ask", "multiline")
          found = wait_state(lambda found: last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "done" and last(found)["body"] == FULL, last(found)

      with subtest("A CRLF stream shows its first chunk while the server holds the rest"):
          answer_next("local", "crlf-hold")
          ai_void("ask", "crlf")
          found = wait_state(lambda found: last(found)["body"] == FIRST)
          assert last(found)["phase"] == "streaming" and found["busy"] is True, found
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "done" and last(found)["body"] == FULL, last(found)

      with subtest("A body that starts with a byte order mark shows its first chunk while the server holds the rest"):
          answer_next("local", "bom-hold")
          ai_void("ask", "bom")
          found = wait_state(lambda found: last(found)["body"] == FIRST)
          assert last(found)["phase"] == "streaming" and found["busy"] is True, found
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "done" and last(found)["body"] == FULL, last(found)

      with subtest("Fifty thousand keep-alive comments under the receive limit, then the reply shows in full"):
          answer_next("local", "pings")
          ai_void("ask", "pings")
          found = wait_state(lambda found: last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "done" and last(found)["body"] == FULL, last(found)

      with subtest("Keep-alive comments of more than 4 MiB in UTF-8, though fewer than 4 Mi characters, end in ai.error.interrupted"):
          answer_next("local", "wide-pings")
          ai_void("ask", "wide pings")
          found = wait_state(lambda found: not found["busy"] and last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "error" and last(found)["error"] == STRINGS["ai.error.interrupted"] and last(found)["body"] == "", last(found)

      with subtest("A header that is not UTF-8, then an unfinished data value one byte past the event limit, ends in ai.error.interrupted"):
          answer_next("local", "latin1-long")
          ai_void("ask", "latin1 header")
          found = wait_state(lambda found: not found["busy"] and last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "error" and last(found)["error"] == STRINGS["ai.error.interrupted"] and last(found)["body"] == FIRST, last(found)

      with subtest("A data line that is not UTF-8 ends in ai.error.interrupted at its line end, while the server holds the stream open"):
          answer_next("local", "bad-line")
          ai_void("ask", "bad line")
          found = wait_state(lambda found: not found["busy"] and last(found)["phase"] in ("done", "error"))
          assert last(found)["phase"] == "error" and last(found)["error"] == STRINGS["ai.error.interrupted"] and last(found)["body"] == FIRST, last(found)

      with subtest("A stream cut inside its [DONE] event, and an event whose data is null, end in ai.error.interrupted"):
          for mode, body in [("cut-done", FIRST), ("null", "")]:
              answer_next("local", mode)
              ai_void("ask", mode)
              found = wait_state(lambda found: last(found)["phase"] in ("done", "error") and not found["busy"])
              assert last(found)["phase"] == "error" and last(found)["error"] == STRINGS["ai.error.interrupted"] and last(found)["body"] == body, (mode, last(found))

      with subtest("The HTTP status decides before the body: a 401 event stream is ai.error.auth, a 500 whose body is [DONE] is ai.error.http"):
          for mode, error in [("auth-sse", fill("ai.error.auth", provider="ollama")), ("http-done", fill("ai.error.http", status="500"))]:
              answer_next("local", mode)
              ai_void("ask", mode)
              found = wait_state(lambda found: last(found)["phase"] in ("done", "error") and not found["busy"])
              assert last(found)["phase"] == "error" and last(found)["error"] == error and last(found)["body"] == "", (mode, last(found))

      with subtest("Scrolling up while a reply streams stops following; later chunks do not pull the view down"):
          answer_next("local", "long-hold")
          ai_void("ask", "long")
          wait_state(lambda found: last(found)["body"] == LONG and found["atEnd"] and found["follow"])
          pointer_at(*control_centre("messages"))
          # Five wheel notches up (QEMU's mouse_move dz > 0); the rest of the reply is released right after them.
          for _ in range(5):
              machine.send_monitor_command("mouse_move 0 0 1")
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] == "done" and not found["moving"])
          assert last(found)["body"] == LONG_FULL, last(found)
          assert found["follow"] is False and found["atEnd"] is False, found
          click("toBottom")
          wait_state(lambda found: found["atEnd"] and found["follow"])

      with subtest("Choosing the cloud provider in the drop-down switches the mode"):
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          found = wait_state(lambda found: found["selected"] == "remote" and not found["menuOpen"])
          assert found["mode"] == "cloud" and found["modeText"] == CLOUD, found

      with subtest("Without a key in the keyring a cloud request ends in ai.error.no_key"):
          machine.succeed(user_shell("printf %s ely-test | gnome-keyring-daemon --unlock > /dev/null"))
          machine.succeed(user_shell("gnome-keyring-daemon --start --components=secrets > /dev/null"))
          ai_void("ask", "no key")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          reply = last(found)
          assert reply["error"] == fill("ai.error.no_key", provider="remote"), reply
          assert reply["via"] == via(CLOUD, "cloud-large") and reply["body"] == "", reply
          assert stub_state("remote")["requests"] == 0

      with subtest("With the key stored, the cloud request carries it as the bearer token and the reply is labelled cloud"):
          machine.succeed(user_shell(f"secret-tool store --label='ElyOS AI remote' ely-ai-provider remote < {KEY_FILE}"))
          ai_void("ask", "cloud question")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          reply = last(found)
          assert reply["body"] == FULL and reply["mode"] == "cloud" and reply["via"] == via(CLOUD, "cloud-large"), reply
          seen = stub_state("remote")
          assert seen["requests"] == 1 and seen["authorization"] == [f"Bearer {KEY}"] and seen["curlrc"] == [None], seen
          # The no_key error block is not conversation: the model sees the earlier exchanges and the new question only.
          assert seen["messages"][-1][-2:] == [{"role": "user", "content": "no key"}, {"role": "user", "content": "cloud question"}], seen
          machine.fail("test -e /tmp/ely-curl-trace")

      with subtest("Errors that echo the key and the question reach the panel as error blocks, and neither reaches the shell's log"):
          for mode, error in [("401", fill("ai.error.auth", provider="remote")), ("leak-error", STRINGS["ai.error.interrupted"]), ("leak-bad", STRINGS["ai.error.interrupted"])]:
              answer_next("remote", mode)
              ai_void("ask", f"{mode} {SECRET_TOPIC}")
              found = wait_state(lambda found: last(found)["phase"] == "error")
              assert last(found)["error"] == error, (mode, last(found))
          log = shell_log()
          assert "ai-panel: " in log, log
          assert KEY not in log, "the key is in the shell's log"
          assert SECRET_TOPIC not in log and FIRST not in log, "conversation text is in the shell's log"

      with subtest("Turning on local only during a cloud stream: the cloud request is closed before the selection moves to the first local provider"):
          answer_next("remote", "hold")
          ai_void("ask", "long cloud answer")
          found = wait_state(lambda found: last(found)["body"] == FIRST)
          assert last(found)["mode"] == "cloud" and found["mode"] == "cloud", found
          held = stub_state("remote")
          traced = len(found["trace"])
          for pid in machine.succeed("pgrep -u alice -x curl").split():
              line = cmdline(pid)
              machine.log(f"curl {pid}: {line}")
              assert KEY not in line, line
          click("localOnly")
          found = wait_state(lambda found: found["localOnly"])
          assert not (found["busy"] and found["mode"] == "local"), found
          seen = wait_stub("remote", lambda seen: seen["disconnects"] == held["disconnects"] + 1)
          assert seen["requests"] == held["requests"], seen
          found = wait_state(lambda found: not found["busy"] and found["mode"] == "local")
          reply = last(found)
          assert reply["phase"] == "stopped" and reply["body"] == FIRST and reply["stopped"] == STRINGS["ai.stopped"], reply
          assert reply["mode"] == "cloud" and reply["via"] == via(CLOUD, "cloud-large"), reply
          assert found["selected"] == "llama" and found["modeText"] == LOCAL, found
          assert found["trace"][traced:] == ["finished:cloud", "select:llama"], found["trace"]

      with subtest("With local only on nothing goes to the cloud: retry, typing, ask and a suggestion all ask the local provider; the cloud entry does nothing"):
          cloud_requests = stub_state("remote")["requests"]
          local_requests = stub_state("local")["requests"]
          click("retry")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert last(found)["mode"] == "local" and last(found)["via"] == via(LOCAL, "llama3"), last(found)
          assert stub_state("local")["messages"][-1][-1] == {"role": "user", "content": "long cloud answer"}
          type_line("typed")
          found = wait_state(lambda found: last(found)["phase"] == "done" and found["messages"][-2]["body"] == "typed")
          assert last(found)["mode"] == "local", last(found)
          ai_void("ask", "stay local")
          found = wait_state(lambda found: last(found)["phase"] == "done" and found["messages"][-2]["body"] == "stay local")
          assert last(found)["mode"] == "local", last(found)
          machine.send_key("ctrl-l")
          wait_state(lambda found: found["messages"] == [])
          click("ai.suggestion.1")
          found = wait_state(lambda found: len(found["messages"]) == 2 and last(found)["phase"] == "done")
          assert found["messages"][0]["body"] == STRINGS["ai.suggestion.1"] and last(found)["mode"] == "local", found
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          assert state()["selected"] == "llama"
          machine.send_key("esc")
          wait_state(lambda found: not found["menuOpen"])
          assert stub_state("local")["requests"] == local_requests + 4
          assert stub_state("remote")["requests"] == cloud_requests

      with subtest("A stream that breaks off reads as ai.error.interrupted; clicking retry asks again and succeeds"):
          answer_next("local", "drop")
          ai_void("ask", "fragile")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          reply = last(found)
          assert reply["error"] == STRINGS["ai.error.interrupted"] and reply["body"] == FIRST and reply["via"] == via(LOCAL, "llama3"), reply
          count = len(found["messages"])
          requests = stub_state("local")["requests"]
          click("errorRetry")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert len(found["messages"]) == count and last(found)["body"] == FULL, found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "fragile"}, seen

      with subtest("An error while the panel is closed sets AiState.unseenError until the panel opens"):
          answer_next("local", "hold-drop")
          ai_void("ask", "while away")
          wait_state(lambda found: last(found)["body"] == FIRST)
          ai_void("close")
          wait_state(lambda found: not found["aiPanelOpen"])
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          assert found["unseenError"] is True and last(found)["error"] == STRINGS["ai.error.interrupted"], found
          ai_void("open")
          found = wait_state(lambda found: found["aiPanelOpen"])
          assert found["unseenError"] is False, found

      with subtest("ask with the panel closed opens it and sends the text"):
          ai_void("close")
          wait_state(lambda found: not found["aiPanelOpen"] and not found["settled"])
          wait_bar(lambda found: found["popout"]["item"] == "")
          requests = stub_state("local")["requests"]
          ai_void("ask", "from the launcher")
          found = wait_state(lambda found: found["aiPanelOpen"] and last(found)["phase"] == "done")
          assert found["messages"][-2] == {"author": "user", "body": "from the launcher", "phase": "done", "mode": "", "via": "", "stopped": "", "error": "", "actions": None}, found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "from the launcher"}, seen

      with subtest("Asking AI from the launcher reaches ai-panel in process, closes the launcher and sends the text"):
          ai_void("close")
          wait_state(lambda found: not found["aiPanelOpen"] and not found["settled"])
          wait_bar(lambda found: found["popout"]["item"] == "")
          requests = stub_state("local")["requests"]
          hypr(f"eval {shlex.quote('hl.config({ input = { repeat_delay = 2000 } })')}")
          ipc_void("launcher", "open")
          wait_ipc(lambda output: json.loads(output)["shown"] and json.loads(output)["settled"], "launcher", "state")
          machine.send_chars("?ask in process")
          wait_ipc(lambda output: json.loads(output)["query"] == "?ask in process", "launcher", "state")
          machine.send_key("ret")
          wait_ipc(lambda output: not json.loads(output)["shown"], "launcher", "state")
          found = wait_state(lambda found: found["aiPanelOpen"] and last(found)["phase"] == "done")
          assert found["messages"][-2] == {"author": "user", "body": "ask in process", "phase": "done", "mode": "", "via": "", "stopped": "", "error": "", "actions": None}, found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "ask in process"}, seen

      with subtest("Screenshot: one question and answer with its destination label"):
          click("localOnly")
          wait_state(lambda found: not found["localOnly"])
          click("input")
          wait_state(lambda found: found["inputFocused"])
          machine.send_key("ctrl-l")
          wait_state(lambda found: found["messages"] == [] and found["settled"])
          empty = bar_state()["popout"]["rect"]["height"]
          ai_void("ask", "hello")
          wait_state(lambda found: len(found["messages"]) == 2 and last(found)["phase"] == "done" and found["settled"])
          # As tall as its contents: the reply makes it taller (T34).
          grown = bar_state()["popout"]["rect"]["height"]
          assert empty < grown <= popout_bounds()["reach"], (empty, grown)
          output = machine.succeed(user_shell(f"{QS} ipc call background toggle 2>&1"))
          assert output == "", repr(output)
          left, top = panel_origin()
          pointer_at(left // 2, top + 300)
          machine.screenshot("ai-panel")

      with subtest("New chat shows only while the pointer or the keys are in the title row, a reply's copy and retry only while they are in that reply or the list scrolls (T34, docs/design.md 2.10)"):
          wait_state(lambda found: found["inputFocused"])
          wait_opacity("headerActions", 0)
          wait_opacity("actions", 0)
          pointer_at(*control_centre("provider"))
          wait_opacity("headerActions", 1)
          wait_opacity("actions", 0)
          pointer_at(*control_centre("via"))
          wait_opacity("actions", 1)
          wait_opacity("headerActions", 0)
          pointer_at(0, 300)
          wait_opacity("actions", 0)
          machine.send_key("shift-tab")
          wait_state(lambda found: not found["inputFocused"])
          wait_opacity("actions", 1)
          machine.send_key("tab")
          wait_state(lambda found: found["inputFocused"])
          wait_opacity("actions", 0)
          # While the list scrolls every reply shows its actions: wheel notches with the pointer at the middle of the list, where the tall question stays and neither reply can reach; each state read while the list moves holds every reply built, until two replies are seen.
          answer_next("local", "full")
          ai_void("ask", "问" * 1500)
          wait_state(lambda found: last(found)["phase"] == "done" and found["atEnd"] and found["settled"])
          x, y, _, h = (float(value) for value in ipc("ai-panel", "rect", "messages").split())
          left, top = panel_origin()
          pointer_at(round(left + x + 10), round(top + y + h / 2))
          wait_opacity("actions", 0)
          replies = lambda found: {i: message["actions"] for i, message in enumerate(found["messages"]) if message["actions"] is not None}
          seen: set[int] = set()
          reads = []
          # Send two notches per step so the flick outlasts su+qs IPC latency on loaded runners; if scrolling up misses reply 3, scroll back down to catch it while moving.
          for dz in (1, -1):
              for _ in range(40):
                  if len(seen) >= 2:
                      break
                  machine.send_monitor_command(f"mouse_move 0 0 {dz}")
                  machine.send_monitor_command(f"mouse_move 0 0 {dz}")
                  found = state()
                  reads.append((found["moving"], replies(found)))
                  if found["moving"]:
                      assert all(replies(found).values()), (reads, found)
                      seen |= replies(found).keys()
          machine.log(f"replies' actions while scrolling, as (moving, {{reply: shown}}): {reads}")
          assert len(seen) >= 2, (reads, state())
          found = wait_state(lambda found: not found["moving"] and not any(replies(found).values()))
          wait_opacity("actions", 0)
          if not found["atEnd"]:
              click("toBottom")
          wait_state(lambda found: found["atEnd"] and found["follow"])

      with subtest("The send button is color.focus; the provider menu is a small drawer of color.bg with radius.xxl from the selector's bottom edge, opening on the spring (T34, A3)"):
          send = control("send")
          picture = screenshot("send")
          assert near(pixel(picture, send["x"] + send["width"] / 2, send["y"] + 4), rgb("focus")), pixel(picture, send["x"] + send["width"] / 2, send["y"] + 4)
          logs: list[list[list[int]]] = []
          # D25: batches of 5 until rule 6 has 5 usable openings, at most 25.
          excluded = 0
          while True:
              for _ in range(5):
                  start = len(shell_log())
                  click("provider")
                  wait_state(lambda found: found["menuOpen"])
                  log = wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: "provider menu open motion ended" in log[start:])
                  found_frames = re.search(r"provider menu open motion ended at \d+; frames (\[.*\])", log[start:])
                  assert found_frames is not None, log[start:][-2000:]
                  logs.append(json.loads(found_frames.group(1)))
                  if len(logs) == 1:
                      menu, selector = control("providerMenu"), control("provider")
                      assert menu["y"] == selector["y"] + selector["height"], (menu, selector)
                      picture = screenshot("provider-menu")
                      bg = rgb("bg")
                      inside = pixel(picture, menu["x"] + menu["width"] - 17, menu["y"] + 17)
                      assert near(inside, bg), inside
                      # radius.xxl 16 at the bottom left corner: the diagonal pixel k = 3 is outside the curve, k = 5 inside (docs/design.md 17, A3).
                      corner = [pixel(picture, menu["x"] + k + 0.5, menu["y"] + menu["height"] - k - 0.5) for k in (3, 5)]
                      assert not near(corner[0], bg) and near(corner[1], bg), corner
                  start = len(shell_log())
                  machine.send_key("esc")
                  wait_state(lambda found: not found["menuOpen"])
                  wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: "provider menu close motion ended" in log[start:])
              verdict, total = judge(logs)
              machine.log(f"provider menu: batch {len(logs) // 5} excluded {total - excluded} of 5")
              excluded = total
              if verdict is not None or len(logs) >= 25:
                  break
          assert verdict is not None, f"fewer than 5 usable openings in {len(logs)}"
          assert verdict["failures"] == [], verdict

      def choose_remote():
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          wait_state(lambda found: found["selected"] == "remote" and not found["menuOpen"])

      def open_gate():
          machine.succeed("echo go > /tmp/ely-curl-gate")

      with subtest("A cloud reply that has ended stays in progress until curl has exited; local only switches after that"):
          machine.succeed("mkfifo -m 666 /tmp/ely-curl-gate")
          restart_shell("curlGated")
          ai_void("open")
          choose_remote()
          answer_next("remote", "linger")
          ai_void("ask", "gated end")
          wait_state(lambda found: last(found)["body"] == FULL)
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          found = state()
          assert found["busy"] is True and last(found)["phase"] == "streaming", found
          traced = len(found["trace"])
          click("localOnly")
          found = wait_state(lambda found: found["localOnly"])
          assert found["selected"] == "remote" and found["busy"] is True, found
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert found["selected"] == "llama" and last(found)["phase"] == "done" and last(found)["body"] == FULL, found
          assert found["trace"][traced:] == ["finished:cloud", "select:llama"], found["trace"]

      with subtest("ask during a cloud stream, then local only: the question waits for the cloud request to finish and goes to the first local provider"):
          click("localOnly")
          wait_state(lambda found: not found["localOnly"])
          choose_remote()
          answer_next("remote", "hold")
          ai_void("ask", "gated cloud")
          wait_state(lambda found: last(found)["body"] == FIRST)
          cloud_requests = stub_state("remote")["requests"]
          local_requests = stub_state("local")["requests"]
          answer_next("local", "linger")
          ai_void("ask", "after the switch")
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          found = state()
          assert found["busy"] is True and found["messages"][-2]["body"] == "gated cloud", found
          click("localOnly")
          found = wait_state(lambda found: found["localOnly"])
          assert found["selected"] == "remote" and found["busy"] is True, found
          open_gate()
          # The local reply lingers after [DONE] and goes through the same gated curl, so it too ends only once the gate opens.
          wait_state(lambda found: found["messages"][-2]["body"] == "after the switch" and last(found)["body"] == FULL)
          open_gate()
          found = wait_state(lambda found: not found["busy"] and found["messages"][-2]["body"] == "after the switch" and last(found)["phase"] in ("done", "error"))
          assert [message["body"] for message in found["messages"]].count("after the switch") == 1, found
          assert found["messages"][-3]["phase"] == "stopped" and found["selected"] == "llama", found
          assert last(found)["phase"] == "done" and last(found)["mode"] == "local" and last(found)["via"] == via(LOCAL, "llama3"), last(found)
          seen = stub_state("local")
          assert seen["requests"] == local_requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "after the switch"}, seen
          assert stub_state("remote")["requests"] == cloud_requests

      with subtest("ask, then a new chat, while a reply streams: once it finishes the conversation is empty and the question is never sent"):
          answer_next("local", "hold")
          ai_void("ask", "in progress")
          wait_state(lambda found: last(found)["body"] == FIRST)
          requests = stub_state("local")["requests"]
          ai_void("ask", "queued ask")
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          click("newChat")
          found = wait_state(lambda found: found["queued"][-1:] == ["clear"])
          assert found["busy"] is True and len(found["messages"]) > 0, found
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert found["messages"] == [], found
          seen = stub_state("local")
          assert seen["requests"] == requests and all(message["content"] != "queued ask" for messages in seen["messages"] for message in messages), seen

      with subtest("Two asks while a reply streams: once it finishes, both go out in order, each after the reply before it"):
          answer_next("local", "hold")
          ai_void("ask", "in progress")
          wait_state(lambda found: last(found)["body"] == FIRST)
          requests = stub_state("local")["requests"]
          answer_next("local", "linger")
          ai_void("ask", "first")
          ai_void("ask", "second")
          wait_state(lambda found: found["queued"] == ["send", "send"])
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          open_gate()
          # Each reply lingers after [DONE] and goes through the same gated curl, so it ends only once the gate opens.
          wait_state(lambda found: found["messages"][-2]["body"] == "first" and last(found)["body"] == FULL and found["queued"] == ["send"])
          answer_next("local", "linger")
          open_gate()
          wait_state(lambda found: found["messages"][-2]["body"] == "second" and last(found)["body"] == FULL and found["queued"] == [])
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert [(message["body"], message["phase"]) for message in found["messages"][-6:]] == [("in progress", "done"), (FIRST, "stopped"), ("first", "done"), (FULL, "done"), ("second", "done"), (FULL, "done")], found
          assert found["input"] == "", found
          seen = stub_state("local")
          assert seen["requests"] == requests + 2 and [messages[-1]["content"] for messages in seen["messages"][-2:]] == ["first", "second"], seen

      with subtest("A blank ask while a reply streams is ignored; the ask after it goes out"):
          answer_next("local", "hold")
          ai_void("ask", "in progress")
          wait_state(lambda found: last(found)["body"] == FIRST)
          requests = stub_state("local")["requests"]
          answer_next("local", "linger")
          ai_void("ask", "  ")
          ai_void("ask", "valid")
          wait_state(lambda found: found["queued"] == ["send"])
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          open_gate()
          # The reply lingers after [DONE] and goes through the same gated curl, so it ends only once the gate opens.
          wait_state(lambda found: found["messages"][-2]["body"] == "valid" and last(found)["body"] == FULL)
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert [(message["body"], message["phase"]) for message in found["messages"][-4:]] == [("in progress", "done"), (FIRST, "stopped"), ("valid", "done"), (FULL, "done")], found
          assert found["input"] == "" and found["queued"] == [], found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "valid"}, seen

      with subtest("A new chat, then ask, while a reply streams: once it finishes the conversation holds that question and its answer only"):
          answer_next("local", "hold")
          ai_void("ask", "in progress")
          wait_state(lambda found: last(found)["body"] == FIRST)
          requests = stub_state("local")["requests"]
          answer_next("local", "linger")
          click("newChat")
          wait_state(lambda found: found["queued"] == ["clear"])
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          ai_void("ask", "fresh question")
          wait_state(lambda found: found["queued"] == ["clear", "send"])
          open_gate()
          # The new reply lingers after [DONE] and goes through the same gated curl, so it too ends only once the gate opens.
          wait_state(lambda found: len(found["messages"]) == 2 and last(found)["body"] == FULL)
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert [(message["author"], message["body"], message["phase"]) for message in found["messages"]] == [("user", "fresh question", "done"), ("assistant", FULL, "done")], found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1] == [{"role": "user", "content": "fresh question"}], seen

      with subtest("A reply past the receive limit ends in ai.error.interrupted and the panel is no longer busy"):
          answer_next("local", "pings")
          ai_void("ask", "too much")
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert last(found)["phase"] == "error" and last(found)["error"] == STRINGS["ai.error.interrupted"], last(found)

      def asks_refused_after_local_only(draft):
          restart_shell("cloudOnlyGated", "remote")
          ai_void("open")
          answer_next("remote", "hold")
          ai_void("ask", "in progress")
          wait_state(lambda found: last(found)["body"] == FIRST)
          cloud_requests = stub_state("remote")["requests"]
          ai_void("ask", "first")
          ai_void("ask", "second")
          wait_state(lambda found: found["queued"] == ["send", "send"])
          machine.wait_until_fails("pgrep -u alice -x curl", timeout=60)
          if draft != "":
              click("input")
              wait_state(lambda found: found["inputFocused"])
              machine.send_chars(draft)
              wait_state(lambda found: found["input"] == draft)
          click("localOnly")
          wait_state(lambda found: found["localOnly"])
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert found["queued"] == [] and found["selected"] == "", found
          assert stub_state("remote")["requests"] == cloud_requests
          machine.fail("pgrep -u alice -x curl")
          return found

      with subtest("Asks refused once local only leaves no provider all wait in the input, in the order asked; the inactive send button keeps its tooltip"):
          found = asks_refused_after_local_only("")
          assert found["input"] == "first\nsecond" and found["unavailable"] == STRINGS["ai.error.no_local_provider"], found
          pointer_at(*control_centre("send"))
          wait_state(lambda found: found["sendTooltip"] == STRINGS["ai.send"])

      with subtest("Asks refused while the input holds a draft come before the draft"):
          found = asks_refused_after_local_only("draft")
          assert found["input"] == "first\nsecond\ndraft", found

      with subtest("A keyring that never answers ends the wait with ai.error.timeout and secret-tool is stopped"):
          restart_shell("keyringHangs")
          ai_void("open")
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          wait_state(lambda found: found["selected"] == "remote")
          requests = stub_state("remote")["requests"]
          ai_void("ask", "hanging keyring")
          wait_state(lambda found: last(found)["phase"] == "waiting")
          machine.succeed("pgrep -u alice -x sleep")
          found = wait_state(lambda found: last(found)["phase"] == "error", timeout=120)
          assert last(found)["error"] == STRINGS["ai.error.timeout"] and found["busy"] is False, found
          machine.wait_until_fails("pgrep -u alice -x sleep", timeout=60)
          assert stub_state("remote")["requests"] == requests

      with subtest("A secret-tool that cannot start ends the wait with ai.error.no_key"):
          restart_shell("keyringMissing")
          ai_void("open")
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          wait_state(lambda found: found["selected"] == "remote")
          ai_void("ask", "missing keyring")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          assert last(found)["error"] == fill("ai.error.no_key", provider="remote") and found["busy"] is False, found

      with subtest("Neither the key nor the conversation is in the journal or on the shell's command line"):
          journal = machine.succeed("journalctl --no-pager -o cat")
          assert KEY not in journal, "the key is in the journal"
          assert SECRET_TOPIC not in journal and FIRST not in journal, "conversation text is in the journal"
          for pid in machine.succeed(QUICKSHELL).split():
              line = cmdline(pid)
              machine.log(f"quickshell {pid}: {line}")
              assert KEY not in line, line
          machine.fail("test -e /tmp/ely-curl-trace")
      assert_shell_kept(machine)
    '';
  }
else
  null
