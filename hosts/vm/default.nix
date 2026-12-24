# Delivery VM: the desktop behind the login screen (user ely, password ely), run with `nix run .#nixosConfigurations.vm.config.system.build.vm`.
{
  self,
  modulesPath,
  pkgs,
  ...
}:
{
  imports = [
    (modulesPath + "/virtualisation/qemu-vm.nix")
    self.nixosModules.default
  ];

  nixpkgs.hostPlatform = "x86_64-linux";
  system.stateVersion = "26.11";

  users.users.ely = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    # Only for this local test VM: the login and sudo.
    initialPassword = "ely";
  };
  ely.desktop.enable = true;
  ely.kernel.enable = true;
  # The wallpaper drifts as on a machine with a GPU, which this VM lacks.
  environment.sessionVariables.ELY_EGLINFO = "${pkgs.coreutils}/bin/true";

  virtualisation = {
    memorySize = 4096;
    cores = 4;
    # home-manager activation builds into the store; a tmpfs store layer would lose that at reboot while the Nix database on the disk keeps it.
    writableStoreUseTmpfs = false;
    qemu.options = [
      "-vga none"
      "-device virtio-gpu-pci"
    ];
  };
}
