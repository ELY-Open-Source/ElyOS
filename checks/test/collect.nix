# Collection and the full local index (PRD 1, 4.4 item 5, 4.6, T54): with ely.ai.collect.enable on by default, the owner's process starts and opens of visible files in the home reach elyd's journal once a minute each, and ely-agent indexes the home's documents, mail and shell history with local vectors, sending changes and forgetting what went; turned off, ely-collect does not run and ely-agent only runs Skills, indexing nothing.
{ pkgs, self, ... }:
let
  docx = pkgs.runCommand "plan.docx" { nativeBuildInputs = [ pkgs.zip ]; } ''
    mkdir word
    echo '<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>ely-docx-marker budget</w:t></w:r></w:p></w:body></w:document>' > word/document.xml
    zip -X plan.zip word/document.xml
    mv plan.zip $out
  '';
  broken = pkgs.runCommand "broken.docx" { nativeBuildInputs = [ pkgs.zip ]; } ''
    mkdir word
    echo '<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>x</ely-tag-marker></w:r></w:p></w:body></w:document>' > word/document.xml
    zip -X broken.zip word/document.xml
    mv broken.zip $out
  '';
  message = pkgs.writeText "message" ''
    From: Bob <bob@example.org>
    Subject: ely-mail-marker lunch
    Date: Thu, 17 Dec 2026 10:00:00 +0000

    See you at noon.
  '';
  node =
    collect:
    { self, ... }:
    {
      imports = [ self.nixosModules.default ];
      ely.kernel.enable = true;
      virtualisation.memorySize = 2048;
      ely.ai = {
        enable = true;
        owner = "alice";
        models = import ./lib/models.nix { inherit pkgs; };
        # Off, an explicit grant of index.write still reaches no index call.
        apps = {
          "org.example.Notes".scopes = [ "chat" ] ++ pkgs.lib.optional (!collect) "index.write";
          "org.example.Settings".scopes = [ "evolution.manage" ];
        };
      }
      // pkgs.lib.optionalAttrs (!collect) { collect.enable = false; };
      environment.systemPackages = [ pkgs.sqlite ];
      users.users.alice = {
        isNormalUser = true;
        linger = true;
      };
    };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "collect";
    node.specialArgs = { inherit self; };
    nodes = {
      on = node true;
      off = node false;
    };
    testScript = ''
      import json
      import shlex
      ${builtins.readFile ./lib/whole-output.py}

      HOME = "/home/alice"
      PLAN = f"{HOME}/Documents/plan.md"
      MAIL = f"{HOME}/Mail/INBOX/cur/1:2,S"

      def alice(machine, command):
          return machine.succeed(f"runuser -u alice -- sh -c {shlex.quote(command)}")

      def user_systemctl(command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemctl --user {command}"

      def rows(machine, database, sql):
          return json.loads(machine.succeed(f"sqlite3 -cmd '.timeout 5000' -json {database} {shlex.quote(sql)}") or "[]")

      def activity(machine):
          return [json.loads(row["body"]) for row in rows(machine, "/ely/journal/*.sqlite", "SELECT body FROM entries WHERE kind = 'activity' ORDER BY id")]

      def documents(machine):
          return [(row["path"], row["kind"]) for row in rows(machine, "/ely/memory/index.sqlite", "SELECT path, kind FROM documents ORDER BY path")]

      def chunks(machine):
          return " ".join(row["text"] for row in rows(machine, "/ely/memory/index.sqlite", "SELECT text FROM chunks"))

      def audited(machine, action):
          return [row["target"] for row in rows(machine, "/ely/journal/*.sqlite", f"SELECT target FROM audit WHERE action = '{action}' AND decision = 'allowed' ORDER BY id")]

      def as_app(machine, app, unit, call):
          return machine.execute(f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{unit} busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.{call} 2>&1")

      def kept(machine, name):
          return f"sqlite3 /ely/journal/*.sqlite \"SELECT 1 FROM entries WHERE kind = 'activity' AND body LIKE '%{name}%'\" | grep 1"

      # A run's own PID picks its log lines, not an earlier run's.
      def rescan(machine, sent):
          machine.succeed(user_systemctl("restart ely-agent.service"))
          pid = machine.succeed(user_systemctl("show -P MainPID ely-agent.service")).strip()
          machine.wait_until_succeeds(f"journalctl --no-pager -o cat _PID={pid} --grep {shlex.quote(f'scanned the home: {sent} sent')}")

      start_all()
      for machine in (on, off):
          machine.wait_for_unit("elyd.service")
          machine.wait_for_unit("user@1000.service")
      # Linger starts ely-agent at boot; its first scan ends before the test writes files.
      on.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'scanned the home'")

      with subtest("ely-collect runs as root holding only CAP_SYS_ADMIN and CAP_DAC_READ_SEARCH, connected to elyd, collection being on by default"):
          on.wait_for_unit("ely-collect.service")
          assert on.succeed("systemctl show -P CapabilityBoundingSet ely-collect.service").split() == ["cap_dac_read_search", "cap_sys_admin"]
          on.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'ely-collect connected'")
          on.succeed("journalctl --no-pager -o cat -u elyd.service --grep 'collection on'")

      with subtest("The owner's process starts and opens of visible files in the home become activity entries, once a minute each"):
          alice(on, f"mkdir -p {HOME}/Documents {HOME}/.cache && echo ely-text-marker plan > {PLAN} && echo ely-hidden-marker > {HOME}/.cache/hidden.txt")
          on.succeed(f"echo ely-root-marker > {HOME}/Documents/root-only.md")
          alice(on, f"cat {PLAN} {HOME}/.cache/hidden.txt > /dev/null && cat {PLAN} > /dev/null")
          on.succeed(f"cat {HOME}/Documents/root-only.md")
          # One connection keeps events in order, so the last open being kept means every earlier one was taken.
          alice(on, f"echo last > {HOME}/Documents/last.md && cat {HOME}/Documents/last.md")
          on.wait_until_succeeds(kept(on, "last.md"))
          events = activity(on)
          opened = [event["path"] for event in events if event["event"] == "open"]
          assert opened.count(PLAN) == 1, opened
          assert not any(".cache" in path or "root-only" in path for path in opened), opened
          assert any(event["event"] == "exec" and event["path"].endswith("/bin/coreutils") for event in events), events

      with subtest("ely-agent indexes the home's documents, mail and shell history with a vector per chunk, and leaves dot folders and binary files out"):
          alice(on, f"mkdir -p {HOME}/Mail/INBOX/cur {HOME}/Mail/INBOX/new {HOME}/Mail/INBOX/tmp && cp ${docx} {HOME}/Documents/plan.docx && cp ${broken} {HOME}/Documents/broken.docx && chmod 600 {HOME}/Documents/plan.docx {HOME}/Documents/broken.docx && echo 'echo ely-history-marker' > {HOME}/.bash_history && printf '\\000\\001\\002' > {HOME}/Documents/blob.bin")
          # Written by root, whose opens are not collected, so only ely-agent opens it.
          on.succeed(f"install -o alice -g users -m 600 ${message} '{MAIL}' && rm {HOME}/Documents/root-only.md")
          rescan(on, 5)
          expected = [
              (f"{HOME}/.bash_history", "terminal_history"),
              (f"{HOME}/Documents/last.md", "document"),
              (f"{HOME}/Documents/plan.docx", "document"),
              (PLAN, "document"),
              (MAIL, "mail"),
          ]
          assert documents(on) == expected, documents(on)
          text = chunks(on)
          for marker in ("ely-text-marker", "ely-docx-marker", "ely-mail-marker", "ely-history-marker"):
              assert marker in text, (marker, text)
          assert "ely-hidden-marker" not in text, text
          # sqlite3 has no sqlite-vec; its shadow table holds each vector's rowid.
          counts = rows(on, "/ely/memory/index.sqlite", "SELECT (SELECT count(*) FROM chunks) AS chunks, (SELECT count(*) FROM chunks_vec_rowids r JOIN chunks c ON c.id = r.rowid) AS vectors")[0]
          assert counts["chunks"] == counts["vectors"] >= 5, counts
          assert sorted(audited(on, "Agent.IndexPut")) == sorted(path for path, _ in expected), audited(on, "Agent.IndexPut")
          assert MAIL not in [event["path"] for event in activity(on)], "ely-agent's reads became activity"

      with subtest("A changed file is sent again and a deleted one forgotten"):
          alice(on, f"echo ely-changed-marker >> {PLAN} && rm {HOME}/Documents/plan.docx")
          rescan(on, 1)
          assert documents(on) == [expected[0], expected[1], expected[3], expected[4]], documents(on)
          text = chunks(on)
          assert "ely-changed-marker" in text and "ely-docx-marker" not in text, text
          assert audited(on, "Agent.IndexRemove") == [f"{HOME}/Documents/plan.docx"], audited(on, "Agent.IndexRemove")

      with subtest("An application without index.write cannot read or write the index"):
          sha = "0" * 64
          for unit, call in (("00000001", "IndexList"), ("00000002", f"IndexPut ssxsas {HOME}/denied document 1 {sha} 1 word"), ("00000003", f"IndexRemove s {HOME}/denied")):
              status, output = as_app(on, "Notes", unit, f"Agent {call}")
              assert status != 0 and "org.example.Notes does not have the scope index.write" in output, (call, status, output)
          assert (PLAN, "document") in documents(on), documents(on)

      with subtest("Activity from before a wipe stays out of the new journal; ely-collect starts over with a new fanotify group and what follows is kept"):
          pid = on.succeed("systemctl show -P MainPID ely-collect.service").strip()
          alice(on, f"echo a > {HOME}/Documents/before-wipe.md && echo b > {HOME}/Documents/after-wipe.md && cat {HOME}/Documents/before-wipe.md")
          on.wait_until_succeeds(kept(on, "before-wipe.md"))
          status, output = as_app(on, "Settings", "00000004", "Evolution Wipe")
          assert status == 0, output
          # The first event after the wipe ends the old connection; ely-collect exits and systemd starts it again.
          on.wait_until_succeeds(f"runuser -u alice -- cat {HOME}/Documents/after-wipe.md > /dev/null; {kept(on, 'after-wipe.md')}")
          assert on.succeed("systemctl show -P MainPID ely-collect.service").strip() != pid
          on.succeed("journalctl --no-pager -o cat -u elyd.service --grep 'dropped ely-collect.s connection'")
          paths = [event["path"] for event in activity(on)]
          assert not any("before-wipe" in path for path in paths), paths

      with subtest("No log holds a file's path or text"):
          logged = whole_output(on, "journalctl -b --no-pager -o cat")
          for secret in ("ely-text-marker", "ely-mail-marker", "ely-tag-marker", "plan.md", "1:2,S"):
              assert secret not in logged, [line for line in logged.splitlines() if secret in line]

      with subtest("With ely.ai.collect.enable off, ely-collect does not run, ely-agent registers for Skill runs without indexing, elyd takes no events or index calls, and nothing is collected or indexed"):
          off.fail("systemctl cat ely-collect.service")
          assert "--index" not in off.succeed(user_systemctl("show -P ExecStart ely-agent.service"))
          off.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'registered with elyd'")
          off.fail("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'scanned the home'")
          assert "ely-agent" not in json.loads(off.succeed("cat /etc/ely/apps.json"))
          off.succeed("journalctl --no-pager -o cat -u elyd.service --grep 'collection off'")
          off.fail("test -e /run/elyd/collect.sock")
          status, output = as_app(off, "Notes", "00000001", "Agent IndexList")
          assert status != 0 and "collection is off" in output, (status, output)
          alice(off, f"mkdir -p {HOME}/Documents && echo ely-text-marker > {PLAN} && cat {PLAN}")
          assert activity(off) == [] and documents(off) == [], (activity(off), documents(off))
    '';
  }
else
  null
