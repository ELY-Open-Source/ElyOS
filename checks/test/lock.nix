# Boots ely.desktop and checks the lock screen (docs/design.md section 5), a process of its own: locking over IPC as Hyprland sees it with one lock process however often it is asked, no other lock client while locked, a wrong then a right password typed on the keyboard, input kept from the desktop while locked, PAM that asks twice, hangs (also with a password typed during the cleanup, and a cleanup that fails, cannot start or cannot read its cgroup, a process that forks after the cleanup read the cgroup, a leftover PAM helper), explains itself or is missing, the unread count, the shell killed or reloaded while locked, two Hyprland instances locked at once, an unlock hyprctl cannot confirm or cannot be started for, the lock process killed, idle locking, the delivery host, and that neither the password nor PAM's diagnostic is logged or on a command line.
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
  node =
    idleSeconds:
    { options, ... }:
    {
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
      # The shipped cleanup of an abandoned attempt, under /etc so the test can take it away; while /tmp/ely-reap-gate is a FIFO it waits for a line on it, while /tmp/ely-reap-fail exists it fails.
      environment.etc."ely-test-reap".source = pkgs.writeShellScript "ely-lock-reap-test" ''
        if [ -p /tmp/ely-reap-gate ]; then read -r _ < /tmp/ely-reap-gate; fi
        if [ -e /tmp/ely-reap-fail ]; then exit 1; fi
        exec ${options.ely.desktop.lock.reapCommand.default} "$@"
      '';
      ely.desktop.lock = {
        inherit idleSeconds;
        authTimeoutSeconds = 5;
        reapCommand = "/etc/ely-test-reap";
      };
    };
  # hyprctl that fails `hyprctl locked` and passes everything else on, for a lock started with it first on PATH.
  # Runs the cleanup ($1) as the lock would, under a stand-in for the lock that has a direct child of its own executable, as a leftover PAM helper would be; prints the first run's exit code, how the helper ended, and the next run's exit code.
  helperHarness = pkgs.writeText "ely-reap-helper.py" ''
    import os, subprocess, sys
    helper = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"], stdin=subprocess.PIPE)
    first = subprocess.run([sys.argv[1], str(os.getpid())], stdout=sys.stderr).returncode
    if first == 0:
        # Finished with the helper still there: end it here, so the harness ends too.
        helper.kill()
    ended = helper.wait()
    second = subprocess.run([sys.argv[1], str(os.getpid())], stdout=sys.stderr).returncode
    print(first, ended, second)
  '';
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

      import re
      import time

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
      SHELL = "pgrep -f '^[^ ]*/bin/quickshell$'"
      LOCK = "pgrep -f '^[^ ]*/bin/quickshell .*--path /etc/ely/lock$'"
      SLEEP = "pgrep -f '^[^ ]*/bin/sleep 600$'"
      # Two password prompts in one conversation; the lock answers only the first.
      TWO_PROMPTS = "auth required ${pamModule "pam_unix"}\nauth required ${testPam}\naccount required ${pamModule "pam_unix"}\n"
      # A module that never returns.
      HANGS = "auth required ${pamModule "pam_exec"} ${lib.getExe' pkgs.coreutils "sleep"} 600\naccount required ${pamModule "pam_unix"}\n"
      # A module that fails with a diagnostic of its own.
      DIAGNOSES = "auth required ${testPam} diagnose\naccount required ${pamModule "pam_unix"}\n"
      DIAGNOSTIC = "ely-test diagnostic"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      FAILING_HYPRCTL = "${failingHyprctl}/bin"
      REAP_GATE = "/tmp/ely-reap-gate"
      REAP_FAIL = "/tmp/ely-reap-fail"
      REAP = "/etc/ely-test-reap"
      HYPRCTL = "${lib.getExe' pkgs.hyprland "hyprctl"}"
      # The only directory on PATH for a lock started by the test, so taking hyprctl out of it leaves the lock unable to start hyprctl.
      HYPRCTL_DIR = "/tmp/ely-hyprctl"
      ENDED = "left by an abandoned PAM attempt"
      CLEANUP_FAILED = "lock: cleaning up the abandoned attempt failed: "
      CLEANED = re.compile(r"lock: the abandoned attempt is cleaned up after (\d+) runs, (\d+) failed")
      UNSTARTED = "Process failed to start"
      FORK_GATE = "/tmp/ely-fork-gate"
      CHILD = "pgrep -f '^[^ ]*/bin/sleep 601$'"
      SLEEP_BIN = "${lib.getExe' pkgs.coreutils "sleep"}"
      PYTHON = "${pkgs.python3.interpreter}"
      HELPER_HARNESS = "${helperHarness}"

      def wait_locked(node, locked):
          """Wait until Hyprland itself reports the session lock as locked or not."""
          wait_for_output(node, user_shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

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

      def shown(state):
          card = state["card"]
          return state["locked"] and state["secure"] and card is not None and card["visible"] and card["focused"] and card["windowActive"]

      def lock_pids(node):
          status, output = node.execute(LOCK)
          return output.split() if status == 0 else []

      def lock_units(node):
          """The lock units systemd runs for this user, one per locked Hyprland instance."""
          output = node.succeed(user_shell("systemctl --user list-units --state=active --plain --no-legend 'ely-lock*'"))
          return [line.split()[0] for line in output.splitlines() if line.strip()]

      def notify(summary):
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely Test", summary, ""])))

      def ended_count():
          return machine.succeed("journalctl --no-pager -o cat").count(ENDED)

      def journal_count(text):
          return machine.succeed("journalctl --no-pager -o cat").count(text)

      def cleanups():
          """(runs, failed runs) of every cleanup the lock logged as done."""
          return [(int(runs), int(failed)) for runs, failed in CLEANED.findall(machine.succeed("journalctl --no-pager -o cat"))]

      def most_runs(seconds):
          """The most cleanup runs the retry delays in /etc/ely/lock.json leave room for within seconds."""
          config = json.loads(machine.succeed("cat /etc/ely/lock.json"))
          runs, elapsed, delay = 1, 0, config["reapRetryFirstMs"]
          while elapsed + delay <= seconds * 1000:
              elapsed += delay
              runs += 1
              delay = min(delay * 2, config["reapRetryMaxMs"])
          return runs

      def cleanup_runs(state):
          """How many cleanup runs the lock has tried for the attempt it abandoned last."""
          return state.get("cleanup", {}).get("runs", 0)

      def retried(state):
          """Four cleanup runs tried, or the attempt no longer held (which the caller then fails on)."""
          return cleanup_runs(state) >= 4 or state["phase"] != "verifying"

      def held_while(take_away, problem, give_back):
          """An attempt that hangs is abandoned while take_away holds its cleanup back: until give_back the cleanup is retried with growing delays, problem is logged once however often it recurs and nothing else is logged about it, the attempt stays verifying and a typed password starts nothing."""
          pam_replace(HANGS)
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(SLEEP, timeout=30)
          errors = journal_count(CLEANUP_FAILED + problem)
          unstarted = journal_count(UNSTARTED)
          done = len(cleanups())
          machine.succeed(take_away)
          started = time.monotonic()
          # authTimeoutSeconds later the cleanup runs, and runs again after each failure.
          state = lock_state(machine, retried)
          assert state["phase"] == "verifying", state
          machine.send_chars(RIGHT + "\n")
          state = lock_state(machine, lambda state: True)
          assert state["phase"] == "verifying", state
          status, output = machine.execute(SLEEP.replace("pgrep", "pgrep -c", 1))
          assert output.strip() == "1", output
          assert journal_count(CLEANUP_FAILED + problem) == errors + 1, journal_count(CLEANUP_FAILED + problem) - errors
          machine.succeed(give_back)
          lock_state(machine, unavailable("timeout"))
          elapsed = time.monotonic() - started
          machine.wait_until_fails(SLEEP, timeout=30)
          assert journal_count(CLEANUP_FAILED + problem) == errors + 1, journal_count(CLEANUP_FAILED + problem) - errors
          assert journal_count(UNSTARTED) == unstarted, journal_count(UNSTARTED) - unstarted
          # The failed runs, the run that ended the leftover, and the one that found none left.
          runs, failed = cleanups()[done]
          machine.log(f"cleanup: {runs} runs, {failed} failed, within {elapsed:.1f} s")
          assert failed >= 3 and runs >= failed + 2, (runs, failed)
          assert runs <= most_runs(elapsed), (runs, most_runs(elapsed))
          wait_locked(machine, True)
          pam_restore()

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
          shell_state(machine, lambda state: not state["starting"])
          pids = lock_pids(machine)
          assert len(pids) == 1, pids
          assert len(lock_units(machine)) == 1, lock_units(machine)

      with subtest("lock lock while locked starts no second lock process"):
          ipc_void("lock", "lock")
          shell_state(machine, lambda state: not state["starting"])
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
          submit(machine, RIGHT, unavailable("second-prompt"))
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM giving no result within authTimeoutSeconds ends the attempt the same way and ends what it left running"):
          pam_replace(HANGS)
          # The first key brings the field back from the error bar and is kept.
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(SLEEP, timeout=30)
          # The password is on no command line while PAM has it.
          # A process that ends during the scan has no command line left to read.
          cmdlines = machine.succeed("for file in /proc/[0-9]*/cmdline; do { tr '\\0' ' ' < $file; } 2>/dev/null || [ ! -e $file ]; echo; done")
          assert RIGHT not in cmdlines, "the password is on a command line"
          done = len(cleanups())
          lock_state(machine, unavailable("timeout"))
          machine.wait_until_fails(SLEEP, timeout=30)
          # The attempt opens again only once a scan after the one that ended the leftover found none.
          runs, failed = cleanups()[done]
          assert runs >= 2 and failed == 0, (runs, failed)
          wait_locked(machine, True)
          pam_restore()

      with subtest("A password typed while an abandoned attempt is being cleaned up starts no attempt for the cleanup to end"):
          pam_replace(HANGS)
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(SLEEP, timeout=30)
          machine.succeed(f"mkfifo -m 666 {REAP_GATE}")
          ended = ended_count()
          # authTimeoutSeconds later the attempt is abandoned and its cleanup waits at the gate.
          machine.wait_until_succeeds("pgrep -f ely-test-rea[p]", timeout=30)
          machine.send_chars(RIGHT + "\n")
          # A round trip to the lock after the keys: had they started an attempt, its pam_exec would be running now.
          lock_state(machine, lambda state: True)
          status, output = machine.execute(SLEEP.replace("pgrep", "pgrep -c", 1))
          assert output.strip() == "1", output
          machine.succeed(f"echo go > {REAP_GATE} && rm {REAP_GATE}")
          lock_state(machine, unavailable("timeout"))
          machine.wait_until_fails(SLEEP, timeout=30)
          assert ended_count() == ended + 1, ended_count() - ended
          # Right after the cleanup a new attempt runs until its own timeout.
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          machine.wait_until_succeeds(SLEEP, timeout=30)
          lock_state(machine, unavailable("timeout"))
          assert ended_count() == ended + 2, ended_count() - ended
          wait_locked(machine, True)
          pam_restore()

      with subtest("A cleanup that exits with an error keeps the attempt verifying and runs again until it succeeds"):
          held_while(f"touch {REAP_FAIL}", f"{REAP} exited with 1\n", f"rm {REAP_FAIL}")

      with subtest("A cleanup that cannot be started keeps the attempt verifying and is started again until it runs"):
          held_while(f"mv {REAP} {REAP}.off", f"cannot start {REAP}: ", f"mv {REAP}.off {REAP}")

      with subtest("The shipped cleanup failing to read its cgroup keeps the attempt verifying until it reads it again"):
          unit = next(name for name in lock_units(machine))
          procs = "/sys/fs/cgroup" + machine.succeed(user_shell(f"systemctl --user show -P ControlGroup {unit}")).strip() + "/cgroup.procs"
          # A file the user cannot read laid over the lock's cgroup.procs, until it is unmounted.
          machine.succeed("install -m 000 /dev/null /tmp/ely-procs-blocked")
          held_while(f"mount --bind /tmp/ely-procs-blocked {procs}", f"{REAP} exited with 1: ", f"umount {procs}")
          assert f"cannot read {procs}" in machine.succeed("journalctl --no-pager -o cat")

      with subtest("A process that starts a child and ends after the cleanup read the lock's cgroup holds the attempt until a later scan has ended the child"):
          unit = next(name for name in lock_units(machine))
          procs = "/sys/fs/cgroup" + machine.succeed(user_shell(f"systemctl --user show -P ControlGroup {unit}")).strip() + "/cgroup.procs"
          main = lock_pids(machine)[0]
          # A parent moved into the lock's cgroup that, once the gate opens, starts a child there and ends.
          machine.succeed(f"mkfifo -m 666 {FORK_GATE}")
          machine.succeed(user_shell(f"setsid sh -c 'read _ < {FORK_GATE}; {SLEEP_BIN} 601 & exit 0' > /dev/null 2>&1 < /dev/null &"))
          parent = machine.wait_until_succeeds(f"pgrep -f '^sh -c read _ < {FORK_GATE[:-1]}[{FORK_GATE[-1]}]'", timeout=30).split()[0]
          machine.succeed(f"echo {parent} > {procs}")
          # What the cleanup reads from now on: the members as they were before the parent forked, the lock and the parent.
          machine.succeed(f"printf '%s\\n' {main} {parent} > /tmp/ely-procs-frozen && chmod 644 /tmp/ely-procs-frozen && mount --bind /tmp/ely-procs-frozen {procs}")
          machine.succeed(f"echo go > {FORK_GATE} && rm {FORK_GATE}")
          machine.wait_until_fails(f"test -e /proc/{parent}", timeout=30)
          machine.wait_until_succeeds(CHILD, timeout=30)
          pam_replace(HANGS)
          submit(machine, RIGHT, lambda state: state["phase"] == "verifying")
          state = lock_state(machine, retried)
          assert state["phase"] == "verifying", state
          machine.succeed(CHILD)
          machine.succeed(f"umount {procs}")
          lock_state(machine, unavailable("timeout"))
          # The attempt opened again only after a scan found the child gone.
          machine.fail(CHILD)
          wait_locked(machine, True)
          pam_restore()

      with subtest("The shipped cleanup does not finish while a PAM helper (a direct child of the lock running the lock's executable) is still running, and ends it"):
          # Quickshell ends and waits for its helper itself when the attempt is aborted, so a stand-in for the lock holds one here.
          output = machine.succeed(user_shell(f"systemd-run --user --wait --pipe --quiet {PYTHON} {HELPER_HARNESS} {REAP}")).split()
          pending = json.loads(machine.succeed("cat /etc/ely/lock.json"))["reapPendingCode"]
          assert output == [str(pending), "-9", "0"], output

      with subtest("PAM failing with a diagnostic of its own shows it as lock.error.pam_unavailable's detail"):
          pam_replace(DIAGNOSES)
          submit(machine, RIGHT, unavailable("pam-error", DIAGNOSTIC))
          wait_locked(machine, True)
          pam_restore()

      with subtest("PAM failing to start shows lock.error.pam_unavailable with no detail of the lock's own"):
          pam_replace(None)
          submit(machine, RIGHT, unavailable("start-failed"))
          wait_locked(machine, True)
          pam_restore()

      with subtest("The right password unlocks the session, the lock process exits, and the desktop layers come back"):
          unlock(machine)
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

      with subtest("Killing the shell while locked leaves the lock as it is, and the password still unlocks"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          pids = lock_pids(machine)
          machine.succeed(SHELL.replace("pgrep", "pkill -KILL", 1))
          machine.wait_until_fails(SHELL, timeout=60)
          wait_locked(machine, True)
          lock_state(machine, shown)
          assert lock_pids(machine) == pids, (lock_pids(machine), pids)
          unlock(machine)
          typed_nothing()
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          machine.wait_until_succeeds(SHELL, timeout=60)
          shell_state(machine, lambda state: not state["starting"])

      with subtest("A shell reload while locked never unlocks, and the password still unlocks after it"):
          ipc_void("lock", "lock")
          wait_locked(machine, True)
          lock_state(machine, shown)
          pids = lock_pids(machine)
          instance = shell_state(machine, lambda state: True)["instance"]
          # Hyprland's lock state, sampled without pause from before the reload until after it.
          machine.succeed(user_shell(f"nohup sh -c 'while :; do hyprctl -i 0 locked; done' > {LOCKED_LOG} 2>&1 &"))
          machine.wait_until_succeeds(f"test -s {LOCKED_LOG}", timeout=30)
          ipc_void("lock", "reloadShell")
          shell_state(machine, lambda state: state["instance"] != instance)
          lock_state(machine, shown)
          machine.succeed("pkill -f 'while :; do hyprctl'")
          samples = machine.succeed(f"cat {LOCKED_LOG}").splitlines()
          machine.log(f"{len(samples)} lock samples")
          assert len(samples) > 10 and set(samples) == {"true"}, sorted(set(samples))
          assert lock_pids(machine) == pids, (lock_pids(machine), pids)
          unlock(machine)
          typed_nothing()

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

          def locked(signature, value):
              wait_for_output(machine, user_shell(f"hyprctl -i {signature} locked"), lambda output: output == ("true\n" if value else "false\n"))

          machine.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "--pid", nested_shell, "call", "--", "lock", "lock")))
          locked(nested["instance"], True)
          machine.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "--pid", shells[0], "call", "--", "lock", "lock")))
          locked(outer, True)
          locked(nested["instance"], True)
          assert sorted(lock_units(machine)) == sorted(f"ely-lock-{signature}.service" for signature in [outer, nested["instance"]]), lock_units(machine)
          assert len(lock_pids(machine)) == 2, lock_pids(machine)
          # The outer lock has the keyboard and goes alone; the nested one stays until its Hyprland ends, which ends it too.
          machine.send_chars(RIGHT + "\n")
          locked(outer, False)
          locked(nested["instance"], True)
          wait_for_output(machine, user_shell("systemctl --user list-units --state=active --plain --no-legend 'ely-lock*'"), lambda output: [line.split()[0] for line in output.splitlines()] == [f"ely-lock-{nested['instance']}.service"])
          assert len(lock_pids(machine)) == 1, lock_pids(machine)
          machine.succeed(f"kill {nested['pid']}")
          wait_for_output(machine, user_shell("hyprctl -j instances"), lambda output: len(json.loads(output)) == 1)
          machine.wait_until_fails(LOCK, timeout=60)
          assert lock_units(machine) == [], lock_units(machine)
          machine.wait_until_succeeds(f"test $({SHELL.replace('pgrep', 'pgrep -c', 1)}) = 1", timeout=60)

      with subtest("A lock that cannot confirm its unlock through hyprctl exits with an error, and the session locks again after it"):
          machine.succeed(user_shell(f"export HYPRLAND_INSTANCE_SIGNATURE={outer_signature()} PATH={FAILING_HYPRCTL}:$PATH; ely-lock"))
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
          machine.succeed(user_shell(f"export HYPRLAND_INSTANCE_SIGNATURE={outer_signature()} PATH={HYPRCTL_DIR}; /run/current-system/sw/bin/ely-lock"))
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
          idle.send_chars(RIGHT + "\n")
          try:
              wait_locked(idle, False)
          except Exception:
              # What the lock saw: its state, and the logs (lock: lines and PAM).
              idle.log(idle.succeed(user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))))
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
          delivery.send_chars("ely\n")
          wait_for_output(delivery, ely_shell("hyprctl -i 0 locked"), lambda output: output == "false\n")
    '';
  }
else
  null
