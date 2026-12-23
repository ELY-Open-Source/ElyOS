# Confirmations (PRD 2.2, 3, T60, TASKS.md D63): a signed user Skill's first run waits for the popup in the bar's popout under the AI entry; Esc refuses and nothing runs, Allow runs it and later runs ask no more; a program outside the manifest is asked for, allowed once by keyboard and denied once by click; every answer and decision is audited, with screenshots of both kinds. L3 (T63, D67): a terminal flow repeated three times is drafted into the trial area, listed, and runs after its first run is allowed; promoted (T63a) it is signed into the accepted area as a generation, and a rollback puts it on trial again.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  hold = "/run/ely-inference/hold";
  keys = pkgs.runCommand "skill-confirm-keys" { nativeBuildInputs = [ pkgs.minisign ]; } ''
    mkdir $out
    minisign -G -W -p $out/trusted.pub -s $out/trusted.key
  '';
  run =
    pkgs.writers.writePython3Bin "ely-test-run"
      {
        libraries = [ pkgs.python3Packages.jeepney ];
        flakeIgnore = [ "E501" ];
      }
      ''
        import json
        import sys

        from jeepney import DBusAddress, HeaderFields, MatchRule, MessageType, new_method_call
        from jeepney.io.blocking import open_dbus_connection

        name, command, cwd = sys.argv[1], sys.argv[2], sys.argv[3]
        skills = DBusAddress("/org/elyos/Ely", bus_name="org.elyos.Ely", interface="org.elyos.Ely.Skills")
        connection = open_dbus_connection(bus="SYSTEM")
        with connection.filter(MatchRule(type="signal", interface="org.elyos.Ely.Skills", member="RunFinished")) as finished:
            reply = connection.send_and_get_reply(new_method_call(skills, "Run", "sss", (name, command, cwd)))
            if reply.header.message_type == MessageType.error:
                print(json.dumps({"error": reply.header.fields[HeaderFields.error_name], "message": reply.body[0]}))
                sys.exit(3)
            run = reply.body[0]
            print(json.dumps({"run": run}), flush=True)
            while True:
                signal = connection.recv_until_filtered(finished)
                if signal.body[0] == run:
                    print(json.dumps({"run": run, "exit": signal.body[1], "output": signal.body[2]}))
                    break
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "skill-confirm";
    nodes.machine =
      { config, ... }:
      {
        imports = [ desktop.node ];
        ely = {
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
            apps = {
              "org.example.Skills".scopes = [
                "skills.manage"
                "skills.run"
              ];
              "org.example.Viewer".scopes = [ "audit.read" ];
              "org.example.Term".scopes = [ "terminal.events" ];
              "org.example.Settings".scopes = [ "evolution.manage" ];
            };
          };
          skills.trustedKeys.elyos = "${keys}/trusted.pub";
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        environment.systemPackages = [
          pkgs.minisign
          run
        ];
      };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      import base64
      import hashlib

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      KEYS = "${keys}"
      SKILLS = "${./skills}"
      FOREVER = 2**63 - 1
      HOME = "/home/alice"
      units = iter(f"{n:08x}" for n in range(1, 1000))
      runs = iter(range(1, 1000))

      def fill(key, **args):
          text = STRINGS[key]
          for name, value in args.items():
              text = text.replace("{" + name + "}", value)
          return text

      def as_app(app, command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --expand-environment=no --unit=app-ely-org.example.{app}-{next(units)} {command}"

      def busctl(app, call):
          return as_app(app, f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely {call}")

      def query(action):
          return json.loads(machine.succeed(busctl("Viewer", f"org.elyos.Ely.Audit Query xxssu 0 {FOREVER} \"\" {action} 1000")))["data"][0]

      def listed():
          return json.loads(machine.succeed(busctl("Skills", "org.elyos.Ely.Skills List")))["data"][0]

      # Starts a run in the background; finished(path) waits for its last line.
      def start(command, name="net-probe", cwd=HOME):
          path = f"/tmp/run-{next(runs)}.json"
          machine.succeed(f"{as_app('Skills', f'ely-test-run {name} ' + shlex.quote(json.dumps(command)) + ' ' + cwd)} > {path} 2>&1 &")
          return path

      def finished(path):
          def done(output):
              lines = output.splitlines()
              return len(lines) > 0 and ("exit" in json.loads(lines[-1]) or "error" in json.loads(lines[-1]))
          return json.loads(wait_for_output(machine, f"cat {path}", done, timeout=120).splitlines()[-1])

      def confirm():
          return json.loads(ipc("ai-panel", "confirm"))

      def wait_confirm(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "ai-panel", "confirm"))
          machine.log(f"confirm: {json.dumps(found, ensure_ascii=False)}")
          return found

      def asked(found):
          return found["shown"] and found["settled"] and found["visible"] and found["takesKeys"] and found["request"] != ""

      def closed(found):
          return not found["shown"] and not found["visible"]

      def answers(app="ely-shell"):
          return [(row[1], row[3], row[4], json.loads(row[5]) if row[5] else None) for row in query("Skills.Answer") if row[1] == app]

      machine.wait_for_unit("elyd.service")
      wait_for_shell(machine)
      # The shell's bridge registered, so elyd asks it (TASKS.md D63 (4)).
      wait_for_output(machine, busctl("Viewer", f"org.elyos.Ely.Audit Query xxssu 0 {FOREVER} \"\" Agent.Register 1000"), lambda output: any(row[1] == "ely-shell" and row[4] == "allowed" for row in json.loads(output)["data"][0]))
      machine.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'registered with elyd'")

      text = open(f"{SKILLS}/net-probe/SKILL.md").read()
      ely = json.loads(next(line.split("ely: ", 1)[1].strip("'") for line in text.splitlines() if line.strip().startswith("ely: ")))
      sha256 = hashlib.sha256(json.dumps(ely["permissions"], sort_keys=True, separators=(",", ":")).encode()).hexdigest()
      comment = f"name=net-probe version={ely['version']} permissions={sha256}"
      machine.succeed(
          "mkdir -p /srv",
          f"cp -r {SKILLS}/net-probe /srv/net-probe && chmod -R u+w /srv/net-probe && find /srv/net-probe -type f -exec chmod 644 {{}} +",
          "nix-store --dump /srv/net-probe > /srv/net-probe.nar",
          f"minisign -S -s {KEYS}/trusted.key -m /srv/net-probe.nar -x /srv/net-probe.minisig -t {shlex.quote(comment)}",
          "chmod 644 /srv/net-probe.nar /srv/net-probe.minisig",
      )
      install = "busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Skills Install hh 3 4 3</srv/net-probe.nar 4</srv/net-probe.minisig"
      machine.succeed(as_app("Skills", f"sh -c {shlex.quote(install)}"))
      assert listed() == [["net-probe", "user", "active", False, False]], listed()
      FIRST_RUN = ["programs:bash", "network"]
      FIRST_LINES = [fill("confirm.permission.programs", name="bash"), STRINGS["confirm.permission.network"]]
      ECHO = ["bash", "-c", "echo ran"]

      with subtest("A user Skill's first run shows the popup under the AI entry with every permission of its manifest and the focus on Deny; Esc refuses it and nothing runs"):
          path = start(ECHO)
          found = wait_confirm(asked)
          assert found["title"] == fill("confirm.first_run.title", skill="net-probe"), found
          assert found["body"] == STRINGS["confirm.first_run.body"], found
          assert found["permissions"] == FIRST_LINES and found["none"] == "", found
          assert found["countdown"] in [fill("confirm.countdown", seconds=str(s)) for s in range(50, 61)], found
          assert found["focused"] == "deny" and found["error"] == "", found
          bar = bar_state()
          entry = bar["rects"]["ai"]
          assert bar["popout"]["item"] == "confirm", bar["popout"]
          assert abs(centre(found["deny"])[1] - centre(found["allow"])[1]) < 1 and found["deny"]["x"] < found["allow"]["x"], found
          assert found["deny"]["y"] > entry["y"] + entry["height"], (found, entry)
          picture = screenshot("skill-confirm-first-run")
          machine.screenshot("skill-confirm-first-run")
          allow, deny = found["allow"], found["deny"]
          assert near(pixel(picture, allow["x"] + 6, allow["y"] + allow["height"] / 2), rgb("focus")), "the allow button is not color.focus"
          assert near(pixel(picture, deny["x"] + 6, deny["y"] + deny["height"] / 2), rgb("surface")), "the deny button is not color.surface"
          assert near(pixel(picture, deny["x"] + deny["width"] / 2, deny["y"] + deny["height"] + 1), rgb("focus")), "the focus ring under deny is cut off"
          machine.send_key("esc")
          wait_confirm(closed)
          result = finished(path)
          assert result["error"] == "org.elyos.Ely.Error.Denied", result
          rows = [(row[1], row[3], row[4], json.loads(row[5])) for row in query("Skills.Run")]
          assert rows == [("org.example.Skills", "net-probe", "refused", {"input": json.dumps(ECHO), "cwd": HOME, "permissions": FIRST_RUN})], rows
          request = found["request"]
          assert answers() == [("ely-shell", "net-probe", "allowed", {"request": request, "kind": "first-run", "permissions": FIRST_RUN, "allow": False})], answers()
          assert listed() == [["net-probe", "user", "active", False, False]], listed()

      with subtest("Asked again, Allow runs it, records the first run as confirmed, and the next run asks no more"):
          path = start(ECHO)
          found = wait_confirm(asked)
          click_rect(found["allow"])
          wait_confirm(closed)
          result = finished(path)
          assert result["exit"] == 0 and result["output"] == "ran\n", result
          assert listed() == [["net-probe", "user", "active", True, False]], listed()
          decisions = [row[4] for row in query("Skills.Run")]
          assert decisions[:2] == ["refused", "confirmed"] and decisions[2:] == ["allowed", "allowed"], decisions
          assert answers()[-1][3]["allow"] is True, answers()
          result = finished(start(ECHO))
          assert result["exit"] == 0 and result["output"] == "ran\n", result
          assert closed(confirm()) and len(answers()) == 2, answers()

      with subtest("A program outside the manifest is asked for on its own: allowed by Tab and Enter it runs once; an answer from another app is denied and audited; denied by a click the run ends with 126"):
          path = start(["cat", "--version"])
          found = wait_confirm(asked)
          assert found["title"] == fill("confirm.beyond.title", skill="net-probe") and found["body"] == STRINGS["confirm.beyond.body"], found
          assert found["permissions"] == [fill("confirm.permission.programs", name="cat")], found
          machine.screenshot("skill-confirm-beyond")
          machine.send_key("tab")
          found = wait_confirm(lambda found: found["focused"] == "allow")
          picture = screenshot("skill-confirm-allow-focused")
          allow = found["allow"]
          # The first pixel past the button's right edge, which falls between pixels.
          assert near(pixel(picture, allow["x"] + allow["width"] + 0.5, allow["y"] + allow["height"] / 2), rgb("focus")), "the focus ring right of allow is cut off"
          assert near(pixel(picture, allow["x"] + allow["width"] / 2, allow["y"] + allow["height"] + 1), rgb("focus")), "the focus ring under allow is cut off"
          machine.send_key("ret")
          wait_confirm(closed)
          result = finished(path)
          assert result["exit"] == 0 and "GNU coreutils" in result["output"], result
          path = start(["cat", "--version"])
          found = wait_confirm(lambda found: asked(found) and found["focused"] == "deny")
          forged = f"busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Skills Answer sb {found['request']} true 2>&1"
          status, output = machine.execute(as_app("Viewer", f"sh -c {shlex.quote(forged)}"))
          assert status != 0 and output.startswith("Call failed: ") and "is not the owner's ely-shell" in output, output
          assert answers("org.example.Viewer") == [("org.example.Viewer", "", "denied", None)], answers("org.example.Viewer")
          assert confirm()["request"] == found["request"], "a refused answer leaves the request waiting"
          click_rect(found["deny"])
          wait_confirm(closed)
          result = finished(path)
          assert result["exit"] == 126 and "GNU coreutils" not in result["output"], result
          rows = [(row[1], row[3], row[4], json.loads(row[5])["permission"]) for row in query("Agent.RequestPermission")]
          assert rows == [("ely-agent", "net-probe", "confirmed", "programs:cat"), ("ely-agent", "net-probe", "refused", "programs:cat")], rows
          assert [(row[3]["kind"], row[3]["permissions"], row[3]["allow"]) for row in answers()[2:]] == [("beyond", ["programs:cat"], True), ("beyond", ["programs:cat"], False)], answers()

      with subtest("Allow pressed on one request and released after it ran out of time and the next one took its place answers nothing"):
          first = start(["cat", "--version"])
          shown = wait_confirm(asked)
          # The next request comes later, so it still has time once the first runs out.
          elapse(20)
          second = start(["cat", "--version"])
          wait_confirm(lambda found: found["queued"] == 2)
          pointer_at(*centre(shown["allow"]))
          pointer_button(True)
          wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: f"a press begins on {shown['request']}" in log, whole=True)
          output = wait_for_output(machine, ipc_command("ai-panel", "confirm"), lambda output: json.loads(one_line(output))["request"] not in ["", shown["request"]], timeout=90)
          found = json.loads(one_line(output))
          assert found["allow"] == shown["allow"], (found, shown)
          pointer_button(False)
          wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda log: f"allow for {shown['request']} not sent" in log, whole=True)
          assert confirm()["request"] == found["request"], confirm()
          assert finished(first)["exit"] == 126
          elapse(0.5)
          click_rect(found["deny"])
          wait_confirm(closed)
          assert finished(second)["exit"] == 126
          assert [row[3]["allow"] for row in answers()[-1:]] == [False], answers()
          assert not any(row[3]["request"] in [shown["request"], found["request"]] and row[3]["allow"] for row in answers()), answers()

      with subtest("A user Skill whose files changed after it was installed does not run, asks nothing, and the refusal is audited as denied"):
          machine.succeed("echo changed >> /ely/skills/user/net-probe/SKILL.md")
          result = finished(start(ECHO))
          assert result["error"] == "org.elyos.Ely.Error.Denied" and "does not load" in result["message"], result
          assert closed(confirm()), confirm()
          row = query("Skills.Run")[-1]
          assert (row[3], row[4]) == ("net-probe", "denied") and "does not load" in json.loads(row[5])["error"], row

      with subtest("A terminal flow repeated three times is drafted into the trial area with the programs it used, listed, asks on its first run, and runs in the directory it is given"):
          FLOW = ["touch made", "ls"]
          flow = "flow-" + hashlib.sha256("\n".join(FLOW).encode()).hexdigest()[:8]
          now = int(machine.succeed("date +%s%3N"))
          for at, command in enumerate(FLOW * 3):
              machine.succeed(busctl("Term", f"org.elyos.Ely.Terminal Event ssix /srv/w {shlex.quote(command)} 0 {now + at}"))
          machine.succeed(busctl("Settings", "org.elyos.Ely.Evolution Evolve"))
          drafted = [(row[1], row[3], row[4], json.loads(row[5])) for row in query("skills.draft")]
          PERMISSIONS = {"files": {"read": ["$CWD"], "write": ["$CWD"]}, "programs": ["ls", "sh", "touch"], "network": False, "memory": {"read": [], "write": []}, "intents": {"read": False, "write": False}}
          assert drafted == [("elyd", flow, "allowed", {"commands": FLOW, "permissions": PERMISSIONS})], drafted
          assert machine.succeed(f"stat -c '%a %U' /ely/skills/evolved/trial/{flow} /ely/skills/evolved/trial/{flow}/scripts/run").split() == ["700", "elyd", "700", "elyd"]
          assert [flow, "evolved", "trial", False, False] in listed(), listed()
          machine.succeed("mkdir -p /srv/w && chmod 777 /srv/w")
          path = start(["scripts/run"], flow, "/srv/w")
          found = wait_confirm(asked)
          assert found["title"] == fill("confirm.first_run.title", skill=flow), found
          click_rect(found["allow"])
          wait_confirm(closed)
          result = finished(path)
          assert result["exit"] == 0 and result["output"] == "made\n", result
          assert answers()[-1][1:] == (flow, "allowed", {"request": found["request"], "kind": "first-run", "permissions": ["files.read:$CWD", "files.write:$CWD", "programs:ls", "programs:sh", "programs:touch"], "allow": True}), answers()
          assert [flow, "evolved", "trial", True, False] in listed(), listed()
          machine.succeed(busctl("Settings", "org.elyos.Ely.Evolution Evolve"))
          assert len(query("skills.draft")) == 1

      with subtest("Promoted after its succeeded run, the trial Skill is signed with the local key into the accepted area as a generation and runs from there; rolling that generation back puts it on trial again"):
          def generations():
              return {row[0]: row[6] for row in json.loads(machine.succeed(busctl("Settings", "org.elyos.Ely.Evolution Generations")))["data"][0]}
          before = next(id for id, state in generations().items() if state == "current")
          machine.succeed(busctl("Skills", f"org.elyos.Ely.Skills Promote s {flow}"))
          generation = max(generations())
          assert generations()[generation] == "current" and generations()[before] == "past", generations()
          row = query("Skills.Promote")[-1]
          assert (row[1], row[3], row[4], json.loads(row[5])) == ("org.example.Skills", flow, "allowed", {"signer": "%016X" % int.from_bytes(base64.b64decode(machine.succeed("sed -n 2p /ely/skills/keys/local-skills.pub"))[2:10], "little"), "permissions": hashlib.sha256(json.dumps(PERMISSIONS, sort_keys=True, separators=(",", ":")).encode()).hexdigest()}), row
          committed = query("evolution.commit")[-1]
          assert (committed[1], committed[3], committed[5]) == ("org.example.Skills", str(generation), f"skill {flow}"), committed
          accepted = f"/ely/skills/evolved/accepted/{flow}"
          machine.succeed(f"nix-store --dump {accepted} > /tmp/accepted.nar", f"minisign -V -p /ely/skills/keys/local-skills.pub -m /tmp/accepted.nar -x {accepted}.minisig")
          assert machine.succeed(f"stat -c '%a %U' /ely/skills/keys/local-skills.key {accepted}.minisig").split() == ["600", "elyd", "600", "elyd"]
          machine.fail(f"test -e /ely/skills/evolved/trial/{flow}")
          assert [flow, "evolved", "active", True, False] in listed(), listed()
          result = finished(start(["scripts/run"], flow, "/srv/w"))
          assert result["exit"] == 0 and result["output"] == "made\n", result
          machine.succeed(busctl("Settings", f"org.elyos.Ely.Evolution Rollback t {before}"))
          assert generations()[before] == "current" and generations()[generation] == "rolled_back", generations()
          machine.succeed(f"test -d /ely/skills/evolved/trial/{flow}")
          machine.fail(f"test -e {accepted}")
          machine.fail(f"test -e {accepted}.minisig")
          assert [flow, "evolved", "trial", True, False] in listed(), listed()
          result = finished(start(["scripts/run"], flow, "/srv/w"))
          assert result["exit"] == 0 and result["output"] == "made\n", result

      assert_shell_kept(machine)
    '';
  }
else
  null
