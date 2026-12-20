# ely.storage (PRD 2.1, T46): disko.nix's layout, / reset to root-blank on every boot, the state impermanence keeps, and /ely's owners and modes (docs/ely-data.md section 1), which ely.ai needs on any disk.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.storage;
  layout = import ./disko.nix { inherit (cfg) device; };
in
{
  options.ely.storage = {
    enable = lib.mkEnableOption "the ElyOS disk layout with the encrypted /ely subvolume";
    device = lib.mkOption {
      type = lib.types.str;
      example = "/dev/nvme0n1";
      description = "The whole disk ElyOS is installed on.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      inherit (layout) disko;
      fileSystems."/persist".neededForBoot = true;
      boot.initrd.systemd.services.ely-root-reset = {
        description = "Reset / to root-blank";
        requiredBy = [ "sysroot.mount" ];
        requires = [ "systemd-cryptsetup@ely.service" ];
        after = [ "systemd-cryptsetup@ely.service" ];
        before = [ "sysroot.mount" ];
        unitConfig.DefaultDependencies = "no";
        # Stays active so the switch-root isolate, which pulls sysroot.mount's requirements, does not run it again on the mounted root.
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          pkgs.btrfs-progs
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.util-linux
        ];
        script = ''
          top=$(mktemp -d)
          mount -t btrfs -o subvol=/ /dev/mapper/ely "$top"
          # Only a listing without root (a boot that failed after the delete) skips the delete; a failed listing fails the unit.
          entries=$(ls -A "$top")
          if printf '%s\n' "$entries" | grep -qx root; then
            btrfs subvolume delete --recursive "$top/root"
          fi
          btrfs subvolume snapshot "$top/root-blank" "$top/root"
          umount "$top"
          echo "ely-root-reset: / is root-blank again"
        '';
      };
      environment.persistence."/persist" = {
        hideMounts = true;
        directories = [
          "/var/lib/nixos"
          "/var/lib/systemd"
          "/var/log"
          # docs/elyd.md section 6
          "/etc/nixos"
          "/var/lib/ely-configd"
          # ely.boot.secureBoot's keys (TASKS.md D71)
          "/var/lib/sbctl"
        ];
        files = [ "/etc/machine-id" ];
      };
    })
    (lib.mkIf (cfg.enable || config.ely.ai.enable) {
      users.users = {
        elyd = {
          isSystemUser = true;
          group = "elyd";
          extraGroups = [ "ely-inference" ];
        };
        ely-inference = {
          isSystemUser = true;
          group = "ely-inference";
        };
      };
      users.groups = {
        elyd = { };
        ely-inference = { };
      };
      systemd.tmpfiles.rules = [
        "d /ely 0750 elyd ely-inference -"
        "d /ely/models 2750 elyd ely-inference -"
      ]
      ++ map (dir: "d /ely/${dir} 0700 elyd elyd -") [
        "journal"
        "memory"
        "intents"
        "skills"
        "evolution"
      ];
    })
  ];
}
