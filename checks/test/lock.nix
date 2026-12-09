# Boots ely.desktop and checks the lock screen (docs/design.md section 5), a process of its own: locking over IPC as Hyprland sees it with one lock process however often it is asked, no other lock client while locked, a wrong then a right password typed on the keyboard, input kept from the desktop while locked, PAM that asks twice, hangs (leaving a program running until the unlock, beside a new attempt) or explains itself, each attempt it abandons with no PAM helper left, PAM missing, the unread count, the shell killed or reloaded while locked, two Hyprland instances locked at once, an unlock hyprctl cannot confirm or cannot be started for, the lock process killed, idle locking, the delivery host, and that neither the password nor PAM's diagnostic is logged or on a command line.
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
  node = idleSeconds: authTimeoutSeconds: {
    imports = [ desktop.node ];
    environment.systemPackages = [
      pkgs.foot
      pkgs.swaylock
      pkgs.libnotify
    ];
    users.users.${user}.password = lib.mkForce password;
    # PAM debugging switched on for the lock unit, which must still keep PAM's messages out of its logs.
    systemd.user.settings.Manager.DefaultEnvironment =
      "QT_LOGGING_RULES=quickshell.service.pam.debug=true";
    ely.desktop.lock = { inherit idleSeconds authTimeoutSeconds; };
  };
  # hyprctl that fails `hyprctl locked` and passes everything else on, for a lock started with it first on PATH.
  failingHyprctl = pkgs.writeShellScriptBin "hyprctl" ''
    if [ "$1" = locked ]; then
      echo "test: hyprctl locked fails" >&2
      exit 1
    fi
    exec ${lib.getExe' pkgs.hyprland "hyprctl"} "$@"
  '';
  pamModule = name: "${pkgs.pam}/lib/security/${name}.so";
  # A PAM module that asks one more question after the password (pam_unix stacked twice would reuse the cached password), or with the argument diagnose fails with an error message of its own.
  testModule =
    pkgs.runCommandCC "pam-ely-test"
      {
        buildInputs = [ pkgs.pam ];
        source = pkgs.writeText "pam_ely_test.c" ''
          #include <security/pam_ext.h>
          #include <security/pam_modules.h>
          #include <stdlib.h>
          #include <string.h>
          int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
            if (argc > 0 && strcmp(argv[0], "diagnose") == 0) {
              pam_error(pamh, "%s", "ely-test diagnostic");
              return PAM_SYSTEM_ERR;
            }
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
        $CC -shared -fPIC -o $out/lib/security/pam_ely_test.so $source -lpam
      '';
  testPam = "${testModule}/lib/security/pam_ely_test.so";
  # A PAM step that waits until the test writes to its FIFO.
  pamGate = pkgs.writeShellScript "pam-ely-gate" "read -r _ < /tmp/ely-pam-gate";
  # Holds a reference to a user unit (D-Bus RefUnit), which keeps it loaded after it ends, until killed.
  refUnit =
    pkgs.runCommandCC "ely-ref-unit"
      {
        buildInputs = [ pkgs.systemd ];
        source = pkgs.writeText "ref_unit.c" ''
          #include <stdio.h>
          #include <string.h>
          #include <unistd.h>
          #include <systemd/sd-bus.h>
          int main(int argc, char **argv) {
            sd_bus *bus = NULL;
            sd_bus_error error = SD_BUS_ERROR_NULL;
            int r = sd_bus_open_user(&bus);
            if (r < 0) {
              fprintf(stderr, "ref-unit: cannot connect to the user bus: %s\n", strerror(-r));
              return 1;
            }
            r = sd_bus_call_method(bus, "org.freedesktop.systemd1", "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", "RefUnit", &error, NULL, "s", argv[1]);
            if (r < 0) {
              fprintf(stderr, "ref-unit: RefUnit %s: %s\n", argv[1], error.message);
              return 1;
            }
            printf("referenced\n");
            fflush(stdout);
            pause();
            return 0;
          }
        '';
      }
      ''
        mkdir -p $out/bin
        $CC -o $out/bin/ref-unit $source -lsystemd
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "lock";
    # hosts/vm takes the flake as a module argument.
    node.specialArgs = { inherit self; };
    nodes = {
      machine = node null 5;
      # Long enough for PAM held at a gate to outlast idleSeconds.
      idle = node 5 60;
      # The delivery VM as shipped, logged in at boot, with idle locking after a few seconds.
      delivery = {
        # hosts/vm as shipped, minus nixpkgs.hostPlatform, which the test framework sets itself.
        imports = [
          (
            { self, modulesPath, ... }:
            builtins.removeAttrs (import ../../hosts/vm { inherit self modulesPath; }) [ "nixpkgs" ]
          )
        ];
        ely.desktop = {
          autoLogin.user = "ely";
          lock.idleSeconds = 5;
        };
      };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      import re

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      RIGHT = ${builtins.toJSON password}
      WRONG = "wrong-Zq81 x"
      FOOT = "${lib.getExe pkgs.foot}"
      SWAYLOCK = "${lib.getExe pkgs.swaylock}"
      TYPED = "/tmp/ely-typed"
      LOCKED_LOG = "/tmp/ely-locked"
      PAM_FILE = "/etc/pam.d/ely-lock"
      UNAVAILABLE = STRINGS["lock.error.pam_unavailable"].replace("{detail}", "")
      # The main shell runs bare; the lock screen is the unit's quickshell with its own config root.
      SHELL = "pgrep -f '^[^ ]*/bin/quickshell --path /etc/ely/shell$'"
      LOCK = "pgrep -f '^[^ ]*/bin/quickshell .*--path /etc/ely/lock$'"
      SLEEP = "pgrep -f '^[^ ]*/bin/sleep 600$'"
      # Two password prompts in one conversation; the lock answers only the first.
      TWO_PROMPTS = "auth required ${pamModule "pam_unix"}\nauth required ${testPam}\naccount required ${pamModule "pam_unix"}\n"
      # A module that never returns.
      HANGS = "auth required ${pamModule "pam_exec"} ${lib.getExe' pkgs.coreutils "sleep"} 600\naccount required ${pamModule "pam_unix"}\n"
      # A module that fails with a diagnostic of its own.
      DIAGNOSES = "auth required ${testPam} diagnose\naccount required ${pamModule "pam_unix"}\n"
      DIAGNOSTIC = "ely-test diagnostic"
      PAM_GATE = "/tmp/ely-pam-gate"
      REF_UNIT = "${refUnit}/bin/ref-unit"
      # The shell's line for an ely-lock that exited 0, which it does only once the lock screen confirmed the unlock.
      UNLOCKED = "lock: the lock screen ended with an unlock"
      # The password checked as usual, then held at PAM_GATE.
      GATED = "auth required ${pamModule "pam_unix"}\nauth required ${pamModule "pam_exec"} ${pamGate}\naccount required ${pamModule "pam_unix"}\n"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      FAILING_HYPRCTL = "${failingHyprctl}/bin"
      HYPRCTL = "${lib.getExe' pkgs.hyprland "hyprctl"}"
      # The only directory on PATH for a lock started by the test, so taking hyprctl out of it leaves the lock unable to start hyprctl.
      HYPRCTL_DIR = "/tmp/ely-hyprctl"

      def wait_locked(node, locked, shell=user_shell):
          """Wait until Hyprland itself reports the session lock as locked or not."""
          wait_for_output(node, shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

      def parse(output):
          try:
              return json.loads(output)
          except json.JSONDecodeError:
              return None

      def lock_state(node, predicate):
          """Wait for the lock process's own state (lock state over its IPC) to satisfy predicate; while it starts or is gone the call answers with an error."""
          command = user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))
          output = wait_for_output(node, command, lambda output: parse(output) is not None and predicate(parse(output)))
          state = json.loads(output)
          node.log(f"lock: {json.dumps(state, ensure_ascii=False)}")
          return state

      def shell_state(node, predicate):
          return json.loads(wait_for_output(node, user_shell(ipc_line("lock", "state")), lambda output: parse(output) is not None and predicate(parse(output))))

      def lock_lines(log):
          return [line.split("qml: ", 1)[1] for line in log.splitlines() if "qml: lock: " in line]

      def shell_lines(node, seen=0, count=0, shell=user_shell):
          """The main shell's lock: lines after its first seen ones, waiting for count of them; its idle monitor logs each change of isIdle."""
          log = wait_for_output(node, shell(qs_line("log", "--no-color")), lambda log: len(lock_lines(log)) >= seen + count)
          return lock_lines(log)[seen : seen + count] if count else lock_lines(log)[seen:]

      def idle_unlock(node, password, shell=user_shell):
          """Type password into an idle lock and check the shell's lines in the order idle and the confirmed unlock came: the unlock first, then the next idle timeout locks; or idle first, then the shell locks again once the lock ends.
          Either way the lock screen and its unit end, and a new lock screen in a unit of a new name holds the compositor's lock."""
          [unit] = lock_units(node, shell)
          pids = lock_pids(node)
          seen = len(shell_lines(node, shell=shell))
          node.send_chars(password + "\n")
          first = shell_lines(node, seen, 2, shell)
          assert first[0] == "lock: input resumed", first
          if first[1] == UNLOCKED:
              rest = ["lock: idle timeout reached", "lock: starting the lock screen"]
          else:
              assert first[1] == "lock: idle timeout reached", first
              rest = ["lock: the lock screen is already starting or running", UNLOCKED, "lock: still idle after the unlock, starting the lock screen again"]
          lines = shell_lines(node, seen + 2, len(rest), shell)
          assert lines == rest, (first, lines)
          node.log(f"shell: {first + lines}")
          for pid in pids:
              node.wait_until_fails(f"kill -0 {pid}", timeout=60)
          wait_for_output(node, "true", lambda _: len(lock_units(node, shell)) == 1 and lock_units(node, shell) != [unit])
          wait_locked(node, True, shell)
          assert len(lock_pids(node)) == 1 and lock_pids(node) != pids, (lock_pids(node), pids)

      def shown(state):
          card = state["card"]
          return state["locked"] and state["secure"] and card is not None and card["visible"] and card["focused"] and card["windowActive"]

      def lock_pids(node):
          status, output = node.execute(LOCK)
          return output.split() if status == 0 else []

      def lock_units(node, shell=user_shell):
          """The lock units systemd runs for this user, one per locked Hyprland instance."""
          output = node.succeed(shell("systemctl --user list-units --state=active --plain --no-legend 'ely-lock*'"))
          return [line.split()[0] for line in output.splitlines() if line.strip()]

      def lock_instances(node):
          """The Hyprland instance of each lock unit, named ely-lock-<instance>-<UUID>.service."""
          instances = []
          for unit in lock_units(node):
              match = re.fullmatch(r"ely-lock-(.+)-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.service", unit)
              assert match is not None, unit
              instances.append(match.group(1))
          return instances

      def notify(summary):
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely Test", summary, ""])))

      def helpers(node):
          """The lock process's direct children that run its executable, as Quickshell's PAM helper does."""
          main = lock_pids(node)[0]
          return node.succeed(f"for child in $(pgrep -P {main}); do if [ /proc/$child/exe -ef /proc/{main}/exe ]; then echo $child; fi; done").split()

      def abandoned(failure, detail=""):
          """Wait for the attempt to end as failure, back to ready with no PAM helper of it left."""
          lock_state(machine, unavailable(failure, detail))
          assert helpers(machine) == [], helpers(machine)

      def sleeps():
          status, output = machine.execute(SLEEP)
          return output.split() if status == 0 else []

      def outer_signature():
          return next(item["instance"] for item in json.loads(machine.succeed(user_shell("hyprctl -j instances"))) if item["wl_socket"] == "wayland-1")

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

      def unavailable(failure, detail=""):
          error = STRINGS["lock.error.pam_unavailable"].replace("{detail}", detail)
          return lambda state: state["phase"] == "ready" and state["failure"] == failure and state["card"] is not None and state["card"]["error"] == error

      def unlock(node):
          node.send_chars(RIGHT + "\n")
          wait_locked(node, False)
          # The lock process quits once Hyprland reports the unlock, and its unit is gone with it.
          node.wait_until_fails(LOCK, timeout=60)
          assert lock_units(node) == [], lock_units(node)

      start_all()
      wait_for_shell(machine)
      wait_for_shell(idle)

      with subtest("Hyprland keeps misc:allow_session_lock_restore off"):
          restore_option(False)

      with subtest("lock lock over IPC, asked twice at once, starts one lock process that locks the session with the card focused"):
          # A terminal that writes whatever reaches it to TYPED; nothing typed while locked may arrive there.
          dispatch(f'hl.dsp.exec_cmd("{FOOT} sh -c \'cat > {TYPED}\'")')
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")
          machine.wait_until_succeeds(f"test -e {TYPED}", timeout=60)
          before = (namespaces(machine), clients(machine))
          wait_locked(machine, False)
          machine.succeed(ipc_command("lock", "lock") + " && " + ipc_command("lock", "lock"))
          wait_locked(machine, True)
          state = lock_state(machine, shown)
          assert state["card"]["hint"] == "" and state["card"]["length"] == 0, state
          # The shell's unread count as the lock was started (NotificationState has none yet).
          assert state["unread"] == 0, state
          shell_state(machine, lambda state: state["running"])
          pids = lock_pids(machine)
          assert len(pids) == 1, pids
          assert len(lock_units(machine)) == 1, lock_units(machine)

      with subtest("lock lock while locked starts no second lock process"):
          ipc_void("lock", "lock")
          shell_state(machine, lambda state: state["running"])
          assert lock_pids(machine) == pids, (lock_pids(machine), pids)
          lock_state(machine, shown)

      with subtest("While locked, another lock client is refused by Hyprland and the lock stays"):
          # swaylock exits 2 with this message when the compositor answers its lock with finished (denied).
          status, output = machine.execute(user_shell(f"timeout 20 {SWAYLOCK} 2>&1"))
          machine.log(output)
          assert status == 2 and "Failed to lock session" in output, (status, output)
          restore_option(False)
          wait_locked(machine, True)
          lock_state(machine, shown)

      with subtest("A wrong password typed on the keyboard shows lock.error.auth_failed and the session stays locked"):
          submit(machine, WRONG, lambda state: state["phase"] == "ready" and state["failure"] == "failed" and state["card"]["hint"] == STRINGS["lock.error.auth_failed"] and state["card"]["length"] == 0)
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

      with subtest("PAM asking a second time ends the attempt at once as lock.error.pam_unavailable, and the session stays locked"):
          pam_replace(TWO_PROMPTS)
          # failure tells the second prompt from the authTimeoutSeconds timeout.
          machine.send_chars(RIGHT + "\n")
          abandoned("second-prompt")
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM giving no result within authTimeoutSeconds ends the attempt the same way; what PAM started stays apart from the next attempt until the unlock"):
          pam_replace(HANGS)
          # The first key brings the field back from the error bar and is kept.
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(SLEEP, timeout=30)
          # The password is on no command line while PAM has it.
          # A process that ends during the scan has no command line left to read.
          cmdlines = machine.succeed("for file in /proc/[0-9]*/cmdline; do { tr '\\0' ' ' < $file; } 2>/dev/null || [ ! -e $file ]; echo; done")
          assert RIGHT not in cmdlines, "the password is on a command line"
          abandoned("timeout")
          left = sleeps()
          assert len(left) == 1, left
          # A new attempt runs beside what the last one left, to its own end, and leaves that as it was.
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(f"test $({SLEEP.replace('pgrep', 'pgrep -c', 1)}) = 2", timeout=30)
          abandoned("timeout")
          assert set(left) < set(sleeps()) and len(sleeps()) == 2, (left, sleeps())
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM failing with a diagnostic of its own shows it as lock.error.pam_unavailable's detail"):
          pam_replace(DIAGNOSES)
          machine.send_chars(RIGHT + "\n")
          abandoned("pam-error", DIAGNOSTIC)
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM failing to start shows lock.error.pam_unavailable with no detail of the lock's own"):
          pam_replace(None)
          submit(machine, RIGHT, unavailable("start-failed"))
          wait_locked(machine, True)
          pam_restore()

      with subtest("The right password unlocks the session, the lock process exits, its unit ends what abandoned attempts left, and the desktop layers come back"):
          unit = lock_units(machine)[0]
          cgroup = "/sys/fs/cgroup" + machine.succeed(user_shell(f"systemctl --user show -P ControlGroup {unit}")).strip()
          assert len(sleeps()) == 2, sleeps()
          for pid in sleeps():
              machine.succeed(f"grep -qxF {pid} {cgroup}/cgroup.procs")
          unlock(machine)
          wait_for_output(machine, user_shell(f"systemctl --user show -P LoadState {unit}"), lambda output: output == "not-found\n")
          assert sleeps() == [], sleeps()
          machine.fail(f"test -e {cgroup}")
          wait_json("hyprctl -i 0 -j layers", lambda layers: {"ely-background", "ely-bar"} <= {layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level})
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")
          typed_nothing()

      with subtest("The lock shows the unread count from before it started and follows notifications that arrive while locked"):
          notify("Ely test before 1")
          notify("Ely test before 2")
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, lambda state: shown(state) and state["unread"] == 2)
          notify("Ely test while locked")
          lock_state(machine, lambda state: state["unread"] == 3)
          unlock(machine)

      with subtest("Killing the shell while locked leaves the lock as it is; the shell comes back by itself, takes the running lock as its own, and the password still unlocks"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          pids = lock_pids(machine)
          [old] = machine.succeed(SHELL).split()
          machine.succeed(f"kill -KILL {old}")
          wait_for_output(machine, SHELL, lambda output: output.split() not in ([], [old]))
          wait_locked(machine, True)
          lock_state(machine, shown)
          assert lock_pids(machine) == pids, (lock_pids(machine), pids)
          shell_state(machine, lambda state: state["running"])
          unlock(machine)
          typed_nothing()
          shell_state(machine, lambda state: not state["running"])

      with subtest("A lock asked for while the restarted shell still looks for a lock screen from before it waits for that search, and the lock screen found covers it: no second one starts"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          pids = lock_pids(machine)
          units = lock_units(machine)
          [old] = machine.succeed(SHELL).split()
          # A stopped user manager holds the new shell's search (adopt-lock.sh asks it for the lock units) until the lock below is asked for.
          manager = machine.succeed(f"systemctl show --property=MainPID --value user@$(id -u {USER}).service").strip()
          machine.succeed(f"kill -STOP {manager}")
          machine.succeed(f"kill -KILL {old}")
          wait_for_output(machine, SHELL, lambda output: output.split() not in ([], [old]))
          shell_state(machine, lambda state: not state["running"])
          seen = len(shell_lines(machine))
          ipc_void("lock", "lock")
          assert shell_lines(machine, seen, 1) == ["lock: looking for a lock screen from before this shell first"], shell_lines(machine, seen)
          machine.succeed(f"kill -CONT {manager}")
          shell_state(machine, lambda state: state["running"])
          lines = shell_lines(machine, seen, 3)
          assert lines == ["lock: looking for a lock screen from before this shell first", f"lock: {units[0]} runs from before this shell, waiting for it to end", "lock: the lock screen from before this shell covers the lock asked for meanwhile"], lines
          assert lock_units(machine) == units and lock_pids(machine) == pids, (lock_units(machine), lock_pids(machine))
          unlock(machine)
          typed_nothing()
          shell_state(machine, lambda state: not state["running"])

      with subtest("A shell reload while locked never unlocks, the reloaded shell takes the lock as its own, and the password still unlocks after it"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          pids = lock_pids(machine)
          instance = shell_state(machine, lambda state: True)["instance"]
          # Hyprland's lock state, sampled without pause from before the reload until after it.
          machine.succeed(user_shell(f"nohup sh -c 'while :; do hyprctl -i 0 locked; done' > {LOCKED_LOG} 2>&1 &"))
          machine.wait_until_succeeds(f"test -s {LOCKED_LOG}", timeout=30)
          ipc_void("lock", "reloadShell")
          # The reloaded shell takes the running lock as its own.
          shell_state(machine, lambda state: state["instance"] != instance and state["running"])
          lock_state(machine, shown)
          machine.succeed("pkill -f 'while :; do hyprctl'")
          samples = machine.succeed(f"cat {LOCKED_LOG}").splitlines()
          machine.log(f"{len(samples)} lock samples")
          assert len(samples) > 10 and set(samples) == {"true"}, sorted(set(samples))
          assert lock_pids(machine) == pids, (lock_pids(machine), pids)
          unlock(machine)
          typed_nothing()
          shell_state(machine, lambda state: not state["running"])
          # The ely-lock that waited for the lock went with the old shell, and still nothing of the lock is left: no file but the instance's fixed ones, no unit, failed ones included.
          signature = outer_signature()
          files = machine.succeed(user_shell("find $XDG_RUNTIME_DIR -maxdepth 1 -name 'ely-lock*' -printf '%f\n'")).split()
          assert sorted(files) == [f"ely-lock-{signature}.lock", f"ely-lock-{signature}.unread"], files
          wait_for_output(machine, user_shell("systemctl --user list-units --all --plain --no-legend 'ely-lock*'"), lambda output: output == "")

      with subtest("Two Hyprland instances of the same user each lock on their own: unlocking one leaves the other locked"):
          outer = outer_signature()
          shells = machine.succeed(SHELL).split()
          # A nested Hyprland in a window of this one, with the session's config.
          dispatch('hl.dsp.exec_cmd("env HYPRLAND_CONFIG=/etc/ely/hyprland.lua Hyprland")')
          output = wait_for_output(machine, user_shell("hyprctl -j instances"), lambda output: len(json.loads(output)) == 2, timeout=120)
          nested = next(item for item in json.loads(output) if item["instance"] != outer)
          # This VM cannot allocate the nested window's buffers, so its output never starts and hyprland.start never fires: its shell is started through it.
          reply = machine.succeed(user_shell(f"hyprctl -i {nested['instance']} dispatch " + shlex.quote('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")'))).strip()
          assert reply == "ok", reply
          try:
              machine.wait_until_succeeds(f"test $({SHELL.replace('pgrep', 'pgrep -c', 1)}) = 2", timeout=120)
          except Exception:
              # What the nested Hyprland came up with: its outputs, the processes, and its own log.
              machine.log(machine.execute(user_shell(f"hyprctl -i {nested['instance']} -j monitors"))[1])
              machine.log(machine.execute("ps -eo pid,ppid,args | grep -E 'Hyprland|quickshell|ely-shell' | grep -v grep")[1])
              machine.log(machine.execute(f"tail -n 60 /run/user/$(id -u {USER})/hypr/{nested['instance']}/hyprland.log")[1])
              raise
          nested_shell = next(pid for pid in machine.succeed(SHELL).split() if pid not in shells)
          # The process exists before its IPC targets do.
          wait_for_output(machine, user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "--pid", nested_shell, "show")), lambda output: re.search(r"^target lock$", output, re.M) is not None, timeout=120)

          def locked(signature, value):
              wait_for_output(machine, user_shell(f"hyprctl -i {signature} locked"), lambda output: output == ("true\n" if value else "false\n"))

          machine.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "--pid", nested_shell, "call", "--", "lock", "lock")))
          locked(nested["instance"], True)
          machine.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "--pid", shells[0], "call", "--", "lock", "lock")))
          locked(outer, True)
          locked(nested["instance"], True)
          assert sorted(lock_instances(machine)) == sorted([outer, nested["instance"]]), lock_units(machine)
          assert len(lock_pids(machine)) == 2, lock_pids(machine)
          # The outer lock has the keyboard and goes alone; the nested one stays until its Hyprland ends, which ends it too.
          machine.send_chars(RIGHT + "\n")
          locked(outer, False)
          locked(nested["instance"], True)
          wait_for_output(machine, "true", lambda _: lock_instances(machine) == [nested["instance"]])
          assert len(lock_pids(machine)) == 1, lock_pids(machine)
          machine.succeed(f"kill {nested['pid']}")
          wait_for_output(machine, user_shell("hyprctl -j instances"), lambda output: len(json.loads(output)) == 1)
          machine.wait_until_fails(LOCK, timeout=60)
          assert lock_units(machine) == [], lock_units(machine)
          machine.wait_until_succeeds(f"test $({SHELL.replace('pgrep', 'pgrep -c', 1)}) = 1", timeout=60)

      with subtest("A lock that cannot confirm its unlock through hyprctl exits with an error, and the session locks again after it"):
          machine.succeed(user_shell(f"export HYPRLAND_INSTANCE_SIGNATURE={outer_signature()} PATH={FAILING_HYPRCTL}:$PATH; nohup ely-lock > /dev/null 2>&1 &"))
          wait_locked(machine, True)
          lock_state(machine, shown)
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          machine.wait_until_fails(LOCK, timeout=60)
          assert lock_units(machine) == [], lock_units(machine)
          assert "lock: cannot confirm the unlock" in machine.succeed("journalctl --no-pager -o cat")
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          unlock(machine)

      with subtest("A lock that cannot start hyprctl to confirm its unlock exits with an error, and the session locks again after it"):
          machine.succeed(f"mkdir -p {HYPRCTL_DIR} && ln -sf {HYPRCTL} {HYPRCTL_DIR}/hyprctl")
          machine.succeed(user_shell(f"export HYPRLAND_INSTANCE_SIGNATURE={outer_signature()} PATH={HYPRCTL_DIR}; /run/current-system/sw/bin/nohup /run/current-system/sw/bin/ely-lock > /dev/null 2>&1 &"))
          wait_locked(machine, True)
          lock_state(machine, shown)
          machine.succeed(f"rm {HYPRCTL_DIR}/hyprctl")
          machine.send_chars(RIGHT + "\n")
          wait_locked(machine, False)
          machine.wait_until_fails(LOCK, timeout=60)
          assert lock_units(machine) == [], lock_units(machine)
          assert "lock: cannot confirm the unlock: cannot start hyprctl locked" in machine.succeed("journalctl --no-pager -o cat")
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          unlock(machine)

      with subtest("With idleSeconds set, the session locks itself once input stops, also after an unlock"):
          wait_locked(idle, True)
          state = lock_state(idle, shown)
          assert shell_state(idle, lambda state: True)["idle"]["timeout"] == 5
          # Whether idle comes back before the unlock completes depends on load, so the lines are checked in the order they came; either way the session ends up locked again.
          try:
              idle_unlock(idle, RIGHT)
          except Exception:
              # What the lock saw: its state, and the logs (lock: lines and PAM).
              idle.log(idle.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))))
              for path in idle.succeed(user_shell("find /run/user/$(id -u)/quickshell -type f -name '*.qslog'")).split():
                  idle.log(idle.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("log", "--no-color", path))))
              raise
          lock_state(idle, shown)

      with subtest("An unlock that outlasts idleSeconds with no input after the password locks the session again once it completes, also while something keeps the ended lock unit loaded, and the password unlocks it"):
          idle.succeed(f"mkfifo -m 666 {PAM_GATE}")
          idle.succeed(f"mv {PAM_FILE} {PAM_FILE}.ely-test && cat > {PAM_FILE} <<'EOF'\n{GATED}EOF")
          pids = lock_pids(idle)
          [unit] = lock_units(idle)
          holder = idle.succeed(user_shell(f"nohup {REF_UNIT} {unit} > /tmp/ely-ref 2>&1 & echo $!")).strip()
          wait_for_output(idle, "cat /tmp/ely-ref", lambda output: output == "referenced\n")
          seen = len(shell_lines(idle))
          idle.send_chars(RIGHT + "\n")
          lock_state(idle, lambda state: state["phase"] == "verifying")
          # The typing resumed the shell's idle monitor for idleSeconds only, which a poll of isIdle can miss, so its log is read; PAM stays at the gate until the monitor is idle again under the lock.
          lines = shell_lines(idle, seen, 3)
          assert lines == ["lock: input resumed", "lock: idle timeout reached", "lock: the lock screen is already starting or running"], lines
          assert shell_state(idle, lambda state: True)["idle"]["isIdle"]
          wait_locked(idle, True)
          idle.succeed(f"echo > {PAM_GATE}")
          idle.wait_until_fails(f"kill -0 {pids[0]}", timeout=60)
          wait_locked(idle, True)
          lock_state(idle, shown)
          assert len(lock_pids(idle)) == 1 and lock_pids(idle) != pids, (lock_pids(idle), pids)
          assert len(lock_units(idle)) == 1 and lock_units(idle) != [unit], (lock_units(idle), unit)
          lines = shell_lines(idle, seen + 3, 2)
          assert lines == [UNLOCKED, "lock: still idle after the unlock, starting the lock screen again"], lines
          # The ended unit is still loaded, held by the reference; failed, as the lock screen ends with unlockedExitCode.
          assert idle.succeed(user_shell(f"systemctl --user show -p LoadState -p ActiveState {unit}")) == "LoadState=loaded\nActiveState=failed\n"
          idle.succeed(f"kill {holder} && rm {PAM_GATE} {PAM_FILE} /tmp/ely-ref && mv {PAM_FILE}.ely-test {PAM_FILE}")
          idle_unlock(idle, RIGHT)
          lock_state(idle, shown)

      with subtest("A shell killed under an idle lock comes back by itself and takes that lock as its own: its idle timeout during the unlock is not lost, the session locks again after it"):
          [old] = idle.succeed(SHELL).split()
          [unit] = lock_units(idle)
          pids = lock_pids(idle)
          idle.succeed(f"kill -KILL {old}")
          wait_for_output(idle, SHELL, lambda output: output.split() not in ([], [old]))
          shell_state(idle, lambda state: state["running"])
          assert lock_units(idle) == [unit] and lock_pids(idle) == pids, (lock_units(idle), lock_pids(idle))
          # The new shell's idle monitor times out under the lock it took, and asks for none.
          wait_for_output(idle, user_shell(qs_line("log", "--no-color")), lambda log: lock_lines(log)[-1:] == ["lock: the lock screen is already starting or running"])
          idle.succeed(f"mkfifo -m 666 {PAM_GATE}")
          idle.succeed(f"mv {PAM_FILE} {PAM_FILE}.ely-test && cat > {PAM_FILE} <<'EOF'\n{GATED}EOF")
          seen = len(shell_lines(idle))
          idle.send_chars(RIGHT + "\n")
          lock_state(idle, lambda state: state["phase"] == "verifying")
          lines = shell_lines(idle, seen, 3)
          assert lines == ["lock: input resumed", "lock: idle timeout reached", "lock: the lock screen is already starting or running"], lines
          idle.succeed(f"echo > {PAM_GATE}")
          idle.wait_until_fails(f"kill -0 {pids[0]}", timeout=60)
          lines = shell_lines(idle, seen + 3, 2)
          assert lines == [UNLOCKED, "lock: still idle after the unlock, starting the lock screen again"], lines
          wait_locked(idle, True)
          lock_state(idle, shown)
          assert len(lock_units(idle)) == 1 and lock_units(idle) != [unit], (lock_units(idle), unit)
          idle.succeed(f"rm {PAM_GATE} {PAM_FILE} && mv {PAM_FILE}.ely-test {PAM_FILE}")

      with subtest("A lock unit stopped before any unlock (SIGTERM) leaves the session locked and is no unlock, so the shell does not lock again after it"):
          seen = len(shell_lines(idle))
          [unit] = lock_units(idle)
          idle.succeed(user_shell(f"systemctl --user stop {unit}"))
          lines = shell_lines(idle, seen, 2)
          assert sorted(lines) == ["lock: ely-lock exited with 1 (0), not locking again", "lock: ely-lock: ely-lock: the lock screen ended without confirming an unlock"], lines
          assert not shell_state(idle, lambda state: True)["running"]
          wait_locked(idle, True)
          assert lock_pids(idle) == [], lock_pids(idle)
          # Last on this node: the session stays locked with no lock screen (Hyprland's lockdead).

      with subtest("Screenshot of the lock screen"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          machine.send_key("shift")
          lock_state(machine, lambda state: shown(state) and state["card"]["awake"] and state["card"]["settled"])
          machine.screenshot("lock")

      with subtest("Neither password is in the journal (the lock unit's included) or in any Quickshell log"):
          for node in [machine, idle]:
              journal = node.succeed("journalctl --no-pager -o cat")
              # The lock units ran with PAM debugging switched on.
              assert "QT_LOGGING_RULES=quickshell.service.pam.debug=true" in node.succeed(user_shell("systemctl --user show-environment"))
              # The journal is read for real: it has the lock unit's own lines.
              assert "lock: locking the session" in journal, "no lock screen lines in the journal"
              logs = node.succeed(user_shell("find /run/user/$(id -u)/quickshell -type f -name '*.qslog'")).split()
              node.log(f"shell logs: {logs}")
              assert logs, "no shell log found"
              # QS_CONFIG_PATH selects a config, which `qs log` refuses together with a log file.
              texts = [node.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("log", "--no-color", path))) for path in logs]
              # The logs are read for real: some lock process logged an unlock.
              assert any("lock: authentication succeeded" in text for text in texts), logs
              # PAM's own diagnostic is for the card only.
              for path, text in zip(logs, texts):
                  for secret in [RIGHT, WRONG, DIAGNOSTIC]:
                      assert secret not in text, (path, secret)
              for secret in [RIGHT, WRONG, DIAGNOSTIC]:
                  assert secret not in journal, secret

      with subtest("Killing the lock process leaves the session locked for good (Hyprland's lockdead): nothing typed reaches the desktop"):
          lock_state(machine, shown)
          machine.succeed(LOCK.replace("pgrep", "pkill -KILL", 1))
          machine.wait_until_fails(LOCK, timeout=60)
          wait_locked(machine, True)
          restore_option(False)
          machine.send_chars("lockdead\n")
          for key in ["meta_l-spc", "meta_l-q"]:
              machine.send_key(key)
          wait_locked(machine, True)
          typed_nothing()
          assert clients(machine) == before[1], clients(machine)
          # Last on this node: a lockdead session is only left from another TTY, which this test does not do.

      with subtest("The delivery VM locks itself when idle and unlocks with its user's password"):
          def ely_shell(command):
              return f"su - ely -c {shlex.quote('export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; ' + command)}"

          delivery.wait_until_succeeds(ely_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-background'", timeout=300)
          wait_for_output(delivery, ely_shell("hyprctl -i 0 locked"), lambda output: output == "true\n", timeout=120)
          idle_unlock(delivery, "ely", ely_shell)
    '';
  }
else
  null
