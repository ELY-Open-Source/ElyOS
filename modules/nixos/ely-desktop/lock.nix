# The lock screen (docs/design.md section 5): its PAM service and timeouts in /etc/ely/lock.json, and the lock screen itself, a Quickshell config of its own (lock/) at /etc/ely/lock that `ely-lock` starts as the user unit ely-lock.service.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop.lock;
  pamService = "ely-lock";
  design = import ../../../design {
    inherit pkgs lib;
    inherit (config.ely.desktop) tokens;
  };
  # lock/ plus the shell files it shares, copied in because Quickshell refuses imports from outside its config root; the sources stay in shell/.
  configRoot = pkgs.runCommand "ely-lock-config" { } ''
    cp -r --no-preserve=mode ${
      lib.fileset.toSource {
        root = ../../../lock;
        fileset = lib.fileset.fileFilter (file: file.hasExt "qml") ../../../lock;
      }
    } $out
    ${lib.concatMapStrings (path: ''
      mkdir -p $out/${dirOf path}
      cp ${../../../shell + "/${path}"} $out/${path}
    '') (import ../../../lock/shared.nix)}
  '';
  run = pkgs.writeShellScript "ely-lock-run" ''
    export QML_IMPORT_PATH=${design.qmlModule}
    exec ${lib.getExe pkgs.quickshell} --path /etc/ely/lock
  '';
  # The unit is transient so each start carries the session's Wayland and Hyprland environment and the unread count ($1); systemd refuses a second ely-lock.service while one exists, and stopping it ends its whole cgroup.
  start = pkgs.writeShellScriptBin "ely-lock" ''
    exec ${lib.getExe' pkgs.systemd "systemd-run"} --user --unit=ely-lock --collect --quiet --service-type=exec \
      --setenv=WAYLAND_DISPLAY --setenv=HYPRLAND_INSTANCE_SIGNATURE --setenv=PATH --setenv=ELY_LOCK_UNREAD="''${1:-0}" \
      ${run}
  '';
  # Ends every process in the lock's cgroup except the lock ($1) and its direct children: what an abandoned PAM attempt left behind (pam_exec starts its program in a session of its own).
  reap = pkgs.writeShellScript "ely-lock-reap" ''
    main=$1
    read -r line < /proc/self/cgroup
    mapfile -t pids < "/sys/fs/cgroup''${line#0::}/cgroup.procs"
    for pid in "''${pids[@]}"; do
      [ "$pid" = "$main" ] && continue
      [ -r "/proc/$pid/status" ] || continue
      parent=
      while read -r key value; do
        if [ "$key" = PPid: ]; then parent=$value; fi
      done < "/proc/$pid/status"
      [ "$parent" = "$main" ] && continue
      read -r name < "/proc/$pid/comm"
      echo "ending process $pid ($name) left by an abandoned PAM attempt"
      kill -KILL "$pid"
    done
  '';
in
{
  options.ely.desktop.lock = {
    enable = lib.mkEnableOption "the lock screen" // {
      default = true;
    };
    idleSeconds = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = 300;
      example = 600;
      description = "Seconds without input after which the session locks itself; null never locks on idle.";
    };
    authTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds an unlock attempt may wait for PAM's result before it is abandoned and the password can be entered again.";
    };
  };

  config = lib.mkIf (config.ely.desktop.enable && cfg.enable) {
    # Password checking as for a login (pam_unix); the lock screen talks to it through Quickshell's PamContext.
    security.pam.services.${pamService} = { };
    environment = {
      etc."ely/lock.json".text = builtins.toJSON {
        inherit pamService;
        inherit (cfg) idleSeconds authTimeoutSeconds;
        reapCommand = "${reap}";
      };
      etc."ely/lock".source = configRoot;
      systemPackages = [ start ];
    };
  };
}
