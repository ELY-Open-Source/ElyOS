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
  # HYPRLAND_CONFIG, unlike --config, is not resolved to its store file at start, so `hyprctl reload` follows a system switch; ~/.config/hypr is not used.
  session = pkgs.writeShellScript "ely-session" ''
    export HYPRLAND_CONFIG=${config.ely.desktop.hyprland.configFile}
    exec ${lib.getExe' hyprland "start-hyprland"}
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
    ./services.nix
  ];

  options.ely.desktop = {
    enable = lib.mkEnableOption "the ElyOS desktop session";
    tokens = lib.mkOption {
      type = lib.types.attrs;
      default = lib.importJSON ../../../design/tokens.json;
      internal = true;
      description = "Design tokens the desktop is generated from; tests override single tokens to check that a system switch applies them.";
    };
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
