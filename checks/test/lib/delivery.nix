# hosts/vm as shipped, minus nixpkgs.hostPlatform (the test framework sets it), with the test's own screen size in place of hosts/vm's display device.
{ xres, yres }:
{
  self,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  vm = import ../../../hosts/vm { inherit self modulesPath pkgs; };
in
builtins.removeAttrs vm [ "nixpkgs" ]
// {
  virtualisation = vm.virtualisation // {
    qemu = vm.virtualisation.qemu // {
      options =
        builtins.filter (
          option: !lib.hasPrefix "-device virtio-gpu-pci" option
        ) vm.virtualisation.qemu.options
        ++ [ "-device virtio-gpu-pci,xres=${toString xres},yres=${toString yres}" ];
    };
  };
}
