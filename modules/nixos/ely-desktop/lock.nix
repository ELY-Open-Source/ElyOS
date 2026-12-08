# The lock screen (docs/design.md section 5): its PAM service and timeouts in /etc/ely/lock.json, and the lock screen itself, a Quickshell config of its own (lock/) at /etc/ely/lock that `ely-lock` starts as a user unit ely-lock-<Hyprland instance>-<id>.service.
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
  # Holding the Hyprland instance's lock file on fd 9 for the lock screen's whole life makes a second lock of the instance fail at once.
  run = pkgs.writeShellScript "ely-lock-run" ''
    export QML_IMPORT_PATH=${design.qmlModule}
    exec 9>"$XDG_RUNTIME_DIR/ely-lock-$HYPRLAND_INSTANCE_SIGNATURE.lock"
    if ! ${lib.getExe' pkgs.util-linux "flock"} -n 9; then
      echo "ely-lock: this Hyprland instance already has a lock screen" >&2
      exit 1
    fi
    exec ${lib.getExe pkgs.quickshell} --no-detailed-logs --log-rules quickshell.service.pam.debug=false --path /etc/ely/lock
  '';
  # The unit is transient so each start carries the session's Wayland and Hyprland environment, and named anew each time, so an ended unit that something still keeps loaded never blocks the next lock; stopping it ends its whole cgroup.
  # --wait keeps ely-lock until the unit ends; ending ely-lock early leaves the unit running. ely-lock exits 0 only when the lock screen confirmed the unlock in ELY_LOCK_CONFIRMED, as a unit stopped by a signal also ends with status 0.
  start = pkgs.writeShellScriptBin "ely-lock" ''
    if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
      echo "ely-lock: HYPRLAND_INSTANCE_SIGNATURE is not set, no Hyprland session to lock" >&2
      exit 1
    fi
    if [ -z "''${XDG_RUNTIME_DIR:-}" ]; then
      echo "ely-lock: XDG_RUNTIME_DIR is not set" >&2
      exit 1
    fi
    if ! read -r id < /proc/sys/kernel/random/uuid; then
      echo "ely-lock: cannot read a unit id" >&2
      exit 1
    fi
    unit="ely-lock-$HYPRLAND_INSTANCE_SIGNATURE-$id"
    confirmed="$XDG_RUNTIME_DIR/$unit.unlocked"
    ${lib.getExe' pkgs.systemd "systemd-run"} --user --unit="$unit" --collect --quiet --wait --service-type=exec \
      --setenv=WAYLAND_DISPLAY --setenv=HYPRLAND_INSTANCE_SIGNATURE --setenv=PATH --setenv=ELY_LOCK_CONFIRMED="$confirmed" \
      ${run}
    status=$?
    if [ "$status" -ne 0 ]; then
      exit "$status"
    fi
    if [ ! -e "$confirmed" ]; then
      echo "ely-lock: the lock screen ended without confirming an unlock" >&2
      exit 1
    fi
    exec ${lib.getExe' pkgs.coreutils "rm"} "$confirmed"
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
      };
      etc."ely/lock".source = configRoot;
      systemPackages = [ start ];
    };
  };
}
