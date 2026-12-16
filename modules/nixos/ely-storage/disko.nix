# The ElyOS disk (PRD 2.1, T46): an ESP and one LUKS2 volume of Btrfs subvolumes; root-blank is the empty root that every boot starts from, /ely is its own subvolume.
{ device }:
let
  options = [
    "compress=zstd"
    "noatime"
  ];
  subvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = options;
  };
in
{
  disko.devices.disk.main = {
    type = "disk";
    inherit device;
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "512M";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        luks = {
          size = "100%";
          content = {
            type = "luks";
            name = "ely";
            settings.allowDiscards = true;
            content = {
              type = "btrfs";
              extraArgs = [ "-f" ];
              postCreateHook = ''
                top=$(mktemp -d)
                mount "$device" "$top" -o subvol=/
                if ! btrfs subvolume show "$top/root-blank" > /dev/null 2>&1; then
                  btrfs subvolume snapshot -r "$top/root" "$top/root-blank"
                fi
                umount "$top"
              '';
              subvolumes = {
                "/root" = subvolume "/";
                "/home" = subvolume "/home";
                "/nix" = subvolume "/nix";
                "/persist" = subvolume "/persist";
                "/ely" = subvolume "/ely";
                "/snapshots" = subvolume "/.snapshots";
              };
            };
          };
        };
      };
    };
  };
}
