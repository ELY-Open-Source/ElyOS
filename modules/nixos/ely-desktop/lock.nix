# The lock screen (docs/design.md section 5): its PAM service and timeouts in /etc/ely/lock.json, and the lock screen itself, a Quickshell config of its own (lock/) at /etc/ely/lock that `ely-lock` starts as the user unit ely-lock-<Hyprland instance>.service.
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
  # Quickshell's PAM debug output quotes PAM's messages: --no-detailed-logs makes it follow the log rules, and the last rule switches it off whatever QT_LOGGING_RULES says.
  run = pkgs.writeShellScript "ely-lock-run" ''
    export QML_IMPORT_PATH=${design.qmlModule}
    exec ${lib.getExe pkgs.quickshell} --no-detailed-logs --log-rules quickshell.service.pam.debug=false --path /etc/ely/lock
  '';
  # The unit is transient so each start carries the session's Wayland and Hyprland environment; named after the Hyprland instance, so systemd refuses a second lock of the same instance while one exists, and stopping it ends its whole cgroup.
  start = pkgs.writeShellScriptBin "ely-lock" ''
    if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
      echo "ely-lock: HYPRLAND_INSTANCE_SIGNATURE is not set, no Hyprland session to lock" >&2
      exit 1
    fi
    exec ${lib.getExe' pkgs.systemd "systemd-run"} --user --unit="ely-lock-$HYPRLAND_INSTANCE_SIGNATURE" --collect --quiet --service-type=exec \
      --setenv=WAYLAND_DISPLAY --setenv=HYPRLAND_INSTANCE_SIGNATURE --setenv=PATH \
      ${run}
  '';
  # The cleanup's exit code when it signalled leftovers: they count as gone only once a later scan finds none.
  reapPendingCode = 3;
  # Ends every process in the lock's cgroup except the lock ($1) and its direct children, what an abandoned PAM attempt left behind (pam_exec starts its program in a session of its own); exits 0 only when a complete scan found none left, a process that ends while read counts as gone and one that cannot be read fails the scan.
  reap = pkgs.writeShellScript "ely-lock-reap" ''
    set -euo pipefail
    main=$1
    if ! read -r line < /proc/self/cgroup; then
      echo "cannot read /proc/self/cgroup" >&2
      exit 1
    fi
    procs="/sys/fs/cgroup''${line#0::}/cgroup.procs"
    if ! mapfile -t pids 2>/dev/null < "$procs"; then
      echo "cannot read $procs" >&2
      exit 1
    fi
    found=0
    for pid in "''${pids[@]}"; do
      if [ "$pid" = "$main" ]; then continue; fi
      parent=
      name=
      if ! { while read -r key value; do
        if [ "$key" = PPid: ]; then parent=$value; fi
      done < "/proc/$pid/status" && read -r name < "/proc/$pid/comm"; } 2>/dev/null; then
        if [ -e "/proc/$pid" ]; then
          echo "cannot read /proc/$pid" >&2
          exit 1
        fi
        continue
      fi
      if [ "$parent" = "$main" ]; then continue; fi
      found=$((found + 1))
      echo "ending process $pid ($name) left by an abandoned PAM attempt"
      if ! kill -KILL "$pid" 2>/dev/null && [ -e "/proc/$pid" ]; then
        echo "cannot end process $pid ($name)" >&2
      fi
    done
    if [ "$found" -gt 0 ]; then exit ${toString reapPendingCode}; fi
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
    reapCommand = lib.mkOption {
      type = lib.types.str;
      internal = true;
      default = "${reap}";
      description = "Run with the lock's pid when an attempt is abandoned, to end what it left in the lock's cgroup; tests wrap it to hold the cleanup.";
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
        inherit (cfg) idleSeconds authTimeoutSeconds reapCommand;
        inherit reapPendingCode;
        # A cleanup that failed or is not yet confirmed runs again after this delay, doubled each time up to the maximum.
        reapRetryFirstMs = 100;
        reapRetryMaxMs = 3200;
      };
      etc."ely/lock".source = configRoot;
      systemPackages = [ start ];
    };
  };
}
