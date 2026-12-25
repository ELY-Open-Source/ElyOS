# Background upgrade through the configuration channel (PRD 4.6, T69, TASKS.md D73): ely-upgrade calls Upgrade, which updates the host flake's ElyOS input in a proposal's worktree, builds it, switches to it and moves main; a generation that fails to activate leaves the system and main where they were; after a boot falls back, main follows the running system; elyd follows each proposal's results into config_proposals and audits them (T69a). The ElyOS input is a local stand-in whose systems are this machine's specialisations (no build inside the VM).
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "upgrade";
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
          config.enable = true;
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} /run/ely-inference/hold";
        nix = {
          enable = true;
          settings = {
            # The stand-in's system is a symlink made by /bin/sh, which a sandbox would not have.
            sandbox = false;
            substituters = lib.mkForce [ ];
            flake-registry = "";
          };
        };
        system.switch.enable = true;
        environment.systemPackages = [
          pkgs.git
          pkgs.dbus
          pkgs.sqlite
        ];
        users.users.alice.isNormalUser = true;
        specialisation = {
          upgraded.configuration.environment.etc."ely-release".text = "2";
          broken.configuration.systemd.services.broken = {
            wantedBy = [ "multi-user.target" ];
            script = "exit 1";
            serviceConfig.Type = "oneshot";
          };
        };
      };
    testScript =
      { nodes, ... }:
      let
        inherit (nodes.machine.specialisation) upgraded broken;
      in
      ''
        import json
        import shlex

        original = "${nodes.machine.system.build.toplevel}"
        upgraded = "${upgraded.configuration.system.build.toplevel}"
        broken = "${broken.configuration.system.build.toplevel}"
        GIT = "git -c user.name=test -c user.email=test@localhost"
        CALL = "busctl call org.elyos.Config /org/elyos/Config org.elyos.Config Upgrade"
        # exit 0 keeps sh from exec'ing ln, which Nix without a sandbox sometimes kills as it exits (TASKS.md D73 (6)).
        HOST = '{ inputs.elyos.url = "git+file:///srv/elyos"; outputs = { elyos, ... }: { nixosConfigurations.machine.config.system.build.toplevel = derivation { name = "system"; system = "${pkgs.stdenv.hostPlatform.system}"; builder = "/bin/sh"; args = [ "-c" "/run/current-system/sw/bin/ln -s ''${elyos.system} $out; exit 0" ]; }; }; }'

        def release(system):
            machine.succeed(f"cd /srv/elyos && printf '{{ outputs = _: {{ system = \"{system}\"; }}; }}' > flake.nix && git add flake.nix && {GIT} commit -m {system}")

        def main():
            return machine.succeed("git -C /etc/nixos rev-parse main").strip()

        def noted():
            return machine.succeed("git -C /etc/nixos notes --ref ely-system show main").strip()

        def running():
            return machine.succeed("readlink -f /run/current-system").strip()

        def signals():
            found = []
            for line in machine.succeed("journalctl -u config-signals -o cat").splitlines():
                if line.startswith("signal ") and "interface=org.elyos.Config;" in line:
                    found.append([line.split("member=")[1]])
                elif line.startswith("signal "):
                    found.append(None)
                elif found and found[-1] is not None and line.startswith("   "):
                    found[-1].append(line.strip())
            return [s for s in found if s is not None]

        # Read as elyd, so no file of /ely comes to belong to root.
        def rows(path, sql):
            return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

        def proposal(id):
            return rows("/ely/evolution/evolution.sqlite", f"SELECT app, reason, patch, status FROM config_proposals WHERE id = {id}")

        def audited(id):
            return [(row["app"], row["action"], row["decision"], row["detail"]) for shard in machine.succeed("ls /ely/journal/*.sqlite").split() for row in rows(shard, f"SELECT app, action, decision, detail FROM audit WHERE action LIKE 'config.%' AND target = '{id}' ORDER BY id")]

        def no_proposal_left():
            assert machine.succeed("git -C /etc/nixos worktree list").count("\n") == 1
            assert machine.succeed("git -C /etc/nixos branch --list 'proposal/*'").strip() == ""

        # Without the installer's /etc/nixos ely-configd fails to start.
        machine.wait_until_succeeds("systemctl is-failed ely-configd.service")
        machine.wait_for_unit("elyd.service")
        machine.succeed("systemd-run --unit=config-signals dbus-monitor --system \"type='signal',sender='org.elyos.Config'\"")

        with subtest("The installer's host flake: main locks the stand-in at this system and is noted with it"):
            machine.succeed("mkdir /srv/elyos && git -C /srv/elyos init -b main")
            release(original)
            machine.succeed(f"mkdir -p /etc/nixos && cd /etc/nixos && git init -b main && printf '%s' {shlex.quote(HOST)} > flake.nix && git add flake.nix && nix flake lock && git add flake.lock && {GIT} commit -m install")
            machine.succeed(f"{GIT} -C /etc/nixos notes --ref ely-system add -m {original} main")
            installed = main()
            machine.succeed("systemctl restart ely-configd.service")

        with subtest("With the input unchanged Upgrade proposes nothing"):
            assert machine.succeed(CALL).strip() == "t 0"
            assert main() == installed
            no_proposal_left()

        with subtest("Upgrade refuses a caller other than root"):
            refused = machine.fail(f"runuser -u alice -- {CALL} 2>&1")
            assert "is not root" in refused, refused

        with subtest("The timer's upgrade builds the new input, switches to it and moves main"):
            release(upgraded)
            machine.succeed("systemctl start ely-upgrade.service")
            machine.wait_until_succeeds("journalctl -u config-signals -o cat | grep -q member=Applied")
            assert running() == upgraded
            assert machine.succeed("readlink -f /nix/var/nix/profiles/system").strip() == upgraded
            assert machine.succeed("cat /etc/ely-release") == "2"
            assert machine.succeed("git -C /etc/nixos log -1 --format=%B main").strip() == 'proposal 2\n\n\n\n{"app":"ely-upgrade","patch":[]}'
            assert machine.succeed("git -C /etc/nixos rev-parse main~1").strip() == installed
            assert noted() == upgraded
            members = signals()
            assert [s[0] for s in members] == ["Proposed", "Built", "Applied"], members
            assert members[0][1:] == ["uint64 2", 'string "ely-upgrade"', 'string ""', 'string "[]"'], members
            assert members[1][1:3] == ["uint64 2", 'string "[]"'] and members[2][1:] == ["uint64 2"], members
            no_proposal_left()
            upgraded_main = main()
            machine.wait_until_succeeds("runuser -u elyd -- sqlite3 -cmd '.timeout 5000' /ely/evolution/evolution.sqlite \"SELECT status FROM config_proposals WHERE id = 2\" | grep -qx applied")
            assert proposal(2) == [{"app": "ely-upgrade", "reason": "", "patch": "[]", "status": "applied"}], proposal(2)
            assert audited(2) == [("elyd", "config.proposed", "allowed", "[]"), ("elyd", "config.built", "allowed", upgraded), ("elyd", "config.applied", "allowed", "")], audited(2)

        with subtest("A generation that fails to activate leaves the system, its profile and main as they were"):
            release(broken)
            assert machine.succeed(CALL).strip() == "t 3"
            machine.wait_until_succeeds("journalctl -u config-signals -o cat | grep -q member=Failed")
            failed = signals()[-1]
            assert failed[:2] == ["Failed", "uint64 3"], failed
            assert failed[2].startswith(f'string "test {broken}: '), failed
            # The signal's log spans lines; ely-configd's error log has all of it.
            logged = machine.succeed("journalctl -u ely-configd -o cat")
            assert f"running {upgraded}, built {broken}" in logged, logged
            assert running() == upgraded
            assert machine.succeed("readlink -f /nix/var/nix/profiles/system").strip() == upgraded
            assert main() == upgraded_main and noted() == upgraded
            no_proposal_left()
            machine.wait_until_succeeds("runuser -u elyd -- sqlite3 -cmd '.timeout 5000' /ely/evolution/evolution.sqlite \"SELECT status FROM config_proposals WHERE id = 3\" | grep -qx failed")
            assert [action for _, action, _, _ in audited(3)] == ["config.proposed", "config.built", "config.failed"], audited(3)

        with subtest("After a boot falls back to the installed system, main follows it and the upgrade is rolled back"):
            machine.succeed(f"{original}/bin/switch-to-configuration test")
            machine.succeed("systemctl restart ely-configd.service")
            machine.wait_until_succeeds("journalctl -u config-signals -o cat | grep -q member=RolledBack")
            rolled_back = signals()[-1]
            assert rolled_back[:2] == ["RolledBack", "uint64 2"], rolled_back
            assert main() == installed and noted() == original
            assert machine.succeed("git -C /etc/nixos status --porcelain").strip() == ""
            machine.wait_until_succeeds("runuser -u elyd -- sqlite3 -cmd '.timeout 5000' /ely/evolution/evolution.sqlite \"SELECT status FROM config_proposals WHERE id = 2\" | grep -qx failed")
            # elyd has asked the channel once more by now: it had the signal by the answer and recorded nothing twice.
            machine.wait_until_succeeds("test $(journalctl -u elyd -o cat | grep -c 'caught up with org.elyos.Config: ') -ge 2")
            assert [action for _, action, _, _ in audited(2)] == ["config.proposed", "config.built", "config.applied", "config.rolled_back"], audited(2)
            assert f"running {original}" in audited(2)[-1][3], audited(2)
      '';
  }
else
  null
