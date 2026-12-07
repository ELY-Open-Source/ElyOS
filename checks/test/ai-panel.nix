# Boots ely.desktop with a local and a cloud provider served by loopback stubs and checks the ai-panel: streaming, destination labels, the keyring key, errors and retry, "local only", `ask`, and that the key leaks nowhere.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit self;
    user = "alice";
  };
  ports = {
    ollama = 8401;
    remote = 8402;
  };
  key = "ely-test-key-5c1e9a7d";
  keyFile = pkgs.writeText "ai-panel-test-key" key;
  # An OpenAI-compatible chat completions stub. POST /control/mode sets how the next request is answered: full, hold (first chunk, then wait for
  # /control/release or the client hanging up), hold-drop (as hold, then reset the connection), drop (first chunk, then reset), 401.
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
            with STATE.lock:
                STATE.requests += 1
                STATE.authorization.append(self.headers.get("Authorization"))
                STATE.messages.append(request["messages"])
                mode, STATE.mode = STATE.mode, "full"
            print(f"chat completion #{STATE.requests}: mode {mode}, model {request['model']}, stream {request['stream']}", flush=True)
            if mode == "401":
                self.reply(401, json.dumps({"error": {"message": "invalid key"}}))
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.event(FIRST)
            if mode == "drop":
                self.reset()
                return
            if mode in ("hold", "hold-drop"):
                if not self.wait_for_release():
                    with STATE.lock:
                        STATE.disconnects += 1
                    print("client hung up while held", flush=True)
                    return
                if mode == "hold-drop":
                    self.reset()
                    return
            for part in REST:
                self.event(part)
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()

        def event(self, text):
            chunk = {"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]}
            self.wfile.write(f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()

        def wait_for_release(self):
            while True:
                ready, _, _ = select.select([self.connection, STATE.release_read], [], [])
                if STATE.release_read in ready:
                    os.read(STATE.release_read, 1)
                    return True
                if self.connection.recv(1, socket.MSG_PEEK) == b"":
                    return False

        def reset(self):
            # Closing with a zero linger time sends RST: the stream breaks off mid-reply.
            self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            self.close_connection = True


    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ai-panel";
    nodes.machine = {
      imports = [ desktop.node ];
      ely.desktop.ai = {
        enable = true;
        providers = {
          ollama = {
            kind = "local";
            endpoint = "http://127.0.0.1:${toString ports.ollama}/v1";
            model = "qwen2.5";
          };
          remote = {
            kind = "cloud";
            endpoint = "http://127.0.0.1:${toString ports.remote}/v1/";
            model = "cloud-large";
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
    testScript = ''
      import json

      ${desktop.pythonHelpers}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      QS = "${lib.getExe' pkgs.quickshell "qs"}"
      CURL = "${lib.getExe pkgs.curl}"
      KEY = "${key}"
      KEY_FILE = "${keyFile}"
      PORTS = {"ollama": ${toString ports.ollama}, "remote": ${toString ports.remote}}
      FIRST = "第一段"
      FULL = "第一段第二段。"
      LOCAL = STRINGS["common.ai.mode.local"]
      CLOUD = STRINGS["common.ai.mode.cloud"]

      def fill(key, **args):
          text = STRINGS[key]
          for name, value in args.items():
              text = text.replace("{" + name + "}", value)
          return text

      def via(mode, model):
          return fill("ai.message.via", mode=mode, model=model)

      def one_line(output):
          assert output.endswith("\n") and output.count("\n") == 1, repr(output)
          return output[:-1]

      # Quickshell 0.3.2 `qs ipc` exits 0 even for a missing target or function and reports it on stderr, so stderr is part of the checked output.
      def ipc_command(*args):
          return user_shell(" ".join([QS, "ipc", "call", "ai-panel", *[shlex.quote(arg) for arg in args]]) + " 2>&1")

      def ipc_void(*args):
          output = machine.succeed(ipc_command(*args))
          assert output == "", repr(output)

      def state():
          return json.loads(one_line(machine.succeed(ipc_command("state"))))

      # On a timeout the shell's log and the stubs' journals show what happened in between.
      def wait_state(predicate):
          try:
              output = wait_for_output(machine, ipc_command("state"), lambda output: predicate(json.loads(one_line(output))))
          except AssertionError:
              machine.log(machine.execute(user_shell(f"{QS} log 2>&1"))[1])
              machine.log(machine.execute("journalctl --no-pager -o cat -u ai-stub-ollama -u ai-stub-remote")[1])
              raise
          found = json.loads(one_line(output))
          machine.log(f"ai-panel state: {json.dumps(found, ensure_ascii=False)}")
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

      def panel_origin():
          layers = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          found = [(layer["x"], layer["y"]) for monitor in layers.values() for level in monitor["levels"].values() for layer in level if layer["namespace"] == "ely-ai-panel"]
          assert len(found) == 1, layers
          return found[0]

      # A real click: Hyprland warps the pointer onto the control's centre, then QEMU presses and releases the left button.
      def click(name):
          wait_state(lambda found: found["settled"])
          x, y, width, height = (float(value) for value in one_line(machine.succeed(ipc_command("rect", name))).split())
          left, top = panel_origin()
          target = f"hl.dsp.cursor.move({{ x = {round(left + x + width / 2)}, y = {round(top + y + height / 2)} }})"
          reply = machine.succeed(user_shell(f"hyprctl -i 0 dispatch {shlex.quote(target)}")).strip()
          assert reply == "ok", f"{target}: {reply}"
          machine.send_monitor_command("mouse_button 1")
          machine.send_monitor_command("mouse_button 0")

      def layers():
          return machine.succeed(user_shell("hyprctl -i 0 layers"))

      def cmdline(pid):
          return machine.succeed(f"cat /proc/{pid}/cmdline").replace("\0", " ")

      start_all()
      for name in PORTS:
          machine.wait_for_unit(f"ai-stub-{name}.service")
          machine.wait_until_succeeds(f"{CURL} -sSf http://127.0.0.1:{PORTS[name]}/control/state", timeout=60)
      wait_for_shell(machine)

      with subtest("Opening through IPC maps the ely-ai-panel layer and sets PanelState.aiPanelOpen"):
          assert "namespace: ely-ai-panel" not in layers()
          found = state()
          assert found["aiPanelOpen"] is False and found["selected"] == "ollama" and found["mode"] == "local", found
          ipc_void("open")
          machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-ai-panel'", timeout=60)
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])

      with subtest("A local reply streams: the first chunk shows with the local label while the stub holds, then the whole text"):
          answer_next("ollama", "hold")
          click("input")
          wait_state(lambda found: found["inputFocused"])
          machine.send_chars("hello\n")
          found = wait_state(lambda found: len(found["messages"]) == 2 and last(found)["body"] == FIRST)
          assert found["messages"][0]["author"] == "user" and found["messages"][0]["body"] == "hello", found
          reply = last(found)
          assert reply["phase"] == "streaming" and reply["mode"] == "local" and reply["via"] == via(LOCAL, "qwen2.5"), reply
          assert found["busy"] is True, found
          stub("ollama", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert last(found)["body"] == FULL and last(found)["via"] == via(LOCAL, "qwen2.5") and found["busy"] is False, found
          seen = stub_state("ollama")
          assert seen["requests"] == 1 and seen["authorization"] == [None], seen
          assert seen["messages"][-1] == [{"role": "user", "content": "hello"}], seen

      with subtest("Choosing the cloud provider in the drop-down switches the mode"):
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          found = wait_state(lambda found: found["selected"] == "remote" and not found["menuOpen"])
          assert found["mode"] == "cloud" and found["modeText"] == CLOUD, found

      with subtest("Without a key in the keyring a cloud request ends in ai.error.no_key"):
          machine.succeed(user_shell("printf %s ely-test | gnome-keyring-daemon --unlock > /dev/null"))
          machine.succeed(user_shell("gnome-keyring-daemon --start --components=secrets > /dev/null"))
          ipc_void("ask", "no key")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          reply = last(found)
          assert reply["error"] == fill("ai.error.no_key", provider="remote"), reply
          assert reply["via"] == via(CLOUD, "cloud-large") and reply["body"] == "", reply
          assert stub_state("remote")["requests"] == 0

      with subtest("With the key stored, the cloud request carries it as the bearer token and the reply is labelled cloud"):
          machine.succeed(user_shell(f"secret-tool store --label='ElyOS AI remote' ely-ai-provider remote < {KEY_FILE}"))
          ipc_void("ask", "cloud question")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          reply = last(found)
          assert reply["body"] == FULL and reply["mode"] == "cloud" and reply["via"] == via(CLOUD, "cloud-large"), reply
          seen = stub_state("remote")
          assert seen["requests"] == 1 and seen["authorization"] == [f"Bearer {KEY}"], seen
          # The no_key error block is not conversation: the model sees the earlier exchange and the new question only.
          assert seen["messages"][-1] == [
              {"role": "user", "content": "hello"},
              {"role": "assistant", "content": FULL},
              {"role": "user", "content": "no key"},
              {"role": "user", "content": "cloud question"},
          ], seen

      with subtest("A 401 from the cloud provider reads as ai.error.auth"):
          answer_next("remote", "401")
          ipc_void("ask", "rejected")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          assert last(found)["error"] == fill("ai.error.auth", provider="remote"), last(found)
          assert stub_state("remote")["requests"] == 2

      with subtest("Turning on local only during a cloud stream aborts it, keeps its text and cloud label with ai.stopped, then selects local"):
          answer_next("remote", "hold")
          ipc_void("ask", "long cloud answer")
          found = wait_state(lambda found: last(found)["body"] == FIRST)
          assert last(found)["mode"] == "cloud" and found["mode"] == "cloud", found
          held = stub_state("remote")
          for pid in machine.succeed("pgrep -u alice -x curl").split():
              line = cmdline(pid)
              machine.log(f"curl {pid}: {line}")
              assert KEY not in line, line
          click("localOnly")
          seen = wait_stub("remote", lambda seen: seen["disconnects"] == held["disconnects"] + 1)
          assert seen["requests"] == held["requests"], seen
          found = wait_state(lambda found: found["localOnly"] and not found["busy"])
          reply = last(found)
          assert reply["phase"] == "stopped" and reply["body"] == FIRST and reply["stopped"] == STRINGS["ai.stopped"], reply
          assert reply["mode"] == "cloud" and reply["via"] == via(CLOUD, "cloud-large"), reply
          assert found["selected"] == "ollama" and found["mode"] == "local" and found["modeText"] == LOCAL, found

      with subtest("With local only on nothing goes to the cloud: its menu entry does nothing and every path asks the local provider"):
          before = stub_state("remote")["requests"]
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:remote")
          found = state()
          assert found["selected"] == "ollama", found
          machine.send_key("esc")
          wait_state(lambda found: not found["menuOpen"])
          local_before = stub_state("ollama")["requests"]
          ipc_void("ask", "stay local")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert last(found)["mode"] == "local" and last(found)["via"] == via(LOCAL, "qwen2.5"), last(found)
          assert stub_state("ollama")["requests"] == local_before + 1
          assert stub_state("remote")["requests"] == before

      with subtest("A stream that breaks off reads as ai.error.interrupted; clicking retry asks again and succeeds"):
          answer_next("ollama", "drop")
          ipc_void("ask", "fragile")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          reply = last(found)
          assert reply["error"] == STRINGS["ai.error.interrupted"] and reply["body"] == FIRST and reply["via"] == via(LOCAL, "qwen2.5"), reply
          count = len(found["messages"])
          requests = stub_state("ollama")["requests"]
          click("errorRetry")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          assert len(found["messages"]) == count and last(found)["body"] == FULL, found
          seen = stub_state("ollama")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "fragile"}, seen

      with subtest("An error while the panel is closed sets AiState.unseenError until the panel opens"):
          answer_next("ollama", "hold-drop")
          ipc_void("ask", "while away")
          wait_state(lambda found: last(found)["body"] == FIRST)
          ipc_void("close")
          wait_state(lambda found: not found["aiPanelOpen"])
          stub("ollama", "POST", "/control/release")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          assert found["unseenError"] is True and last(found)["error"] == STRINGS["ai.error.interrupted"], found
          ipc_void("open")
          found = wait_state(lambda found: found["aiPanelOpen"])
          assert found["unseenError"] is False, found

      with subtest("ask with the panel closed opens it and sends the text"):
          ipc_void("close")
          wait_state(lambda found: not found["aiPanelOpen"] and not found["settled"])
          machine.wait_until_fails(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-ai-panel'", timeout=60)
          requests = stub_state("ollama")["requests"]
          ipc_void("ask", "from the launcher")
          found = wait_state(lambda found: found["aiPanelOpen"] and last(found)["phase"] == "done")
          assert found["messages"][-2] == {"author": "user", "body": "from the launcher", "phase": "done", "mode": "", "via": "", "stopped": "", "error": ""}, found
          seen = stub_state("ollama")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "from the launcher"}, seen

      with subtest("Screenshot: one question and answer with its destination label"):
          click("input")
          wait_state(lambda found: found["inputFocused"])
          machine.send_key("ctrl-l")
          wait_state(lambda found: found["messages"] == [])
          ipc_void("ask", "hello")
          wait_state(lambda found: len(found["messages"]) == 2 and last(found)["phase"] == "done" and found["settled"])
          output = machine.succeed(user_shell(f"{QS} ipc call background toggle 2>&1"))
          assert output == "", repr(output)
          left, top = panel_origin()
          reply = machine.succeed(user_shell("hyprctl -i 0 dispatch " + shlex.quote(f"hl.dsp.cursor.move({{ x = {left // 2}, y = {top + 300} }})"))).strip()
          assert reply == "ok", reply
          machine.screenshot("ai-panel")

      with subtest("The key appears neither in the journal nor on the shell's command line"):
          journal = machine.succeed("journalctl --no-pager -o cat")
          assert KEY not in journal, "the key is in the journal"
          for pid in machine.succeed(QUICKSHELL).split():
              line = cmdline(pid)
              machine.log(f"quickshell {pid}: {line}")
              assert KEY not in line, line
    '';
  }
else
  null
