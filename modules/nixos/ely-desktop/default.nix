# ely.desktop: boots through greetd into a Hyprland session (hyprland.nix) that starts the Quickshell shell from shell/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  hyprland = config.programs.hyprland.package;
  # The session always loads the module's config; a user's ~/.config/hypr/hyprland.lua is not used in it.
  session = pkgs.writeShellScript "ely-session" ''
    exec ${lib.getExe' hyprland "start-hyprland"} -- --config ${config.ely.desktop.hyprland.configFile}
  '';
in
{
  imports = [
    ./ai.nix
    ./lock.nix
    ./greeter.nix
    ./boot.nix
    ./apps-theme.nix
    ./hyprland.nix
    ./fonts.nix
  ];

  options.ely.desktop = {
    enable = lib.mkEnableOption "the ElyOS desktop session";
    autoLogin.user = lib.mkOption {
      type = lib.types.nullOr lib.types.nonEmptyStr;
      default = null;
      example = "alice";
      description = "User that greetd logs straight into the session once at boot, without a password; null boots to the login.";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.hyprland.enable = true;

    services.greetd = {
      enable = true;
      # greetd exits 0 when the greeter quits without a session; restart it. It skips initial_session once /run/greetd.run exists.
      restart = true;
      settings = {
        # Text login after the session ends, or at boot without autoLogin.user; T16 replaces it with the ElyOS greeter.
        default_session.command = "${lib.getExe' config.services.greetd.package "agreety"} --cmd ${session}";
        initial_session = lib.mkIf (cfg.autoLogin.user != null) {
          command = "${session}";
          user = cfg.autoLogin.user;
        };
      };
    };
  };
}
