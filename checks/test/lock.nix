# Boots ely.desktop and checks the lock screen (docs/design.md section 5): locking over IPC as Hyprland sees it, a wrong then a right password typed on the keyboard, input kept from the desktop while locked, a shell killed while locked, idle locking, and that the password is never logged.
{
  pkgs,
  lib,
  self,
}:
let
  user = "alice";
  desktop = import ./lib/desktop.nix { inherit self user; };
  # Spaces, capitals and punctuation, so a password split or echoed anywhere would show.
  password = "Ely lock-4471";
  node = idleSeconds: {
    imports = [ desktop.node ];
    environment.systemPackages = [ pkgs.foot ];
    users.users.${user}.password = lib.mkForce password;
    ely.desktop.lock = { inherit idleSeconds; };
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "lock";
    nodes = {
      machine = node null;
      idle = node 5;
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      RIGHT = ${builtins.toJSON password}
      WRONG = "wrong-Zq81 x"
      FOOT = "${lib.getExe pkgs.foot}"
      TYPED = "/tmp/ely-typed"

      def wait_locked(node, locked):
          """Wait until Hyprland itself reports the session lock as locked or not."""
          wait_for_output(node, user_shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

      def lock_state(node, predicate):
          output = wait_for_output(node, user_shell(ipc_line("lock", "state")), lambda output: predicate(json.loads(output)))
          state = json.loads(output)
          node.log(f"lock: {json.dumps(state, ensure_ascii=False)}")
          return state

      def shown(state):
          card = state["card"]
          return state["locked"] and state["secure"] and card is not None and card["visible"] and card["focused"]

      def namespaces(node):
          layers = json.loads(node.succeed(user_shell("hyprctl -i 0 -j layers")))
          return {layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level}

      def clients(node):
          return [client["class"] for client in json.loads(node.succeed(user_shell("hyprctl -i 0 -j clients")))]

      def submit(node, text, then):
          node.send_chars(text + "\n")
          return lock_state(node, then)

      start_all()
      wait_for_shell(machine)
      wait_for_shell(idle)

      with subtest("Hyprland lets a restarted lock client take the lock over"):
          option = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j getoption misc:allow_session_lock_restore")))
          assert option["bool"] is True and option["set"] is True, option

      with subtest("lock lock over IPC locks the session as Hyprland reports it, with the card focused"):
          # A terminal that writes whatever reaches it to TYPED; nothing typed while locked may arrive there.
          dispatch(f'hl.dsp.exec_cmd("{FOOT} sh -c \'cat > {TYPED}\'")')
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")
          machine.wait_until_succeeds(f"test -e {TYPED}", timeout=60)
          before = (namespaces(machine), clients(machine))
          wait_locked(machine, False)
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          state = lock_state(machine, shown)
          assert state["card"]["hint"] == "" and state["card"]["length"] == 0, state

      with subtest("A wrong password typed on the keyboard shows lock.error.auth_failed and the session stays locked"):
          submit(machine, WRONG, lambda state: state["phase"] == "ready" and state["card"]["hint"] == STRINGS["lock.error.auth_failed"] and state["card"]["length"] == 0)
          wait_locked(machine, True)

      with subtest("While locked, global shortcuts and typing reach no window and open nothing"):
          for key in ["meta_l-spc", "meta_l-a", "meta_l-n", "meta_l-shift-n", "meta_l-esc", "ctrl-alt-delete", "meta_l-q", "meta_l-2"]:
              machine.send_key(key)
          # Typed into the lock's field, so it is one more wrong password; its result shows every key before it has been handled.
          submit(machine, "foot", lambda state: state["phase"] == "ready" and state["card"]["hint"] == STRINGS["lock.error.auth_failed"] and state["card"]["length"] == 0)
          wait_locked(machine, True)
          assert (namespaces(machine), clients(machine)) == before, ((namespaces(machine), clients(machine)), before)
          assert machine.succeed(f"stat -c %s {TYPED}") == "0\n", machine.succeed(f"cat {TYPED}")
          wait_prop("false", "launcher", "shown")
          for function in ["aiPanelOpen", "controlCenterOpen"]:
              assert ipc("bar", function) == "false", function

      with subtest("The right password unlocks the session and the desktop layers come back"):
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          lock_state(machine, lambda state: not state["locked"] and state["surfaces"] == 0)
          wait_json("hyprctl -i 0 -j layers", lambda layers: {"ely-background", "ely-bar"} <= {layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level})
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")

      with subtest("Killing quickshell while locked keeps the session locked; a new shell shows the lock and unlocks with the password"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          machine.succeed(QUICKSHELL.replace("pgrep", "pkill -KILL", 1))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          wait_locked(machine, True)
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          machine.wait_until_succeeds(QUICKSHELL, timeout=60)
          lock_state(machine, shown)
          wait_locked(machine, True)
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          assert machine.succeed(f"stat -c %s {TYPED}") == "0\n", machine.succeed(f"cat {TYPED}")

      with subtest("With idleSeconds set, the session locks itself once input stops, also after an unlock"):
          wait_locked(idle, True)
          state = lock_state(idle, shown)
          assert state["idle"]["timeout"] == 5, state
          idle.send_chars(RIGHT + "\n")
          wait_locked(idle, False)
          wait_locked(idle, True)
          lock_state(idle, shown)

      with subtest("Screenshot of the lock screen"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          machine.send_key("shift")
          lock_state(machine, lambda state: shown(state) and state["card"]["awake"] and state["card"]["settled"])
          machine.screenshot("lock")

      with subtest("Neither password is in the journal or in any shell log"):
          for node in [machine, idle]:
              journal = node.succeed("journalctl --no-pager -o cat")
              logs = node.succeed(user_shell("find /run/user/$(id -u)/quickshell -type f -name '*.qslog'")).split()
              node.log(f"shell logs: {logs}")
              assert logs, "no shell log found"
              # QS_CONFIG_PATH selects a config, which `qs log` refuses together with a log file.
              texts = [node.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("log", "--no-color", path))) for path in logs]
              # The logs are read for real: some shell logged an unlock.
              assert any("lock: authentication succeeded" in text for text in texts), logs
              for path, text in zip(logs, texts):
                  for secret in [RIGHT, WRONG]:
                      assert secret not in text, (path, secret)
              for secret in [RIGHT, WRONG]:
                  assert secret not in journal, secret
    '';
  }
else
  null
