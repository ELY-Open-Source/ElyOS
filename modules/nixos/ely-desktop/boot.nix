# The boot splash (docs/design.md sections 2.6 and 3): Plymouth with the ely theme over a quiet boot, handing the screen over to the login screen.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop.boot;
  theme = import ../../../boot/plymouth {
    inherit pkgs lib;
    inherit (config.ely.desktop) tokens;
  };
  plymouth = lib.getExe' config.boot.plymouth.package "plymouth";
  # Greeter.qml writes to this file once its first frame is on screen.
  drawnFile = "/run/ely-boot/greeter-drawn";
in
{
  options.ely.desktop.boot.enable = lib.mkEnableOption "the boot splash";

  config = lib.mkIf (config.ely.desktop.enable && cfg.enable) (
    lib.mkMerge [
      {
        boot = {
          plymouth = {
            enable = true;
            theme = "ely";
            themePackages = [ theme ];
            # Window.GetHeight() is then the physical height the script picks S from (section 2.6).
            extraConfig = "DeviceScale=1";
          };
          consoleLogLevel = 3;
          # A serial console would make Plymouth show its text details instead of the theme.
          kernelParams = [
            "quiet"
            "udev.log_level=3"
            "plymouth.ignore-serial-consoles"
          ];
        };
      }

      # Section 2.6: Plymouth draws the handoff frame and lets go of the display before greetd starts the login Hyprland, and quits keeping it on screen only once the greeter has drawn over it; autoLogin.user boots past the greeter, so Plymouth's own quit stays.
      (lib.mkIf (config.ely.desktop.greeter.enable && config.ely.desktop.autoLogin.user == null) {
        services.greetd.greeterManagesPlymouth = true;
        # greetd sets tty1 to text mode and clears it before the login Hyprland starts (greetd/src/session/worker.rs); fbcon on tty1 would paint it black over the handoff frame, so it only takes tty2 and on.
        boot.kernelParams = [ "fbcon=vc:2-63" ];
        systemd = {
          services = {
            plymouth-quit.wantedBy = lib.mkForce [ ];
            plymouth-quit-wait.wantedBy = lib.mkForce [ ];
            ely-boot-handoff = {
              description = "Hand the boot splash over to the login screen";
              wantedBy = [ "greetd.service" ];
              before = [ "greetd.service" ];
              after = [
                "plymouth-start.service"
                "systemd-user-sessions.service"
              ];
              serviceConfig = {
                Type = "oneshot";
                # Plymouth is gone after the first handoff; a greetd restart starts nothing here.
                RemainAfterExit = true;
                # plymouthd draws what display-message changes before it answers, and deactivating stops its drawing.
                ExecStart = [
                  "${plymouth} display-message --text=${theme.handoffMessage}"
                  "${plymouth} deactivate"
                ];
              };
            };
            ely-boot-quit = {
              description = "Quit the boot splash under the greeter's first frame";
              serviceConfig = {
                Type = "oneshot";
                # Active until shutdown, so a greeter's first frame after a logout starts nothing.
                RemainAfterExit = true;
                ExecStart = "${plymouth} quit --retain-splash";
              };
            };
          };
          paths.ely-boot-quit = {
            description = "Wait for the greeter's first frame";
            wantedBy = [ "greetd.service" ];
            before = [ "greetd.service" ];
            after = [ "systemd-tmpfiles-setup.service" ];
            pathConfig.PathModified = drawnFile;
          };
          tmpfiles.rules = [ "f ${drawnFile} 0644 greeter greeter -" ];
        };
      })
    ]
  );
}
