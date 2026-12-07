# Cold-boots ely.desktop: auto-login despite the user's own Hyprland config, then logout to the login screen and a login through it.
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
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${desktop.greeterHelpers}

      start_all()
      machine.wait_for_unit("greetd.service")
      machine.log(machine.succeed("cat /home/alice/.config/hypr/hyprland.lua"))

      with subtest("Hyprland and Quickshell run as the auto-login user, despite the user's own Hyprland config"):
          wait_for_shell(machine)

      with subtest("Hyprland runs the module's config without errors and ignores the user's"):
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"
          pid = machine.succeed(QUICKSHELL).strip()
          environ = machine.succeed(f"cat /proc/{pid}/environ")
          assert "XDG_RUNTIME_DIR=" in environ and "ELY_TEST_USER_CONFIG" not in environ, environ
          machine.log(machine.succeed(user_shell("hyprctl -i 0 layers")))

      machine.screenshot("session")

      with subtest("Leaving the session shows the login screen instead of logging in again"):
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          greeter_state(machine, ready, timeout=300)
          assert owners(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")
          machine.succeed("test -e /run/greetd.run")

      with subtest("The password typed on the login screen starts the session for that user"):
          greeter_login(machine, PASSWORD)
          wait_for_shell(machine)
    '';
  }
else
  null
