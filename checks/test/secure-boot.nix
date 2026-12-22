# Secure Boot (PRD 1, 4.2, T67, T77a, TASKS.md D71, D85): with ely.boot.secureBoot, on lanzaboote's test image (its UEFI firmware without enrolled keys), the first boot makes the keys and hands them to systemd-boot and reboots; systemd-boot enrolls them, so the second boot runs under Secure Boot from a signed unified kernel image, with the loaders and the stub signed and the keys kept; the generation boots counted (T68, D72) and is marked good; the menu lists the AI generation to go back to, and booting its entry goes back under Secure Boot.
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
      {
        self,
        pkgs,
        lib,
        config,
        ...
      }:
      {
        imports = [
          self.nixosModules.default
          "${common}/lanzaboote.nix"
        ];
        lanzabooteTest = {
          keyFixture = false;
          persistentRoot = true;
        };
        # elyd copies the models into /ely, on the root partition.
        image.repart.partitions.root.repartConfig.SizeMinBytes = lib.mkForce "1G";
        ely = {
          boot.secureBoot.enable = true;
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} /run/ely-inference/hold";
        environment.systemPackages = [
          pkgs.sbctl
          pkgs.sqlite
        ];
        users.users.alice.isNormalUser = true;
        system.switch.enable = true;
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

        with subtest("The menu lists the AI generation to go back to as an entry of the signed image"):
            def evolution(sql):
                return machine.succeed(f'runuser -u elyd -- sqlite3 /ely/evolution/evolution.sqlite "{sql}"').split()

            machine.wait_for_unit("elyd.service")
            machine.succeed("systemctl stop elyd.service")
            evolution("UPDATE generations SET state = 'past' WHERE id = 1; INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (2, 1, 6, 'later', 1.0, 'current')")
            machine.succeed("systemctl start elyd.service")
            machine.wait_until_succeeds("test -e /boot/loader/entries/ely-ai-generation-1.conf")
            entry = machine.succeed("cat /boot/loader/entries/ely-ai-generation-1.conf")
            assert re.fullmatch(rf"title ElyOS - AI Generation 1 \(\d{{4}}-\d\d-\d\d\)\nsort-key lanza-ely-ai\nuki /EFI/Linux/{re.escape(uki[0])}\n", entry), (entry, uki)

        with subtest("Installing the boot loader writes the entry"):
            machine.succeed("rm /boot/loader/entries/ely-ai-generation-1.conf")
            machine.succeed("/run/current-system/bin/switch-to-configuration boot")
            assert machine.succeed("cat /boot/loader/entries/ely-ai-generation-1.conf") == entry

        with subtest("Booting the entry runs the signed image under Secure Boot and takes /ely back to the generation"):
            machine.succeed("bootctl set-oneshot ely-ai-generation-1.conf")
            machine.shutdown()
            machine.start()
            machine.wait_for_unit("elyd.service")
            status = machine.succeed("bootctl status")
            assert "Secure Boot: enabled (user)" in status, status
            states = evolution("SELECT id, state FROM generations ORDER BY id")
            assert states == ["1|current", "2|rolled_back"], states
      '';
  }
else
  null
