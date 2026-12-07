# Cold-boots ely.desktop and checks that greetd starts Hyprland and Quickshell as the auto-login user.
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
    nodes.machine = desktop.node;
    testScript = ''
      ${desktop.pythonHelpers}

      machine.start()
      machine.wait_for_unit("greetd.service")
      machine.wait_until_succeeds("pgrep -f '^([^ ]*/)?Hyprland( |$)'", timeout=300)
      machine.wait_until_succeeds("pgrep -f '^[^ ]*/bin/quickshell( |$)'", timeout=300)

      with subtest("Hyprland and Quickshell run as the auto-login user"):
          for executable in ["Hyprland", "quickshell"]:
              found = owners(machine, executable)
              machine.log(f"{executable} runs as {found}")
              assert found == [USER], f"{executable} runs as {found}, expected [{USER!r}]"

      with subtest("Quickshell maps the ely-background layer"):
          machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-background'", timeout=120)
          machine.log(machine.succeed(user_shell("hyprctl -i 0 layers")))

      with subtest("The background layer is fully drawn over the Hyprland wallpaper"):
          machine.wait_until_succeeds(pixel_hex(640, 400) + " | grep -qx 1e2a3a", timeout=60)

      machine.screenshot("session")
    '';
  }
else
  null
