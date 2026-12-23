# ELY Terminal with elyd (TASKS.md T53): each command its shell ends lands in elyd's journal with the line the shell itself sent, elyd decides each request on the ctl Unix socket by the requester's scope and audits it, and without elyd the terminal runs and serves no socket.
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  terminal = self.packages.${pkgs.stdenv.hostPlatform.system}.ely-terminal;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "terminal-elyd";
    nodes.machine = {
      imports = [ desktop.node ];
      ely = {
        kernel.enable = true;
        ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
          apps."org.example.Ctl".scopes = [ "terminal.ctl.use" ];
        };
      };
      programs.zsh.enable = true;
      environment.systemPackages = [
        pkgs.ncurses
        pkgs.socat
        pkgs.sqlite
      ];
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}

      APP_ID = "${terminal.appId}"
      SOCKET = "/run/user/1000/elyterminal/ctl.sock"
      FIRST = "app-ely-${terminal.appId}-0000000a"
      PLAIN = "app-ely-org.example.Plain-0000000e"
      ZSH = "app-ely-${terminal.appId}-00000012"
      ALONE = "app-ely-${terminal.appId}-0000000d"
      # A program's D and C with another session's token end and start no command of this shell.
      FOREIGN_D = "printf '\\033]133;D;7;ely=other\\007'"
      FOREIGN_C = "printf '\\033]133;C;ely=other;cmdline_url=forged\\007'"
      # The quotes, ; and % a line holds come back as typed.
      ODD = "echo 'a;b' \"%\" ely-secret-bash"

      def as_unit(unit, command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect '--unit={unit}' {command}"

      def journal(unit):
          return f"journalctl --no-pager -o cat _SYSTEMD_USER_UNIT={unit}.service"

      def main_pid(unit):
          return int(machine.succeed(user_shell(f"systemctl --user show -p MainPID --value {unit}.service")))

      # The terminal as the launcher starts it, in a unit naming its application ID; a typed marker shows its shell reads.
      def open_terminal(unit, marker):
          machine.succeed(user_shell(f"systemd-run --user --collect --unit={unit} -E WAYLAND_DISPLAY=wayland-1 elyterminal"))
          pid = main_pid(unit)
          wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["pid"] == pid and c["mapped"] for c in clients))
          machine.send_chars(f"touch {marker}\n")
          machine.wait_for_file(marker)
          return pid

      def ask(unit, words):
          machine.succeed(f"echo {shlex.quote(json.dumps({'words': words}))} > /tmp/ely-request.json")
          return json.loads(machine.succeed(as_unit(unit, f"sh -c 'socat -t 60 - UNIX-CONNECT:{SOCKET} < /tmp/ely-request.json'")))

      # The sqlite3 CLI waits for elyd's locks as elyd does (busy_timeout in pkgs/elyd/src/store.rs).
      def rows(sql):
          return json.loads(machine.succeed(f"sqlite3 -cmd '.timeout 5000' -json /ely/journal/*.sqlite {shlex.quote(sql)}") or "[]")

      def entries():
          return [(row["app"], row["session"], json.loads(row["body"])) for row in rows("SELECT app, session, body FROM entries WHERE kind = 'terminal' ORDER BY id")]

      def wait_entry(command):
          wait_for_output(machine, "true", lambda _: any(body["command"] == command for _, _, body in entries()))

      def decided():
          return [(row["app"], row["target"], row["decision"], json.loads(row["detail"])) for row in rows("SELECT app, target, decision, detail FROM audit WHERE action = 'Terminal.AuthorizeCtl' ORDER BY id")]

      machine.start()
      wait_for_shell(machine)
      machine.wait_for_unit("elyd.service")

      with subtest("bash hands each command's own line once it entered history, and only the shell's own marks count"):
          first = open_terminal(FIRST, "/tmp/ely-ready")
          assert "each ended command goes to it" in whole_output(machine, journal(FIRST))
          # Typed in one go; the empty line runs nothing, the line with a leading space stays out of history, and the screens change under the last two.
          machine.send_chars(f"cd /tmp\nls /ely-missing\n\n{FOREIGN_D}\n{FOREIGN_C}\nHISTCONTROL=ignorespace\n{ODD}\n true ely-secret-hidden\ntput smcup; tput rmcup\nclear\n")
          wait_entry("clear")
          shell = lambda cwd, command, exit: (APP_ID, "", {"cwd": cwd, "command": command, "exit": exit})
          assert entries() == [
              shell("/home/alice", "touch /tmp/ely-ready", 0),
              shell("/home/alice", "cd /tmp", 0),
              shell("/tmp", "ls /ely-missing", 2),
              shell("/tmp", FOREIGN_D, 0),
              shell("/tmp", FOREIGN_C, 0),
              shell("/tmp", "HISTCONTROL=ignorespace", 0),
              shell("/tmp", ODD, 0),
              shell("/tmp", "tput smcup; tput rmcup", 0),
              shell("/tmp", "clear", 0),
          ], entries()
          events = rows("SELECT app, decision FROM audit WHERE action = 'Terminal.Event'")
          assert events == [{"app": APP_ID, "decision": "allowed"}] * 9, events

      with subtest("elyd lets a requester with terminal.ctl.use list the sessions and refuses one without it"):
          allowed = ask("app-ely-org.example.Ctl-0000000b", ["sessions"])
          assert "/tmp" in allowed.get("ok", ""), allowed
          refused = ask("app-ely-org.example.Nope-0000000c", ["read", "1"])
          assert refused == {"error": "elyd refused terminal access"}, refused
          assert decided() == [
              (APP_ID, "", "allowed", {"app": "org.example.Ctl", "action": "sessions"}),
              (APP_ID, "1", "denied", {"app": "org.example.Nope", "action": "read"}),
          ], decided()

      with subtest("A later copy without terminal.ctl takes the socket, elyd refuses its questions and events, and the older copy's exit leaves the socket"):
          open_terminal(PLAIN, "/tmp/ely-plain")
          assert "replaces another copy's socket" in whole_output(machine, journal(PLAIN))
          machine.send_chars("true ely-secret-denied\n")
          wait_for_output(machine, journal(PLAIN), lambda output: output.count("elyd: refused a command that ended 0") == 2, whole=True)
          refused = ask("app-ely-org.example.Ctl-0000000f", ["sessions"])
          assert refused == {"error": "elyd refused terminal access"}, refused
          assert decided()[-1] == ("org.example.Plain", "", "denied", {"app": "org.example.Ctl", "action": "sessions"}), decided()
          dispatch('hl.dsp.focus({ direction = "left" })')
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("pid") == first)
          dispatch('hl.dsp.window.close()')
          machine.wait_until_fails(user_shell(f"systemctl --user is-active --quiet {FIRST}.service"))
          assert "is a later copy's and stays" in whole_output(machine, journal(FIRST))
          refused = ask("app-ely-org.example.Ctl-00000010", ["sessions"])
          assert refused == {"error": "elyd refused terminal access"}, refused

      with subtest("zsh hands its own line too, but not one its history leaves out"):
          # A copy restores the sessions the last one saved, their shells with them.
          machine.succeed(user_shell(f"systemctl --user stop {PLAIN}.service"))
          machine.succeed(user_shell("rm -f ~/.config/ELYTerminal/sessions.json && mkdir -p ~/.config/ELYTerminal && echo '{\"shell\": \"/run/current-system/sw/bin/zsh\"}' > ~/.config/ELYTerminal/settings.json"))
          before = len(entries())
          open_terminal(ZSH, "/tmp/ely-zsh")
          machine.send_chars("setopt hist_ignore_space\necho 'z;1' \"%\" ely-secret-zsh\n true ely-secret-zsh-hidden\nfalse\n")
          wait_entry("false")
          shell = lambda command, exit: (APP_ID, "", {"cwd": "/home/alice", "command": command, "exit": exit})
          assert entries()[before:] == [
              shell("touch /tmp/ely-zsh", 0),
              shell("setopt hist_ignore_space", 0),
              shell("echo 'z;1' \"%\" ely-secret-zsh", 0),
              shell("false", 1),
          ], entries()[before:]

      with subtest("Without elyd the terminal runs its shell and serves no socket"):
          machine.succeed(user_shell(f"systemctl --user stop {ZSH}.service"))
          machine.succeed("systemctl stop elyd.service")
          open_terminal(ALONE, "/tmp/ely-without-elyd")
          machine.send_chars("true ely-secret-alone; touch /tmp/ely-alone\n")
          machine.wait_for_file("/tmp/ely-alone")
          output = whole_output(machine, journal(ALONE))
          assert "org.elyos.Ely is not on the system bus" in output, output
          machine.fail(as_unit("app-ely-org.example.Ctl-00000011", f"socat -u /dev/null UNIX-CONNECT:{SOCKET}"))

      with subtest("No log holds a command's text, sent, refused, kept out of history or with elyd away"):
          logged = whole_output(machine, "journalctl -b --no-pager -o cat")
          assert "ely-secret" not in logged, [line for line in logged.splitlines() if "ely-secret" in line]
    '';
  }
else
  null
