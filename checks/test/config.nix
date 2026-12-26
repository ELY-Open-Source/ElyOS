# The system configuration channel's proposals (PRD 4.6, T84a, TASKS.md D94, docs/elyd.md section 6): the owner proposes a change to ely-settings.json, builds it, confirms it with an administrator's password and the system switches to it; patches the options cannot take, other users, a closure that is not the proposal's and a base main has left are refused with the system and main as they were; other users get no signals; one change is under way at a time; what the channel did while elyd was stopped is recorded once it runs (T85a, D97). The host flake's systems are this machine's specialisations (no build inside the VM).
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "config";
    node.specialArgs = { inherit self; };
    # Only the background upgrade, without the AI layer; elyd's user is there, as ely.storage makes it.
    nodes.upgrades =
      { self, lib, ... }:
      {
        imports = [ self.nixosModules.default ];
        ely.config.enable = true;
        nix.enable = lib.mkForce true;
        environment.systemPackages = [ pkgs.git ];
        system.switch.enable = true;
        users = {
          groups.elyd = { };
          users = {
            alice.isNormalUser = true;
            elyd = {
              isSystemUser = true;
              group = "elyd";
            };
          };
        };
        specialisation.owned.configuration.ely.ai.owner = "alice";
      };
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
          packages = [ "python3Packages.pygments" ];
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
            apps = {
              "org.example.Chat".scopes = [ "chat" ];
              "org.example.Settings".scopes = [ "evolution.manage" ];
            };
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
          pkgs.glib
          pkgs.sqlite
        ];
        users.users = {
          alice = {
            isNormalUser = true;
            linger = true;
            extraGroups = [ "wheel" ];
            password = "alice's";
          };
          bob.isNormalUser = true;
        };
        specialisation.changed.configuration.environment.etc."ely-release".text = "changed";
      };
    testScript =
      { nodes, ... }:
      let
        inherit (nodes.machine.specialisation) changed;
      in
      ''
        import json
        import shlex
        from contextlib import contextmanager

        original = "${nodes.machine.system.build.toplevel}"
        changed = "${changed.configuration.system.build.toplevel}"
        GIT = "git -c user.name=test -c user.email=test@localhost"
        SETTINGS = {"ely": {"desktop": {"lock": {"idleSeconds": 300}}}}
        # Its system by the settings' idleSeconds; exit 0 keeps sh from exec'ing ln, which Nix without a sandbox sometimes kills as it exits (TASKS.md D73 (6)).
        HOST = '{ outputs = _: let seconds = (builtins.fromJSON (builtins.readFile ./ely-settings.json)).ely.desktop.lock.idleSeconds; in { nixosConfigurations.machine.config.system.build.toplevel = derivation { name = "system"; system = "${pkgs.stdenv.hostPlatform.system}"; builder = "/bin/sh"; args = [ "-c" "''${if seconds == 700 then "read go < /srv/hold; " else ""}/run/current-system/sw/bin/ln -s ''${if seconds == 13 then throw "thirteen is refused" else if seconds == 300 then "' + original + '" else "' + changed + '"} $out; exit 0" ]; }; }; }'
        CALL = "busctl call org.elyos.Config /org/elyos/Config org.elyos.Config"

        def seconds(value):
            return json.dumps([{"op": "replace", "path": "/ely/desktop/lock/idleSeconds", "value": value}])

        def call(user, method, *args):
            return f"runuser -u {user} -- {CALL} {method} {shlex.join(str(a) for a in args)}"

        def propose(patch, reason="", user="alice"):
            return int(machine.succeed(call(user, "Propose", "ss", patch, reason)).split()[1])

        def refused(why, command):
            output = machine.fail(f"{command} 2>&1")
            assert why in output, output

        # Apply by alice, who types what `password` in /srv holds; busctl would give up after 25 s.
        def confirmed(id, closure, password):
            return f"env LC_ALL=C.UTF-8 ${pkgs.python3.interpreter} ${./lib/polkit-call.py} /srv/{password} /run/current-system/sw/bin/{CALL.replace('busctl', 'busctl --timeout=infinity', 1)} Apply ts {id} {closure}"

        def apply(id, closure, password="right"):
            return f"runuser -u alice -- {confirmed(id, closure, password)} 2>&1"

        def build(id):
            machine.succeed(call("alice", "Build", "t", id))
            wait_for_signal(f"Built (uint64 {id}, ")

        def main():
            return machine.succeed("git -C /etc/nixos rev-parse main").strip()

        def running():
            return machine.succeed("readlink -f /run/current-system").strip()

        # The signals `user` was sent, as gdbus prints them.
        def signals(user):
            return [line.split("org.elyos.Config.", 1)[1] for line in machine.succeed(f"journalctl -u listen-{user} -o cat").splitlines() if line.startswith("/org/elyos/Config: ")]

        def wait_for_signal(start):
            machine.wait_until_succeeds(f"journalctl -u listen-alice -o cat | grep -qF {shlex.quote('/org/elyos/Config: org.elyos.Config.' + start)}")

        def proposals():
            return machine.succeed("git -C /etc/nixos worktree list").count("\n") - 1, machine.succeed("git -C /etc/nixos for-each-ref --format='%(refname:short)' refs/heads/proposal").split()

        def wait_for_status(id, status):
            machine.wait_until_succeeds(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' /ely/evolution/evolution.sqlite 'SELECT status FROM config_proposals WHERE id = {id}' | grep -qx {status}")

        # Read as elyd, so no file of /ely comes to belong to root.
        def rows(path, sql):
            return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

        def status(id):
            return [row["status"] for row in rows("/ely/evolution/evolution.sqlite", f"SELECT status FROM config_proposals WHERE id = {id}")]

        def audited(id):
            return [(row["action"], row["detail"]) for shard in machine.succeed("ls /ely/journal/*.sqlite").split() for row in rows(shard, f"SELECT action, detail FROM audit WHERE action LIKE 'config.%' AND target = '{id}' ORDER BY id")]

        # How often elyd has asked the channel for what it missed.
        def catch_ups():
            return machine.succeed("journalctl -u elyd -o cat").count("caught up with org.elyos.Config: ")

        with subtest("The installer's host flake with its settings"):
            machine.wait_for_unit("elyd.service")
            machine.succeed("mkfifo -m 666 /srv/hold /srv/late && printf %s \"alice's\" > /srv/right && printf wrong > /srv/wrong")
            machine.succeed(f"mkdir -p /etc/nixos && cd /etc/nixos && git init -b main && printf '%s' {shlex.quote(HOST)} > flake.nix && printf '%s' {shlex.quote(json.dumps(SETTINGS))} > ely-settings.json && git add . && {GIT} commit -m install")
            machine.succeed(f"{GIT} -C /etc/nixos notes --ref ely-system add -m {original} main")
            installed = main()
            machine.succeed("systemctl restart ely-configd.service")
            for user in ["alice", "bob"]:
                machine.succeed(f"systemd-run --unit=listen-{user} --uid={user} /run/current-system/sw/bin/gdbus monitor --system --dest org.elyos.Config")
                machine.wait_until_succeeds(f"journalctl -u listen-{user} -o cat | grep -q 'org.elyos.Config is owned by'")

        with subtest("The schema has what a user can set, and ely.packages are installed"):
            ely = json.loads(machine.succeed("cat /etc/ely/settings-schema.json"))["properties"]["ely"]["properties"]
            assert ely["packages"]["type"] == "array" and "owner" in ely["ai"]["properties"], ely
            assert "config" not in ely, ely
            assert "socket" not in ely["ai"]["properties"] and "chat" not in ely["ai"]["properties"]["models"]["properties"], ely
            machine.succeed("runuser -u alice -- pygmentize -V")

        with subtest("Patches the settings cannot take are refused"):
            for patch, why in [
                ("{", "no JSON Patch"),
                (seconds(300), "changes nothing"),
                (seconds(0), "/ely/desktop/lock/idleSeconds"),
                ('[{"op": "add", "path": "/ely/ai", "value": {"socket": "/tmp/socket"}}]', "socket"),
                ('[{"op": "add", "path": "/ely/packages", "value": ["a b"]}]', "/ely/packages/0"),
                ('[{"op": "add", "path": "/ely/config", "value": {"enable": false}}]', "config"),
                ('[{"op": "add", "path": "/networking", "value": {}}]', "networking"),
            ]:
                refused(why, call("alice", "Propose", "ss", patch, ""))
            assert proposals() == (0, [])

        with subtest("Another user, root and a Skill run are refused"):
            for user in ["bob", "root"]:
                for method in [("Propose", "ss", seconds(600), ""), ("Build", "t", 1), ("Apply", "ts", 1, changed), ("Reject", "t", 1), ("Proposals",)]:
                    refused("may not change the configuration", call(user, *method))
            refused("Skill run", f"systemd-run --wait --pipe --uid=alice --unit=ely-skill-{'0' * 32} /run/current-system/sw/bin/{CALL} Propose ss {shlex.quote(seconds(600))} skill")
            assert proposals() == (0, [])

        with subtest("The owner's proposal is committed beside main and built"):
            assert propose(seconds(600), "lock later") == 1
            wait_for_signal("Proposed (uint64 1, 'unknown', 'lock later', ")
            assert machine.succeed("git -C /etc/nixos log -1 --format=%B proposal/1").strip() .startswith("proposal 1\n\nlock later\n\n{")
            assert json.loads(machine.succeed("git -C /etc/nixos show proposal/1:ely-settings.json"))["ely"]["desktop"]["lock"]["idleSeconds"] == 600
            refused("has not been built", call("alice", "Apply", "ts", 1, changed))
            build(1)
            built = signals("alice")[-1]
            assert '"op":"replace"' in built and '"value":600' in built and built.endswith(f"'{changed}')"), built
            assert propose(seconds(900), "later still") == 2
            build(2)

        with subtest("Without the right closure and an administrator's password nothing is applied"):
            for other in [original, changed + "/", changed.replace("/store/", "/store/./")]:
                refused("was built as", call("alice", "Apply", "ts", 1, other))
            refused("no proposal 7", call("alice", "Apply", "ts", 7, changed))
            refused("was not authorized", call("alice", "Apply", "ts", 1, changed))
            refused("was not authorized", apply(1, changed, "wrong"))
            assert running() == original and main() == installed

        with subtest("Confirmed with the password, the system switches and main moves"):
            asked = machine.succeed(apply(1, changed))
            assert "应用配置改动 #1。" in asked and f"版本路径：{changed}" in asked, asked
            wait_for_signal("Applied (uint64 1,)")
            assert running() == changed and machine.succeed("cat /etc/ely-release") == "changed"
            assert machine.succeed("readlink -f /nix/var/nix/profiles/system").strip() == changed
            assert machine.succeed("git -C /etc/nixos rev-parse main~1").strip() == installed
            assert machine.succeed("git -C /etc/nixos notes --ref ely-system show main").strip() == changed
            assert json.loads(machine.succeed("cat /etc/nixos/ely-settings.json"))["ely"]["desktop"]["lock"]["idleSeconds"] == 600
            assert proposals() == (1, ["proposal/2"])
            wait_for_status(1, "applied")
            applied = main()

        with subtest("A proposal from before main moved is refused and can be rejected"):
            refused("main has changed since proposal 2", call("alice", "Apply", "ts", 2, changed))
            machine.succeed(call("alice", "Reject", "t", 2))
            wait_for_signal("Rejected (uint64 2,)")
            assert proposals() == (0, [])
            wait_for_status(2, "rejected")
            refused("no proposal 2", call("alice", "Reject", "t", 2))

        with subtest("A proposal that does not build is gone, with its log"):
            assert propose(seconds(13)) == 3
            machine.succeed(call("alice", "Build", "t", 3))
            wait_for_signal("Failed (uint64 3, ")
            assert "thirteen is refused" in signals("alice")[-1], signals("alice")
            assert proposals() == (0, [])
            assert running() == changed and main() == applied
            wait_for_status(3, "failed")

        with subtest("elyd may propose too"):
            assert propose(seconds(1200), user="elyd") == 4
            wait_for_signal("Proposed (uint64 4, 'elyd', ")
            machine.succeed(call("elyd", "Reject", "t", 4))
            wait_for_signal("Rejected (uint64 4,)")

        with subtest("While one change is under way every other call is refused"):
            assert propose(seconds(700)) == 5
            machine.succeed(call("alice", "Build", "t", 5))
            for command in [call("alice", "Propose", "ss", seconds(800), ""), call("alice", "Build", "t", 5), call("alice", "Apply", "ts", 5, changed), call("alice", "Reject", "t", 5), f"{CALL} Upgrade"]:
                refused("another change is under way", command)
            machine.succeed("echo go > /srv/hold")
            wait_for_signal("Built (uint64 5, ")

        with subtest("While the password is awaited others go on, and what they change is seen after it"):
            assert propose(seconds(800)) == 6
            build(6)
            machine.succeed(f"systemd-run --unit=late --uid=alice -E PATH {confirmed(5, changed, 'late')}")
            machine.wait_until_succeeds("journalctl -u late -o cat | grep -q 'Authenticating as'")
            machine.succeed(apply(6, changed))
            wait_for_signal("Applied (uint64 6,)")
            applied = main()
            machine.succeed("printf %s \"alice's\" > /srv/late")
            machine.wait_until_succeeds("journalctl -u late -o cat | grep -q 'main has changed since proposal 5'")
            assert main() == applied

        # Refused as a proposal that has ended, whatever is left of it.
        def ended(id):
            for method in [("Build", "t", id), ("Apply", "ts", id, changed), ("Reject", "t", id)]:
                refused(f"no proposal {id}", call("alice", *method))

        # Keeps git from deleting the proposal's branch.
        def lock(id):
            return f"/etc/nixos/.git/refs/heads/proposal/{id}.lock"

        with subtest("A rejection that cannot end the proposal leaves it open"):
            machine.succeed("mkdir -p /var/lib/ely-configd/ended/5/kept")
            refused("ending the proposal", call("alice", "Reject", "t", 5))
            refused("main has changed since proposal 5", call("alice", "Apply", "ts", 5, changed))
            machine.succeed("rm -r /var/lib/ely-configd/ended/5")

        with subtest("A rejected proposal has ended though its branch is left, which the next start deletes"):
            machine.succeed(f"touch {lock(5)}")
            machine.succeed(call("alice", "Reject", "t", 5))
            wait_for_signal("Rejected (uint64 5,)")
            ended(5)
            assert proposals() == (0, ["proposal/5"])
            machine.succeed(f"rm {lock(5)} && systemctl restart ely-configd.service")
            assert proposals() == (0, [])

        with subtest("An applied proposal stays applied though its branch is left"):
            assert propose(seconds(900)) == 7
            build(7)
            machine.succeed(f"touch {lock(7)}")
            machine.succeed(apply(7, changed))
            wait_for_signal("Applied (uint64 7,)")
            wait_for_status(7, "applied")
            ended(7)
            assert proposals() == (0, ["proposal/7"])
            wait_for_status(7, "applied")
            machine.succeed(f"rm {lock(7)}")

        with subtest("A proposal that failed to build stays failed though its branch is left"):
            assert propose(seconds(13)) == 8
            machine.succeed(f"touch {lock(8)}")
            machine.succeed(call("alice", "Build", "t", 8))
            wait_for_signal("Failed (uint64 8, ")
            wait_for_status(8, "failed")
            ended(8)
            assert proposals() == (0, ["proposal/8"])
            wait_for_status(8, "failed")
            machine.succeed(f"rm {lock(8)}")

        with subtest("Over a restart an open proposal stays open, and one that is in main is cleared"):
            assert propose(seconds(600)) == 9
            build(9)
            machine.succeed("git -C /etc/nixos worktree add -b proposal/99 /var/lib/ely-configd/proposals/99 main")
            ended(99)
            wait_for_status(9, "pending")
            asked = catch_ups()
            machine.succeed("systemctl restart ely-configd.service")
            assert proposals() == (1, ["proposal/9"])
            machine.wait_until_succeeds(f"test $(journalctl -u elyd -o cat | grep -c 'caught up with org.elyos.Config: ') -gt {asked}")
            machine.succeed(apply(9, changed))
            wait_for_signal("Applied (uint64 9,)")
            assert proposals() == (0, [])
            wait_for_status(9, "applied")
            assert audited(9) == [("config.proposed", seconds(600)), ("config.built", changed), ("config.applied", "")], audited(9)

        # Stops elyd, which a switch would start again, while body runs.
        @contextmanager
        def elyd_stopped():
            machine.succeed("touch /srv/without-elyd && systemctl stop elyd.service")
            yield
            machine.fail("systemctl is-active elyd.service")
            asked = catch_ups()
            machine.succeed("rm /srv/without-elyd && systemctl start elyd.service")
            machine.wait_until_succeeds(f"test $(journalctl -u elyd -o cat | grep -c 'caught up with org.elyos.Config: ') -gt {asked}")

        with subtest("What ended while elyd was stopped is recorded once it runs, and what was opened has its row"):
            machine.succeed("mkdir -p /run/systemd/system/elyd.service.d && printf '[Unit]\nConditionPathExists=!/srv/without-elyd\n' > /run/systemd/system/elyd.service.d/without.conf && systemctl daemon-reload")
            for id in [10, 11, 12]:
                assert propose(seconds(900 + id)) == id
                wait_for_status(id, "pending")
            with elyd_stopped():
                machine.succeed(call("alice", "Reject", "t", 10))
                wait_for_signal("Rejected (uint64 10,)")
                build(11)
                machine.succeed(apply(11, changed))
                wait_for_signal("Applied (uint64 11,)")
                assert propose(seconds(2000), "two\n\nparts") == 13
                assert propose(seconds(2100)) == 14
                machine.succeed(call("alice", "Reject", "t", 14))
                wait_for_signal("Rejected (uint64 14,)")
                made = int(machine.succeed("git -C /etc/nixos log -1 --format=%at proposal/13"))
                machine.wait_until_succeeds(f"test $(date +%s) -gt {made + 2}")
            assert [status(id) for id in [9, 10, 11, 12, 13, 14]] == [["applied"], ["failed"], ["applied"], ["pending"], ["pending"], []]
            assert rows("/ely/evolution/evolution.sqlite", "SELECT app, reason, patch, created_at FROM config_proposals WHERE id = 13") == [{"app": "unknown", "reason": "two\n\nparts", "patch": json.dumps(json.loads(seconds(2000)), separators=(",", ":"), sort_keys=True), "created_at": made * 1000}]
            assert [action for action, _ in audited(10)] == ["config.proposed", "config.failed"] and audited(10)[1][1].startswith("caught up: "), audited(10)
            assert audited(11)[1:] == [("config.applied", "caught up: ")], audited(11)
            assert [action for action, _ in audited(12)] == ["config.proposed"], audited(12)
            assert [action for action, _ in audited(13)] == ["config.proposed"] and audited(13)[0][1].startswith("caught up: ["), audited(13)
            assert audited(9)[3:] == [] and audited(14) == [], (audited(9), audited(14))
            for id in [12, 13]:
                machine.succeed(call("alice", "Reject", "t", id))
                wait_for_status(id, "rejected")

        with subtest("What went back while elyd was stopped is recorded once it runs"):
            with elyd_stopped():
                machine.succeed(f"{original}/bin/switch-to-configuration test && systemctl restart ely-configd.service")
                wait_for_signal("RolledBack (uint64 11, ")
                assert main() == installed
            assert [status(id) for id in [1, 9, 10, 11, 12]] == [["failed"], ["failed"], ["failed"], ["failed"], ["rejected"]]
            assert audited(11)[2:] == [("config.rolled_back", "caught up: main no longer has it")], audited(11)

        with subtest("A proposal that cannot be committed fails, and its patch is not in the failure's text"):
            machine.succeed("mkdir -p /etc/nixos/.git/hooks && printf '#!/bin/sh\nexit 1\n' > /etc/nixos/.git/hooks/pre-commit && chmod +x /etc/nixos/.git/hooks/pre-commit")
            output = machine.fail(f"{call('alice', 'Propose', 'ss', seconds(987654), "")} 2>&1")
            assert "committing the proposal" in output and "987654" not in output, output
            machine.succeed("rm /etc/nixos/.git/hooks/pre-commit")
            assert "987654" not in machine.succeed("journalctl -u ely-configd -o cat")
            assert proposals() == (0, [])

        # A command of alice as the application org.example.<app>.
        def as_app(app, *command):
            return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-00000001 {shlex.join(command)} 2>&1"

        def draft(text, app="Chat"):
            return as_app(app, "busctl", "--system", "--json=short", "call", "org.elyos.Ely", "/org/elyos/Ely", "org.elyos.Ely.Settings", "Draft", "s", text)

        # The error's name and message, of which busctl tells only the message.
        def draft_error(text, app="Chat"):
            output = machine.fail(as_app(app, "gdbus", "call", "--system", "--dest", "org.elyos.Ely", "--object-path", "/org/elyos/Ely", "--method", "org.elyos.Ely.Settings.Draft", json.dumps(text)))
            return output.strip().removeprefix("Error: GDBus.Error:")

        def drafts():
            shards = sorted(machine.succeed("ls /ely/journal/*.sqlite").split())
            return [(row["app"], row["target"], row["decision"], row["detail"]) for shard in shards for row in rows(shard, "SELECT app, target, decision, detail FROM audit WHERE action = 'Settings.Draft' ORDER BY id")]

        with subtest("elyd turns a sentence into a patch the channel takes, by the local model, and proposes nothing itself"):
            machine.wait_for_unit("user@1000.service")
            told = len(signals("alice"))
            patches = [json.loads(machine.succeed(draft(text)))["data"][0] for text in ["ely-draft-lock please", "ely-draft-install please"]]
            assert json.loads(patches[0]) == [{"op": "add", "path": "/ely/desktop/lock/idleSeconds", "value": 600}], patches
            assert json.loads(patches[1]) == [{"op": "test", "path": "/ely", "value": SETTINGS["ely"]}, {"op": "add", "path": "/ely/packages", "value": ["blender"]}], patches
            assert proposals() == (0, []) and main() == installed and len(signals("alice")) == told
            for patch in patches:
                machine.succeed(call("alice", "Reject", "t", propose(patch)))
            assert drafts() == [("org.example.Chat", "", "allowed", patch) for patch in patches], drafts()

        with subtest("A sentence without a change the model may make is refused, and nothing it said is logged"):
            before = len(drafts())
            why = {
                "ely-draft-none please": "NotFound: the request names no setting to change and no program",
                "ely-draft-same please": "Invalid: the settings are so already",
                "  ": "Invalid: the request is empty",
                "ely-draft-other please": "Failed: the model's answer is no change it may make",
            }
            errors = [f"org.elyos.Ely.Error.{error}" for error in why.values()]
            told = [draft_error(text) for text in why]
            assert told == errors, told
            denied = draft_error("ely-draft-lock please", "Settings")
            assert denied == "org.elyos.Ely.Error.Denied: org.example.Settings does not have the scope chat", denied
            refusals = [row[2:] for row in drafts()[before:]]
            assert refusals == [("allowed", error) for error in errors] + [("denied", "")], refusals
            logged = machine.succeed("journalctl -u elyd -o cat")
            assert "ely-draft-" not in logged and "ely-secret-device" not in logged

        with subtest("A wipe does not wait for the model, and what it drafts then is dropped"):
            machine.succeed("touch /run/ely-inference/hold")
            machine.succeed(f"systemd-run --unit=drafting -E PATH sh -c {shlex.quote(draft('ely-draft-lock please'))}")
            machine.wait_until_succeeds("journalctl -u llama-cpp -o cat | grep -q 'holding a settings request'")
            machine.succeed(as_app("Settings", "busctl", "--system", "call", "org.elyos.Ely", "/org/elyos/Ely", "org.elyos.Ely.Evolution", "Wipe"))
            machine.succeed("rm /run/ely-inference/hold")
            machine.wait_until_succeeds("journalctl -u drafting -o cat | grep -q cancelled")
            assert [(row[2], "cancelled" in row[3]) for row in drafts()] == [("allowed", True)], drafts()

        with subtest("Without the AI layer elyd's user may propose nothing, and without an owner no one may"):
            upgrades.succeed(f"mkdir -p /etc/nixos && cd /etc/nixos && git init -b main && {GIT} commit --allow-empty -m install && systemctl restart ely-configd.service")
            for user in ["alice", "elyd"]:
                assert "may not change the configuration" in upgrades.fail(f"{call(user, 'Propose', 'ss', '[]', "")} 2>&1")
            upgrades.succeed("/run/current-system/specialisation/owned/bin/switch-to-configuration test && systemctl restart ely-configd.service")
            assert "may not change the configuration" in upgrades.fail(f"{call('elyd', 'Propose', 'ss', '[]', "")} 2>&1")
            assert "reading the settings" in upgrades.fail(f"{call('alice', 'Propose', 'ss', '[]', "")} 2>&1")

        with subtest("Another user got none of the signals"):
            assert len(signals("alice")) == 44, signals("alice")
            assert machine.succeed("systemctl is-active listen-bob").strip() == "active"
            assert signals("bob") == [], signals("bob")
      '';
  }
else
  null
