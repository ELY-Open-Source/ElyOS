# The intent service (PRD 2.2, 4.2, T55): elyd keeps the owner's intents and their task graph, draws intents from conversations and terminal commands with the local model, here a stub, and from calendar events ely-agent sends; the current intent reaches the shell through ely-shell-bridge.
{ pkgs, self, ... }:
let
  socket = "/run/ely-inference/llama.sock";
  hold = "/run/ely-inference/hold";
  event = pkgs.writeText "review.ics" (
    builtins.concatStringsSep "\r\n" [
      "BEGIN:VCALENDAR"
      "VERSION:2.0"
      "PRODID:-//test//EN"
      "BEGIN:VEVENT"
      "UID:review@example.org"
      "DTSTAMP:20261201T000000Z"
      "DTSTART:20261218T090000Z"
      "SUMMARY:Budget review"
      "END:VEVENT"
      "END:VCALENDAR"
      ""
    ]
  );
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "intents";
    node.specialArgs = { inherit self; };
    nodes.machine =
      {
        self,
        lib,
        elyPackages,
        ...
      }:
      {
        imports = [ self.nixosModules.default ];
        ely.kernel.enable = true;
        virtualisation.memorySize = 2048;
        ely.ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
          apps = {
            "org.example.Notes".scopes = [
              "chat"
              "intents.read"
              "intents.write"
            ];
            "org.example.Viewer".scopes = [ "chat" ];
            "org.example.Term".scopes = [ "terminal.events" ];
            "org.example.Settings".scopes = [ "evolution.manage" ];
            ely-shell.scopes = [
              "chat"
              "intents.read"
            ];
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${socket} ${hold}";
        environment.systemPackages = [
          pkgs.sqlite
          elyPackages.elyd
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript = ''
      import datetime
      import json
      import re
      import shlex
      ${builtins.readFile ./lib/whole-output.py}

      HOME = "/home/alice"
      CALENDAR = f"{HOME}/.calendars/work/review.ics"
      BRIDGE = f"{HOME}/bridge.out"

      def alice(command):
          return machine.succeed(f"runuser -u alice -- sh -c {shlex.quote(command)}")

      def user_systemctl(command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemctl --user {command}"

      def rows(sql):
          return json.loads(machine.succeed(f"sqlite3 -cmd '.timeout 5000' -json /ely/intents/intents.sqlite {shlex.quote(sql)}") or "[]")

      def intents():
          return rows("SELECT id, title, status, source_kind, source_ref, coalesce(due, 0) AS due FROM intents ORDER BY id")

      def current():
          return rows("SELECT coalesce(intent, 0) AS intent FROM current") or [{"intent": 0}]

      # The journal is one shard a day, and a run can cross midnight.
      def audited(action, app):
          shards = sorted(machine.succeed("ls /ely/journal/*.sqlite").split())
          sql = shlex.quote(f"SELECT target, decision, detail FROM audit WHERE action = '{action}' AND app = '{app}' ORDER BY id")
          return [(row["target"], row["decision"], row["detail"]) for shard in shards for row in json.loads(machine.succeed(f"sqlite3 -cmd '.timeout 5000' -json {shard} {sql}") or "[]")]

      def as_app(app, unit, *busctl):
          return machine.execute(f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{unit} busctl --system {' '.join(busctl)} 2>&1")

      def call(app, unit, method):
          return as_app(app, unit, "call org.elyos.Ely /org/elyos/Ely", f"org.elyos.Ely.{method}")

      # The bridge's LocalOnly lines interleave with its intent lines, so the last intent line is the one shown; it carries the stored ID and creation time.
      def shows(title):
          stored = [None] if title is None else rows(f"SELECT id, created_at AS created, title FROM intents WHERE title = '{title}'")
          def last(last_try):
              shown = [json.loads(line)["intent"] for line in whole_output(machine, f"cat {BRIDGE}").splitlines() if "intent" in json.loads(line)]
              return shown[-1:] == stored
          retry(last, timeout=datetime.timedelta(seconds=60))

      # A run's own PID picks its log lines, not an earlier run's; broken.ics is the one file that does not parse.
      def rescan(sent):
          machine.succeed(user_systemctl("restart ely-agent.service"))
          pid = machine.succeed(user_systemctl("show -P MainPID ely-agent.service")).strip()
          machine.wait_until_succeeds(f"journalctl --no-pager -o cat _PID={pid} --grep {shlex.quote(f'scanned the calendars: {sent} sent, 0 skipped, 1 unparsed')}")

      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("llama-cpp.service")
      machine.wait_for_unit("user@1000.service")
      machine.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'scanned the calendars'")
      # The shell's unit name gives the bridge the application ID ely-shell; stdin stays open as the shell's does.
      alice(f"XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --unit=ely-shell --collect -p StandardOutput=file:{BRIDGE} -p StandardError=journal -- /run/current-system/sw/bin/sh -c 'PATH=/run/current-system/sw/bin; tail -f /dev/null | exec ely-shell-bridge'")
      shows(None)

      with subtest("The owner adds intents into a task graph; working on one makes it current, finishing it leaves none, and the shell hears each change"):
          status, output = call("Notes", "00000001", "Intents Add ssxt 'Write the report' 'For Monday' 0 0")
          assert status == 0 and output.strip() == "t 1", output
          status, output = call("Notes", "00000002", "Intents Add ssxt 'Draft the summary' ''' 1797584400000 1")
          assert status == 0 and output.strip() == "t 2", output
          assert rows("SELECT parent, child FROM edges") == [{"parent": 1, "child": 2}]
          status, output = call("Notes", "00000003", "Intents Add ssxt 'Orphan' ''' 0 9")
          assert status != 0 and "no intent 9" in output, output
          status, output = call("Notes", "00000004", "Intents SetStatus ts 2 doing")
          assert status == 0, output
          status, output = as_app("Notes", "00000005", "get-property org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Intents Current")
          assert status == 0 and output.strip() == "t 2", output
          shows("Draft the summary")
          status, output = call("Notes", "00000006", "Intents SetStatus ts 2 done")
          assert status == 0, output
          shows(None)
          assert current() == [{"intent": 0}], current()
          status, output = call("Notes", "00000007", "Intents List as 1 open")
          assert status == 0 and re.fullmatch(r'a\(tsssxx\) 1 1 "Write the report" "open" "For Monday" 0 [1-9][0-9]*', output.strip()), output
          assert [row[:2] for row in audited("Intents.Add", "org.example.Notes")] == [("1", "allowed"), ("2", "allowed"), ("", "denied")], audited("Intents.Add", "org.example.Notes")
          assert [(target, json.loads(detail)) for target, _, detail in audited("Intents.SetStatus", "org.example.Notes")] == [("2", {"status": "doing"}), ("2", {"status": "done"})]

      with subtest("An application without intents.read or intents.write cannot read or change intents, and its refusals are audited"):
          for unit, method, scope in (("00000001", "Intents List as 0", "intents.read"), ("00000002", "Intents Add ssxt x ''' 0 0", "intents.write"), ("00000003", "Intents SetStatus ts 1 doing", "intents.write")):
              status, output = call("Viewer", unit, method)
              assert status != 0 and f"org.example.Viewer does not have the scope {scope}" in output, (method, output)
          status, output = as_app("Viewer", "00000004", "get-property org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Intents Current")
          assert status != 0 and "Access denied" in output, output
          assert [row[1] for row in audited("Intents.List", "org.example.Viewer")] == ["denied"], audited("Intents.List", "org.example.Viewer")
          assert [row[1] for row in audited("Intents.Current", "org.example.Viewer")] == ["denied"], audited("Intents.Current", "org.example.Viewer")
          assert len(intents()) == 2, intents()

      with subtest("The local model draws a conversation's intent: kept as doing and current, and the shell shows its title"):
          status, output = call("Notes", "00000008", "Chat Start ssa{sv} trip 'ely-intent-chat: book the trains for Friday' 0")
          assert status == 0, output
          machine.wait_until_succeeds("sqlite3 /ely/intents/intents.sqlite \"SELECT 1 FROM intents WHERE title = 'Plan the trip'\" | grep 1")
          drawn = intents()[-1]
          request = output.strip().split('"')[1]
          assert drawn == {"id": 3, "title": "Plan the trip", "status": "doing", "source_kind": "conversation", "source_ref": request, "due": 0}, drawn
          assert current() == [{"intent": 3}], current()
          shows("Plan the trip")

      with subtest("A terminal command's intent is drawn and becomes current; text with no intent changes nothing"):
          status, output = call("Term", "00000001", "Terminal Event ssix /home/alice/src 'make release' 0 1797584400000")
          assert status == 0, output
          machine.wait_until_succeeds("sqlite3 /ely/intents/intents.sqlite \"SELECT 1 FROM intents WHERE title = 'Ship the release'\" | grep 1")
          assert intents()[-1] == {"id": 4, "title": "Ship the release", "status": "doing", "source_kind": "terminal", "source_ref": "org.example.Term@1797584400000", "due": 0}, intents()
          assert current() == [{"intent": 4}], current()
          shows("Ship the release")
          status, output = call("Term", "00000002", "Terminal Event ssix /home/alice ls 0 1797584400001")
          assert status == 0, output
          machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'no intent in a terminal of org.example.Term'")
          assert len(intents()) == 4 and current() == [{"intent": 4}], (intents(), current())

      with subtest("Renaming the current intent reaches the shell; a model answer of the wrong form keeps nothing"):
          status, output = call("Notes", "00000009", "Intents Update tssx 4 'Ship the release today' ''' 0")
          assert status == 0, output
          shows("Ship the release today")
          status, output = call("Term", "00000004", "Terminal Event ssix /home/alice ely-intent-bad 0 1797584400003")
          assert status == 0, output
          machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'drawing intents: the model.s answer is not the intents form'")
          assert len(intents()) == 4, intents()

      with subtest("ely-agent sends the owner's calendar events: each is an open intent once, and a removed one is dropped"):
          alice(f"mkdir -p {HOME}/.calendars/work && cp ${event} {CALENDAR} && chmod 600 {CALENDAR} && echo BEGIN:ely-secret-ics > {HOME}/.calendars/work/broken.ics")
          rescan(1)
          assert intents()[-1] == {"id": 5, "title": "Budget review", "status": "open", "source_kind": "calendar", "source_ref": json.dumps([CALENDAR, "review@example.org"], separators=(",", ":")), "due": 1797584400000}, intents()
          rescan(1)
          assert len(intents()) == 5, intents()
          assert [json.loads(detail)["intent"] for _, _, detail in audited("Agent.CalendarPut", "ely-agent")] == [5, None], audited("Agent.CalendarPut", "ely-agent")
          alice(f"rm {CALENDAR}")
          rescan(0)
          assert intents()[-1]["status"] == "dropped", intents()
          assert rows("SELECT path FROM calendar") == []
          assert current() == [{"intent": 4}], current()

      with subtest("An intent drawn from before a wipe stays out of the emptied store"):
          machine.succeed("touch ${hold}")
          status, output = call("Term", "00000003", "Terminal Event ssix /home/alice 'make release notes' 0 1797584400002")
          assert status == 0, output
          machine.wait_until_succeeds("journalctl --no-pager -o cat -u llama-cpp.service --grep 'holding an intents request'")
          status, output = call("Settings", "00000001", "Evolution Wipe")
          assert status == 0, output
          machine.succeed("rm ${hold}")
          machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'dropped intents drawn before /ely was wiped'")
          assert intents() == [] and current() == [{"intent": 0}], (intents(), current())
          # The wipe tells the shell there is no current intent any more.
          shows(None)

      with subtest("Neither elyd, ely-agent nor the bridge logs an intent's title, a conversation's text, a model's answer or an event file"):
          # The bridge logs reach the journal; the model's bad answer and the unparsed event were awaited above.
          machine.succeed("journalctl -b --no-pager -o cat _SYSTEMD_USER_UNIT=ely-shell.service --grep 'the current intent is set'")
          logged = whole_output(machine, "journalctl -b --no-pager -o cat -u elyd.service -u llama-cpp.service") + whole_output(machine, "journalctl -b --no-pager -o cat _SYSTEMD_USER_UNIT=ely-shell.service _SYSTEMD_USER_UNIT=ely-agent.service")
          for secret in ("Plan the trip", "book the trains", "Ship the release", "Budget review", "Draft the summary", "ely-secret-due", "ely-secret-ics"):
              assert secret not in logged, [line for line in logged.splitlines() if secret in line]
    '';
  }
else
  null
