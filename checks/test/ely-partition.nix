# The /ely encrypted partition (PRD 2.1, T46): disko installs ely.storage's layout, the installed system unlocks LUKS2, /ely is its own Btrfs subvolume with docs/ely-data.md section 1's owners and modes, an ordinary user reads nothing in it, the inference group reads models elyd writes, it snapshots, a reboot resets / while /ely, /home and the kept state stay, and a failed reset, with the old / in place or after deleting it, keeps /sysroot unmounted.
{
  pkgs,
  lib,
  self,
}:
if pkgs.stdenv.hostPlatform.isLinux then
  self.inputs.disko.lib.testLib.makeDiskoTest {
    inherit pkgs;
    name = "ely-partition";
    disko-config =
      lib.recursiveUpdate (import ../../modules/nixos/ely-storage/disko.nix { device = "/dev/vda"; })
        {
          disko.devices.disk.main.content.partitions.luks.content.settings.keyFile = "/tmp/secret.key";
        };
    extraSystemConfig = {
      imports = [
        self.inputs.impermanence.nixosModules.impermanence
        ../../modules/nixos/ely-ai
        ../../modules/nixos/ely-mcp
        ../../modules/nixos/ely-storage
      ];
      # ely-storage reads ely.ai.enable; elyd stays off, so ely.storage alone brings /ely's owners and modes.
      _module.args.elyPackages = self.packages.${pkgs.stdenv.hostPlatform.system};
      ely.storage = {
        enable = true;
        device = "/dev/vda";
      };
      users.users = {
        ely.isNormalUser = true;
        # Stands in for T48's inference service user.
        inference = {
          isSystemUser = true;
          group = "ely-inference";
        };
      };
      testing.initrdBackdoor = true;
      # The instrumentation's boot.panic_on_fail would crash the VM in the emergency mode a failed reset leads to, which the test inspects.
      boot.initrd.systemd.services.panic-on-fail.enable = false;
      # findmnt for the stage 1 checks.
      boot.initrd.systemd.initrdBin = [ pkgs.util-linux ];
    };
    bootCommands = "machine.switch_root()";
    extraTestScript = ''
      def mode(path):
          return machine.succeed(f"stat -c '%U %G %a' {path}").strip()

      with subtest("The LUKS2 volume unlocks at boot"):
          machine.succeed("cryptsetup isLuks --type luks2 /dev/vda2")
          machine.succeed("cryptsetup status ely | grep -q 'type: *LUKS2'")

      with subtest("/ely is its own Btrfs subvolume, apart from / and /home"):
          for mountpoint, subvol in [("/", "/root"), ("/home", "/home"), ("/ely", "/ely")]:
              source, options = machine.succeed(f"findmnt -no SOURCE,FSTYPE,OPTIONS --mountpoint {mountpoint}").split(maxsplit=1)
              assert source == f"/dev/mapper/ely[{subvol}]", (mountpoint, source)
              assert options.startswith("btrfs ") and f"subvol={subvol}," in options.strip() + ",", options
          machine.succeed("btrfs subvolume show /ely")

      with subtest("/ely has the owners and modes of docs/ely-data.md section 1"):
          assert mode("/ely") == "elyd ely-inference 750", mode("/ely")
          assert mode("/ely/models") == "elyd ely-inference 2750", mode("/ely/models")
          for name in ["journal", "memory", "intents", "skills", "evolution"]:
              assert mode(f"/ely/{name}") == "elyd elyd 700", (name, mode(f"/ely/{name}"))
          assert machine.succeed("ls -A /ely").split() == ["evolution", "intents", "journal", "memory", "models", "skills"]

      with subtest("An ordinary user reads nothing in /ely"):
          machine.succeed("install -o elyd -g elyd -m 0600 /dev/null /ely/journal/kept")
          machine.succeed("echo kept > /ely/journal/kept")
          machine.fail("su ely -c 'ls /ely'")
          machine.fail("su ely -c 'cat /ely/journal/kept'")
          machine.fail("su ely -c 'ls /ely/models'")

      with subtest("A model elyd writes is read by the inference group only"):
          machine.succeed("echo weights > /tmp/weights", "runuser -u elyd -- install -m 0640 /tmp/weights /ely/models/probe")
          assert mode("/ely/models/probe") == "elyd ely-inference 640", mode("/ely/models/probe")
          assert machine.succeed("runuser -u inference -- cat /ely/models/probe").strip() == "weights"
          machine.fail("runuser -u inference -- ls /ely/journal")
          machine.fail("runuser -u ely -- cat /ely/models/probe")

      with subtest("/ely snapshots on its own"):
          machine.succeed("btrfs subvolume snapshot -r /ely /.snapshots/ely-test")
          assert machine.succeed("cat /.snapshots/ely-test/journal/kept").strip() == "kept"

      with subtest("A reboot resets / while /ely, /home and the kept state stay"):
          machine.succeed(
              "touch /dropped",
              "mkdir -p /etc/nixos /var/lib/ely-configd /home/ely",
              "echo kept > /etc/nixos/kept",
              "echo kept > /var/lib/ely-configd/kept",
              "echo kept > /home/ely/kept",
              "sync",
          )
          machine_id = machine.succeed("cat /etc/machine-id")
          machine.shutdown()
          machine.start()
          machine.switch_root()
          machine.wait_for_unit("multi-user.target")
          machine.succeed("journalctl -b -o cat | grep -q 'ely-root-reset: / is root-blank again'")
          machine.fail("test -e /dropped")
          for path in ["/ely/journal/kept", "/etc/nixos/kept", "/var/lib/ely-configd/kept", "/home/ely/kept", "/.snapshots/ely-test/journal/kept"]:
              assert machine.succeed(f"cat {path}").strip() == "kept", path
          assert machine.succeed("cat /etc/machine-id") == machine_id
          assert mode("/ely/journal/kept") == "elyd elyd 600", mode("/ely/journal/kept")

      def state(unit):
          return machine.succeed(f"systemctl show -P ActiveState {unit}").strip()

      def top(*commands):
          machine.succeed("mkdir -p /top", "mount -t btrfs -o subvol=/ /dev/mapper/ely /top", *commands, "umount /top")

      with subtest("A reset that fails while the old / is still there keeps /sysroot unmounted"):
          machine.shutdown()
          machine.start()
          machine.wait_for_unit("initrd.target")
          machine.succeed("findmnt /sysroot", "systemctl stop sysroot.mount")
          machine.fail("findmnt /sysroot")
          top("touch /top/root/old-root")
          machine.succeed(
              "mkdir -p /run/systemd/system/ely-root-reset.service.d",
              "printf '[Service]\\nExecStartPre=/bin/false\\n' > /run/systemd/system/ely-root-reset.service.d/fail.conf",
              "systemctl daemon-reload",
              "systemctl stop ely-root-reset.service",
          )
          # With wantedBy in place of requiredBy this start mounts the old / and the asserts below fail.
          machine.fail("systemctl start sysroot.mount")
          assert state("ely-root-reset.service") == "failed", state("ely-root-reset.service")
          assert state("sysroot.mount") == "inactive", state("sysroot.mount")
          machine.fail("findmnt /sysroot")
          top("test -e /top/root/old-root")
          machine.succeed(
              "rm -r /run/systemd/system/ely-root-reset.service.d",
              "systemctl daemon-reload",
              "systemctl reset-failed ely-root-reset.service",
          )

      with subtest("A /root that is no subvolume fails the reset instead of being kept"):
          assert state("ely-root-reset.service") == "inactive", state("ely-root-reset.service")
          top("btrfs subvolume delete --recursive /top/root", "mkdir /top/root", "touch /top/root/plain")
          machine.fail("systemctl start sysroot.mount")
          assert state("ely-root-reset.service") == "failed", state("ely-root-reset.service")
          assert state("sysroot.mount") == "inactive", state("sysroot.mount")
          top("test -e /top/root/plain", "test ! -e /top/root/root-blank", "rm -r /top/root")
          # initrd-find-nixos-closure already ran in this boot and its ln fails on the link it left.
          machine.succeed("systemctl reset-failed ely-root-reset.service", "rm /nixos-closure", "systemctl start initrd.target")
          machine.switch_root()
          machine.wait_for_unit("multi-user.target")
          machine.succeed("journalctl -b -o cat | grep -q 'ely-root-reset: / is root-blank again'")
          machine.fail("test -e /old-root")
          machine.fail("test -e /plain")

      with subtest("A reset that fails after deleting / leaves a boot whose next reset rebuilds /"):
          top("mv /top/root-blank /top/root-away")
          machine.succeed("touch /dropped", "sync")
          machine.shutdown()
          machine.start()
          machine.wait_until_succeeds("systemctl is-failed ely-root-reset.service")
          machine.fail("findmnt /sysroot")
          top("test ! -e /top/root", "mv /top/root-away /top/root-blank")
          machine.succeed("systemctl restart ely-root-reset.service", "systemctl start initrd.target")
          machine.switch_root()
          machine.wait_for_unit("multi-user.target")
          machine.fail("test -e /dropped")
          assert machine.succeed("cat /ely/journal/kept").strip() == "kept"
    '';
  }
else
  null
