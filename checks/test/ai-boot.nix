# The boot menu's AI generations (PRD 3, T61b, TASKS.md D64 (8), D65, D85): elyd publishes the generations it can go back to, systemd-boot gets one entry for each, and booting an older one's entry takes /ely back to it. The menu names ElyOS and shows only when a key is held (PRD 4.5, T77, D83).
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ai-boot";
    enableOCR = true;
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
        ely.kernel.enable = true;
        ely.ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} /run/ely-inference/hold";
        boot.loader.systemd-boot.enable = true;
        virtualisation = {
          useBootLoader = true;
          useEFIBoot = true;
          mountHostNixStore = true;
        };
        environment.systemPackages = [ pkgs.sqlite ];
        users.users.alice.isNormalUser = true;
      };
    testScript = ''
      import datetime
      import json
      import shlex
      import time

      ${builtins.readFile ./lib/elapse.py}
      ENTRIES = "/boot/loader/entries"
      TEA = {"kind": "fact", "scope": "personal", "text": "The user drinks tea", "source_kind": "user", "source_ref": "user", "created_at": 5, "updated_at": 5, "generation": 2}

      # Read and written as elyd, so no file of /ely comes to belong to root.
      def rows(path, sql):
          return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

      def evolution(sql):
          return rows("/ely/evolution/evolution.sqlite", sql)

      def memories():
          return [row["text"] for row in rows("/ely/memory/memory.sqlite", "SELECT text FROM memories ORDER BY id")]

      def generations():
          return [(row["id"], row["state"]) for row in evolution("SELECT id, state FROM generations ORDER BY id")]

      def published():
          return json.loads(machine.succeed("cat /run/elyd/generations.json"))

      # The firmware writes the menu to the serial console too, whose log starts anew at each start; this is the menu's last entry.
      def menu_shown():
          return "Reboot Into Firmware Interface" in machine.get_console_log()

      def ours():
          return sorted(machine.succeed(f"ls {ENTRIES}").split())

      machine.start()
      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("ely-boot-entries.path")

      with subtest("With only the root generation elyd publishes nothing to go back to and the menu has no AI entries"):
          machine.wait_for_file("/run/elyd/generations.json")
          assert published() == [], published()
          assert not [name for name in ours() if name.startswith("ely-ai-generation-")], ours()

      with subtest("A second generation gives the root one an entry: the default entry with its title and a later sort key"):
          machine.succeed("systemctl stop elyd.service")
          rows("/ely/memory/memory.sqlite", "INSERT INTO memories (id, kind, scope, text, source_kind, source_ref, created_at, updated_at, generation) VALUES (1, 'fact', 'personal', 'The user drinks tea', 'user', 'user', 5, 5, 2); INSERT INTO memories_fts (rowid, text) VALUES (1, 'The user drinks tea')")
          after = json.dumps(TEA).replace("'", "'''")
          evolution(f"UPDATE generations SET state = 'past' WHERE id = 1; INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (2, 1, 6, 'remember tea', 1.0, 'current'); INSERT INTO changes (generation, layer, target, before, after) VALUES (2, 'L1', 'memory:1', NULL, '{after}')")
          machine.succeed("systemctl start elyd.service")
          created = evolution("SELECT created_at FROM generations WHERE id = 1")[0]["created_at"]
          machine.wait_until_succeeds(f"test -e {ENTRIES}/ely-ai-generation-1.conf")
          assert published() == [{"id": 1, "created_at": created}], published()
          # With boot counting (T68) loader.conf names the entry as preferred; once the boot is good its file has no counter.
          machine.wait_for_unit("systemd-bless-boot.service")
          default = machine.succeed("sed -n 's/^preferred //p' /boot/loader/loader.conf").strip()
          template = machine.succeed(f"cat {ENTRIES}/{default}").splitlines()
          entry = machine.succeed(f"cat {ENTRIES}/ely-ai-generation-1.conf").splitlines()
          date = datetime.datetime.fromtimestamp(created / 1000, datetime.timezone.utc).strftime("%Y-%m-%d")
          assert entry[0] == f"title ElyOS - AI Generation 1 ({date})", entry
          expected = [line + "-ely-ai" if line.startswith("sort-key ") else line for line in template if not line.startswith("title ")]
          assert entry[1:] == expected, (entry, template)
          assert generations() == [(1, "past"), (2, "current")], generations()

      with subtest("The menu stays hidden, and holding a key while the machine starts shows it: ElyOS and its AI generation"):
          assert not menu_shown()
          assert template[0] == "title ElyOS", template
          machine.shutdown()
          machine.start()
          # The up key opens the menu and stays on the default entry.
          for _ in range(100):
              machine.send_key("up")
              elapse(0.1)
          # In the firmware's font OCR takes the I of AI for an l.
          machine.wait_for_text("Generation 1")
          machine.screenshot("boot-menu")

      with subtest("Booting the root generation's entry takes /ely back to it, audited as elyd's own rollback, and the menu drops the entry"):
          machine.send_key("down")
          machine.send_key("ret")
          machine.wait_for_unit("elyd.service")
          assert menu_shown()
          assert generations() == [(1, "current"), (2, "rolled_back")], generations()
          assert memories() == [], memories()
          audited = [(row["app"], row["target"], row["decision"], row["detail"]) for shard in machine.succeed("ls /ely/journal/*.sqlite").split() for row in rows(shard, "SELECT app, target, decision, detail FROM audit WHERE action = 'evolution.rollback'")]
          assert audited == [("elyd", "1", "allowed", "")], audited
          machine.wait_until_fails(f"test -e {ENTRIES}/ely-ai-generation-1.conf")
          assert published() == [], published()
          machine.succeed("journalctl -b -u elyd.service --grep 'rolled back to generation 1'")

      with subtest("The boot's choice counts once: elyd starting again in the same boot leaves a later generation"):
          machine.succeed("systemctl stop elyd.service")
          evolution("UPDATE generations SET state = 'past' WHERE id = 1; INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES (3, 1, 7, 'later', 1.0, 'current')")
          machine.succeed("systemctl start elyd.service")
          assert generations() == [(1, "past"), (2, "rolled_back"), (3, "current")], generations()

      with subtest("Generations published while the entries are being written get theirs after it"):
          DROPIN = "/run/systemd/system/ely-boot-entries.service.d"

          # A restart of elyd as generation `id`, made current after `parent`, which publishes.
          def grown(id, parent):
              machine.succeed("systemctl stop elyd.service")
              evolution(f"UPDATE generations SET state = 'past' WHERE id = {parent}; INSERT INTO generations (id, parent, created_at, summary, score, state) VALUES ({id}, {parent}, 8, 'later', 1.0, 'current')")
              machine.succeed("systemctl start elyd.service")

          machine.wait_until_succeeds(f"test -e {ENTRIES}/ely-ai-generation-1.conf")
          machine.wait_until_succeeds("systemctl show -P ActiveState ely-boot-entries.service | grep -qx inactive")
          # The service, its entries written, does not end until something writes to the pipe.
          machine.succeed(f"mkfifo /run/ely-hold && mkdir -p {DROPIN} && printf '[Service]\nExecStartPost=/run/current-system/sw/bin/cat /run/ely-hold\n' > {DROPIN}/hold.conf && systemctl daemon-reload")
          grown(4, 3)
          machine.wait_until_succeeds("systemctl show -P SubState ely-boot-entries.service | grep -qx start-post")
          grown(5, 4)
          assert [row["id"] for row in published()] == [4, 3, 1], published()
          assert "ely-ai-generation-4.conf" not in ours(), ours()
          machine.succeed(f"rm -r {DROPIN} && systemctl daemon-reload && echo > /run/ely-hold")
          machine.wait_until_succeeds(f"test -e {ENTRIES}/ely-ai-generation-4.conf", timeout=60)

      with subtest("The next boot is the default entry's, without a menu, and leaves /ely where it is"):
          machine.shutdown()
          machine.start()
          machine.wait_for_unit("elyd.service")
          assert not menu_shown()
          assert generations() == [(1, "past"), (2, "rolled_back"), (3, "past"), (4, "past"), (5, "current")], generations()
    '';
  }
else
  null
