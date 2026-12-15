# Preview-only differences from the delivery VM: the host's shell/ is mounted and copied to the config root, and the host reaches the guest through the QEMU guest agent.
# tools/preview.mjs sets ELY_PREVIEW_SHELL to the shell/ to share and TMPDIR to the directory for the agent's socket; GUEST_SHARED and GUEST_COPY in tools/lib/preview.mjs name the paths below.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  shared = "/mnt/ely-shell";
  local = "/run/ely-preview/shell";
in
{
  # cache=never: a copy made right after a host edit reads the new content, not cached attributes.
  virtualisation.sharedDirectories.ely-shell = {
    source = ''"$ELY_PREVIEW_SHELL"'';
    target = shared;
    cache = "never";
  };

  virtualisation.qemu.options = [
    # Quoted: the run script expands this unquoted, and $TMPDIR may hold spaces.
    "-chardev socket,id=qga0,path=\"$TMPDIR\"/qga.sock,server=on,wait=off"
    "-device virtio-serial-pci"
    "-device virtserialport,chardev=qga0,name=org.qemu.guest_agent.0"
  ];

  # tools/lib/preview.mjs REGISTRATION_ATTR: a rebuilt system's closure, which the guest's Nix database loads before switching to it.
  system.build.elyPreviewRegistration = pkgs.closureInfo {
    rootPaths = [ config.system.build.toplevel ];
  };

  # Guest inotify misses host writes to the share, so Quickshell loads a guest copy that the host's tool updates through the agent after each edit.
  environment.etc."ely/shell".source = lib.mkForce local;
  # wtype: the self-test types the password on the login screen.
  environment.systemPackages = [
    pkgs.rsync
    pkgs.wtype
  ];
  systemd.services.ely-preview-shell-copy = {
    description = "Copy the host's shell/ into the guest before the session starts";
    wantedBy = [ "multi-user.target" ];
    before = [ "greetd.service" ];
    unitConfig.RequiresMountsFor = shared;
    path = [
      pkgs.rsync
      pkgs.util-linux
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # The lock is GUEST_COPY_LOCK in tools/lib/preview.mjs: the tool's first copy can start while this one runs.
    script = "flock /run/ely-preview.lock rsync --recursive --times --delete --mkpath ${shared}/ ${local}/";
  };
}
