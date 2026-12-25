# ely.desktop: boots through greetd into a Hyprland session (hyprland.nix) that starts the Quickshell shell from shell/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  startHyprland = import ./start-hyprland.nix { inherit lib pkgs config; };
  # HYPRLAND_CONFIG, unlike --config, is not resolved to its store file at start, so `hyprctl reload` follows the link home-manager renews on a system switch (modules/home/hyprland.nix).
  session = pkgs.writeShellScript "ely-session" ''
    export HYPRLAND_CONFIG="$HOME/.config/hypr/hyprland.lua"
    exec ${startHyprland}
  '';
in
{
  imports = [
    ./ai.nix
    ./weather.nix
    ./lock.nix
    ./greeter.nix
    ./boot.nix
    ./apps-theme.nix
    ./hyprland.nix
    ./home.nix
    ./fonts.nix
    ./services.nix
    ./settings.nix
    ./binaries.nix
    ./office.nix
  ];

  options.ely.desktop = {
    enable = lib.mkEnableOption "the ElyOS desktop session";
    tokens = lib.mkOption {
      type = lib.types.attrs;
      default = lib.importJSON ../../../design/tokens.json;
      apply =
        tokens:
        if cfg.font == null then tokens else lib.recursiveUpdate tokens { font.family.sans = cfg.font; };
      internal = true;
      description = "Design tokens the desktop is generated from; tests override single tokens to check that a system switch applies them.";
    };
    session = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default = "${session}";
      description = "The command that starts the ElyOS session for a logged-in user.";
    };
    anyPassword = lib.mkOption {
      type = lib.types.bool;
      default = false;
      internal = true;
      description = "Let any text unlock the screen and log in, and say so there: for the installation medium, whose user has an empty password, which neither screen sends.";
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
    # Hyprland 0.57.2 makes no frame object for a capture of a window that is closing, so the shell's destroy of it is a protocol error that ends its connection (T27i).
    programs.hyprland.package = pkgs.hyprland.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./hyprland-toplevel-export-closed.patch ];
    });

    services.greetd = {
      enable = true;
      # greetd exits 0 when the greeter quits without a session; restart it. It skips initial_session once /run/greetd.run exists.
      restart = true;
      settings = {
        # The login after the session ends, or at boot without autoLogin.user: the ElyOS greeter (greeter.nix), or agreety without it.
        default_session.command =
          if cfg.greeter.enable then
            cfg.greeter.session
          else
            "${lib.getExe' config.services.greetd.package "agreety"} --cmd ${session}";
        initial_session = lib.mkIf (cfg.autoLogin.user != null) {
          command = "${session}";
          user = cfg.autoLogin.user;
        };
      };
    };
  };
}
