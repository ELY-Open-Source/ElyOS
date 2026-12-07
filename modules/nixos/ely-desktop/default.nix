# ely.desktop: boots through greetd into a Hyprland session that starts the Quickshell shell from shell/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  hyprland = config.programs.hyprland.package;
  hyprlandConfig = pkgs.writeText "hyprland.lua" ''
    hl.on("hyprland.start", function()
      hl.exec_cmd("${lib.getExe pkgs.quickshell} --path ${../../../shell}")
    end)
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
  ];

  options.ely.desktop = {
    enable = lib.mkEnableOption "the ElyOS desktop session";
    autoLogin.user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "alice";
      description = "User that greetd logs straight into the Hyprland session, without asking for a password.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.autoLogin.user != null;
        message = "ely.desktop.autoLogin.user must be set: there is no greeter to log in with yet.";
      }
    ];

    programs.hyprland.enable = true;
    environment.etc."xdg/hypr/hyprland.lua".source = hyprlandConfig;

    services.greetd = {
      enable = true;
      settings.default_session = {
        command = lib.getExe' hyprland "start-hyprland";
        user = cfg.autoLogin.user;
      };
    };
  };
}
