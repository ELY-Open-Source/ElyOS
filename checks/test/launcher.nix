# The launcher of docs/design.md section 8: real keys open it with keyboard focus, search and launch apps, move the selection, empty and failure states, Esc, and handing text to ai-panel.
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
  sleep = lib.getExe' pkgs.coreutils "sleep";
  # Records the systemd unit it runs in and the argv it was started with in /tmp/ely-test-unit-<first argument> and /tmp/ely-test-argv-<first argument> (NUL separated), then stays running.
  recorder = pkgs.writeShellScript "ely-test-record" ''
    ${lib.getExe' pkgs.coreutils "basename"} "$(${lib.getExe' pkgs.coreutils "cut"} -d: -f3 /proc/self/cgroup)" > "/tmp/ely-test-unit-$1"
    printf '%s\0' "$@" > "/tmp/ely-test-argv-$1"
    exec ${sleep} infinity
  '';
  # Executable, but its interpreter does not exist: exec fails with ENOENT after every path lookup succeeds.
  badInterpreter = pkgs.writeTextFile {
    name = "ely-test-bad-interpreter";
    executable = true;
    text = "#!/run/ely-test-missing-interpreter\n";
  };
  # A terminal emulator the test picks through the user's xdg-terminals.list; hidden from the launcher. Its command follows "-e".
  terminalEntry =
    id: exec:
    entry id "Fixture Terminal ${id}" exec {
      noDisplay = true;
      categories = [
        "System"
        "TerminalEmulator"
      ];
      extraConfig."X-TerminalArgExec" = "-e";
    };
  # Preloaded into the receipt helper by the interrupt terminal: an exec of the recorder first waits for /run/ely-test-exec-gate, so the test can kill the helper before that exec.
  execGate = pkgs.runCommandCC "ely-test-exec-gate" { } ''
    mkdir -p $out/lib
    cc -shared -fPIC -o $out/lib/exec-gate.so ${pkgs.writeText "exec-gate.c" ''
      #define _GNU_SOURCE
      #include <dlfcn.h>
      #include <fcntl.h>
      #include <string.h>
      #include <unistd.h>

      static void hold(const char *path) {
        char byte;
        int gate;
        if (strstr(path, "ely-test-record") == NULL) return;
        gate = open("/run/ely-test-exec-gate", O_RDONLY);
        if (gate >= 0 && read(gate, &byte, 1) < 0) close(gate);
      }

      int execvp(const char *file, char *const argv[]) {
        hold(file);
        return ((int (*)(const char *, char *const[]))dlsym(RTLD_NEXT, "execvp"))(file, argv);
      }

      int execv(const char *path, char *const argv[]) {
        hold(path);
        return ((int (*)(const char *, char *const[]))dlsym(RTLD_NEXT, "execv"))(path, argv);
      }

      int execve(const char *path, char *const argv[], char *const envp[]) {
        hold(path);
        return ((int (*)(const char *, char *const[], char *const[]))dlsym(RTLD_NEXT, "execve"))(path, argv, envp);
      }
    ''} -ldl
  '';
  interruptTerminal = pkgs.writeShellScript "ely-test-interrupt-terminal" ''
    [ "$1" = -e ] && shift
    LD_PRELOAD=${execGate}/lib/exec-gate.so exec "$@"
  '';
  # A terminal client that hands its command to a separate user service and exits; that service waits for the test's gate, then runs the command in foot.
  proxyTerminal = pkgs.writeShellScript "ely-test-proxy-terminal" ''
    [ "$1" = -e ] && shift
    unit=$(${lib.getExe' pkgs.coreutils "basename"} "$(${lib.getExe' pkgs.coreutils "cut"} -d: -f3 /proc/self/cgroup)")
    echo "$unit" > /tmp/ely-test-proxy-unit
    exec systemd-run --user --collect --quiet --expand-environment=no -- ${proxyServer} "$@"
  '';
  # Records foot's exit status, which is that of the helper it ran, in /tmp/ely-test-proxy-done.
  proxyServer = pkgs.writeShellScript "ely-test-proxy-server" ''
    read -r _ < /run/ely-test-proxy-gate
    ${lib.getExe pkgs.foot} -- "$@"
    echo $? > /tmp/ely-test-proxy-done
  '';
  # Starts, never runs its command and never exits.
  stuckTerminal = pkgs.writeShellScript "ely-test-stuck-terminal" "exec ${sleep} infinity";
  entry =
    id: desktopName: exec: extra:
    pkgs.makeDesktopItem (
      {
        name = "ely-test-${id}";
        inherit desktopName exec;
      }
      // extra
    );
  # Fixture apps: a distinct sleep each, so the process shows which row was launched; "Broken" cannot be executed.
  app = name: exec: entry (lib.toLower name) "Ely Test ${name}" exec { };
  # Matched through their keyword only; pinyin order (a, bo, ci) differs from code point order (啊 U+554A, 次 U+6B21, 波 U+6CE2).
  sortApp = id: name: entry "sort-${id}" name "${sleep} 3401" { keywords = [ "elysort" ]; };
  # ai-panel (T13) is the only writer of AiState.mode and the ask receiver. This copy of the shell starts with a local provider selected and replaces ai-panel with a stand-in that records what ask received and gives the bar's popout an empty view.
  aiPanelStandIn = pkgs.writeText "AiPanel.qml" ''
    import QtQuick
    import Quickshell
    import Quickshell.Io
    import qs.state

    Scope {
        id: root

        property list<string> received: []

        Item {
            id: view

            property real maxHeight
            property point pointer
            property bool settled

            implicitWidth: 100
            implicitHeight: 100
            Component.onCompleted: PanelState.aiView = view
        }

        Connections {
            target: PanelState

            function onAiPanelToggleRequested(): void {
                ipc.toggle();
            }

            function onAiPanelCloseRequested(): void {
                ipc.close();
            }

            function onAiAskRequested(text: string): void {
                root.received = [...root.received, text];
                PanelState.aiPanelOpen = true;
            }
        }

        IpcHandler {
            id: ipc

            target: "ai-panel"

            function toggle(): void {
                PanelState.aiPanelOpen = !PanelState.aiPanelOpen;
            }

            function open(): void {
                PanelState.aiPanelOpen = true;
            }

            function close(): void {
                PanelState.aiPanelOpen = false;
            }

            function received(): string {
                return JSON.stringify(root.received);
            }
        }
    }
  '';
  shellWithLocalAi = pkgs.runCommand "ely-shell-local-ai" { } ''
    cp -r ${../../shell} $out
    chmod -R u+w $out
    substituteInPlace $out/state/AiState.qml --replace-fail 'property string mode: "none"' 'property string mode: "local"'
    substituteInPlace $out/modules/launcher/Launcher.qml --replace-fail 'terminalDeadline: 30000' 'terminalDeadline: 5000'
    cp ${aiPanelStandIn} $out/modules/ai-panel/AiPanel.qml
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "launcher";
    nodes.machine =
      { config, ... }:
      {
        imports = [ desktop.node ];
        environment.systemPackages = [
          pkgs.foot
          pkgs.wtype
          (app "Alpha" "${sleep} 3101")
          (app "Beta" "${sleep} 3102")
          (app "Broken" "/run/ely-test-missing-program")
          (entry "described" "Described App" "${sleep} 3103" {
            icon = "foot";
            genericName = "ElyGenericTag";
            comment = "ElyCommentOnlySentence";
          })
          # Desktop IDs whose app unit names come to 255 bytes, and 256 with one more byte (docs/elyd.md section 2).
          (entry "edge-${lib.strings.replicate 207 "a"}" "Edge Probe" "${recorder} edge" { })
          (entry "over-${lib.strings.replicate 208 "a"}" "Over Probe" "${recorder} over" { })
          # A quoted "$" is written "\$" in a desktop file (Desktop Entry spec, "The Exec key").
          (entry "argv" "Argv Probe" ''${recorder} argv "\$HOME" "\''${PATH}" "two words"'' { })
          (entry "terminal" "Terminal Probe" ''${recorder} terminal "\$HOME" "\''${PATH}" "two words"'' {
            terminal = true;
          })
          (entry "terminal-missing" "Terminal Missing" "/run/ely-test-missing-program" { terminal = true; })
          (entry "terminal-interpreter" "Terminal Interpreter" "${badInterpreter}" { terminal = true; })
          (entry "terminal-interrupt" "Terminal Interrupt" "${recorder} interrupt" { terminal = true; })
          (terminalEntry "footclient-no-wait" "${lib.getExe' pkgs.foot "footclient"} --no-wait")
          (terminalEntry "interrupt" "${interruptTerminal}")
          (terminalEntry "stuck" "${stuckTerminal}")
          (terminalEntry "proxy" "${proxyTerminal}")
          (sortApp "ci" "次")
          (sortApp "a" "啊")
          (sortApp "bo" "波")
          # While /run/ely-test-gate exists, a launch waits until the test writes to that FIFO, so a launch can be held across closing and reopening.
          (lib.hiPrio (
            pkgs.writeShellScriptBin "systemd-run" ''
              if [ -p /run/ely-test-gate ]; then read -r _ < /run/ely-test-gate; fi
              exec ${config.systemd.package}/bin/systemd-run "$@"
            ''
          ))
        ];
        # A session-wide LC_ALL that conflicts with the launcher's zh_CN collation.
        environment.sessionVariables.LC_ALL = "en_US.UTF-8";
        # The terminal cases are written against foot.
        xdg.terminal-exec.settings.default = [ "foot.desktop" ];
        # No terminal can be chosen: the default list names a missing entry and the installed ones are excluded from the fallback.
        specialisation.noTerminal.configuration.xdg.terminal-exec.settings.default = lib.mkForce [
          "ely-test-missing.desktop"
          "-${self.packages.${pkgs.stdenv.hostPlatform.system}.ely-terminal.desktopId}"
          "-foot.desktop"
          "-footclient.desktop"
          "-foot-server.desktop"
          "-ely-test-footclient-no-wait.desktop"
          "-ely-test-interrupt.desktop"
          "-ely-test-stuck.desktop"
          "-ely-test-proxy.desktop"
        ];
        specialisation.localAi.configuration.environment.etc."ely/shell".source =
          lib.mkForce shellWithLocalAi;
      };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      from PIL import ImageChops

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      TOKENS = json.load(open("${../../design/tokens.json}"))
      ${desktop.motionHelpers (lib.getExe pkgs.nodejs)}
      WTYPE = "${lib.getExe pkgs.wtype}"
      JQ = "${lib.getExe pkgs.jq}"
      SLEEP = "${sleep}"
      FOOT = "${lib.getExe pkgs.foot}"
      PERL = "${lib.getExe pkgs.perl}"
      GATE = "/run/ely-test-gate"
      LAUNCHER = TOKENS["size"]["launcher"]
      PAD = TOKENS["space"]["lg"]
      THICKNESS = TOKENS["size"]["frame"]["thickness"]
      CORNER = THICKNESS + 2 * TOKENS["radius"]["frame"]
      FIXTURES = ["Ely Test Alpha", "Ely Test Beta", "Ely Test Broken"]

      # Every read also checks that the list view shows exactly the rows the launcher computed, and highlights the selected one.
      def wait_state(predicate):
          def check(state):
              return state["listed"] == len(state["rows"]) and state["current"] == state["selected"] and predicate(state)
          state = json.loads(wait_ipc(lambda output: check(json.loads(output)), "launcher", "state"))
          machine.log(f"launcher state: {json.dumps(state, ensure_ascii=False)}")
          return state

      def wait_received(expected):
          machine.log(f"ai-panel received: {wait_ipc(lambda output: json.loads(output) == expected, 'ai-panel', 'received')}")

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

      def recorded(name):
          path = f"/tmp/ely-test-argv-{name}"
          raw = wait_for_output(machine, f"cat {path}", lambda output: output.endswith("\0"))
          return raw[:-1].split("\0")

      def open_with_keys(key="meta_l-spc"):
          machine.send_key(key)
          wait_layer(True)
          # Keys sent before the compositor gives the launcher keyboard focus would reach another window.
          return wait_state(lambda state: state["shown"] and state["focused"] and state["query"] == "")

      def launcher_log():
          return [line for line in machine.succeed(user_shell(qs_line("log", "--no-color"))).splitlines() if "launcher: " in line]

      # The drawer's motions in the shell's log since `start` launcher lines: kind, how it ended and its frames as [ms, reach].
      def drawer_motions(start):
          log = "\n".join(launcher_log()[start:])
          return [(kind, how, json.loads(frames)) for kind, how, frames in re.findall(r"launcher: drawer (\w+) motion (\w+) at reach -?\d+; frames (\[.*\])", log)]

      # The open drawer at rest: from the bottom frame, centred, size.launcher.width wide, as deep as its rows, the error line and the capsule with the padding, the capsule lowest (L1, L4).
      def check_drawer(state):
          drawer, capsule, screen = state["drawer"], state["capsule"], state["screen"]
          assert drawer["y"] + drawer["height"] == screen["height"], state
          assert abs(drawer["x"] + drawer["width"] / 2 - screen["width"] / 2) <= 1 and drawer["width"] == min(LAUNCHER["width"], screen["width"] - 2 * CORNER), state
          rows = min(len(state["rows"]), LAUNCHER["maxRows"]) * LAUNCHER["rowHeight"]
          error = 0 if state["error"] == "" else state["errorRect"]["height"] + TOKENS["space"]["sm"]
          reach = drawer["height"] - THICKNESS
          assert reach == min(rows + TOKENS["space"]["sm"] + error + LAUNCHER["inputHeight"] + 2 * PAD, screen["height"] - TOKENS["size"]["bar"]["height"] - CORNER), state
          assert capsule["y"] + capsule["height"] == drawer["y"] + reach - PAD, state
          assert all(rect is None or rect["y"] + rect["height"] <= capsule["y"] for rect in state["rowRects"]), state

      # Run only when typed text did not reach the launcher: which surface holds the keyboard, whether a modifier is still down.
      def log_input_state():
          for command in ["hyprctl -i 0 -j activewindow", "hyprctl -i 0 -j clients", "hyprctl -i 0 -j layers", "hyprctl -i 0 -j devices", "tail -n 200 $XDG_RUNTIME_DIR/hypr/*/hyprland.log"]:
              machine.log(f"{command}: {machine.execute(user_shell(command))[1]}")
          machine.log(f"launcher state: {machine.execute(ipc_command('launcher', 'state'))[1]}")
          machine.log(f"qs log: {machine.execute(user_shell(qs_line('log') + ' | tail -n 100'))[1]}")
          machine.execute(user_shell(f"{WTYPE} x"))
          machine.log(f"launcher state after wtype x: {machine.execute(ipc_command('launcher', 'state'))[1]}")
          machine.send_chars("y")
          machine.log(f"launcher state after QEMU y: {machine.execute(ipc_command('launcher', 'state'))[1]}")
          machine.log(f"devices after: {machine.execute(user_shell('hyprctl -i 0 -j devices'))[1]}")

      def type_query(text):
          machine.send_chars(text)
          try:
              return wait_state(lambda state: state["query"] == text)
          except Exception:
              log_input_state()
              raise

      # Characters the QEMU keyboard cannot type (full-width, Chinese) go through the Wayland virtual keyboard.
      def type_unicode(text):
          machine.succeed(user_shell(f"{WTYPE} {shlex.quote(text)}"))
          return wait_state(lambda state: state["query"] == text)

      def close_with_esc():
          machine.send_key("esc")
          wait_layer(False)
          wait_state(lambda state: not state["shown"] and not state["visible"])

      def set_scale(scale):
          name = monitor()["name"]
          lua = f'hl.monitor({{ output = "{name}", mode = "preferred", position = "auto", scale = {scale} }})'
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_for_output(machine, user_shell("hyprctl -i 0 -j monitors"), lambda output: [m["scale"] for m in json.loads(output)] == [scale])

      # The shell's own log: the launcher's QML must not warn. IpcHandler reports its read-only `shown` property this way, as for other modules.
      def check_log():
          log = machine.succeed(user_shell(qs_line("log")))
          machine.log(log)
          warnings = [line for line in log.splitlines() if "@modules/launcher/" in line and 'Signal detected: "shownChanged"' not in line]
          assert warnings == [], warnings

      # Terminal launches wait for their receipt on a FIFO in the runtime directory; none may be left behind.
      def assert_no_receipts():
          left = [name for name in machine.succeed(user_shell("ls -A $XDG_RUNTIME_DIR")).split() if name.startswith("ely-launcher-receipt-")]
          assert left == [], left

      # For each `sleep infinity`, the process names of its parent and grandparent.
      def sleep_chains():
          parent = {pid: ppid for pid, ppid in (line.split() for line in machine.succeed("ps -eo pid=,ppid=").splitlines())}
          table = [line.split(None, 1) for line in machine.succeed("ps -eo pid=,args=").splitlines()]
          return [[machine.succeed(f"cat /proc/{parent[pid]}/comm").strip(), machine.succeed(f"cat /proc/{parent[parent[pid]]}/comm").strip()] for pid, args in table if args == f"{SLEEP} infinity"]

      # In the interrupt terminal the helper's child cannot exec the recorder while /run/ely-test-exec-gate is not written: that child's and the helper's pids.
      def held_helper():
          def find(output):
              rows = [line.split(None, 2) for line in output.splitlines()]
              args = {row[0]: row[2] if len(row) == 3 else "" for row in rows}
              for row in rows:
                  parent = args.get(row[1], "")
                  if parent.split()[:3] == [PERL, "/etc/ely/shell/modules/launcher/terminal.pl", "exec"] and "ely-test-record interrupt" in parent:
                      return row[0], row[1]
              return None
          return find(wait_for_output(machine, "ps -eo pid=,ppid=,args=", lambda output: find(output) is not None))

      def client_classes(output):
          return [client["class"] for client in json.loads(output)]

      # The user's xdg-terminals.list comes first in xdg-terminal-exec's search, so a test can pick the default terminal at run time; None restores the system's.
      def use_terminal(entry_id):
          # Its cache is keyed on `ls -l` of the config, which shows minutes only: two same-length lists written within a minute would share it.
          machine.succeed(user_shell("rm -f ~/.cache/xdg-terminal-exec"))
          if entry_id is None:
              machine.succeed(user_shell("rm ~/.config/xdg-terminals.list"))
          else:
              machine.succeed(user_shell(f"mkdir -p ~/.config && echo {entry_id} > ~/.config/xdg-terminals.list"))
          chosen = machine.succeed(user_shell("xdg-terminal-exec --print-id")).strip()
          assert chosen == (entry_id or "foot.desktop"), chosen

      # Enter on the only match fails to launch it: the launcher stays open with the launch error and no window opens. after_enter runs right after Enter.
      def launch_fails(query, app, after_enter=lambda: None):
          before = client_classes(machine.succeed(user_shell("hyprctl -i 0 -j clients")))
          open_with_keys()
          state = type_query(query)
          assert titles(state)[0] == app and state["selected"] == 0, state
          machine.send_key("ret")
          after_enter()
          state = wait_state(lambda state: state["error"] != "" and state["launch"] == {"app": app, "done": True})
          assert state["shown"] and state["error"] == STRINGS["launcher.error.launch_failed"].replace("{app}", app), state
          assert "ely-launcher" in namespaces()
          # A terminal that did open closes again once its command failed.
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: client_classes(output) == before)
          assert_no_receipts()
          close_with_esc()

      start_all()
      wait_for_shell(machine)
      machine.succeed(user_shell(NO_KEY_REPEAT))
      assert json.loads(machine.succeed(user_shell("hyprctl -i 0 -j getoption input:repeat_rate")))["int"] == 0
      foot_name = next(line[len("Name="):] for line in machine.succeed("cat /run/current-system/sw/share/applications/foot.desktop").splitlines() if line.startswith("Name="))

      with subtest("A single SUPER press opens the launcher and another closes it; SUPER with another key does not (L2, H6)"):
          start = len(launcher_log())
          machine.send_key("meta_l-q")
          open_with_keys("meta_l")
          machine.send_key("meta_l")
          wait_layer(False)
          wait_state(lambda state: not state["shown"] and not state["visible"])
          toggles = [line for line in launcher_log()[start:] if re.search(r"launcher: (opened|closed)", line)]
          assert len(toggles) == 2 and "opened" in toggles[0] and "closed" in toggles[1], toggles

      with subtest("No scrim: the screen around the open drawer stays as it was (L1)"):
          ipc_void("background", "toggle")
          before = screenshot("before").getpixel((100, 400))
          open_with_keys()
          wait_state(lambda state: state["settled"])
          after = screenshot("after").getpixel((100, 400))
          assert before == after, (before, after)
          close_with_esc()
          ipc_void("background", "toggle")

      with subtest("Opening and closing the launcher: the drawer's edge moves on the spring by rule 6 (L4)"):
          ipc_void("background", "toggle")
          opens: list[list[list[int]]] = []
          closes: list[list[list[int]]] = []
          bound = monitor()["height"] - TOKENS["size"]["bar"]["height"] - CORNER
          # D25: batches of 10 until 5 of each direction are usable, at most 100; a direction's first verdict is final.
          judged, excluded = set(), {"open": 0, "close": 0}
          while True:
              for _ in range(10):
                  start = len(launcher_log())
                  open_with_keys()
                  wait_state(lambda state: state["settled"])
                  close_with_esc()
                  wait_for_output(machine, user_shell(qs_line("log", "--no-color")), lambda _: len(drawer_motions(start)) == 2)
                  motions = drawer_motions(start)
                  assert [motion[:2] for motion in motions] == [("open", "ended"), ("close", "ended")], motions
                  opens.append(motions[0][2])
                  closes.append(motions[1][2])
              for name, recordings, options in [("open", opens, {"roomPx": bound - opens[0][-1][1]}), ("close", closes, {"closing": True})]:
                  if name in judged:
                      continue
                  verdict, total = judge(recordings, **options)
                  machine.log(f"launcher {name}: batch {len(recordings) // 10} excluded {total - excluded[name]} of 10")
                  excluded[name] = total
                  if verdict is not None:
                      assert verdict["failures"] == [], (name, verdict)
                      judged.add(name)
              if len(judged) == 2 or len(opens) >= 100:
                  break
          assert len(judged) == 2, f"fewer than 5 usable recordings in {len(opens)}: {judged}"
          ipc_void("background", "toggle")

      with subtest("Esc while the drawer follows a filter turns it back from where it is at its velocity (L4)"):
          open_with_keys()
          height = wait_state(lambda state: state["settled"])["drawer"]["height"]
          start = len(launcher_log())
          # One command in the VM types the filter and presses Esc once the drawer has moved, so Esc lands in the resize, past its first frame (TASKS.md T58b).
          machine.succeed(user_shell(f"{WTYPE} zzqq && end=$((SECONDS + 10)) && until {ipc_line('launcher', 'state')} | {JQ} -e '.drawer.height != {height}' > /dev/null; do [ $SECONDS -lt $end ] || exit 1; done && {WTYPE} -k Escape"))
          wait_layer(False)
          lines = [line for line in launcher_log()[start:] if "launcher: drawer " in line]
          close = next(index for index, line in enumerate(lines) if "drawer close motion starts" in line)
          turned = re.search(r"drawer resize motion retargeted at reach (\d+);", lines[close - 1])
          began = re.search(r"from reach (\d+) at (-?\d+) px/s", lines[close])
          assert turned is not None and began is not None and turned.group(1) == began.group(1) and int(began.group(2)) != 0, lines

      with subtest("SUPER + Space opens the ely-launcher layer and the typed characters reach its query"):
          assert "ely-launcher" not in namespaces()
          state = open_with_keys()
          assert state["error"] == "", state
          assert "ask" not in [row["kind"] for row in state["rows"]], state
          check_drawer(wait_state(lambda state: state["settled"]))
          type_query("foot")

      with subtest("The typed app is the first result; Enter launches it and closes the launcher"):
          state = wait_state(lambda state: state["query"] == "foot")
          assert state["rows"][0] == {"kind": "app", "title": foot_name, "enabled": True}, state
          assert state["selected"] == 0 and state["rows"][-1] == {"kind": "ask", "title": STRINGS["launcher.ai_unavailable"], "enabled": False}, state
          machine.send_key("ret")
          wait_layer(False)
          wait_state(lambda state: not state["shown"])
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: [client["class"] for client in json.loads(output)] == ["foot"])

      with subtest("Up moves the selection away from the capsule and Down toward it, without wrapping, and Enter launches the selected app"):
          open_with_keys()
          state = type_query("ely test")
          assert titles(state) == [*FIXTURES, STRINGS["launcher.ai_unavailable"]] and state["selected"] == 0, state
          machine.send_key("down")
          machine.send_key("up")
          machine.send_key("up")
          machine.send_key("ctrl-n")
          state = wait_state(lambda state: state["selected"] == 1 and state["settled"])
          check_drawer(state)
          ys = [rect["y"] for rect in state["rowRects"]]
          assert ys == sorted(ys, reverse=True), state
          machine.send_key("ret")
          wait_layer(False)
          wait_for_output(machine, "ps -eo args=", lambda output: f"{SLEEP} 3102" in output.splitlines())
          assert f"{SLEEP} 3101" not in processes()

      with subtest("A window that maps while the launcher is open does not take the keyboard from it"):
          open_with_keys()
          before = len(json.loads(machine.succeed(user_shell("hyprctl -i 0 -j clients"))))
          machine.succeed(user_shell(f"systemd-run --user --collect --unit=ely-test-late-window {FOOT}"))
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == before + 1)
          type_query("ely test alpha")
          close_with_esc()
          machine.succeed(user_shell("systemctl --user stop ely-test-late-window"))
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == before)

      with subtest("A window that closes while the launcher is open does not take the keyboard from it"):
          before = len(json.loads(machine.succeed(user_shell("hyprctl -i 0 -j clients"))))
          machine.succeed(user_shell(f"systemd-run --user --collect --unit=ely-test-closing-window {FOOT}"))
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == before + 1)
          open_with_keys()
          machine.succeed(user_shell("systemctl --user stop ely-test-closing-window"))
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == before)
          type_query("ely test alpha")
          close_with_esc()

      with subtest("An app that cannot be executed keeps the launcher open and shows the launch error"):
          open_with_keys()
          state = type_query("broken")
          assert titles(state)[0] == "Ely Test Broken" and state["selected"] == 0, state
          machine.send_key("ret")
          state = wait_state(lambda state: state["error"] != "" and state["settled"])
          assert state["shown"] and state["error"] == STRINGS["launcher.error.launch_failed"].replace("{app}", "Ely Test Broken"), state
          check_drawer(state)
          assert state["errorRect"]["y"] + state["errorRect"]["height"] <= state["capsule"]["y"], state
          assert "ely-launcher" in namespaces()
          close_with_esc()

      with subtest("The launched program receives the desktop entry's arguments verbatim, $ included, in a unit named for elyd"):
          open_with_keys()
          state = type_query("argv probe")
          assert titles(state)[0] == "Argv Probe", state
          machine.send_key("ret")
          wait_layer(False)
          argv = recorded("argv")
          assert argv == ["argv", "$HOME", "''${PATH}", "two words"], argv
          unit = machine.succeed("cat /tmp/ely-test-unit-argv").strip()
          assert re.fullmatch(r"app-ely-ely\\x2dtest\\x2dargv-[0-9a-f]+\.service", unit), unit

      with subtest("An app unit name of 255 bytes is used, and an app one byte longer launches in a unit systemd names"):
          open_with_keys()
          state = type_query("edge probe")
          assert titles(state)[0] == "Edge Probe", state
          machine.send_key("ret")
          wait_layer(False)
          assert recorded("edge") == ["edge"]
          unit = machine.succeed("cat /tmp/ely-test-unit-edge").strip()
          assert len(unit) == 255 and re.fullmatch(r"app-ely-ely\\x2dtest\\x2dedge\\x2da{207}-[0-9a-f]{8}\.service", unit), unit
          open_with_keys()
          state = type_query("over probe")
          assert titles(state)[0] == "Over Probe", state
          machine.send_key("ret")
          wait_layer(False)
          assert recorded("over") == ["over"]
          unit = machine.succeed("cat /tmp/ely-test-unit-over").strip()
          assert re.fullmatch(r"run-[^/]+\.service", unit), unit
          assert any("ely-test-over-" in line and "is too long for an app unit name" in line for line in launcher_log()), "no log line for the long ID"

      with subtest("A Terminal=true entry runs its command inside the system's default terminal"):
          open_with_keys()
          type_query("terminal probe")
          machine.send_key("ret")
          wait_layer(False)
          argv = recorded("terminal")
          assert argv == ["terminal", "$HOME", "''${PATH}", "two words"], argv
          unit = machine.succeed("cat /tmp/ely-test-unit-terminal").strip()
          assert re.fullmatch(r"app-ely-ely\\x2dtest\\x2dterminal-[0-9a-f]+\.service", unit), unit
          # Both probes end in `sleep infinity`; only the terminal probe's runs under foot, as the child of the receipt helper.
          chains = sleep_chains()
          assert chains.count(["perl", "foot"]) == 1, chains
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: client_classes(output) == ["foot", "foot"])
          assert_no_receipts()

      with subtest("A Terminal=true entry whose program is missing keeps the launcher open with the launch error, and no terminal opens"):
          launch_fails("terminal missing", "Terminal Missing")

      with subtest("A Terminal=true entry whose program exists but cannot be executed keeps the launcher open with the launch error, and no terminal stays"):
          launch_fails("terminal interpreter", "Terminal Interpreter")

      with subtest("Without a terminal to choose, a Terminal=true entry keeps the launcher open with the launch error"):
          machine.succeed("/run/current-system/specialisation/noTerminal/bin/switch-to-configuration test")
          machine.fail(user_shell("xdg-terminal-exec --print-id"))
          launch_fails("terminal probe", "Terminal Probe")
          machine.succeed("/run/booted-system/bin/switch-to-configuration test")
          machine.succeed(user_shell("xdg-terminal-exec --print-id"))

      with subtest("A terminal client that exits before its server runs the command still counts as launched"):
          machine.succeed(user_shell(f"systemd-run --user --collect --unit=ely-test-foot-server {FOOT} --server"))
          wait_for_output(machine, user_shell("ls -A $XDG_RUNTIME_DIR"), lambda output: "foot-wayland-1.sock" in output.split())
          use_terminal("ely-test-footclient-no-wait.desktop")
          machine.succeed("rm /tmp/ely-test-argv-terminal")
          open_with_keys()
          type_query("terminal probe")
          machine.send_key("ret")
          wait_layer(False)
          state = wait_state(lambda state: state["launch"] == {"app": "Terminal Probe", "done": True})
          assert not state["shown"] and not state["error"], state
          argv = recorded("terminal")
          assert argv == ["terminal", "$HOME", "''${PATH}", "two words"], argv
          assert_no_receipts()
          use_terminal(None)

      with subtest("A terminal client whose service ends before the command runs elsewhere still counts as launched"):
          machine.succeed("mkfifo -m 666 /run/ely-test-proxy-gate")
          use_terminal("ely-test-proxy.desktop")
          machine.succeed("rm /tmp/ely-test-argv-terminal")
          open_with_keys()
          type_query("terminal probe")
          machine.send_key("ret")
          unit = wait_for_output(machine, "cat /tmp/ely-test-proxy-unit", lambda output: output.strip().endswith(".service")).strip()
          # Inactive means its ExecStopPost has run too, so the launcher saw the client's service end before the command could run.
          wait_for_output(machine, user_shell(f"systemctl --user is-active {unit} || true"), lambda output: output.strip() in ["inactive", "failed"])
          machine.succeed("echo go > /run/ely-test-proxy-gate")
          wait_layer(False)
          state = wait_state(lambda state: state["launch"] == {"app": "Terminal Probe", "done": True})
          assert not state["shown"] and not state["error"], state
          argv = recorded("terminal")
          assert argv == ["terminal", "$HOME", "''${PATH}", "two words"], argv
          assert_no_receipts()
          use_terminal(None)
          machine.succeed("rm /run/ely-test-proxy-gate")

      with subtest("A helper killed before it executes the command is a launch failure"):
          machine.succeed("mkfifo -m 666 /run/ely-test-exec-gate")
          use_terminal("ely-test-interrupt.desktop")

          def kill_helper():
              machine.succeed("kill -KILL {} {}".format(*held_helper()))

          launch_fails("terminal interrupt", "Terminal Interrupt", kill_helper)
          machine.fail("cat /tmp/ely-test-argv-interrupt")
          use_terminal(None)
          machine.succeed("rm /run/ely-test-exec-gate")

      with subtest("Only the helper's child dying before it executes the command is a launch failure too"):
          machine.succeed("mkfifo -m 666 /run/ely-test-exec-gate")
          use_terminal("ely-test-interrupt.desktop")

          def kill_child():
              machine.succeed(f"kill -KILL {held_helper()[0]}")

          launch_fails("terminal interrupt", "Terminal Interrupt", kill_child)
          machine.fail("cat /tmp/ely-test-argv-interrupt")
          use_terminal(None)
          machine.succeed("rm /run/ely-test-exec-gate")

      with subtest("Matches are ordered by name in zh_CN (pinyin) collation, also under a conflicting LC_ALL"):
          hyprland = machine.succeed(HYPRLAND).split()
          assert len(hyprland) == 1, hyprland
          assert "LC_ALL=en_US.UTF-8" in machine.succeed(f"cat /proc/{hyprland[0]}/environ").split("\0")
          open_with_keys()
          state = type_query("elysort")
          assert titles(state) == ["啊", "波", "次", STRINGS["launcher.ai_unavailable"]], titles(state)
          close_with_esc()

      with subtest("App rows show only their name (D17(4)); GenericName is searched while Comment is not"):
          desktop_file = machine.succeed("cat /run/current-system/sw/share/applications/ely-test-described.desktop")
          assert "GenericName=ElyGenericTag" in desktop_file and "Comment=ElyCommentOnlySentence" in desktop_file, desktop_file

          def assert_row_texts(state):
              checked = 0
              for index, row in enumerate(state["rows"]):
                  shown = state["rowTexts"][index]
                  if shown is None:
                      continue
                  checked += 1
                  if row["kind"] == "app":
                      expected = [row["title"]] if state["rowIcons"][index] else [row["title"][:1], row["title"]]
                  elif row["kind"] == "ask":
                      expected = [row["title"], STRINGS["common.ai.mode.none"]]
                  else:
                      expected = [row["title"]]
                  assert shown == expected, (index, row, shown, state["rowIcons"][index])
              assert checked >= min(len(state["rows"]), LAUNCHER["maxRows"]), (checked, len(state["rows"]))

          open_with_keys()
          state = type_query("elygenerictag")
          assert [row["title"] for row in state["rows"] if row["kind"] == "app"] == ["Described App"], state
          state = wait_state(lambda state: state["settled"] and state["rowIcons"][0])
          assert state["rowTexts"][0] == ["Described App"], state
          assert_row_texts(state)
          close_with_esc()

          open_with_keys()
          state = type_query("elycommentonlysentence")
          assert [row["kind"] for row in state["rows"]] == ["notice", "ask"], state
          assert_row_texts(wait_state(lambda state: state["settled"]))
          close_with_esc()

          open_with_keys()
          assert_row_texts(wait_state(lambda state: state["settled"]))
          state = type_query("foot")
          state = wait_state(lambda state: state["settled"] and all(state["rowIcons"][i] for i, row in enumerate(state["rows"]) if row["kind"] == "app"))
          assert all(state["rowTexts"][i] == [row["title"]] for i, row in enumerate(state["rows"]) if row["kind"] == "app"), state
          assert_row_texts(state)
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

      with subtest("The settings are found by name; without the configuration channel they only open panels, and say so (T84b)"):
          close_with_esc()
          open_with_keys()
          state = type_unicode(STRINGS["settings.title"])
          assert state["rows"][0] == {"kind": "settings", "title": STRINGS["settings.title"], "enabled": True} and state["selected"] == 0, state
          machine.send_key("ret")
          state = wait_state(lambda state: state["layer"] == "settings" and state["settled"])
          assert titles(state) == [*(STRINGS[f"settings.panel.{name}"] for name in ["control_center", "ai", "weather", "session"]), STRINGS["settings.unavailable"]] and state["rows"][-1]["kind"] == "notice", state
          machine.send_key("esc")
          wait_state(lambda state: state["layer"] == "apps" and state["query"] == "")

      with subtest("Esc closes the launcher; it opens again with an empty query"):
          close_with_esc()
          state = open_with_keys()
          assert sorted({row["kind"] for row in state["rows"]}) == ["app", "settings"], state
          state = type_query("?hello")
          assert state["rows"] == [{"kind": "ask", "title": STRINGS["launcher.ai_unavailable"], "enabled": False}], state
          machine.send_key("ret")
          state = wait_state(lambda state: state["query"] == "?hello")
          assert state["shown"] and state["ask"]["text"] == "", state
          close_with_esc()

      with subtest("A launch still running when the launcher is closed and reopened does not touch the new opening"):
          machine.succeed(f"mkfifo -m 666 {GATE}")
          for app, query in [("Ely Test Alpha", "ely test alpha"), ("Ely Test Broken", "ely test broken"), ("Terminal Missing", "terminal missing")]:
              open_with_keys()
              type_query(query)
              machine.send_key("ret")
              wait_state(lambda state: state["launch"]["app"] == app and not state["launch"]["done"])
              close_with_esc()
              open_with_keys()
              type_query("zzqq")
              machine.succeed(f"echo go > {GATE}")
              state = wait_state(lambda state: state["launch"]["app"] == app and state["launch"]["done"])
              assert state["shown"] and state["query"] == "zzqq" and state["error"] == "", state
              close_with_esc()
          machine.succeed(f"rm {GATE}")
          assert_no_receipts()

      with subtest("A real pointer: moving onto a row selects it, a pointer resting over the list does not, clicks launch and a click outside the drawer closes"):
          pointer_at(4, monitor()["height"] / monitor()["scale"] - 4)
          open_with_keys()
          state = type_query("ely test")
          assert state["selected"] == 0, state
          pointer_at(*centre(state["rowRects"][2]))
          state = wait_state(lambda state: state["selected"] == 2)
          machine.send_chars(" b")
          state = wait_state(lambda state: state["query"] == "ely test b" and titles(state)[:2] == ["Ely Test Beta", "Ely Test Broken"])
          assert state["selected"] == 0, state
          before = processes().count(f"{SLEEP} 3102")
          click_rect(state["rowRects"][0])
          wait_layer(False)
          wait_for_output(machine, "ps -eo args=", lambda output: output.splitlines().count(f"{SLEEP} 3102") == before + 1)
          state = open_with_keys()
          click_at(4, state["screen"]["height"] - 4)
          wait_layer(False)
          wait_state(lambda state: not state["shown"])

      with subtest("A pointer already resting over the list when the launcher opens does not select a row"):
          open_with_keys()
          state = type_query("ely test")
          pointer_at(*centre(state["rowRects"][2]))
          wait_state(lambda state: state["selected"] == 2)
          close_with_esc()
          open_with_keys()
          state = type_query("ely test")
          assert state["selected"] == 0, state
          close_with_esc()

      with subtest("On a short logical screen the drawer stops at the bar's corners and the list scrolls to its last row"):
          set_scale(2)
          open_with_keys()
          state = wait_state(lambda state: state["settled"])
          check_drawer(state)
          drawer, view = state["drawer"], state["list"]
          assert drawer["y"] >= TOKENS["size"]["bar"]["height"] + CORNER - THICKNESS and view["y"] >= drawer["y"] + PAD, state
          last = len(state["rows"]) - 1
          for _ in range(last):
              machine.send_key("up")
          state = wait_state(lambda state: state["selected"] == last)
          row, view = state["rowRects"][last], state["list"]
          assert row is not None and view["y"] <= row["y"] and row["y"] + row["height"] <= view["y"] + view["height"], state
          close_with_esc()
          set_scale(1)

      with subtest("With a local AI provider, a ? or ？ prefix plus Enter sends the text to ai-panel ask and closes the launcher"):
          check_log()
          machine.succeed("/run/current-system/specialisation/localAi/bin/switch-to-configuration test")
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          wait_state(lambda state: not state["shown"])
          wait_received([])
          open_with_keys()
          state = type_query("?  hello world ")
          assert state["rows"] == [{"kind": "ask", "title": ask_title("hello world"), "enabled": True}] and state["selected"] == 0, state
          machine.send_key("ret")
          wait_layer(False)
          wait_received(["hello world"])
          open_with_keys()
          state = type_unicode("？你好 ")
          assert state["rows"] == [{"kind": "ask", "title": ask_title("你好"), "enabled": True}], state
          machine.send_key("ret")
          wait_layer(False)
          wait_received(["hello world", "你好"])

      with subtest("Text that looks like an option reaches ai-panel as is"):
          open_with_keys()
          type_query("?--help")
          machine.send_key("ret")
          wait_layer(False)
          wait_received(["hello world", "你好", "--help"])
          open_with_keys()
          type_query("-x --y")
          machine.send_key("ctrl-ret")
          wait_layer(False)
          wait_received(["hello world", "你好", "--help", "-x --y"])

      with subtest("Markup and $ sequences in the input are shown and sent as plain text"):
          open_with_keys()
          state = type_query("?<b>x</b>$&")
          assert state["rows"] == [{"kind": "ask", "title": ask_title("<b>x</b>$&"), "enabled": True}], state
          assert state["plainText"] == {"titles": [True], "error": True}, state
          machine.send_key("ret")
          wait_layer(False)
          wait_received(["hello world", "你好", "--help", "-x --y", "<b>x</b>$&"])

      with subtest("Without a prefix the ask-AI row is last, and Ctrl+Enter on any row sends the whole input"):
          open_with_keys()
          state = type_query("ely test")
          assert titles(state) == [*FIXTURES, ask_title("ely test")] and state["rows"][-1]["enabled"], state
          assert state["plainText"] == {"titles": [True] * 4, "error": True}, state
          machine.send_key("ctrl-ret")
          wait_layer(False)
          wait_received(["hello world", "你好", "--help", "-x --y", "<b>x</b>$&", "ely test"])

      with subtest("A terminal that never runs the command fails the launch at the deadline, and the next launch starts at once"):
          use_terminal("ely-test-stuck.desktop")
          launch_fails("terminal probe", "Terminal Probe")
          use_terminal(None)
          before = processes().count(f"{SLEEP} 3101")
          open_with_keys()
          type_query("ely test alpha")
          machine.send_key("ret")
          wait_layer(False)
          wait_for_output(machine, "ps -eo args=", lambda output: output.splitlines().count(f"{SLEEP} 3101") == before + 1)

      with subtest("A systemd-run that does not return fails the launch at the deadline, is ended, and the next launch starts at once"):
          machine.succeed(f"mkfifo -m 666 {GATE}")
          launch_fails("terminal probe", "Terminal Probe")
          left = [line for line in processes() if "/bin/systemd-run " in line and "ely-launcher-receipt-" in line]
          assert left == [], left
          machine.succeed(f"rm {GATE}")
          before = processes().count(f"{SLEEP} 3101")
          open_with_keys()
          type_query("ely test alpha")
          machine.send_key("ret")
          wait_layer(False)
          wait_for_output(machine, "ps -eo args=", lambda output: output.splitlines().count(f"{SLEEP} 3101") == before + 1)

      with subtest("A terminal that reaches the command only after the deadline does not run it, and a retry runs it once"):
          machine.succeed("mkfifo -m 666 /run/ely-test-proxy-gate")
          machine.succeed("rm -f /tmp/ely-test-argv-terminal /tmp/ely-test-proxy-done")
          use_terminal("ely-test-proxy.desktop")
          windows = client_classes(machine.succeed(user_shell("hyprctl -i 0 -j clients")))
          launch_fails("terminal probe", "Terminal Probe")
          # The proxy service blocks opening the gate until it is written (wait_for_partner).
          wait_for_output(machine, "ps -eo wchan:32=,args=", lambda output: any(line.split()[:1] == ["wait_for_partner"] and "ely-test-proxy-server" in line for line in output.splitlines()))
          machine.succeed("echo go > /run/ely-test-proxy-gate")
          wait_for_output(machine, "ls /tmp/ely-test-proxy-done /tmp/ely-test-argv-terminal 2>/dev/null || true", lambda output: output.strip() != "")
          machine.fail("cat /tmp/ely-test-argv-terminal")
          status = machine.succeed("cat /tmp/ely-test-proxy-done").strip()
          assert status != "0", status
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: client_classes(output) == windows)
          use_terminal(None)
          machine.succeed("rm /run/ely-test-proxy-gate")
          probes = sleep_chains().count(["perl", "foot"])
          open_with_keys()
          type_query("terminal probe")
          machine.send_key("ret")
          wait_layer(False)
          argv = recorded("terminal")
          assert argv == ["terminal", "$HOME", "''${PATH}", "two words"], argv
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: sorted(client_classes(output)) == sorted([*windows, "foot"]))
          chains = sleep_chains()
          assert chains.count(["perl", "foot"]) == probes + 1, chains
          assert_no_receipts()

      with subtest("Screenshot: the open launcher with a query and its results, wallpaper drift paused"):
          ipc_void("ai-panel", "close")
          ipc_void("background", "toggle")
          open_with_keys()
          type_query("foot")
          # Wait out the opening animation: two consecutive frames must be identical.
          previous = screenshot("settle-0")
          for attempt in range(1, 20):
              current = screenshot(f"settle-{attempt}")
              if ImageChops.difference(previous, current).getbbox() is None:
                  break
              previous = current
          else:
              raise AssertionError("the launcher did not come to rest")
          machine.screenshot("launcher")
          close_with_esc()
          ipc_void("background", "toggle")
          check_log()
      assert_shell_kept(machine)
    '';
  }
else
  null
