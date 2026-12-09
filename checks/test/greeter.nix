# The login screen (docs/design.md section 4): the delivery host cold-boots to it and logs in through the real greetd after a wrong password; autoLogin.user skips it;
# a greeter talking to a scripted greetd (lib/greetd-stub.py) on a 1920 × 1440 screen with two users covers scale 2, greetd unreachable and back, a dropped authentication connection,
# greetd restarting, a failed session start, the last user, a rebuilt session, late answers and the power buttons.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit self;
    user = "ely";
  };
  # hosts/vm as shipped, minus nixpkgs.hostPlatform, which the test framework sets itself.
  delivery = {
    imports = [
      (
        { self, modulesPath, ... }:
        builtins.removeAttrs (import ../../hosts/vm { inherit self modulesPath; }) [ "nixpkgs" ]
      )
    ];
  };
  stubDir = "/run/ely-greetd-stub";
  # Put first on the greeter's PATH, where the test places a systemctl or hyprctl of its own.
  testBin = "/run/ely-greeter-test/bin";
  stub = pkgs.writers.writePython3 "ely-greetd-stub" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./lib/greetd-stub.py
  );
  failingSystemctl = pkgs.writeShellScript "systemctl" ''
    echo "ely-test: systemctl $* refused" >&2
    exit 1
  '';
  succeedingSystemctl = pkgs.writeShellScript "systemctl" ''
    echo "$*" > /tmp/ely-test-systemctl
  '';
  # An executable whose interpreter does not exist: exec fails, so Quickshell's Process cannot start it.
  unstartable = pkgs.writeTextFile {
    name = "unstartable";
    executable = true;
    text = "#!/nonexistent/interpreter\n";
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "greeter";
    # hosts/vm takes the flake as a module argument.
    node.specialArgs = { inherit self; };
    nodes = {
      machine = delivery;
      auto = {
        imports = [ delivery ];
        ely.desktop.autoLogin.user = "ely";
      };
      stub =
        { config, ... }:
        {
          imports = [ delivery ];
          ely.desktop.greeter.timeoutSeconds = 5;
          # Sorted before ely, so the greeter starts on bob until a login is remembered.
          users.users.bob.isNormalUser = true;
          services.greetd.settings.default_session.command = lib.mkForce (
            toString (
              pkgs.writeShellScript "ely-greeter-stubbed" ''
                export GREETD_SOCK=${stubDir}/greetd.sock PATH=${testBin}:$PATH
                exec ${config.ely.desktop.greeter.session}
              ''
            )
          );
          systemd.tmpfiles.rules = [
            "d ${stubDir} 0755 root root -"
            "d ${testBin} 0755 root root -"
          ];
          systemd.services.ely-greetd-stub.serviceConfig.ExecStart = stub;
          # 1440 physical pixels high: scale 2 by docs/design.md section 2.6.
          virtualisation.qemu.options = [
            "-global virtio-gpu-device.xres=1920"
            "-global virtio-gpu-device.yres=1440"
          ];
        };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${desktop.greeterHelpers}

      from typing import Any

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      GREETER = "pgrep -u greeter -f '^[^ ]*/bin/quickshell --path /etc/ely/greeter$'"
      STUB = "${stubDir}"
      TEST_BIN = "${testBin}"

      def fill(key, detail):
          return STRINGS[key].replace("{detail}", detail)

      def owners_now(node, executable):
          node.log(node.succeed("ps -eo user=,args="))
          return owners(node, executable)

      def monitor(node):
          monitors = json.loads(node.succeed(greeter_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1, monitors
          return monitors[0]

      def layers(node):
          return node.succeed(greeter_shell("hyprctl -i 0 layers"))

      def since(state, before):
          """The UI states the greeter went through after the first len(before) of its trail."""
          assert state["trail"][: len(before)] == before, (state["trail"], before)
          return state["trail"][len(before) :]

      # Long enough that its request needs padding: the unpadded length has a byte at or above 0x80 (greeter/login.mjs, encode).
      LONG_WRONG = "wrong-" + "p" * 100
      assert len(json.dumps({"type": "post_auth_message_response", "response": LONG_WRONG}, separators=(",", ":"))) & 0x80

      with subtest("The delivery host cold-boots to the login screen: the ely-greeter layer, no user session, scale 1, a first frame of only the halo and the mark"):
          machine.start()
          machine.wait_for_unit("greetd.service")
          state = greeter_state(machine, ready, timeout=300)
          assert state["users"] == ["ely"] and state["user"] == "ely", state
          assert state["handoff"] == ["halo", "mark"], state
          assert state["card"]["maximumLength"] == 5000, state
          assert "namespace: ely-greeter" in layers(machine), layers(machine)
          assert owners_now(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")
          assert monitor(machine)["scale"] == 1.0, monitor(machine)
          errors = machine.succeed(greeter_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"the login Hyprland's config errors: {errors}"
          machine.screenshot("greeter")

      with subtest("A wrong password, sent to greetd as a padded request, shows greeter.error.auth_failed and starts no session"):
          before = state["trail"]
          machine.send_chars(f"{LONG_WRONG}\n")
          state = greeter_state(machine, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "")
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          assert state["card"]["length"] == 0 and state["card"]["focused"], state
          assert since(state, before) == ["verifying", "submit"], state
          assert owners_now(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")
          assert "pam_authenticate: AUTH_ERR" in machine.succeed("journalctl --no-pager -o cat -u greetd")

      with subtest("The right password starts Hyprland as ely with the ely-background layer, and the greeter is gone"):
          machine.send_chars("ely\n")
          wait_for_shell(machine)
          machine.fail(GREETER)
          assert machine.succeed("cat /var/lib/ely-greeter/last-user") == "ely\n"
          journal = machine.succeed("journalctl --no-pager -o cat")
          assert "greeter: -> post_auth_message_response (answer)" in journal and LONG_WRONG not in journal, "the greeter's log of the delivery host"

      machine.shutdown()

      with subtest("With autoLogin.user the boot goes straight into the session, without the greeter"):
          auto.start()
          wait_for_shell(auto)
          auto.fail("pgrep -u greeter")

      auto.shutdown()

      def stub_log():
          return [json.loads(line) for line in stub.succeed(f"cat {STUB}/log").splitlines()]

      def requests():
          return [entry for entry in stub_log() if "request" in entry]

      def attempt():
          """The requests from the first create_session on; before it the greeter only cancels (each connection starts with cancel_session)."""
          sent = [entry["request"] for entry in requests()]
          first = sent.index("create_session")
          assert set(sent[:first]) <= {"cancel_session"}, sent
          return sent[first:]

      def start_stub(scenario):
          stub.succeed(f"echo {scenario} > {STUB}/scenario && systemctl restart ely-greetd-stub")
          wait_for_output(stub, f"cat {STUB}/log", lambda output: output.startswith('{"listening"'))

      def instance():
          """The running greeter, from its own IPC: its pid, its start time in clock ticks (/proc/<pid>/stat field 22) and as a date."""
          pid = greeter_state(stub, lambda state: True)["pid"]
          ticks = stub.succeed(f"sed 's/.*) //' /proc/{pid}/stat | cut -d' ' -f20").strip()
          since = stub.succeed(f"date -d \"$(ps -o lstart= -p {pid})\" '+%Y-%m-%d %H:%M:%S'").strip()
          return pid, ticks, since

      def alive(greeter):
          """A command that succeeds while that greeter instance runs, whatever else has its command line or its pid later."""
          pid, ticks, _ = greeter
          return f"test \"$(sed 's/.*) //' /proc/{pid}/stat | cut -d' ' -f20)\" = {ticks}"

      def login(password):
          """Type password into the greeter once it is ready; the greeter instance that got it."""
          greeter_state(stub, ready, timeout=300)
          greeter = instance()
          stub.send_chars(f"{password}\n")
          return greeter

      def restart_greeter(scenario):
          """End the running greeter, so greetd starts a new one, against the stub playing scenario."""
          # After a launch greetd restarts and starts the next greeter on its own.
          old = instance()
          start_stub(scenario)
          stub.succeed(f"kill {old[0]}")
          stub.wait_until_fails(alive(old), timeout=60)
          greeter_state(stub, lambda state: state["pid"] != old[0])

      def logged_in(greeter):
          """The greeter took the session: greetd got start_session and that greeter instance quit."""
          stub.wait_until_fails(alive(greeter), timeout=60)
          if [entry["request"] for entry in requests()][-1] != "start_session":
              started = greeter[2]
              evidence = [
                  "coredumpctl --no-pager list",
                  "coredumpctl --no-pager info",
                  f"journalctl --no-pager -o short-monotonic --since '{started}' SYSLOG_IDENTIFIER=ely-greeter",
                  "find /run/user/$(id -u greeter)/quickshell -newermt '" + started + "'",
                  "for log in $(find /run/user/$(id -u greeter)/quickshell -name log.qslog -newermt '" + started + "'); do runuser -u greeter -- ${lib.getExe pkgs.quickshell} log $log; done",
              ]
              for command in evidence:
                  stub.log(command)
                  stub.log(stub.execute(command)[1])
          assert [entry["request"] for entry in requests()][-1] == "start_session", requests()

      def cursor():
          return stub.succeed("journalctl -n 1 --show-cursor -o cat").split("cursor: ")[1].strip()

      def greeter_journal(mark):
          """What the greeters logged after the journal cursor mark."""
          return stub.succeed(f"journalctl --no-pager -o cat --after-cursor='{mark}' SYSLOG_IDENTIFIER=ely-greeter")

      def release():
          stub.succeed(f"echo go > {STUB}/release")

      with subtest("Without greetd listening the greeter starts as unreachable, with the error bar instead of the card, and a typed password goes nowhere"):
          stub.start()
          stub.wait_for_unit("greetd.service")
          state = greeter_state(stub, lambda state: state["settled"] and state["ui"] == "unreachable", timeout=300)
          assert state["unreachable"] == STRINGS["greeter.error.greetd_unavailable"] and state["card"] is None, state
          assert state["reason"] == "unavailable", state
          stub.send_chars("stub-right\n")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert "verifying" not in state["trail"], state

      with subtest("The greeter writes its output straight to journald's stream socket: only its run script holds that socket besides it, and its lines reach the journal from the greeter itself over the stdout transport"):
          pid = str(instance()[0])
          run = stub.succeed(f"ps -o ppid= -p {pid}").strip()
          target = stub.succeed(f"readlink /proc/{pid}/fd/1").strip()
          assert target.startswith("socket:[") and stub.succeed(f"readlink /proc/{pid}/fd/2").strip() == target, target
          held = sorted({path.split("/")[2] for path in stub.succeed(f"for fd in /proc/[0-9]*/fd/*; do if [ \"$(readlink $fd 2>/dev/null)\" = '{target}' ]; then echo $fd; fi; done").split()})
          assert held == sorted([pid, run]), (held, pid, run)
          entries = [json.loads(line) for line in wait_for_output(stub, f"journalctl --no-pager -o json SYSLOG_IDENTIFIER=ely-greeter _PID={pid}", lambda output: output.strip() != "").splitlines()]
          assert {entry["_TRANSPORT"] for entry in entries} == {"stdout"}, entries

      with subtest("The login Hyprland scales a 1440-pixel-high screen by 2"):
          screen = monitor(stub)
          assert screen["height"] == 1440 and screen["scale"] == 2.0, screen

      with subtest("Once greetd listens, the same greeter process connects, has greetd cancel any session, and only then opens submit; its login is remembered"):
          first = instance()
          start_stub("normal")
          state = greeter_state(stub, ready)
          assert state["trail"] == ["submit", "unreachable", "submit"], state
          assert [entry["request"] for entry in requests()][0] == "cancel_session", requests()
          assert instance() == first
          assert state["users"] == ["bob", "ely"] and state["user"] == "bob", state
          logged_in(login("stub-right"))
          assert stub.succeed("cat /var/lib/ely-greeter/last-user") == "bob\n"

      with subtest("greetd closing only the authentication connection is unreachable at once; the greeter reconnects to the listening greetd, cancels, reopens submit and logs in"):
          restart_greeter("drop-auth")
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and "unreachable" in state["trail"])
          assert state["trail"] == ["submit", "verifying", "unreachable", "submit"], state
          assert attempt() == ["create_session", "post_auth_message_response", "cancel_session"], requests()
          assert {"dropped": True} in stub_log()
          stub.send_chars("stub-right\n")
          logged_in(greeter)

      with subtest("greetd restarting during authentication, while the greeter runs on, is unreachable; the greeter reopens submit on the new greetd and logs in"):
          restart_greeter("hold-auth")
          greeter = login("stub-right")
          wait_for_output(stub, f"cat {STUB}/log", lambda output: '{"held": "post_auth_message_response"}' in output)
          start_stub("normal")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and "unreachable" in state["trail"])
          assert state["trail"] == ["submit", "verifying", "unreachable", "submit"], state
          assert [entry["request"] for entry in requests()] == ["cancel_session"], requests()
          assert instance() == greeter
          stub.send_chars("stub-right\n")
          logged_in(greeter)

      with subtest("A failed session start fades back in before submit reopens, with greeter.error.session_failed and greetd's description; the last user stays until a login starts"):
          restart_greeter("session-fails-once")
          state = greeter_state(stub, ready)
          assert state["user"] == "bob", state
          stub.send_key("right")
          state = greeter_state(stub, lambda state: state["user"] == "ely")
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "")
          assert state["card"]["hint"] == fill("greeter.error.session_failed", "ely-test: the session did not start"), state
          assert state["trail"] == ["submit", "verifying", "fading", "launching", "returning", "submit"], state
          assert not state["faded"], state
          assert stub.succeed("cat /var/lib/ely-greeter/last-user") == "bob\n"
          stub.send_chars("\n")
          logged_in(greeter)
          starts = [entry for entry in requests() if entry["request"] == "start_session"]
          assert len(starts) == 2 and starts[1]["cmd"] == starts[0]["cmd"] and starts[0]["cmd"][0].endswith("-ely-session"), starts
          assert stub.succeed("cat /var/lib/ely-greeter/last-user") == "ely\n"

      def decoy(unit):
          """A process with the greeter's command line under the greeter user, like the child the greeter forks before exec."""
          stub.succeed(f"systemd-run --unit={unit} --uid=greeter --setenv=PATH=/run/current-system/sw/bin bash -c 'sleep 600 | exec -a \"/decoy/bin/quickshell --path /etc/ely/greeter\" bash'")

      with subtest("A session greetd still configures is rebuilt under verifying with the one password: a wrong one fails, the right one starts the session"):
          # Decoys older and newer than the greeter do not pass for it.
          decoy("ely-test-decoy-older")
          restart_greeter("rebuild")
          greeter_login(stub, "wrong-password")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "")
          assert state["trail"] == ["submit", "verifying", "submit"], state
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          assert attempt() == ["create_session", "cancel_session", "create_session", "post_auth_message_response", "cancel_session"], requests()
          assert [entry["response"] for entry in requests() if entry["request"] == "post_auth_message_response"] == ["wrong-password"], requests()
          restart_greeter("rebuild")
          decoy("ely-test-decoy-newer")
          wait_for_output(stub, GREETER, lambda output: len(output.split()) == 3)
          logged_in(login("stub-right"))
          stub.succeed("systemctl stop ely-test-decoy-older ely-test-decoy-newer")
          assert attempt() == ["create_session", "cancel_session", "create_session", "post_auth_message_response", "start_session"], requests()

      with subtest("No answer within the timeout makes verifying unreachable, not submit; a late failure then reopens submit and a late success launches"):
          restart_greeter("hold-auth")
          greeter_login(stub, "wrong-password")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["reason"] == "timeout" and state["trail"] == ["submit", "verifying", "unreachable"], state
          release()
          state = greeter_state(stub, lambda state: state["ui"] == "submit")
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          greeter = instance()
          stub.send_chars("stub-right\n")
          greeter_state(stub, lambda state: state["ui"] == "unreachable" and state["trail"][-2] == "verifying")
          release()
          logged_in(greeter)

      with subtest("A session start without an answer within the timeout fades back as unreachable; its late success still launches"):
          restart_greeter("hold-start")
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable" and not state["faded"])
          assert state["trail"] == ["submit", "verifying", "fading", "launching", "unreachable"] and state["reason"] == "timeout", state
          release()
          logged_in(greeter)

      with subtest("A result held until the greeter shows the timeout comes on the same connection with no cancel_session before it: a late failure reopens submit, a late success starts the session"):
          # The release follows the observed timeout; that no second deadline follows is the node test's.
          restart_greeter("hold-auth")
          login("wrong-password")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["reason"] == "timeout" and state["trail"] == ["submit", "verifying", "unreachable"], state
          release()
          state = greeter_state(stub, lambda state: state["ui"] != "unreachable")
          assert state["trail"] == ["submit", "verifying", "unreachable", "submit"], state
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          assert attempt() == ["create_session", "post_auth_message_response", "cancel_session"], requests()
          entries = stub_log()
          assert entries.index({"released": "post_auth_message_response"}) < entries.index({"request": "cancel_session"}, entries.index({"request": "create_session"})), entries
          restart_greeter("hold-auth")
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["reason"] == "timeout", state
          release()
          logged_in(greeter)
          assert attempt() == ["create_session", "post_auth_message_response", "start_session"], requests()

      with subtest("A start_session greetd is still handling when its connection ends, and schedules only later, leaves the greeter unreachable for good: it sends nothing more and never reopens submit"):
          restart_greeter("start-in-flight")
          greeter = login("stub-right")
          greeter_state(stub, lambda state: state["ui"] == "unreachable" and "launching" in state["trail"])
          wait_for_output(stub, f"cat {STUB}/log", lambda output: '{"scheduled": true}' in output, timeout=60)
          state = greeter_state(stub, lambda state: True)
          assert state["ui"] == "unreachable" and state["trail"] == ["submit", "verifying", "fading", "launching", "unreachable"], state
          assert attempt()[-1] == "start_session", requests()
          stub.succeed(alive(greeter))

      with subtest("A start_session greetd scheduled at once but never answered before closing the connection leaves the greeter unreachable as well"):
          restart_greeter("start-unknown")
          mark = cursor()
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable" and "launching" in state["trail"])
          assert state["trail"] == ["submit", "verifying", "fading", "launching", "unreachable"], state
          assert attempt()[-1] == "start_session", requests()
          journal = greeter_journal(mark)
          assert "greeter: launching -> unreachable on closed (disconnected)" in journal, journal
          stub.succeed(alive(greeter))

      with subtest("A greetd reply with an encoded surrogate (bytes ED A0 80), which Qt's own decoding accepts, is a protocol fault: the connection closes, submit reopens on reconnect and the login works"):
          restart_greeter("bad-utf8")
          mark = cursor()
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and "unreachable" in state["trail"])
          assert state["trail"] == ["submit", "verifying", "unreachable", "submit"], state
          assert {"sent": "an encoded surrogate"} in stub_log()
          journal = greeter_journal(mark)
          assert "greeter: verifying -> unreachable on malformed (protocol)" in journal and "a greetd reply that is not UTF-8" in journal, journal
          stub.send_chars("stub-right\n")
          logged_in(greeter)

      with subtest("PAM messages each within the reply limit but adding up to over 256 KiB on one connection close it as a protocol fault; submit reopens on reconnect and the login works"):
          restart_greeter("flood")
          mark = cursor()
          greeter = login("stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and "unreachable" in state["trail"], timeout=120)
          assert state["trail"] == ["submit", "verifying", "unreachable", "submit"], state
          acks = [entry for entry in requests() if entry["request"] == "post_auth_message_response"]
          assert 100 < len(acks) < 140 and all(entry["response"] is None for entry in acks), len(acks)
          # journald forwards every 2000-character PAM message to the serial console, so the greeter's log arrives late.
          wait_for_output(stub, f"journalctl --no-pager -o cat --after-cursor='{mark}' SYSLOG_IDENTIFIER=ely-greeter", lambda journal: "over 262144" in journal, timeout=120)
          stub.send_chars("stub-right\n")
          logged_in(greeter)

      def press_power(state, button):
          screen = monitor(stub)
          centre = state["power"][button]
          events = [{"type": "abs", "data": {"axis": axis, "value": round(position * screen["scale"] / size * 0x7FFF)}} for axis, position, size in [("x", centre["x"], screen["width"]), ("y", centre["y"], screen["height"])]]
          arguments: Any = {"events": events}
          qmp = stub.qmp_client
          assert qmp is not None
          qmp.send("input-send-event", arguments)
          for down in [True, False]:
              button: Any = {"events": [{"type": "btn", "data": {"down": down, "button": "left"}}]}
              qmp.send("input-send-event", button)

      with subtest("Reboot and power-off run systemctl; its error output, or failing to start it, shows greeter.power.error"):
          restart_greeter("normal")
          state = greeter_state(stub, ready)
          stub.succeed(f"ln -sf ${failingSystemctl} {TEST_BIN}/systemctl")
          press_power(state, "reboot")
          state = greeter_state(stub, lambda state: state["power"]["error"] != "")
          assert state["power"]["error"] == fill("greeter.power.error", "ely-test: systemctl reboot refused"), state
          stub.succeed(f"ln -sf ${unstartable} {TEST_BIN}/systemctl")
          press_power(state, "poweroff")
          state = greeter_state(stub, lambda state: state["power"]["error"] == fill("greeter.power.error", ""))
          assert "greeter: cannot start systemctl poweroff" in stub.succeed("journalctl --no-pager -o cat")
          stub.succeed(f"ln -sf ${succeedingSystemctl} {TEST_BIN}/systemctl")
          press_power(state, "poweroff")
          wait_for_output(stub, "cat /tmp/ely-test-systemctl", lambda output: output == "poweroff\n")
          state = greeter_state(stub, lambda state: state["power"]["error"] == "")

      with subtest("A caps lock check whose hyprctl cannot start is logged, and the card stays usable"):
          stub.succeed(f"ln -sf ${unstartable} {TEST_BIN}/hyprctl")
          stub.send_chars("x")
          wait_for_output(stub, "journalctl --no-pager -o cat", lambda output: "greeter: cannot start hyprctl devices" in output)
          state = greeter_state(stub, lambda state: state["card"]["length"] == 1)
          assert state["ui"] == "submit" and state["card"]["focused"], state

      with subtest("No password is in the journal"):
          journal = stub.succeed("journalctl --no-pager -o cat")
          assert "stub-right" not in journal and "wrong-password" not in journal, "a password is in the journal"
    '';
  }
else
  null
