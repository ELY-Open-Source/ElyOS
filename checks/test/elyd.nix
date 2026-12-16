# elyd (PRD 2.2, T47): it runs as elyd and alone may own org.elyos.Ely, answers the owner's applications that hold the scope, denies other applications, the unknown one and other users, writes every call to the audit and serves it back, and refuses to start beside a stray entry in /ely.
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "elyd";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, ... }:
      {
        imports = [ self.nixosModules.default ];
        ely.ai = {
          enable = true;
          owner = "ely";
          apps = {
            "org.example.Audit-viewer".scopes = [ "audit.read" ];
            ely-shell.scopes = [ "audit.read" ];
            "org.example.Other".scopes = [ "chat" ];
            # Granted here so the test shows unknown gets nothing anyway.
            unknown.scopes = [ "audit.read" ];
          };
        };
        environment.systemPackages = [ pkgs.dbus ];
        users.users = {
          ely = {
            isNormalUser = true;
            linger = true;
          };
          guest = {
            isNormalUser = true;
            linger = true;
          };
        };
      };
    testScript = ''
      import json

      machine.wait_for_unit("elyd.service")
      for user in ("ely", "guest"):
          machine.wait_for_unit(f"user@{machine.succeed(f'id -u {user}').strip()}.service")

      FOREVER = 2**63 - 1
      VIEWER = r"app-ely-org.example.Audit\x2dviewer-0000001f.service"

      def as_unit(user, unit, command):
          uid = machine.succeed(f"id -u {user}").strip()
          return f"runuser -u {user} -- env XDG_RUNTIME_DIR=/run/user/{uid} systemd-run --user --wait --pipe --quiet --collect '--unit={unit}' {command}"

      def query(user, unit, app="", action=""):
          output = machine.succeed(as_unit(user, unit, f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Audit Query xxssu 0 {FOREVER} '{app}' '{action}' 1000"))
          return [tuple(row) for row in json.loads(output)["data"][0]]

      def denied(user, unit):
          status, output = machine.execute(as_unit(user, unit, f"dbus-send --system --print-reply --dest=org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Audit.Query int64:0 int64:{FOREVER} string: string: uint32:1000 2>&1"))
          assert status != 0 and "org.elyos.Ely.Error.Denied" in output, (status, output)
          return output

      with subtest("elyd runs as elyd, which alone may own org.elyos.Ely"):
          assert machine.succeed("systemctl show -P User elyd.service").strip() == "elyd"
          uid = machine.succeed("id -u elyd").strip()
          assert f"UID={uid}" in machine.succeed("busctl --system status org.elyos.Ely").split(), "org.elyos.Ely is not elyd's"
          status, output = machine.execute("runuser -u ely -- dbus-send --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.RequestName string:org.elyos.Ely uint32:0 2>&1")
          assert status != 0 and "AccessDenied" in output, (status, output)

      with subtest("elyd creates the stores with docs/ely-data.md section 1's owners and modes"):
          day = machine.succeed("date -u +%F").strip()
          for path, expected in [
              (f"/ely/journal/{day}.sqlite", "elyd elyd 600"),
              ("/ely/memory/memory.sqlite", "elyd elyd 600"),
              ("/ely/memory/index.sqlite", "elyd elyd 600"),
              ("/ely/intents/intents.sqlite", "elyd elyd 600"),
              ("/ely/skills/skills.sqlite", "elyd elyd 600"),
              ("/ely/models/models.sqlite", "elyd ely-inference 640"),
              ("/ely/evolution/evolution.sqlite", "elyd elyd 600"),
          ]:
              assert machine.succeed(f"stat -c '%U %G %a' {path}").strip() == expected, path

      with subtest("The owner's application with audit.read gets an answer that holds its own call"):
          rows = query("ely", VIEWER)
          assert rows[-1][1:] == ("org.example.Audit-viewer", "Audit.Query", "", "allowed", ""), rows
          assert query("ely", "ely-shell.service")[-1][1:3] == ("ely-shell", "Audit.Query")

      with subtest("An application without the scope, an unknown one and another user are denied"):
          assert "org.example.Other does not have the scope audit.read" in denied("ely", "app-ely-org.example.Other-0000002a.service")
          assert "unknown does not have the scope audit.read" in denied("ely", "ely-test-plain.service")
          assert "is not the owner of /ely" in denied("guest", VIEWER)

      with subtest("The audit holds each denial and filters by application and action"):
          rows = query("ely", VIEWER)
          decisions = [(app, decision) for _, app, action, _, decision, _ in rows if action == "Audit.Query"]
          assert decisions[-5:] == [
              ("ely-shell", "allowed"),
              ("org.example.Other", "denied"),
              ("unknown", "denied"),
              ("org.example.Audit-viewer", "denied"),
              ("org.example.Audit-viewer", "allowed"),
          ], decisions
          other = query("ely", VIEWER, app="org.example.Other")
          assert [row[1:5] for row in other] == [("org.example.Other", "Audit.Query", "", "denied")], other
          assert query("ely", VIEWER, action="Memory.Search") == []

      with subtest("The audit outlives a restart"):
          before = query("ely", VIEWER)
          machine.succeed("systemctl restart elyd.service")
          after = query("ely", VIEWER)
          assert after[: len(before)] == before and len(after) == len(before) + 1, (before, after)

      with subtest("A stray entry in /ely keeps elyd from starting and names its path"):
          machine.succeed("touch /ely/stray")
          machine.fail("systemctl restart elyd.service")
          machine.wait_until_succeeds("journalctl -u elyd.service | grep -F '/ely/stray: not one of'")
          machine.succeed("rm /ely/stray", "systemctl restart elyd.service")
          query("ely", VIEWER)
    '';
  }
else
  null
