# The login screen (docs/design.md section 4): the delivery host cold-boots to it and logs in after a wrong password; autoLogin.user skips it;
# a greeter talking to a scripted greetd (lib/greetd-stub.py) on a 1920 × 1440 screen covers scale 2, greetd unreachable, a lost connection, a failed session start, a rebuilt session, late answers and the power buttons.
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

      with subtest("The delivery host cold-boots to the login screen: the ely-greeter layer, no user session, scale 1"):
          machine.start()
          machine.wait_for_unit("greetd.service")
          state = greeter_state(machine, ready, timeout=300)
          assert state["users"] == ["ely"] and state["user"] == "ely", state
          assert "namespace: ely-greeter" in layers(machine), layers(machine)
          assert owners_now(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")
          assert monitor(machine)["scale"] == 1.0, monitor(machine)
          errors = machine.succeed(greeter_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"the login Hyprland's config errors: {errors}"
          machine.screenshot("greeter")

      with subtest("A wrong password shows greeter.error.auth_failed and starts no session"):
          before = state["trail"]
          machine.send_chars("wrong-password\n")
          state = greeter_state(machine, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "")
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          assert state["card"]["length"] == 0 and state["card"]["focused"], state
          assert since(state, before) == ["verifying", "submit"], state
          assert owners_now(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")

      with subtest("The right password starts Hyprland as ely with the ely-background layer, and the greeter is gone"):
          machine.send_chars("ely\n")
          wait_for_shell(machine)
          machine.fail(GREETER)
          assert machine.succeed("cat /var/lib/ely-greeter/last-user") == "ely\n"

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

      def restart_greeter(scenario):
          """End the running greeter, so greetd starts a new one, against the stub playing scenario (None: no stub at all)."""
          # After a launch greetd restarts and starts the next greeter on its own.
          old = wait_for_output(stub, GREETER, lambda output: output.strip() != "", timeout=120).strip()
          if scenario is None:
              stub.succeed("systemctl stop ely-greetd-stub")
          else:
              stub.succeed(f"echo {scenario} > {STUB}/scenario && systemctl restart ely-greetd-stub")
              wait_for_output(stub, f"cat {STUB}/log", lambda output: output.startswith('{"listening"'))
          stub.succeed(f"kill {old}")
          stub.wait_until_fails(f"kill -0 {old}", timeout=60)
          wait_for_output(stub, GREETER, lambda output: output.strip() not in ["", old], timeout=120)

      def release():
          stub.succeed(f"echo go > {STUB}/release")

      with subtest("Without greetd's socket the greeter starts as unreachable, with the error bar instead of the card, and a typed password goes nowhere"):
          stub.start()
          stub.wait_for_unit("greetd.service")
          state = greeter_state(stub, lambda state: state["settled"] and state["ui"] == "unreachable", timeout=300)
          assert state["unreachable"] == STRINGS["greeter.error.greetd_unavailable"] and state["card"] is None, state
          stub.send_chars("stub-right\n")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert "verifying" not in state["trail"], state

      with subtest("The login Hyprland scales a 1440-pixel-high screen by 2"):
          screen = monitor(stub)
          assert screen["height"] == 1440 and screen["scale"] == 2.0, screen

      with subtest("A connection greetd closes during authentication leaves verifying for unreachable at once, not after the timeout"):
          restart_greeter("disconnect")
          greeter_login(stub, "stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["reason"] == "disconnected" and state["trail"] == ["submit", "verifying", "unreachable"], state
          assert state["unreachable"] == STRINGS["greeter.error.greetd_unavailable"], state

      with subtest("A failed session start fades back to submit with greeter.error.session_failed and greetd's description; the next login launches"):
          restart_greeter("session-fails-once")
          greeter_login(stub, "stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "" and not state["faded"])
          assert state["card"]["hint"] == fill("greeter.error.session_failed", "ely-test: the session did not start"), state
          assert state["trail"] == ["submit", "verifying", "fading", "launching", "submit"], state
          old = stub.succeed(GREETER).strip()
          stub.send_chars("\n")
          stub.wait_until_fails(f"kill -0 {old}", timeout=60)
          starts = [entry for entry in requests() if entry["request"] == "start_session"]
          assert len(starts) == 2 and starts[1]["cmd"] == starts[0]["cmd"] and starts[0]["cmd"][0].endswith("-ely-session"), starts
          assert stub.succeed("cat /var/lib/ely-greeter/last-user") == "ely\n"

      with subtest("A session greetd rebuilds after 'a session is already being configured' stays verifying with the one password, then ends right"):
          restart_greeter("rebuild")
          greeter_login(stub, "wrong-password")
          state = greeter_state(stub, lambda state: state["ui"] == "submit" and state["card"]["hint"] != "")
          assert state["trail"] == ["submit", "verifying", "submit"], state
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          sent = [entry["request"] for entry in requests()]
          assert sent[:4] == ["create_session", "cancel_session", "create_session", "post_auth_message_response"], sent
          assert [entry["response"] for entry in requests() if entry["request"] == "post_auth_message_response"] == ["wrong-password"], requests()
          old = stub.succeed(GREETER).strip()
          stub.send_chars("stub-right\n")
          stub.wait_until_fails(f"kill -0 {old}", timeout=60)
          assert [entry["request"] for entry in requests()][-1] == "start_session", requests()

      with subtest("Quickshell 0.3.2 drops the success of a rebuilt session with the right password: the greeter stays verifying, then shows greetd as unreachable, never submit"):
          restart_greeter("rebuild")
          greeter_login(stub, "stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["trail"] == ["submit", "verifying", "unreachable"] and state["reason"] == "timeout", state
          sent = [entry["request"] for entry in requests()]
          assert sent == ["create_session", "cancel_session", "create_session", "post_auth_message_response", "cancel_session"], sent

      with subtest("No answer within the timeout makes verifying unreachable, not submit; a late failure then reopens submit and a late success launches"):
          restart_greeter("hold-auth")
          greeter_login(stub, "wrong-password")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable")
          assert state["reason"] == "timeout" and state["trail"] == ["submit", "verifying", "unreachable"], state
          release()
          state = greeter_state(stub, lambda state: state["ui"] == "submit")
          assert state["card"]["hint"] == STRINGS["greeter.error.auth_failed"], state
          old = stub.succeed(GREETER).strip()
          stub.send_chars("stub-right\n")
          greeter_state(stub, lambda state: state["ui"] == "unreachable" and state["trail"][-2] == "verifying")
          release()
          stub.wait_until_fails(f"kill -0 {old}", timeout=60)

      with subtest("A session start without an answer within the timeout fades back as unreachable; its late success still launches"):
          restart_greeter("hold-start")
          greeter_login(stub, "stub-right")
          state = greeter_state(stub, lambda state: state["ui"] == "unreachable" and not state["faded"])
          assert state["trail"] == ["submit", "verifying", "fading", "launching", "unreachable"] and state["reason"] == "timeout", state
          old = stub.succeed(GREETER).strip()
          release()
          stub.wait_until_fails(f"kill -0 {old}", timeout=60)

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
