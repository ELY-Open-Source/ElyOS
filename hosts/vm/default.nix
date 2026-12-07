# Delivery VM: the desktop behind the login screen (user ely, password ely), run with `nix run .#nixosConfigurations.vm.config.system.build.vm`.
{ self, modulesPath, ... }:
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

  virtualisation = {
    memorySize = 4096;
    cores = 4;
    qemu.options = [
      "-vga none"
      "-device virtio-gpu-pci"
    ];
  };
}
