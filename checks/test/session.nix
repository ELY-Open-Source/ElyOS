# Cold-boots ely.desktop: auto-login despite the user's own Hyprland config, logout to agreety, and a login that survives agreety giving up.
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
      imports = [
        desktop.node
        desktop.promptNode
      ];
      systemd.tmpfiles.rules = [
        "d /home/alice/.config 0755 alice users -"
        "d /home/alice/.config/hypr 0755 alice users -"
        ''f /home/alice/.config/hypr/hyprland.lua 0644 alice users - hl.env("ELY_TEST_USER_CONFIG", "1")''
      ];
    };
    nodes.nouser = {
      imports = [
        desktop.node
        desktop.promptNode
      ];
      ely.desktop.autoLogin.user = lib.mkForce null;
    };
    testScript = ''
      ${desktop.pythonHelpers}

      # agreety 0.10.3 exits after this many failed logins (agreety/src/main.rs, --max-failures default).
      AGREETY_MAX_FAILURES = 5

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

      with subtest("Leaving the session shows the agreety login instead of logging in again"):
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          machine.wait_until_fails(HYPRLAND, timeout=60)
          wait_for_prompt(machine, "login: ")
          assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
          machine.fail(HYPRLAND)
          machine.succeed("test -e /run/greetd.run")

      with subtest("Failing logins past agreety's limit brings the login back, without auto-login"):
          fail_logins_until_greetd_restarts(machine, AGREETY_MAX_FAILURES)

      with subtest("The right password then starts the session for that user"):
          login(machine, PASSWORD, None)
          wait_for_shell(machine)

      with subtest("Without autoLogin.user the boot shows the login, which survives agreety giving up and then logs the user in"):
          nouser.wait_for_unit("greetd.service")
          wait_for_prompt(nouser, "login: ")
          # A kernel message printed after the prompt must not hide it (seen once: an hrtimer warning on tty1).
          nouser.succeed("echo 'ely-test: kernel message after the login prompt' > /dev/kmsg")
          wait_for_prompt(nouser, "login: ")
          nouser.wait_until_tty_matches("12", "ely-test: kernel message after the login prompt", timeout=60)
          nouser.fail(HYPRLAND)
          fail_logins_until_greetd_restarts(nouser, AGREETY_MAX_FAILURES)
          login(nouser, PASSWORD, None)
          wait_for_shell(nouser)
    '';
  }
else
  null
