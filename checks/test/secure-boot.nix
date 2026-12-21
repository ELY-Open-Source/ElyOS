# Secure Boot (PRD 1, 4.2, T67, TASKS.md D71): with ely.boot.secureBoot, on lanzaboote's test image (its UEFI firmware without enrolled keys), the first boot makes the keys and hands them to systemd-boot and reboots; systemd-boot enrolls them, so the second boot runs under Secure Boot from a signed unified kernel image, with the loaders and the stub signed and the keys kept; the generation boots counted (T68, D72) and is marked good.
{ pkgs, self, ... }:
let
  common = "${self.inputs.lanzaboote}/nix/tests/lanzaboote/common";
  inherit (pkgs.stdenv.hostPlatform) efiArch;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "secure-boot";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, pkgs, ... }:
      {
        imports = [
          self.nixosModules.default
          "${common}/lanzaboote.nix"
        ];
        lanzabooteTest = {
          keyFixture = false;
          persistentRoot = true;
        };
        ely.boot.secureBoot.enable = true;
        environment.systemPackages = [ pkgs.sbctl ];
      };
    testScript =
      { nodes, ... }:
      (import "${common}/image-helper.nix" { inherit (nodes) machine; })
      + ''
        import re

        with subtest("The first boot makes the keys, hands them to systemd-boot and reboots"):
            machine.connect()
            machine.connected = False
            machine.connect()

        with subtest("The generation boots counted and is marked good"):
            # The first boot may mark it good before its reboot; systemd-bless-boot runs only on a counted boot.
            machine.wait_until_succeeds("journalctl -u systemd-bless-boot.service -o cat | grep -q '^Finished'")
            uki = machine.succeed("ls /boot/EFI/Linux/").split()
            assert len(uki) == 1 and "+" not in uki[0], uki

        with subtest("The second boot runs under Secure Boot from a signed unified kernel image"):
            status = machine.succeed("bootctl status")
            assert "Secure Boot: enabled (user)" in status, status
            inspected = machine.succeed("bootctl kernel-inspect /boot/EFI/Linux/nixos-generation-1-*.efi")
            assert "Kernel Type: uki" in inspected, inspected
            assert re.search(r"OS: ElyOS .*\(Generation 1, ", inspected), inspected
            # The stub checks the kernel and initrd under EFI/nixos by the hashes signed into it, so only the loaders and the stub are signed.
            signed = [line.split()[1] for line in machine.succeed("sbctl verify").splitlines() if line.startswith("✓")]
            assert sorted(signed) == sorted(machine.succeed("ls /boot/EFI/BOOT/BOOT${pkgs.lib.toUpper efiArch}.EFI /boot/EFI/systemd/systemd-boot${efiArch}.efi /boot/EFI/Linux/*.efi").split()), signed
            assert len(machine.succeed("journalctl --list-boots --quiet").strip().splitlines()) == 2

        with subtest("The keys stay and are not made or handed over again"):
            machine.succeed("test -s /var/lib/sbctl/keys/db/db.key")
            for unit in ("generate-sb-keys.service", "prepare-sb-auto-enroll.service"):
                assert "start condition unmet" in machine.fail(f"systemctl status {unit}"), unit
      '';
  }
else
  null
