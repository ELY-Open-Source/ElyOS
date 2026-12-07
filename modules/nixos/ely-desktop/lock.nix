# The lock screen (docs/design.md section 5): its PAM service and idle timeout, handed to the shell's lock module in /etc/ely/lock.json.
{ config, lib, ... }:
let
  cfg = config.ely.desktop.lock;
  pamService = "ely-lock";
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
    # Password checking as for a login (pam_unix); the shell talks to it through Quickshell's PamContext.
    security.pam.services.${pamService} = { };
    environment.etc."ely/lock.json".text = builtins.toJSON {
      inherit pamService;
      inherit (cfg) idleSeconds authTimeoutSeconds;
    };
  };
}
