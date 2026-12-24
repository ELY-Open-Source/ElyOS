# The login screen (docs/design.md section 4): greetd's default session is a Hyprland that only runs the greeter, a Quickshell config of its own (greeter/) at /etc/ely/greeter, with the users, the session command and the attempt timeout in /etc/ely/greeter.json.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop.greeter;
  inherit (config.ely.desktop) tokens;
  design = import ../../../design {
    inherit pkgs lib;
    inherit tokens;
  };
  lua = builtins.toJSON;
  hyprland = config.programs.hyprland.package;
  lastUserFile = "/var/lib/ely-greeter/last-user";
  cacheDir = "/var/cache/ely-greeter";
  # greeter/ plus the shell files it shares, copied in because Quickshell refuses imports from outside its config root; the sources stay in shell/.
  configRoot = pkgs.runCommand "ely-greeter-config" { } ''
    cp -r --no-preserve=mode ${
      lib.fileset.toSource {
        root = ../../../greeter;
        fileset = lib.fileset.fileFilter (file: file.hasExt "qml" || file.hasExt "mjs") ../../../greeter;
      }
    } $out
    ${lib.concatMapStrings (path: ''
      mkdir -p $out/${dirOf path}
      cp ${../../../shell + "/${path}"} $out/${path}
    '') (import ../../../greeter/shared.nix)}
  '';
  # Quickshell exits once greetd has taken the session (or on any failure); the login Hyprland then ends, so greetd starts the session or restarts. systemd-cat execs into it with journald's stream socket as its output, as ely-greeter.
  run = pkgs.writeShellScript "ely-greeter-run" ''
    export QML_IMPORT_PATH=${design.qmlModule}
    status=0
    ${lib.getExe pkgs.quickshell} --path /etc/ely/greeter || status=$?
    echo "ely-greeter: quickshell exited with $status, ending the login Hyprland"
    exec ${lib.getExe' hyprland "hyprctl"} dispatch 'hl.dsp.exit()'
  '';
  # Each screen gets the scale S of docs/design.md section 2.6 from its mode's pixel height; no animations, so the first frame is the handoff frame. Black until the greeter's surface opens, so the screen stays black apart from the pointer from the takeover to the handoff frame; color.wallpaper.base after, under the greeter's fade out.
  hyprlandConfig = pkgs.writeText "greeter-hyprland.lua" ''
    hl.config({
      misc = {
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        background_color = ${lua "rgba(000000ff)"},
      },
      animations = { enabled = false },
    })
    hl.on("monitor.added", function(monitor)
      hl.monitor({ output = monitor.name, mode = "preferred", position = "auto", scale = monitor.height >= 1440 and "2" or "1" })
    end)
    hl.on("layer.opened", function(layer)
      if layer.namespace == "ely-greeter" then
        hl.config({ misc = { background_color = ${lua "rgba(${lib.toLower (lib.removePrefix "#" tokens.color.wallpaper.base)}ff)"} } })
        print("greeter: its surface opened, the background turns color.wallpaper.base")
      end
    end)
    hl.on("hyprland.start", function()
      hl.exec_cmd(${lua "${config.systemd.package}/bin/systemd-cat --identifier=ely-greeter ${run}"})
    end)
  '';
  # greetd gives the session tty1 as its output; the login Hyprland's lines go to journald as ely-greeter-hyprland instead, so none reaches the console under the boot splash's handoff frame. XDG_CACHE_HOME keeps Mesa's shader cache across greeter starts (the greeter's home is /var/empty).
  session = pkgs.writeShellScript "ely-greeter-session" ''
    export HYPRLAND_CONFIG=${hyprlandConfig}
    export XDG_CACHE_HOME=${cacheDir}
    exec ${config.systemd.package}/bin/systemd-cat --identifier=ely-greeter-hyprland ${
      import ./start-hyprland.nix { inherit lib pkgs config; }
    }
  '';
in
{
  options.ely.desktop.greeter = {
    enable = lib.mkEnableOption "the graphical greeter; off, greetd's text login agreety is used" // {
      default = true;
    };
    timeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds the greeter waits for greetd's answer to a login or a session start before it shows greetd as unreachable.";
    };
    session = lib.mkOption {
      type = lib.types.str;
      internal = true;
      readOnly = true;
      default = "${session}";
      description = "greetd's default session command: the login Hyprland that runs the greeter.";
    };
  };

  config = lib.mkIf (config.ely.desktop.enable && cfg.enable) {
    security.pam.services.greetd.allowNullPassword = lib.mkIf config.ely.desktop.anyPassword true;
    environment.etc = {
      "ely/greeter".source = configRoot;
      "ely/greeter.json".text = builtins.toJSON {
        users = map (user: { inherit (user) name home; }) (
          lib.sort (a: b: a.name < b.name) (
            lib.filter (user: user.isNormalUser) (lib.attrValues config.users.users)
          )
        );
        session = [ config.ely.desktop.session ];
        inherit (cfg) timeoutSeconds;
        inherit (config.ely.desktop) anyPassword;
        inherit lastUserFile;
      };
    };
    systemd.tmpfiles.rules = [
      "d ${dirOf lastUserFile} 0755 greeter greeter -"
      "d ${cacheDir} 0700 greeter greeter -"
    ];
  };
}
