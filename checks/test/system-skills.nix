# System Skills (PRD 2.4, T57): on a store without fs-verity, here the test VM's 9p share, ely.skills cannot seal the enabled Skills and elyd loads none; with their store paths bound read-only from Btrfs, as ely.storage keeps /nix and NixOS binds /nix/store, every file is sealed with the digest recorded at build time while the store stays read-only outside the sealing unit, and elyd lists both as system Skills, follows each switched generation's manifest, an empty one when none is enabled, without restarting while the switch seals new files, and a file replaced in the store, unsealed or sealed with another digest, keeps its Skill from loading.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "system-skills";
    node.specialArgs = { inherit self; };
    nodes.machine =
      {
        self,
        lib,
        config,
        ...
      }:
      {
        imports = [ self.nixosModules.default ];
        ely = {
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
            apps."org.example.Skills".scopes = [ "skills.run" ];
          };
          skills.enable = [
            "git-workflow"
            "office-report"
          ];
        };
        specialisation = {
          oneSkill.configuration.ely.skills.enable = lib.mkForce [ "office-report" ];
          noSkill.configuration.ely.skills.enable = lib.mkForce [ ];
        };
        virtualisation.memorySize = 2048;
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        environment.systemPackages = [
          pkgs.btrfs-progs
          pkgs.fsverity-utils
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript = ''
      import json
      import shlex

      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("user@1000.service")
      BASE = machine.succeed("readlink -f /run/current-system").strip()
      skills = json.loads(machine.succeed("cat /etc/ely/skills.json"))
      backing = {name: "/var/store/" + declared["path"].removeprefix("/nix/store/") for name, declared in skills.items()}
      skill = skills["git-workflow"]["path"] + "/SKILL.md"
      copy = backing["git-workflow"] + "/SKILL.md"
      recorded = skills["git-workflow"]["files"]["SKILL.md"]
      BOTH = [["git-workflow", "system", "active", True, True], ["office-report", "system", "active", True, True]]
      ONE = [["office-report", "system", "active", True, True]]
      units = iter(f"{n:08d}" for n in range(1, 100))

      def listed():
          command = f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.Skills-{next(units)} busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Skills List"
          return json.loads(machine.succeed(command))["data"][0]

      def refused(reason):
          machine.wait_until_succeeds(f"journalctl --no-pager -o cat -u elyd.service --grep {shlex.quote(reason)}")

      def measured(file):
          return machine.succeed(f"fsverity measure {file}").split()[0].removeprefix("sha256:")

      def elyd():
          return machine.succeed("systemctl show -P InvocationID elyd.service").strip()

      def read_only():
          for declared in skills.values():
              options = machine.succeed(f"findmnt --first-only -n -o OPTIONS --target {declared['path']}").strip().split(",")
              assert "ro" in options, (declared["path"], options)

      def replace(changed):
          machine.succeed(f"cp {copy} /tmp/SKILL.md")
          if changed:
              machine.succeed("echo changed >> /tmp/SKILL.md")
          machine.succeed(f"rm {copy}", f"cp /tmp/SKILL.md {copy}")

      with subtest("On a store without fs-verity the Skills cannot be sealed, and elyd loads none of them"):
          machine.wait_until_succeeds("systemctl is-failed ely-skills-verity.service")
          machine.succeed("journalctl --no-pager -o cat -u ely-skills-verity.service --grep 'FS_IOC_ENABLE_VERITY failed'")
          assert listed() == [], listed()
          for name in skills:
              refused(f"the system Skill {name} does not load: SKILL.md: measuring its fs-verity digest: ENOTTY")

      with subtest("With the Skills' store paths bound read-only from Btrfs, every file is sealed with the digest recorded at build time, and elyd lists both as system Skills"):
          machine.succeed("truncate -s 256M /var/store.img", "mkfs.btrfs -q /var/store.img", "mkdir /var/store", "mount -o loop /var/store.img /var/store")
          for name, declared in skills.items():
              machine.succeed(f"cp -a {declared['path']} /var/store/", f"mount --bind {backing[name]} {declared['path']}", f"mount -o remount,bind,ro {declared['path']}")
              machine.fail(f"touch {declared['path']}/written")
          started = elyd()
          machine.succeed("systemctl restart ely-skills-verity.service")
          for name, declared in skills.items():
              for file, digest in declared["files"].items():
                  assert measured(f"{declared['path']}/{file}") == digest, (name, file)
          read_only()
          assert listed() == BOTH, listed()
          machine.fail(f"echo changed >> {copy}")

      with subtest("A switch to a generation without git-workflow lists only office-report, and the switch back seals its unsealed file and lists both, with elyd never restarted"):
          machine.succeed(f"{BASE}/specialisation/oneSkill/bin/switch-to-configuration test")
          assert listed() == ONE, listed()
          replace(changed=False)
          machine.fail(f"fsverity measure {skill}")
          machine.succeed(f"{BASE}/bin/switch-to-configuration test")
          assert measured(skill) == recorded
          read_only()
          assert listed() == BOTH, listed()
          assert elyd() == started

      with subtest("A switch to a generation without system Skills leaves an empty manifest, no sealing unit and an empty list, and the switch back starts the unit, which seals the unsealed file"):
          machine.succeed(f"{BASE}/specialisation/noSkill/bin/switch-to-configuration test")
          assert json.loads(machine.succeed("cat /etc/ely/skills.json")) == {}
          machine.fail("test -e /etc/systemd/system/ely-skills-verity.service")
          assert listed() == [], listed()
          replace(changed=False)
          machine.fail(f"fsverity measure {skill}")
          machine.succeed(f"{BASE}/bin/switch-to-configuration test")
          assert measured(skill) == recorded
          read_only()
          assert listed() == BOTH, listed()
          assert elyd() == started

      with subtest("A Skill file replaced in the store is not sealed, and elyd does not load its Skill"):
          replace(changed=True)
          assert listed() == ONE, listed()
          refused("the system Skill git-workflow does not load: SKILL.md: it is not sealed with fs-verity")

      with subtest("Sealing the replaced file gives another digest than the recorded one, and elyd still does not load its Skill"):
          machine.succeed("systemctl restart ely-skills-verity.service")
          read_only()
          assert listed() == ONE, listed()
          refused(f"the system Skill git-workflow does not load: SKILL.md measures fs-verity digest {measured(skill)}, not the recorded {recorded}")
    '';
  }
else
  null
