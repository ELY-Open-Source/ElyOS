# Boots ely.desktop and checks that the main shell runs supervised: its output goes straight to journald, a crash brings it back in its login session, crashes in a row stop being restarted, and a logout leaves nothing of it.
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
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "shell-supervision";
    nodes.machine = desktop.node;
    testScript = ''
      import re

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      SHELL = "pgrep -u alice -f '^[^ ]*/bin/quickshell --path /etc/ely/shell$'"
      SUPERVISOR = "pgrep -u alice -f '/nix/store/[^ ]*-ely-shell-supervise$'"
      TARGETS = sorted(["background", "bar", "launcher", "notifications", "control-center", "ai-panel", "osd", "session", "lock"])
      INSTANCE = "/tmp/ely-test-instance"
      # journald's state file of an open ely-shell stream.
      STREAMS = "grep -lx IDENTIFIER=ely-shell /run/systemd/journal/streams/*"

      def shell_pid(old=None):
          """The one main shell, once it is not old."""
          return wait_for_output(machine, SHELL, lambda output: len(output.split()) == 1 and output.split() != [old], timeout=120).strip()

      def wait_targets():
          wait_for_output(machine, user_shell(qs_line("ipc", "show")), lambda output: sorted(re.findall(r"^target (\S+)$", output, re.M)) == TARGETS, timeout=120)

      def session_env(pid):
          pairs = [item.split("=", 1) for item in machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ").splitlines() if "=" in item]
          env = dict(pairs)
          return {name: env.get(name) for name in ["WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "XDG_RUNTIME_DIR"]}

      def login_session(pid):
          """The login session whose scope holds the process, as its cgroup names it."""
          sessions = re.findall(r"/(session-[^/]+\.scope)", machine.succeed(f"cat /proc/{pid}/cgroup"))
          assert len(sessions) == 1, (pid, sessions)
          return sessions[0]

      def notes():
          """What ely-shell itself wrote to the journal; the shell's own output shares the identifier."""
          return [line for line in machine.succeed("journalctl -b --no-pager -o cat -t ely-shell").splitlines() if line.startswith("ely-shell: ")]

      def notes_until(seen, last):
          """The notes after the first seen ones, once the last of them satisfies last; journald gets them after the supervisor wrote them."""
          wait_for_output(machine, "true", lambda _: len(notes()) > seen and last(notes()[-1]))
          lines = notes()[seen:]
          machine.log("\n".join(lines))
          return lines

      def message(entry):
          """An entry's MESSAGE as text; journalctl writes one with control bytes, as Quickshell's coloured lines, as a list of byte values."""
          value = entry["MESSAGE"]
          return bytes(value).decode() if isinstance(value, list) else value

      def journal_entries(command, text):
          """The entries of the journalctl -o json command whose message contains text, once there is one."""
          found = lambda output: [entry for entry in map(json.loads, output.splitlines()) if text in message(entry)]
          return found(wait_for_output(machine, command, lambda output: found(output) != []))

      def start_shell():
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')

      start_all()
      wait_for_shell(machine)
      wait_targets()

      with subtest("The main shell writes its output straight to journald's stream socket: only its supervisor holds that socket besides it, and its lines reach the journal from the shell itself over the stdout transport"):
          pid = shell_pid()
          supervisor = machine.succeed(f"ps -o ppid= -p {pid}").strip()
          assert machine.succeed(SUPERVISOR).split() == [supervisor], (machine.succeed(SUPERVISOR), supervisor)
          target = machine.succeed(f"readlink /proc/{pid}/fd/1").strip()
          assert target.startswith("socket:[") and machine.succeed(f"readlink /proc/{pid}/fd/2").strip() == target, target
          held = sorted({path.split("/")[2] for path in machine.succeed(f"for fd in /proc/[0-9]*/fd/*; do if [ \"$(readlink $fd 2>/dev/null)\" = '{target}' ]; then echo $fd; fi; done").split()})
          assert held == sorted([pid, supervisor]), (held, pid, supervisor)
          machine.succeed("timeout 10 " + user_shell(ipc_line("background", "text", "ely.test.journal")))
          entries = journal_entries("journalctl -b --no-pager -o json -t ely-shell", "ely.test.journal")
          assert all(entry["_TRANSPORT"] == "stdout" and entry["_PID"] == pid for entry in entries), entries

      with subtest("A main shell killed with SIGKILL comes back by itself in its login session, with every IPC target"):
          old = shell_pid()
          env = session_env(old)
          session = login_session(old)
          machine.log(f"shell {old}: {env}, {session}")
          machine.succeed(f"kill -KILL {old}")
          new = shell_pid(old)
          assert session_env(new) == env, (session_env(new), env)
          assert login_session(new) == session, (login_session(new), session)
          wait_targets()

      with subtest("A main shell ended with SIGTERM is not started again, and its supervisor ends"):
          seen = len(notes())
          pid = shell_pid()
          machine.succeed(f"kill -TERM {pid}")
          machine.wait_until_fails(SHELL, timeout=60)
          machine.wait_until_fails(SUPERVISOR, timeout=60)
          lines = notes_until(seen, lambda line: True)
          assert lines == ["ely-shell: the shell exited with 143"], lines

      with subtest("Crashes in a row are restarted each after a pause, up to five starts a minute, which ends the restarts with its reason in the journal"):
          start_shell()
          pid = shell_pid()
          seen = len(notes())
          for restart in range(4):
              machine.succeed(f"kill -KILL {pid}")
              pid = shell_pid(pid)
          machine.succeed(f"kill -KILL {pid}")
          machine.wait_until_fails(SUPERVISOR, timeout=60)
          machine.fail(SHELL)
          lines = notes_until(seen, lambda line: line.endswith("not starting it again"))
          assert lines == ["ely-shell: the shell exited with 137, starting it again"] * 4 + ["ely-shell: the shell exited with 137 and started 5 times within 60 s, not starting it again"], lines
          start_shell()
          shell_pid()
          wait_targets()

      with subtest("A shell that keeps failing is not started again once its parent, the Hyprland instance, is gone"):
          seen = len(notes())
          # A sh stands in for the instance's Hyprland, and a shell config that does not exist makes each start of the shell fail; killing the sh leaves the supervisor running, as ending Hyprland does.
          machine.succeed(user_shell(f"HYPRLAND_INSTANCE_SIGNATURE=ely-test WAYLAND_DISPLAY=ely-test-none QS_CONFIG_PATH=/ely-test-none nohup sh -c 'echo $$ > {INSTANCE}; /run/current-system/sw/bin/ely-shell & wait' > /dev/null 2>&1 &"))
          wait_for_output(machine, "true", lambda _: any(line.endswith(", starting it again") for line in notes()[seen:]))
          instance = machine.succeed(f"cat {INSTANCE}").strip()
          supervisor = machine.succeed(f"pgrep -P {instance} -f '/nix/store/[^ ]*-ely-shell-supervise$'").strip()
          machine.succeed(f"kill -KILL {instance} && rm {INSTANCE}")
          machine.wait_until_fails(f"kill -0 {supervisor}", timeout=60)
          lines = notes_until(seen, lambda line: line.endswith("not starting it again"))
          assert lines[-1].endswith("and its Hyprland instance is gone, not starting it again"), lines
          assert all(line.endswith(", starting it again") for line in lines[:-1]) and 1 <= len(lines) - 1 < 5, lines
          shell_pid()
          wait_targets()

      with subtest("A logout leaves no main shell and no supervisor, and the shell is not started again"):
          seen = len(notes())
          machine.succeed(STREAMS)
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          machine.wait_until_fails(SHELL, timeout=60)
          machine.wait_until_fails(SUPERVISOR, timeout=60)
          machine.wait_until_fails("pgrep -u alice -f '^([^ ]*/)?Hyprland( |$)'", timeout=60)
          # The session's end stops the supervisor in its pause too; journald drops a stream's state file once it read the stream to its end.
          machine.wait_until_fails(STREAMS, timeout=60)
          lines = notes()[seen:]
          machine.log("\n".join(lines))
          assert not any(line.endswith(", starting it again") for line in lines), lines
    '';
  }
else
  null
