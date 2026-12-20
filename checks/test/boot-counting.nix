# Rollback after failed boots (PRD 4.6, T68, TASKS.md D72): with systemd-boot, a new generation that does not reach multi-user.target boots its 3 tries, is marked bad, and the previous generation boots and is marked good.
{ pkgs, self, ... }:
let
  base =
    { self, ... }:
    {
      imports = [ self.nixosModules.default ];
      boot.loader.systemd-boot.enable = true;
      virtualisation = {
        useBootLoader = true;
        useEFIBoot = true;
      };
      nix.enable = true;
      system.switch.enable = true;
      environment.etc."machine-id".text = "1234567890abcdef1234567890abcdef\n";
    };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "boot-counting";
    node.specialArgs = { inherit self; };
    nodes = {
      machine =
        { nodes, ... }:
        {
          imports = [ base ];
          system.extraDependencies = [ nodes.bad.system.build.toplevel ];
        };
      bad = {
        imports = [ base ];
        systemd.services.failing = {
          script = "exit 1";
          requiredBy = [ "boot-complete.target" ];
          before = [ "boot-complete.target" ];
          serviceConfig.Type = "oneshot";
        };
      };
    };
    testScript =
      { nodes, ... }:
      ''
        good = "${nodes.machine.system.build.toplevel}"
        bad = "${nodes.bad.system.build.toplevel}"

        def booted(system):
            machine.wait_for_unit("multi-user.target")
            assert machine.succeed("readlink -f /run/current-system").strip() == system

        def entry(generation):
            return machine.succeed(f"grep -l 'version Generation {generation} NixOS' /boot/loader/entries/nixos-*.conf").strip()

        machine.start(allow_reboot=True)

        with subtest("The first generation boots counted and is marked good"):
            booted(good)
            machine.succeed("test -e /sys/firmware/efi/efivars/LoaderBootCountPath-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f")
            machine.wait_for_unit("systemd-bless-boot.service")
            assert "+" not in entry(1), entry(1)

        with subtest("A new generation gets 3 tries"):
            machine.succeed(f"nix-env -p /nix/var/nix/profiles/system --set {bad}")
            machine.succeed(f"{bad}/bin/switch-to-configuration boot")
            assert entry(2).endswith("+3.conf"), entry(2)

        with subtest("The new generation fails to complete each of its 3 boots"):
            for done in range(1, 4):
                machine.reboot()
                booted(bad)
                assert entry(2).endswith(f"+{3 - done}-{done}.conf"), entry(2)

        with subtest("After its tries the previous generation boots again"):
            machine.reboot()
            booted(good)
            assert entry(2).endswith("+0-3.conf"), entry(2)
            assert "+" not in entry(1), entry(1)
      '';
  }
else
  null
