# Boots ely.desktop and elyd with loopback provider stubs and checks the ai-panel through elyd (T50): streaming, labels, the built-in model, keys, errors, retry, "local only", `ask`, scrolling, no leaks.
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
  # The provider stand-in; its modes are in its docstring.
  stub = pkgs.writers.writePython3 "ai-stub" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./lib/ai-stub.py
  );
  # The bridge holding each done or failed line (marking /tmp/ely-bridge-held) until a line is written to /tmp/ely-bridge-gate.
  gatedBridge = "${pkgs.writeShellScript "bridge-gated" ''
    ${
      lib.getExe' self.packages.${pkgs.stdenv.hostPlatform.system}.elyd "ely-shell-bridge"
    } | while IFS= read -r line; do
      case $line in
        '{"done":'* | '{"failed":'*)
          : > /tmp/ely-bridge-held
          read -r _ < /tmp/ely-bridge-gate
          rm /tmp/ely-bridge-held
          ;;
      esac
      printf '%s\n' "$line"
    done
  ''}";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ai-panel";
    nodes.machine = {
      imports = [ desktop.node ];
      ely = {
        kernel.enable = true;
        # llama comes first in name order, ollama is the default: "local only" must select the first local provider, not the default.
        desktop.ai.defaultProvider = "ollama";
        ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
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
      };
      # elyd's own chat model would otherwise write until its context is full.
      services.llama-cpp.settings.n-predict = 16;
      specialisation = {
        keyringHangs.configuration.ely.desktop.ai.secretTool =
          "${pkgs.writeShellScript "secret-tool-hangs" "exec sleep 600"}";
        keyringMissing.configuration.ely.desktop.ai.secretTool = "/nonexistent/secret-tool";
        bridgeGated.configuration.ely.desktop.ai.bridge = gatedBridge;
        localOnlyDenied.configuration.ely.ai.apps.ely-shell.scopes = lib.mkForce [ "chat" ];
        # No providers: the shell never runs the bridge (T56).
        aiOff.configuration.ely.ai.enable = lib.mkForce false;
      };
      # Sets the current intent the panel shows (T55) and lists the creation times the plugin hears (T56).
      ely.ai.apps."org.example.Notes".scopes = [
        "intents.write"
        "intents.read"
      ];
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
      CHAT_MODEL = "${(import ./lib/models.nix { inherit pkgs; }).chat.name}"
      KEY = "${key}"
      KEY_FILE = "${keyFile}"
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
          return whole_output(machine, user_shell(f"{QS} log 2>&1"))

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

      # Without a specialisation the shell restarts on the current configuration; while_stopped runs with no shell and no bridge.
      def restart_shell(specialisation, selected="ollama", while_stopped=lambda: None, ready=None):
          if specialisation is not None:
              machine.succeed(f"{BASE}/specialisation/{specialisation}/bin/switch-to-configuration test")
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          # The bridge ends once the shell's end closes its stdin; the next shell's bridge takes the same unit name.
          machine.wait_until_fails(user_shell("systemctl --user is-active --quiet ely-shell"), timeout=60)
          while_stopped()
          reply = hypr(f"dispatch {shlex.quote('hl.dsp.exec_cmd(\"/run/current-system/sw/bin/ely-shell\")')}").strip()
          assert reply == "ok", reply
          wait_state(ready or (lambda found: found["selected"] == selected and found["unavailable"] == ""))

      start_all()
      for name in PORTS:
          machine.wait_for_unit(f"ai-stub-{name}.service")
          machine.wait_until_succeeds(f"{CURL} -sSf http://127.0.0.1:{PORTS[name]}/control/state", timeout=60)
      machine.wait_for_unit("elyd.service")
      wait_for_shell(machine)
      BASE = machine.succeed("readlink -f /run/current-system").strip()
      wait_state(lambda found: found["unavailable"] == "")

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
          elapse((TOKENS["motion"]["duration"]["tooltipDelay"] + 500) / 1000)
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

      with subtest("A local reply streams through elyd: the first chunk shows with the local label while the stub holds, then the whole text; the bridge runs as ely-shell.service"):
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
          assert seen["requests"] == 1 and seen["authorization"] == [None], seen
          assert seen["messages"][-1] == [{"role": "user", "content": "hello"}], seen
          machine.succeed(user_shell("systemctl --user is-active --quiet ely-shell"))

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

      with subtest("A header that is not UTF-8, then an unfinished data value past elyd's 4 MiB reply limit, ends in ai.error.interrupted"):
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
          # The local reply to "long" is retried on the cloud provider, which never gets as far as elyd.
          click("retry")
          found = wait_state(lambda found: last(found)["phase"] == "error")
          assert found["messages"][-2]["body"] == "long", found
          reply = last(found)
          assert reply["error"] == fill("ai.error.no_key", provider="remote"), reply
          assert reply["via"] == via(CLOUD, "cloud-large") and reply["body"] == "", reply
          assert stub_state("remote")["requests"] == 0

      with subtest("With the key stored, the cloud request carries it as the bearer token and the reply is labelled cloud"):
          machine.succeed(user_shell(f"secret-tool store --label='ElyOS AI remote' ely-ai-provider remote < {KEY_FILE}"))
          click("errorRetry")
          found = wait_state(lambda found: last(found)["phase"] == "done")
          reply = last(found)
          assert reply["body"] == FULL and reply["mode"] == "cloud" and reply["via"] == via(CLOUD, "cloud-large"), reply
          seen = stub_state("remote")
          assert seen["requests"] == 1 and seen["authorization"] == [f"Bearer {KEY}"], seen
          # elyd had the local turn of "long", so this retry replaces it there: "long" goes out once, without the local reply the panel dropped.
          assert seen["messages"][-1][-1] == {"role": "user", "content": "long"}, seen
          assert [message for message in seen["messages"][-1] if message["content"] in ("long", LONG_FULL)] == [{"role": "user", "content": "long"}], seen
          ai_void("ask", "cloud question")
          found = wait_state(lambda found: last(found)["phase"] == "done" and not found["busy"])
          seen = stub_state("remote")
          assert seen["requests"] == 2 and seen["messages"][-1][-1] == {"role": "user", "content": "cloud question"}, seen
          assert seen["messages"][-1][-3:-1] == [{"role": "user", "content": "long"}, {"role": "assistant", "content": FULL}], seen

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

      with subtest("Turning on local only during a cloud stream: elyd closes the cloud request before the selection moves to the first local provider"):
          answer_next("remote", "hold")
          ai_void("ask", "long cloud answer")
          found = wait_state(lambda found: last(found)["body"] == FIRST)
          assert last(found)["mode"] == "cloud" and found["mode"] == "cloud", found
          held = stub_state("remote")
          traced = len(found["trace"])
          # The session holds the SECRET_TOPIC asks, so the shell and the bridge carry the conversation now; none of alice's command lines shows it or the key.
          lines = [cmdline(pid) for pid in machine.succeed("pgrep -u alice").split()]
          assert any("ely-shell-bridge" in line for line in lines), lines
          for line in lines:
              assert KEY not in line and SECRET_TOPIC not in line and FIRST not in line, line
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
          # The stopped cloud turn is replaced: the local retry sends what it sent, not its question twice.
          assert stub_state("local")["messages"][-1] == stub_state("remote")["messages"][-1], (stub_state("local")["messages"][-1], stub_state("remote")["messages"][-1])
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

      with subtest("elyd's own chat model is the last local entry, named ai.provider.builtin; a turn to it is answered locally by that model"):
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          rows = {name: control(f"provider:{name}")["y"] for name in ["llama", "ollama", "builtin", "remote"]}
          assert rows["llama"] < rows["ollama"] < rows["builtin"] < rows["remote"], rows
          assert ipc("ai-panel", "text", "providerLabel:builtin") == STRINGS["ai.provider.builtin"]
          click("provider:builtin")
          found = wait_state(lambda found: found["selected"] == "builtin" and not found["menuOpen"])
          assert found["mode"] == "local" and ipc("ai-panel", "text", "providerLabel") == STRINGS["ai.provider.builtin"], found
          requests = stub_state("local")["requests"] + stub_state("remote")["requests"]
          ai_void("ask", "to the built-in model")
          found = wait_state(lambda found: last(found)["phase"] in ("done", "error") and not found["busy"], timeout=180)
          assert last(found)["phase"] == "done" and last(found)["mode"] == "local" and last(found)["via"] == via(LOCAL, CHAT_MODEL), last(found)
          assert stub_state("local")["requests"] + stub_state("remote")["requests"] == requests
          click("provider")
          wait_state(lambda found: found["menuOpen"])
          click("provider:llama")
          wait_state(lambda found: found["selected"] == "llama" and not found["menuOpen"])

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
          # The retried turn and its question go out once: a retry sends what the turn it replaces sent.
          assert seen["messages"][-1] == seen["messages"][-2], seen["messages"][-2:]
          click("retry")
          wait_stub("local", lambda seen: seen["requests"] == requests + 2)
          found = wait_state(lambda found: last(found)["phase"] == "done" and not found["busy"])
          assert len(found["messages"]) == count and last(found)["body"] == FULL, found
          seen = stub_state("local")
          assert seen["messages"][-1] == seen["messages"][-2], seen["messages"][-2:]

      with subtest("A stop elyd refuses keeps the panel busy until elyd ends the turn; a question asked meanwhile follows the whole turn"):
          answer_next("local", "hold")
          ai_void("ask", "held turn")
          wait_state(lambda found: last(found)["body"] == FIRST)
          # elyd audits every call, so a writer holding the journal past busy_timeout makes it refuse the Cancel.
          shard = f"/ely/journal/{machine.succeed('date -u +%F').strip()}.sqlite"
          refusals = shell_log().count("ai-panel: elyd did not cancel")
          machine.succeed(f"systemd-run --unit=journal-held sh -c \"(echo '.timeout 5000'; echo 'BEGIN IMMEDIATE;'; echo \\\"SELECT 'held';\\\"; exec ${pkgs.coreutils}/bin/tail -f /dev/null) | ${lib.getExe pkgs.sqlite} -bail {shard}\"")
          machine.wait_until_succeeds("journalctl -u journal-held.service -o cat | grep -qx held")
          click("send")
          ai_void("ask", "after the failed stop")
          wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: log.count("ai-panel: elyd did not cancel") == refusals + 2, whole=True)
          found = state()
          assert found["busy"] and found["queued"] == ["send"] and last(found)["body"] == FIRST, found
          machine.succeed("systemctl stop journal-held.service")
          requests = stub_state("local")["requests"]
          stub("local", "POST", "/control/release")
          found = wait_state(lambda found: found["messages"][-2]["body"] == "after the failed stop" and last(found)["phase"] == "done" and not found["busy"])
          assert found["messages"][-3]["phase"] == "stopped" and found["messages"][-3]["body"] == FIRST and last(found)["body"] == FULL, found
          # elyd wrote the held turn's whole reply before it took the next question.
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-3:] == [{"role": "user", "content": "held turn"}, {"role": "assistant", "content": FULL}, {"role": "user", "content": "after the failed stop"}], seen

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
          assert found["messages"][-2] == {"author": "user", "body": "from the launcher", "phase": "done", "mode": "", "via": "", "stopped": "", "error": "", "feedback": "", "feedbackFailed": "", "actions": None}, found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1][-1] == {"role": "user", "content": "from the launcher"}, seen

      with subtest("Asking AI from the launcher reaches ai-panel in process, closes the launcher and sends the text"):
          ai_void("close")
          wait_state(lambda found: not found["aiPanelOpen"] and not found["settled"])
          wait_bar(lambda found: found["popout"]["item"] == "")
          requests = stub_state("local")["requests"]
          machine.succeed(user_shell(NO_KEY_REPEAT))
          ipc_void("launcher", "open")
          wait_ipc(lambda output: json.loads(output)["shown"] and json.loads(output)["settled"], "launcher", "state")
          machine.send_chars("?ask in process")
          wait_ipc(lambda output: json.loads(output)["query"] == "?ask in process", "launcher", "state")
          machine.send_key("ret")
          wait_ipc(lambda output: not json.loads(output)["shown"], "launcher", "state")
          found = wait_state(lambda found: found["aiPanelOpen"] and last(found)["phase"] == "done")
          assert found["messages"][-2] == {"author": "user", "body": "ask in process", "phase": "done", "mode": "", "via": "", "stopped": "", "error": "", "feedback": "", "feedbackFailed": "", "actions": None}, found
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

      with subtest("Screenshot: the current intent shows under the title row as one plain line, and goes when it is done (T55, docs/design.md section 11)"):
          before = bar_state()["popout"]["rect"]["height"]
          assert state()["intent"] is None, state()
          intents = "systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.Notes-{unit} busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Intents"
          machine.succeed(user_shell(intents.format(unit="00000001") + " Add ssxt $'<b>Plan</b>\\nthe trip' ''' 0 0"))
          machine.succeed(user_shell(intents.format(unit="00000002") + " SetStatus ts 1 doing"))
          found = wait_state(lambda found: found["intent"] is not None and found["settled"])
          assert found["intent"]["text"] == fill("ai.intent.current", title="<b>Plan</b>\nthe trip") and found["intent"]["lines"] == 1, found["intent"]
          # The popout's rectangle is in whole pixels; the line is not.
          assert abs(bar_state()["popout"]["rect"]["height"] - (before + found["intent"]["height"])) < 1, (before, found["intent"], bar_state()["popout"])
          machine.screenshot("ai-panel-intent")
          machine.succeed(user_shell(intents.format(unit="00000003") + " SetStatus ts 1 done"))
          wait_state(lambda found: found["intent"] is None and found["settled"])
          assert bar_state()["popout"]["rect"]["height"] == before, (before, bar_state()["popout"])

      with subtest("SUPER + A reaches the ai-panel through the ely-hyprland plugin; SUPER + I goes to the workspace the current intent was first current on, and an intent change moves nothing (T56, D59)"):
          assert "ely-hyprland" in hypr("plugin list"), hypr("plugin list")
          for open_after in (False, True):
              machine.send_key("meta_l-a")
              wait_state(lambda found: found["aiPanelOpen"] is open_after)
          wait_state(lambda found: found["settled"] and found["inputFocused"])

          def workspace():
              return json.loads(hypr("-j activeworkspace"))["id"]

          def focus(number):
              hypr(f"dispatch {shlex.quote(f'hl.dsp.focus({{ workspace = {number} }})')}")
              wait_for_output(machine, "true", lambda _: workspace() == number)

          # The plugin's own report, through the ely event the shell logs, of the creation time it heard and the workspace it keeps for intent.
          TELLS = "ai-panel: tells Hyprland the current intent is"

          def report(intent, created, number):
              return f"ai-panel: Hyprland keeps intent {intent} created {created} on workspace {number}"

          def kept(start, intent, created, number):
              wait_for_output(machine, "true", lambda _: report(intent, created, number) in shell_log()[start:])

          listing = intents.replace(" busctl ", " busctl --json=short ")
          units = iter(f"{n:08d}" for n in range(10, 100))

          # The creation time elyd lists for intent: what elyd, the bridge and the shell must carry to the plugin.
          def created(intent):
              rows = json.loads(machine.succeed(user_shell(listing.format(unit=next(units)) + " List as 0")))["data"][0]
              return next(row[5] for row in rows if row[0] == intent)

          def current(unit, command, intent, number):
              start = len(shell_log())
              machine.succeed(user_shell(intents.format(unit=unit) + " " + command))
              kept(start, intent, created(intent), number)

          def intent_focus(number, stays):
              start = len(shell_log())
              machine.send_key("meta_l-i")
              wait_for_output(machine, "true", lambda _: f"ai-panel: Hyprland focused workspace {number} for the current intent" in shell_log()[start:])
              assert workspace() == (stays if number == 0 else number), (number, stays, workspace())

          focus(2)
          machine.succeed(user_shell(intents.format(unit="00000004") + " Add ssxt 'Write the notes' ''' 0 0"))
          current("00000005", "SetStatus ts 2 doing", 2, 2)
          assert workspace() == 2
          focus(3)
          machine.succeed(user_shell(intents.format(unit="00000006") + " Add ssxt 'Read the mail' ''' 0 0"))
          current("00000007", "SetStatus ts 3 doing", 3, 3)
          focus(1)
          intent_focus(3, 1)
          focus(1)
          current("00000008", "SetStatus ts 2 doing", 2, 2)
          assert workspace() == 1
          intent_focus(2, 1)
          # After a wipe elyd numbers intents from 1 again: the same ID with another creation time is another intent; the checks above show the real creation time arrives.
          for number, made in ((1, 100), (3, 200)):
              focus(number)
              start = len(shell_log())
              hypr(f"dispatch {shlex.quote(f'function() hl.plugin.ely.intent(7, {made}) end')}")
              kept(start, 7, made, number)
          focus(1)
          intent_focus(3, 1)
          wait_state(lambda found: found["settled"] and found["inputFocused"])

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
          seen, reads = scroll_replies()
          machine.log(f"replies' actions while scrolling, as (moving, {{reply: shown}}): {reads}")
          assert len(seen) >= 2, (reads, state())
          found = wait_state(lambda found: not found["moving"] and not any(reply_actions(found).values()))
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
                  log = wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: "provider menu open motion ended" in log[start:], whole=True)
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
                  wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: "provider menu close motion ended" in log[start:], whole=True)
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
          machine.succeed("echo go > /tmp/ely-bridge-gate")

      def wait_held():
          machine.wait_until_succeeds("test -e /tmp/ely-bridge-held", timeout=60)

      with subtest("A cloud reply elyd has ended stays in progress until the bridge passes its end on; local only switches after that"):
          machine.succeed("mkfifo -m 666 /tmp/ely-bridge-gate")
          restart_shell("bridgeGated")
          ai_void("open")
          choose_remote()
          answer_next("remote", "linger")
          ai_void("ask", "gated end")
          wait_state(lambda found: last(found)["body"] == FULL)
          wait_held()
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
          wait_held()
          found = state()
          assert found["busy"] is True and found["messages"][-2]["body"] == "gated cloud", found
          click("localOnly")
          found = wait_state(lambda found: found["localOnly"])
          assert found["selected"] == "remote" and found["busy"] is True, found
          open_gate()
          # The local reply's end goes through the same gated bridge, so it too ends only once the gate opens.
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
          wait_held()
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
          wait_held()
          open_gate()
          # Each reply's end goes through the same gated bridge, so it ends only once the gate opens.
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
          wait_held()
          open_gate()
          # The reply's end goes through the same gated bridge, so it ends only once the gate opens.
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
          wait_held()
          ai_void("ask", "fresh question")
          wait_state(lambda found: found["queued"] == ["clear", "send"])
          open_gate()
          # The new reply's end goes through the same gated bridge, so it too ends only once the gate opens.
          wait_state(lambda found: len(found["messages"]) == 2 and last(found)["body"] == FULL)
          open_gate()
          found = wait_state(lambda found: not found["busy"])
          assert [(message["author"], message["body"], message["phase"]) for message in found["messages"]] == [("user", "fresh question", "done"), ("assistant", FULL, "done")], found
          seen = stub_state("local")
          assert seen["requests"] == requests + 1 and seen["messages"][-1] == [{"role": "user", "content": "fresh question"}], seen

      def asks_refused_while_elyd_is_gone(draft):
          ai_void("open")
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])
          # The input is disabled while elyd is gone, so a draft is typed before.
          if draft != "":
              click("input")
              wait_state(lambda found: found["inputFocused"])
              machine.send_chars(draft)
              wait_state(lambda found: found["input"] == draft)
          machine.succeed("systemctl stop elyd.service")
          found = wait_state(lambda found: found["unavailable"] == STRINGS["ai.error.unavailable"])
          assert found["busy"] is False, found
          ai_void("ask", "first")
          ai_void("ask", "second")
          found = wait_state(lambda found: found["input"].startswith("first\nsecond"))
          assert found["queued"] == [] and not found["busy"], found
          return found

      with subtest("Asks refused while elyd is gone all wait in the input, in the order asked; the inactive send button keeps its tooltip"):
          requests = stub_state("local")["requests"] + stub_state("remote")["requests"]
          found = asks_refused_while_elyd_is_gone("")
          assert found["input"] == "first\nsecond" and found["unavailable"] == STRINGS["ai.error.unavailable"], found
          pointer_at(*control_centre("send"))
          wait_state(lambda found: found["sendTooltip"] == STRINGS["ai.send"])
          assert stub_state("local")["requests"] + stub_state("remote")["requests"] == requests
          machine.succeed("systemctl start elyd.service")
          wait_state(lambda found: found["unavailable"] == "")
          restart_shell("bridgeGated")

      with subtest("Asks refused while the input holds a draft come before the draft"):
          found = asks_refused_while_elyd_is_gone("draft")
          assert found["input"] == "first\nsecond\ndraft", found
          machine.succeed("systemctl start elyd.service")
          wait_state(lambda found: found["unavailable"] == "")

      with subtest("A keyring that never answers ends the wait with ai.error.timeout and secret-tool is stopped"):
          restart_shell("keyringHangs")
          ai_void("open")
          wait_state(lambda found: found["aiPanelOpen"] and found["settled"])
          # "Local only", left on above, is elyd's and outlives the shell.
          click("localOnly")
          wait_state(lambda found: not found["localOnly"])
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
          # Local only turned on while the key is read stops the request there, before elyd has it, and moves to a local provider.
          ai_void("ask", "hanging keyring again")
          wait_state(lambda found: last(found)["phase"] == "waiting")
          machine.succeed("pgrep -u alice -x sleep")
          click("localOnly")
          found = wait_state(lambda found: found["localOnly"] and not found["busy"])
          assert last(found)["phase"] == "stopped" and last(found)["mode"] == "cloud" and found["selected"] == "llama", found
          machine.wait_until_fails("pgrep -u alice -x sleep", timeout=60)
          click("localOnly")
          wait_state(lambda found: not found["localOnly"])
          assert stub_state("remote")["requests"] == requests

      with subtest("A shell that starts tells Hyprland there is no intent, then the bridge's current intent, which keeps its workspace (T56, D59)"):
          focus(1)
          restart_shell(None)
          made = created(2)
          kept(0, 2, made, 2)
          # The plugin's report of the start's telling can come before the new shell's event socket is up, so SUPER + I shows the order held.
          log = shell_log()
          assert log.index(f"{TELLS} 0 created 0") < log.index(f"{TELLS} 2 created {made}"), log
          intent_focus(2, 1)

      with subtest("A shell that starts after the current intent ended hears none from the bridge too, and SUPER + I then moves nothing (T56, D59)"):
          focus(1)
          restart_shell(None, while_stopped=lambda: machine.succeed(user_shell(intents.format(unit="00000009") + " SetStatus ts 2 done")))
          wait_for_output(machine, "true", lambda _: shell_log().count(f"{TELLS} 0 created 0") == 2)
          kept(0, 0, 0, 0)
          intent_focus(0, 1)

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

      with subtest("When elyd refuses to turn local only on, the switch goes back to the value elyd holds"):
          restart_shell("localOnlyDenied")
          ai_void("open")
          refusals = shell_log().count("ai-panel: elyd refused to change local only")
          click("localOnly")
          wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: log.count("ai-panel: elyd refused to change local only") == refusals + 1, whole=True)
          found = state()
          assert found["localOnly"] is False and found["unavailable"] == "", found

      with subtest("A shell whose bridge never runs, with ely.ai off, tells Hyprland there is no intent, and SUPER + I then moves nothing (T56, D59)"):
          # Back on the base configuration, where the bridge may read intents again.
          restart_shell(None, while_stopped=lambda: machine.succeed(f"{BASE}/bin/switch-to-configuration test"))
          focus(2)
          machine.succeed(user_shell(intents.format(unit=next(units)) + " Add ssxt 'Pack the bags' ''' 0 0"))
          current(next(units), "SetStatus ts 4 doing", 4, 2)
          focus(1)
          # The switch happens with no shell, so no bridge leaving can tell the plugin first.
          restart_shell(None, while_stopped=lambda: machine.succeed(f"{BASE}/specialisation/aiOff/bin/switch-to-configuration test"), ready=lambda found: found["unavailable"] == STRINGS["ai.unavailable.no_provider"])
          log = shell_log()
          assert log.count(f"{TELLS} 0 created 0") == 1 and "the bridge to elyd" not in log, log
          intent_focus(0, 1)

      with subtest("Neither the key nor the conversation is in the journal"):
          journal = whole_output(machine, "journalctl --no-pager -o cat")
          assert KEY not in journal, "the key is in the journal"
          assert SECRET_TOPIC not in journal and FIRST not in journal, "conversation text is in the journal"
      assert_shell_kept(machine)
    '';
  }
else
  null
