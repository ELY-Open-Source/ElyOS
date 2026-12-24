# Cold-boots ely.desktop (auto-login, the user's own Hyprland config set aside by home-manager), logs out and in through the login screen, and through agreety with and without auto-login.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "session";
    # CI's ARM machines have no KVM (TASKS.md D44); there this test runs emulated.
    requiredFeatures.kvm = pkgs.stdenv.hostPlatform.isx86_64;
    nodes = {
      machine = {
        imports = [ desktop.node ];
        # Stands in for Hyprland's own, which comes after it in Hyprland's PATH, and leaves a file whenever it is started.
        environment.systemPackages = [
          (lib.hiPrio (pkgs.writeShellScriptBin "hyprland-update-screen" "echo \"$*\" >> ~/news-started"))
        ];
        systemd.tmpfiles.rules = [
          "d /home/alice/.config 0755 alice users -"
          "d /home/alice/.config/hypr 0755 alice users -"
          ''f /home/alice/.config/hypr/hyprland.lua 0644 alice users - hl.env("ELY_TEST_USER_CONFIG", "1")''
        ];
      };
      agreety = {
        imports = [
          desktop.node
          desktop.promptNode
        ];
      };
      nouser = {
        imports = [
          desktop.node
          desktop.promptNode
        ];
        ely.desktop.autoLogin.user = lib.mkForce null;
      };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.greeterHelpers}
      ${desktop.agreetyHelpers}

      # agreety 0.10.3 exits after this many failed logins (agreety/src/main.rs, --max-failures default).
      AGREETY_MAX_FAILURES = 5

      machine.start()
      machine.wait_for_unit("greetd.service")
      machine.wait_for_unit("home-manager-alice.service")

      with subtest("Hyprland and Quickshell run as the auto-login user"):
          wait_for_shell(machine)

      with subtest("home-manager kept the user's own config aside and linked the module's in its place"):
          kept = machine.succeed("cat /home/alice/.config/hypr/hyprland.lua.pre-ely")
          assert "ELY_TEST_USER_CONFIG" in kept, kept
          target = machine.succeed("readlink -f /home/alice/.config/hypr/hyprland.lua").strip()
          assert target.startswith("/nix/store/") and target.endswith("-hyprland.lua"), target

      with subtest("Hyprland runs the module's config without errors and not the user's own"):
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"
          pid = machine.succeed(QUICKSHELL).strip()
          environ = machine.succeed(f"cat /proc/{pid}/environ")
          assert "XDG_RUNTIME_DIR=" in environ and "ELY_TEST_USER_CONFIG" not in environ, environ
          machine.log(machine.succeed(user_shell("hyprctl -i 0 layers")))

      machine.screenshot("session")

      assert_shell_kept(machine)

      with subtest("Leaving the session shows the login screen instead of logging in again"):
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          since = shell_ended(machine)
          greeter_state(machine, ready, timeout=300)
          assert owners(machine, "Hyprland") == ["greeter"], owners(machine, "Hyprland")
          machine.succeed("test -e /run/greetd.run")

      with subtest("The password typed on the login screen starts the session for that user"):
          greeter_login(machine, PASSWORD)
          wait_for_shell(machine)

      with subtest("Hyprland shows no window with its own news at the login it would"):
          # It wrote 0.0.0 at the user's first login, and at the second its version, right before it starts that program; the shell, up by now, starts later.
          assert machine.succeed("cat /home/alice/.local/share/hyprland/lastVersion").strip() == "${pkgs.hyprland.version}"
          machine.fail("test -e /home/alice/news-started")

      assert_shell_kept(machine, since=since)
      machine.shutdown()

      with subtest("With the login screen off, leaving the auto-login session shows the agreety login instead of logging in again"):
          agreety.start()
          wait_for_shell(agreety)
          assert_shell_kept(agreety)
          agreety.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          agreety.wait_until_fails(HYPRLAND, timeout=60)
          since = shell_ended(agreety)
          wait_for_prompt(agreety, "login: ")
          assert owners(agreety, "agreety") == ["greeter"], owners(agreety, "agreety")
          agreety.fail(HYPRLAND)
          agreety.succeed("test -e /run/greetd.run")

      with subtest("Failing logins past agreety's limit brings the login back, without auto-login, and the right password then starts the session"):
          fail_logins_until_greetd_restarts(agreety, AGREETY_MAX_FAILURES)
          login(agreety, PASSWORD, None)
          wait_for_shell(agreety)

      assert_shell_kept(agreety, since=since)
      agreety.shutdown()

      with subtest("With the login screen off and no autoLogin.user the boot shows agreety, which survives giving up and then logs the user in"):
          nouser.start()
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
      assert_shell_kept(nouser)
    '';
  }
else
  null
