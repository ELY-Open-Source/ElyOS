# The launcher of docs/design.md section 8: real keys open it with keyboard focus, search and launch apps, move the selection, empty and failure states, Esc, and handing text to ai-panel.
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
  sleep = lib.getExe' pkgs.coreutils "sleep";
  # Fixture apps: a distinct sleep each, so the process shows which row was launched; "Broken" cannot be executed.
  app =
    name: exec:
    pkgs.makeDesktopItem {
      name = "ely-test-${lib.toLower name}";
      desktopName = "Ely Test ${name}";
      inherit exec;
    };
  # ai-panel (T13) is the only writer of AiState.mode; this stand-in shell starts with a local provider selected.
  shellWithLocalAi = pkgs.runCommand "ely-shell-local-ai" { } ''
    cp -r ${../../shell} $out
    chmod -R u+w $out
    substituteInPlace $out/state/AiState.qml --replace-fail 'property string mode: "none"' 'property string mode: "local"'
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "launcher";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [
        pkgs.foot
        (app "Alpha" "${sleep} 3101")
        (app "Beta" "${sleep} 3102")
        (app "Broken" "/run/ely-test-missing-program")
      ];
      specialisation.localAi.configuration.environment.etc."ely/shell".source =
        lib.mkForce shellWithLocalAi;
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import json
      from PIL import Image, ImageChops

      ${desktop.pythonHelpers}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      QS = "${lib.getExe' pkgs.quickshell "qs"}"
      SLEEP = "${sleep}"
      HINT = " · ".join(STRINGS[key] for key in ["launcher.hint.open", "launcher.hint.ask_ai", "launcher.hint.prefix", "launcher.hint.close"])
      FIXTURES = ["Ely Test Alpha", "Ely Test Beta", "Ely Test Broken"]

      def one_line(output):
          assert output.endswith("\n") and output.count("\n") == 1, repr(output)
          return output[:-1]

      # Quickshell 0.3.2 `qs ipc` exits 0 even for a missing target or function and reports it on stderr, so stderr is part of the checked output.
      def ipc_command(*args):
          return user_shell(" ".join([QS, "ipc", "call", *args]) + " 2>&1")

      def ipc_void(*args):
          output = machine.succeed(ipc_command(*args))
          assert output == "", repr(output)

      # Every read also checks that the list view shows exactly the rows the launcher computed.
      def wait_state(predicate):
          def check(state):
              return state["listed"] == len(state["rows"]) and predicate(state)
          output = wait_for_output(machine, ipc_command("launcher", "state"), lambda output: check(json.loads(one_line(output))))
          state = json.loads(one_line(output))
          machine.log(f"launcher state: {state}")
          return state

      def namespaces():
          found = []
          def walk(node):
              if isinstance(node, dict):
                  if isinstance(node.get("namespace"), str):
                      found.append(node["namespace"])
                  for value in node.values():
                      walk(value)
              elif isinstance(node, list):
                  for value in node:
                      walk(value)
          walk(json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers"))))
          return found

      def wait_layer(present):
          wait_for_output(machine, user_shell("hyprctl -i 0 -j layers"), lambda _: ("ely-launcher" in namespaces()) == present)

      def titles(state):
          return [row["title"] for row in state["rows"]]

      def ask_title(text):
          return STRINGS["launcher.ask_ai"].replace("{query}", text)

      def processes():
          return machine.succeed("ps -eo args=").splitlines()

      def open_with_keys():
          machine.send_key("meta_l-spc")
          wait_layer(True)
          return wait_state(lambda state: state["shown"] and state["query"] == "")

      def type_query(text):
          machine.send_chars(text)
          return wait_state(lambda state: state["query"] == text)

      def close_with_esc():
          machine.send_key("esc")
          wait_layer(False)
          wait_state(lambda state: not state["shown"] and not state["visible"])

      # The shell's own log: the launcher's QML must not warn. IpcHandler reports its read-only `shown` property this way, as for other modules.
      def check_log():
          log = machine.succeed(user_shell(f"{QS} log 2>&1"))
          machine.log(log)
          warnings = [line for line in log.splitlines() if "@modules/launcher/" in line and 'Signal detected: "shownChanged"' not in line]
          assert warnings == [], warnings

      def screenshot(path):
          machine.screenshot(path)
          return Image.open(path).convert("RGB")

      start_all()
      wait_for_shell(machine)
      foot_name = next(line[len("Name="):] for line in machine.succeed("cat /run/current-system/sw/share/applications/foot.desktop").splitlines() if line.startswith("Name="))

      with subtest("SUPER + Space opens the ely-launcher layer and the typed characters reach its query"):
          assert "ely-launcher" not in namespaces()
          state = open_with_keys()
          assert state["hint"] == HINT and not state["error"], state
          assert "ask" not in [row["kind"] for row in state["rows"]], state
          type_query("foot")

      with subtest("The typed app is the first result; Enter launches it and closes the launcher"):
          state = wait_state(lambda state: state["query"] == "foot")
          assert state["rows"][0] == {"kind": "app", "title": foot_name, "enabled": True}, state
          assert state["selected"] == 0 and state["rows"][-1] == {"kind": "ask", "title": STRINGS["launcher.ai_unavailable"], "enabled": False}, state
          machine.send_key("ret")
          wait_layer(False)
          wait_state(lambda state: not state["shown"])
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: [client["class"] for client in json.loads(output)] == ["foot"])

      with subtest("The arrow keys move the selection, without wrapping, and Enter launches the selected app"):
          open_with_keys()
          state = type_query("ely test")
          assert titles(state) == [*FIXTURES, STRINGS["launcher.ai_unavailable"]] and state["selected"] == 0, state
          machine.send_key("up")
          machine.send_key("down")
          state = wait_state(lambda state: state["selected"] == 1)
          machine.send_key("ret")
          wait_layer(False)
          wait_for_output(machine, "ps -eo args=", lambda output: f"{SLEEP} 3102" in output.splitlines())
          assert f"{SLEEP} 3101" not in processes()

      with subtest("An app that cannot be executed keeps the launcher open and shows the launch error"):
          open_with_keys()
          state = type_query("broken")
          assert titles(state)[0] == "Ely Test Broken" and state["selected"] == 0, state
          machine.send_key("ret")
          state = wait_state(lambda state: state["error"])
          assert state["shown"] and state["hint"] == STRINGS["launcher.error.launch_failed"].replace("{app}", "Ely Test Broken"), state
          assert "ely-launcher" in namespaces()
          close_with_esc()

      with subtest("No match shows launcher.empty and selects the ask-AI row, which reads launcher.ai_unavailable and does nothing"):
          open_with_keys()
          state = type_query("zzqq")
          assert state["rows"] == [
              {"kind": "notice", "title": STRINGS["launcher.empty"], "enabled": True},
              {"kind": "ask", "title": STRINGS["launcher.ai_unavailable"], "enabled": False},
          ] and state["selected"] == 1, state
          machine.send_key("ret")
          machine.send_key("ctrl-ret")
          state = wait_state(lambda state: state["query"] == "zzqq")
          assert state["shown"] and state["ask"]["text"] == "", state
          assert "ely-launcher" in namespaces()

      with subtest("Esc closes the launcher; it opens again with an empty query"):
          close_with_esc()
          state = open_with_keys()
          assert state["rows"] and all(row["kind"] == "app" for row in state["rows"]), state
          state = type_query("?hello")
          assert state["rows"] == [{"kind": "ask", "title": STRINGS["launcher.ai_unavailable"], "enabled": False}], state
          assert state["hint"] == " · ".join([STRINGS["launcher.hint.ask_ai_prefix_mode"], STRINGS["launcher.hint.close"]]), state
          machine.send_key("ret")
          state = wait_state(lambda state: state["query"] == "?hello")
          assert state["shown"] and state["ask"]["text"] == "", state
          close_with_esc()

      with subtest("With a local AI provider, a ? prefix plus Enter sends the text to ai-panel ask and closes the launcher"):
          check_log()
          machine.succeed("/run/current-system/specialisation/localAi/bin/switch-to-configuration test")
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          reply = machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exec_cmd(\"/run/current-system/sw/bin/ely-shell\")'")).strip()
          assert reply == "ok", reply
          wait_state(lambda state: not state["shown"])
          open_with_keys()
          state = type_query("?  hello world ")
          assert state["rows"] == [{"kind": "ask", "title": ask_title("hello world"), "enabled": True}] and state["selected"] == 0, state
          machine.send_key("ret")
          wait_layer(False)
          state = wait_state(lambda state: state["ask"]["exitCode"] == 0)
          assert not state["shown"] and state["ask"] == {"text": "hello world", "exitCode": 0, "error": ""}, state

      with subtest("Without a prefix the ask-AI row is last, and Ctrl+Enter on any row sends the whole input"):
          open_with_keys()
          state = type_query("ely test")
          assert titles(state) == [*FIXTURES, ask_title("ely test")] and state["rows"][-1]["enabled"], state
          machine.send_key("ctrl-ret")
          wait_layer(False)
          state = wait_state(lambda state: state["ask"]["text"] == "ely test" and state["ask"]["exitCode"] == 0)
          assert state["ask"]["error"] == "", state

      with subtest("Screenshot: the open launcher with a query and its results, wallpaper drift paused"):
          ipc_void("background", "toggle")
          open_with_keys()
          type_query("foot")
          # Wait out the opening animation: two consecutive frames must be identical.
          previous = screenshot(os.path.join(os.environ["TMPDIR"], "settle-0.png"))
          for attempt in range(1, 20):
              current = screenshot(os.path.join(os.environ["TMPDIR"], f"settle-{attempt}.png"))
              if ImageChops.difference(previous, current).getbbox() is None:
                  break
              previous = current
          else:
              raise AssertionError("the launcher did not come to rest")
          machine.screenshot("launcher")
          close_with_esc()
          ipc_void("background", "toggle")
          check_log()
    '';
  }
else
  null
