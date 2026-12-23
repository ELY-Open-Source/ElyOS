# The NVIDIA driver (PRD 4.6, T80): ely-nvidia-driver names the branch for simulated graphics cards, by the real pci.ids, or the cards none is for, and none for the VM's own; a system with the desktop evaluates with each branch and has its kernel modules.
{ pkgs, self, ... }:
let
  inherit (pkgs) lib;
  # No machine here has such a card, and the driver is not in the binary cache: the systems are evaluated, not built. The delivery VM would not do, as qemu-vm.nix forces its own video driver.
  system =
    driver:
    let
      inherit
        (self.inputs.nixpkgs.lib.nixosSystem {
          modules = [
            self.nixosModules.default
            {
              nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
              system.stateVersion = "26.11";
              boot.loader.systemd-boot.enable = true;
              fileSystems."/" = {
                device = "/dev/disk/by-label/nixos";
                fsType = "ext4";
              };
              ely = {
                desktop.enable = true;
                kernel.enable = true;
                nvidia = { inherit driver; };
              };
            }
          ];
        })
        config
        ;
    in
    {
      toplevel = builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;
      modules = map lib.getName config.boot.extraModulePackages;
      version = if driver == null then null else config.hardware.nvidia.package.version;
      nouveau = !lib.elem "nouveau" config.boot.blacklistedKernelModules;
    };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "nvidia";
    nodes.machine = {
      imports = [ self.nixosModules.default ];
      ely.kernel.enable = true;
    };
    testScript = ''
      import json

      PROGRAM = "${self.packages.${pkgs.stdenv.hostPlatform.system}.elyd}/bin/ely-nvidia-driver"
      IDS = "${pkgs.hwdata}/share/hwdata/pci.ids"
      SYSTEMS = json.loads(${
        builtins.toJSON (
          builtins.toJSON (
            lib.mapAttrs (_: system) {
              none = null;
              stable = "stable";
              legacy_580 = "legacy_580";
            }
          )
        )
      })


      def choice(devices):
          return json.loads(machine.succeed(f"{PROGRAM} {devices} {IDS}"))


      # A directory like /sys/bus/pci/devices with the devices (vendor, class, device).
      def simulated(name, *devices):
          for i, (vendor, device_class, device) in enumerate(devices):
              path = f"/tmp/{name}/0000:0{i}:00.0"
              machine.succeed(f"mkdir -p {path} && echo {vendor} > {path}/vendor && echo {device_class} > {path}/class && echo {device} > {path}/device")
          return f"/tmp/{name}"


      machine.wait_for_unit("multi-user.target")

      with subtest("The VM's own PCI devices need no NVIDIA driver"):
          assert choice("/sys/bus/pci/devices") == {"driver": None, "unsupported": []}

      with subtest("A simulated card gets the driver branch of its generation, one older than both is named as unsupported"):
          for name, device, driver in [("rtx-5080", "0x2c02", "stable"), ("rtx-2080-ti", "0x1e04", "stable"), ("gtx-1080", "0x1b80", "legacy_580"), ("gtx-980-ti", "0x17c8", "legacy_580"), ("gtx-680", "0x1180", None)]:
              found = choice(simulated(name, ("0x10de", "0x030000", device), ("0x10de", "0x040300", "0x22e8")))
              assert found["driver"] == driver and len(found["unsupported"]) == (driver is None), (name, found)

      with subtest("In a laptop the NVIDIA card beside the Intel one counts; an old and a new card share 580, or the newest gets its branch"):
          assert choice(simulated("laptop", ("0x8086", "0x030000", "0x9a49"), ("0x10de", "0x030200", "0x2684"))) == {"driver": "stable", "unsupported": []}
          assert choice(simulated("mixed", ("0x10de", "0x030000", "0x2684"), ("0x10de", "0x030000", "0x1b80"))) == {"driver": "legacy_580", "unsupported": []}
          found = choice(simulated("apart", ("0x10de", "0x030000", "0x2c02"), ("0x10de", "0x030000", "0x1b80")))
          assert found["driver"] == "stable" and "GP104" in found["unsupported"][0] and len(found["unsupported"]) == 1, found

      with subtest("At boot the check passes without a card, and fails naming the driver once there is a card the option is not set for"):
          machine.wait_for_unit("ely-nvidia-check.service")
          machine.succeed(f"mount --bind {simulated('unset', ('0x10de', '0x030000', '0x2684'))} /sys/bus/pci/devices")
          machine.fail("systemctl restart ely-nvidia-check.service")
          machine.succeed("journalctl -u ely-nvidia-check.service -o cat --grep '^ely.nvidia.driver is null, but this machine.s cards need \"stable\"$'")
          machine.succeed("umount /sys/bus/pci/devices")

      with subtest("Each value of ely.nvidia.driver gives the system its branch's kernel modules and version (the program's device IDs are read off these two), and no system has nouveau"):
          machine.log(json.dumps(SYSTEMS))
          assert SYSTEMS["none"]["modules"] == [] and not SYSTEMS["none"]["nouveau"], SYSTEMS["none"]
          assert SYSTEMS["stable"]["modules"] == ["nvidia-open"] and SYSTEMS["stable"]["version"] == "620.73.04" and not SYSTEMS["stable"]["nouveau"], SYSTEMS["stable"]
          assert SYSTEMS["legacy_580"]["modules"] == ["nvidia-kernel-modules"] and SYSTEMS["legacy_580"]["version"] == "580.196.07" and not SYSTEMS["legacy_580"]["nouveau"], SYSTEMS["legacy_580"]
          assert len({system["toplevel"] for system in SYSTEMS.values()}) == 3, SYSTEMS
    '';
  }
else
  null
