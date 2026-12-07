# Cold-boots ely.desktop for a user with their own Hyprland config; the ElyOS session must still start the shell, and leaving it must show the login.
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit self;
    user = "alice";
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "session";
    nodes.machine = {
      imports = [ desktop.node ];
      systemd.tmpfiles.rules = [
        "d /home/alice/.config 0755 alice users -"
        "d /home/alice/.config/hypr 0755 alice users -"
        ''f /home/alice/.config/hypr/hyprland.lua 0644 alice users - hl.env("ELY_TEST_USER_CONFIG", "1")''
      ];
    };
    testScript = ''
      ${desktop.pythonHelpers}

      hyprland = "pgrep -f '^([^ ]*/)?Hyprland( |$)'"

      machine.start()
      machine.wait_for_unit("greetd.service")
      machine.log(machine.succeed("cat /home/alice/.config/hypr/hyprland.lua"))
      machine.wait_until_succeeds(hyprland, timeout=300)
      machine.wait_until_succeeds("pgrep -f '^[^ ]*/bin/quickshell( |$)'", timeout=300)
      machine.wait_until_succeeds(user_shell("hyprctl -i 0 version"), timeout=60)

      with subtest("Hyprland and Quickshell run as the auto-login user, despite the user's own Hyprland config"):
          for executable in ["Hyprland", "quickshell"]:
              found = owners(machine, executable)
              machine.log(f"{executable} runs as {found}")
              assert found == [USER], f"{executable} runs as {found}, expected [{USER!r}]"

      with subtest("Hyprland runs the module's config without errors and ignores the user's"):
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"
          pid = machine.succeed("pgrep -f '^[^ ]*/bin/quickshell( |$)'").strip()
          environ = machine.succeed(f"cat /proc/{pid}/environ")
          assert "XDG_RUNTIME_DIR=" in environ and "ELY_TEST_USER_CONFIG" not in environ, environ

      with subtest("Quickshell maps the ely-background layer"):
          machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-background'", timeout=120)
          machine.log(machine.succeed(user_shell("hyprctl -i 0 layers")))

      machine.screenshot("session")

      with subtest("Leaving the session shows the agreety login instead of logging in again"):
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          machine.wait_until_fails(hyprland, timeout=60)
          machine.wait_until_tty_matches("1", "login: ", timeout=60)
          assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
          machine.fail(hyprland)
    '';
  }
else
  null
