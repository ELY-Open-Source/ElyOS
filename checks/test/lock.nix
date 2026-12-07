# Boots ely.desktop and checks the lock screen (docs/design.md section 5): locking over IPC as Hyprland sees it, no other lock client while locked, a wrong then a right password typed on the keyboard, input kept from the desktop while locked, PAM that asks twice, hangs or is missing, a config reload and a killed shell while locked, idle locking, the delivery host, and that the password is never logged.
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
    environment.systemPackages = [
      pkgs.foot
      pkgs.swaylock
    ];
    users.users.${user}.password = lib.mkForce password;
    ely.desktop.lock = {
      inherit idleSeconds;
      authTimeoutSeconds = 5;
    };
  };
  pamModule = name: "${pkgs.pam}/lib/security/${name}.so";
  # A PAM module that asks one more question after the password; pam_unix stacked twice would reuse the cached password instead.
  secondPrompt =
    pkgs.runCommandCC "pam-second-prompt"
      {
        buildInputs = [ pkgs.pam ];
        source = pkgs.writeText "pam_second_prompt.c" ''
          #include <security/pam_ext.h>
          #include <security/pam_modules.h>
          #include <stdlib.h>
          int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
            char *response = NULL;
            if (pam_prompt(pamh, PAM_PROMPT_ECHO_OFF, &response, "Second password: ") != PAM_SUCCESS) return PAM_AUTH_ERR;
            free(response);
            return PAM_SUCCESS;
          }
          int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) { return PAM_SUCCESS; }
        '';
      }
      ''
        mkdir -p $out/lib/security
        $CC -shared -fPIC -o $out/lib/security/pam_second_prompt.so $source -lpam
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "lock";
    # hosts/vm takes the flake as a module argument.
    node.specialArgs = { inherit self; };
    nodes = {
      machine = node null;
      idle = node 5;
      # The delivery VM as shipped, with idle locking after a few seconds.
      delivery = {
        # hosts/vm as shipped, minus nixpkgs.hostPlatform, which the test framework sets itself.
        imports = [
          (
            { self, modulesPath, ... }:
            builtins.removeAttrs (import ../../hosts/vm { inherit self modulesPath; }) [ "nixpkgs" ]
          )
        ];
        ely.desktop.lock.idleSeconds = 5;
      };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      RIGHT = ${builtins.toJSON password}
      WRONG = "wrong-Zq81 x"
      FOOT = "${lib.getExe pkgs.foot}"
      SWAYLOCK = "${lib.getExe pkgs.swaylock}"
      TYPED = "/tmp/ely-typed"
      LOCKED_LOG = "/tmp/ely-locked"
      PAM_FILE = "/etc/pam.d/ely-lock"
      UNAVAILABLE = STRINGS["lock.error.pam_unavailable"].replace("{detail}", "")
      # Two password prompts in one conversation; the lock answers only the first.
      TWO_PROMPTS = "auth required ${pamModule "pam_unix"}\nauth required ${secondPrompt}/lib/security/pam_second_prompt.so\naccount required ${pamModule "pam_unix"}\n"
      # A module that never returns.
      HANGS = "auth required ${pamModule "pam_exec"} ${lib.getExe' pkgs.coreutils "sleep"} 600\naccount required ${pamModule "pam_unix"}\n"

      def wait_locked(node, locked):
          """Wait until Hyprland itself reports the session lock as locked or not."""
          wait_for_output(node, user_shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

      def parse(output):
          try:
              return json.loads(output)
          except json.JSONDecodeError:
              return None

      def lock_state(node, predicate):
          # While the shell reloads, the call can answer with an error instead of the state.
          output = wait_for_output(node, user_shell(ipc_line("lock", "state")), lambda output: parse(output) is not None and predicate(parse(output)))
          state = json.loads(output)
          node.log(f"lock: {json.dumps(state, ensure_ascii=False)}")
          return state

      def shown(state):
          card = state["card"]
          return state["locked"] and state["secure"] and card is not None and card["visible"] and card["focused"] and card["windowActive"]

      def restore_option(value):
          wait_json("hyprctl -i 0 -j getoption misc:allow_session_lock_restore", lambda option: option["bool"] is value)

      def namespaces(node):
          layers = json.loads(node.succeed(user_shell("hyprctl -i 0 -j layers")))
          return {layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level}

      def clients(node):
          return [client["class"] for client in json.loads(node.succeed(user_shell("hyprctl -i 0 -j clients")))]

      def submit(node, text, then):
          node.send_chars(text + "\n")
          return lock_state(node, then)

      def typed_nothing():
          assert machine.succeed(f"stat -c %s {TYPED}") == "0\n", machine.succeed(f"cat {TYPED}")

      def pam_replace(text):
          """Swap the lock's PAM service for text, or remove it when text is None, until pam_restore."""
          machine.succeed(f"mv {PAM_FILE} {PAM_FILE}.ely-test")
          if text is not None:
              machine.succeed(f"cat > {PAM_FILE} <<'EOF'\n{text}EOF")

      def pam_restore():
          machine.succeed(f"rm -f {PAM_FILE} && mv {PAM_FILE}.ely-test {PAM_FILE}")

      def unavailable(state):
          return state["phase"] == "ready" and state["card"] is not None and state["card"]["error"] == UNAVAILABLE

      start_all()
      wait_for_shell(machine)
      wait_for_shell(idle)

      with subtest("Outside a crash recovery, Hyprland keeps a lock client from taking the lock over"):
          restore_option(False)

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

      with subtest("While locked, another lock client is refused by Hyprland and the shell's lock stays"):
          # swaylock exits 2 with this message when the compositor answers its lock with finished (denied).
          status, output = machine.execute(user_shell(f"timeout 20 {SWAYLOCK} 2>&1"))
          machine.log(output)
          assert status == 2 and "Failed to lock session" in output, (status, output)
          restore_option(False)
          wait_locked(machine, True)
          lock_state(machine, shown)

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
          typed_nothing()
          wait_prop("false", "launcher", "shown")
          for function in ["aiPanelOpen", "controlCenterOpen"]:
              assert ipc("bar", function) == "false", function

      with subtest("PAM asking a second time ends the attempt as lock.error.pam_unavailable and the session stays locked"):
          pam_replace(TWO_PROMPTS)
          submit(machine, RIGHT, unavailable)
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM giving no result within authTimeoutSeconds ends the attempt the same way"):
          pam_replace(HANGS)
          # The first key brings the field back from the error bar and is kept.
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          lock_state(machine, unavailable)
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM failing to start shows lock.error.pam_unavailable with no detail of the shell's own"):
          pam_replace(None)
          submit(machine, RIGHT, unavailable)

          wait_locked(machine, True)
          pam_restore()

      with subtest("The right password unlocks the session and the desktop layers come back"):
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          lock_state(machine, lambda state: not state["locked"] and state["surfaces"] == 0)
          wait_json("hyprctl -i 0 -j layers", lambda layers: {"ely-background", "ely-bar"} <= {layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level})
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")
          typed_nothing()

      with subtest("A config reload while locked never unlocks, and the password still unlocks after it"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          instance = lock_state(machine, shown)["instance"]
          # Hyprland's lock state, sampled without pause from before the reload until after it.
          machine.succeed(user_shell(f"nohup sh -c 'while :; do hyprctl -i 0 locked; done' > {LOCKED_LOG} 2>&1 &"))
          machine.wait_until_succeeds(f"test -s {LOCKED_LOG}", timeout=30)
          ipc_void("lock", "reloadShell")
          lock_state(machine, lambda state: shown(state) and state["instance"] != instance)
          machine.succeed("pkill -f 'while :; do hyprctl'")
          samples = machine.succeed(f"cat {LOCKED_LOG}").splitlines()
          machine.log(f"{len(samples)} lock samples")
          assert len(samples) > 10 and set(samples) == {"true"}, sorted(set(samples))
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          typed_nothing()

      with subtest("Killing quickshell while locked keeps the session locked; a new shell takes the lock over, closes the restore window, and unlocks with the password"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          machine.succeed(QUICKSHELL.replace("pgrep", "pkill -KILL", 1))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          wait_locked(machine, True)
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          machine.wait_until_succeeds(QUICKSHELL, timeout=60)
          lock_state(machine, shown)
          restore_option(False)
          wait_locked(machine, True)
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          typed_nothing()

      with subtest("With idleSeconds set, the session locks itself once input stops, also after an unlock"):
          wait_locked(idle, True)
          state = lock_state(idle, shown)
          assert state["idle"]["timeout"] == 5, state
          idle.send_chars(RIGHT + "\n")
          try:
              wait_locked(idle, False)
          except Exception:
              # What the lock saw: its state, and the shell's log (lock: lines and PAM).
              idle.log(idle.succeed(user_shell(ipc_line("lock", "state"))))
              for path in idle.succeed(user_shell("find /run/user/$(id -u)/quickshell -type f -name '*.qslog'")).split():
                  idle.log(idle.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("log", "--no-color", path))))
              raise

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

      with subtest("The delivery VM locks itself when idle and unlocks with its user's password"):
          def ely_shell(command):
              return f"su - ely -c {shlex.quote('export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; ' + command)}"

          delivery.wait_until_succeeds(ely_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-background'", timeout=300)
          wait_for_output(delivery, ely_shell("hyprctl -i 0 locked"), lambda output: output == "true\n", timeout=120)
          delivery.send_chars("ely\n")
          wait_for_output(delivery, ely_shell("hyprctl -i 0 locked"), lambda output: output == "false\n")
    '';
  }
else
  null
