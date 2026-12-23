# The ai-panel's adopt and reject buttons (PRD 3, T61a, TASKS.md D64 (1)): a finished reply's buttons have elyd write an adopted or rejected signal naming that reply, the last click counts, and feedback elyd does not take shows ai.feedback.failed; screenshots of both.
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
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ai-feedback";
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
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} /run/ely-inference/hold";
        environment.systemPackages = [ pkgs.sqlite ];
      };
    extraPythonPackages = python: [ python.pillow ];
    testScript =
      { nodes, ... }:
      ''

        ${desktop.pythonHelpers}
        ${desktop.ipcHelpers}
        ${desktop.pointerHelpers}
        ${desktop.imageHelpers}

        STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
        TOKENS = json.load(open("${../../design/tokens.json}"))
        FRAME = TOKENS["size"]["frame"]["thickness"]
        RADIUS = TOKENS["radius"]["frame"]
        BAR_HEIGHT = TOKENS["size"]["bar"]["height"]

        def ai_command(*args):
            return ipc_command("ai-panel", *args)

        def state():
            return json.loads(ipc("ai-panel", "state"))

        def wait_state(predicate, timeout=60):
            try:
                output = wait_for_output(machine, ai_command("state"), lambda output: predicate(json.loads(one_line(output))), timeout)
            except AssertionError:
                machine.log(machine.execute(user_shell(f"{QS} log 2>&1"))[1])
                raise
            found = json.loads(one_line(output))
            machine.log(f"ai-panel state: {json.dumps({**found, 'trace': found['trace'][-6:]}, ensure_ascii=False)[:3000]}")
            return found

        ${builtins.readFile ./lib/ai-panel-popout.py}

        def label(name):
            return ipc("ai-panel", "label", name)

        def rows(path, sql):
            return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

        def journal(sql):
            shards = sorted(machine.succeed("ls /ely/journal/*.sqlite").split())
            return [(shard.removeprefix("/ely/journal/").removesuffix(".sqlite"), row) for shard in shards for row in rows(shard, sql)]

        def signals():
            return [json.loads(row["body"]) for _, row in journal("SELECT body FROM entries WHERE kind = 'signal' ORDER BY id")]

        def replies():
            return {f"{date}/{row['id']}": (row["app"], row["body"]) for date, row in journal("SELECT id, app, body FROM entries WHERE kind = 'assistant'")}

        def audited():
            return [(row["app"], row["target"], row["decision"], row["detail"]) for _, row in journal("SELECT app, target, decision, detail FROM audit WHERE action = 'Chat.Feedback' ORDER BY id")]

        def requests():
            return [line.split("ai-panel: feedback ", 1)[1].split(" on ")[1] for line in whole_output(machine, user_shell(f"{QS} log 2>&1")).splitlines() if "ai-panel: feedback " in line]

        # Asks text and waits until its reply is done; the reply's index.
        def ask(text):
            ipc_void("ai-panel", "ask", text)
            found = wait_state(lambda found: found["settled"] and len(found["messages"]) > 0 and found["messages"][-1]["author"] == "assistant" and found["messages"][-1]["phase"] == "done")
            assert found["messages"][-2]["body"] == text, found
            return len(found["messages"]) - 1

        def press(name):
            pointer_at(*control_centre(name))
            wait_opacity("actions", 1)
            click(name)

        machine.wait_for_unit("elyd.service")
        machine.wait_for_file("${nodes.machine.ely.ai.socket}")
        wait_for_shell(machine)
        wait_state(lambda found: found["unavailable"] == "")

        with subtest("A finished reply has Useful and Not useful; Useful has elyd write an adopted signal naming that reply and marks the button"):
            first = ask("ely-feedback-first")
            assert label("adopt") == STRINGS["ai.feedback.adopt"] and label("reject") == STRINGS["ai.feedback.reject"]
            press("adopt")
            found = wait_state(lambda found: found["messages"][first]["feedback"] == "adopted")
            assert found["messages"][first]["feedbackFailed"] == "", found
            assert label("adopt") == STRINGS["ai.feedback.adopted"] and label("reject") == STRINGS["ai.feedback.reject"]
            [signal] = signals()
            assert signal["signal"] == "adopted", signal
            assert replies()[signal["entry"]] == ("ely-shell", found["messages"][first]["body"]), (signal, replies())
            machine.screenshot("ai-feedback-adopted")

        with subtest("Not useful afterwards has elyd write a rejected signal on the same reply; the button marks move with it"):
            press("reject")
            wait_state(lambda found: found["messages"][first]["feedback"] == "rejected")
            assert label("adopt") == STRINGS["ai.feedback.adopt"] and label("reject") == STRINGS["ai.feedback.rejected"]
            found = signals()
            assert [signal["signal"] for signal in found] == ["adopted", "rejected"] and found[0]["entry"] == found[1]["entry"], found
            [request] = set(requests())
            assert audited() == [("ely-shell", request, "allowed", "adopted"), ("ely-shell", request, "allowed", "rejected")], audited()

        with subtest("After elyd restarts it no longer knows the reply: Useful shows ai.feedback.failed, keeps the mark, and writes no signal"):
            machine.succeed("systemctl restart elyd.service")
            machine.wait_for_unit("elyd.service")
            wait_state(lambda found: found["unavailable"] == "")
            press("adopt")
            found = wait_state(lambda found: found["messages"][first]["feedbackFailed"] == STRINGS["ai.feedback.failed"])
            assert found["messages"][first]["feedback"] == "rejected", found
            assert ipc("ai-panel", "text", "feedbackFailed") == STRINGS["ai.feedback.failed"]
            assert label("reject") == STRINGS["ai.feedback.rejected"]
            assert len(signals()) == 2, signals()
            wait_for_output(machine, user_shell(f"{QS} log 2>&1"), lambda output: f"elyd did not take feedback adopted on {request}: NotFound" in output, whole=True)
            machine.screenshot("ai-feedback-failed")

        with subtest("A reply of a later turn takes feedback again; the earlier reply keeps its failure line"):
            second = ask("ely-feedback-second")
            press("adopt")
            found = wait_state(lambda found: found["messages"][second]["feedback"] == "adopted")
            assert found["messages"][second]["feedbackFailed"] == "" and found["messages"][first]["feedbackFailed"] == STRINGS["ai.feedback.failed"], found
            assert [signal["signal"] for signal in signals()] == ["adopted", "rejected", "adopted"], signals()
            assert replies()[signals()[2]["entry"]] == ("ely-shell", found["messages"][second]["body"]), replies()

        assert_shell_kept(machine)
      '';
  }
else
  null
