# AI generations (PRD 3, T61, TASKS.md D64): the owner's feedback on a reply becomes an evaluation case; Evolve scores each pending proposal on a copy of the memory store, discards one that scores lower than the current generation, makes no generation of proposals that score lower together, and commits the rest as a generation; Rollback restores an ancestor; layers switch proposals on and off; a nightly timer calls Evolve, and a wipe stops an evolution under way. L1 (T62, D66): a turn's own words become memory proposals, and Evolve proposes deleting duplicates; L2 (T62a): Evolve proposes the profile the journal gives. L4 (T64, D68): a proposal activating a LoRA adapter is evaluated with its preset section, and turns name the active one.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
  # One chat turn over the system bus and, once it is done, the feedback argv[3] on the same connection: prints the request ID, the end signal and the feedback's result as JSON lines.
  turn =
    pkgs.writers.writePython3Bin "ely-test-turn"
      {
        libraries = [ pkgs.python3Packages.jeepney ];
        flakeIgnore = [ "E501" ];
      }
      ''
        import json
        import sys

        from jeepney import DBusAddress, HeaderFields, MatchRule, MessageType, new_method_call
        from jeepney.io.blocking import open_dbus_connection

        session, text, feedback = sys.argv[1], sys.argv[2], sys.argv[3]
        chat = DBusAddress("/org/elyos/Ely", bus_name="org.elyos.Ely", interface="org.elyos.Ely.Chat")
        connection = open_dbus_connection(bus="SYSTEM")
        with connection.filter(MatchRule(type="signal", interface="org.elyos.Ely.Chat")) as signals:
            reply = connection.send_and_get_reply(new_method_call(chat, "Start", "ssa{sv}", (session, text, {})))
            assert reply.header.message_type == MessageType.method_return, reply.body
            request = reply.body[0]
            print(json.dumps({"request": request}), flush=True)
            while True:
                signal = connection.recv_until_filtered(signals)
                name = signal.header.fields[HeaderFields.member]
                if signal.body[0] == request and name in ("Done", "Failed"):
                    print(json.dumps({"end": name}), flush=True)
                    break
            answer = connection.send_and_get_reply(new_method_call(chat, "Feedback", "ss", (request, feedback)))
            if answer.header.message_type == MessageType.error:
                print(json.dumps({"feedback": answer.header.fields[HeaderFields.error_name]}), flush=True)
            else:
                print(json.dumps({"feedback": "ok"}), flush=True)
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "evolution";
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
        virtualisation.memorySize = 2048;
        ely.ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
          apps = {
            "org.example.Notes".scopes = [
              "chat"
              "memory.read:personal"
              "memory.write:personal"
            ];
            "org.example.Viewer".scopes = [ "chat" ];
            "org.example.Settings".scopes = [ "evolution.manage" ];
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold} hashed";
        environment.systemPackages = [
          pkgs.sqlite
          turn
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript =
      { nodes, ... }:
      ''
        import hashlib
        import json
        import shlex

        units = iter(f"{n:08x}" for n in range(1, 100000))

        def as_app(app, command):
            return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{next(units)} {command}"

        def call(app, interface, method, *args):
            return machine.execute(as_app(app, f"busctl --system --json=short --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.{interface} {method} {' '.join(args)}") + " 2>&1")

        def evolve():
            status, output = call("Settings", "Evolution", "Evolve")
            assert status == 0, output
            return json.loads(output)["data"][0]

        # Read as elyd, so no file of /ely comes to belong to root.
        def rows(path, sql):
            return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

        def evolution(sql):
            return rows("/ely/evolution/evolution.sqlite", sql)

        def journal(sql):
            shards = sorted(machine.succeed("ls /ely/journal/*.sqlite").split())
            return [(shard.removeprefix("/ely/journal/").removesuffix(".sqlite"), row) for shard in shards for row in rows(shard, sql)]

        def audited(action):
            return [(row["app"], row["target"], row["decision"], row["detail"]) for _, row in journal(f"SELECT app, target, decision, detail FROM audit WHERE action = '{action}' ORDER BY id")]

        def memories():
            return [(row["text"], row["generation"]) for row in rows("/ely/memory/memory.sqlite", "SELECT text, generation FROM memories ORDER BY id")]

        def generations():
            status, output = call("Settings", "Evolution", "Generations")
            assert status == 0, output
            return [(row[0], row[1], row[3], row[4], round(row[5], 6), row[6]) for row in json.loads(output)["data"][0]]

        def proposals():
            return {row["id"]: (row["status"], row["score"] if row["score"] is None else round(row["score"], 6)) for row in evolution("SELECT id, status, score FROM proposals")}

        def memory(text, source=("user", "user")):
            return {"target": "memory", "after": {"kind": "fact", "scope": "personal", "text": text, "source_kind": source[0], "source_ref": source[1]}}

        def propose(layer, summary, *changes):
            body = json.dumps({"summary": summary, "changes": list(changes)}).replace("'", "'''")
            return evolution(f"INSERT INTO proposals (created_at, layer, body, status) VALUES (0, '{layer}', '{body}', 'pending') RETURNING id")[0]["id"]

        def held(n):
            machine.wait_until_succeeds(f"test $(journalctl --no-pager -o cat -u llama-cpp.service --grep 'holding an evaluation request' | wc -l) -ge {n}")

        def chat(session, text, feedback):
            status, output = machine.execute(as_app("Notes", f"ely-test-turn {shlex.quote(session)} {shlex.quote(text)} {shlex.quote(feedback)}"))
            assert status == 0, output
            lines = [json.loads(line) for line in output.splitlines()]
            assert lines[1] == {"end": "Done"}, lines
            return lines[0]["request"], lines[2]["feedback"]

        machine.wait_for_unit("elyd.service")
        machine.wait_for_file("${nodes.machine.ely.ai.socket}")
        machine.wait_for_unit("user@1000.service")

        # Profile proposals stay out until the subtest about them.
        status, output = call("Settings", "Evolution", "SetLayer", "sb", "L2", "false")
        assert status == 0, output

        with subtest("Feedback on a finished turn of the same connection is a signal naming its reply; another connection's is NotFound and an unknown signal Invalid, all audited"):
            request, result = chat("s1", "what do I drink", "adopted")
            assert result == "ok", result
            status, output = call("Notes", "Chat", "Feedback", "ss", request, "adopted")
            assert status != 0 and f"no finished turn {request} of this connection" in output, output
            other, result = chat("s1", "and when", "loved")
            assert result == "org.elyos.Ely.Error.Invalid", result
            signals = [json.loads(row["body"]) for _, row in journal("SELECT body FROM entries WHERE kind = 'signal' ORDER BY id")]
            assert [signal["signal"] for signal in signals] == ["adopted"], signals
            named = [(f"{date}/{row['id']}", row) for date, row in journal("SELECT id, kind, app, session, body FROM entries ORDER BY id") if f"{date}/{row['id']}" == signals[0]["entry"]]
            assert [(row["kind"], row["app"], row["session"], row["body"]) for _, row in named] == [("assistant", "org.example.Notes", "s1", "ok")], named
            assert audited("Chat.Feedback") == [("org.example.Notes", request, "allowed", "adopted"), ("org.example.Notes", request, "allowed", "adopted"), ("org.example.Notes", other, "allowed", "loved")], audited("Chat.Feedback")

        with subtest("Without proposals Evolve makes no generation but draws the adopted reply as a case"):
            assert evolve() == 0
            assert evolution("SELECT input, expected FROM eval_cases") == [{"input": "what do I drink", "expected": "ok"}]
            assert json.loads(audited("Evolution.Evolve")[-1][3]) == {"cases": 1, "accepted": [], "discarded": []}

        with subtest("Evolve commits the proposal that scores no lower than the current generation, discards the worse one, the malformed one and the one without its source, and leaves the switched-off layer's"):
            reply = [json.loads(row["body"]) for _, row in journal("SELECT body FROM entries WHERE kind = 'signal' ORDER BY id")][0]["entry"]
            good = propose("L1", "remember tea", memory("The user drinks tea", ("conversation", reply)))
            bad = propose("L1", "remember the bad answer", memory("ely-evolve-bad"))
            later = propose("L4", "remember coffee", memory("The user drinks coffee"))
            broken = propose("L1", "change a skill", {"target": "skill:a", "after": None})
            unsourced = propose("L1", "remember from nowhere", memory("The user hikes", ("conversation", "test")))
            assert evolve() == 2
            found = proposals()
            assert found[good][0] == "accepted" and found[good][1] == 1.0, found
            assert found[bad][0] == "discarded" and found[bad][1] < 0.9, found
            assert found[later] == ("pending", None) and found[broken] == ("discarded", None) and found[unsourced] == ("discarded", None), found
            assert memories() == [("The user drinks tea", 2)], memories()
            assert generations() == [(1, 0, "", False, 0.0, "past"), (2, 1, "remember tea", True, 1.0, "current")], generations()
            assert evolution("SELECT generation, layer, target, before FROM changes") == [{"generation": 2, "layer": "L1", "target": "memory:1", "before": None}]
            assert json.loads(audited("Evolution.Evolve")[-1][3]) == {"cases": 1, "accepted": [good], "discarded": [bad, broken, unsourced]}
            assert audited("evolution.commit") == [("org.example.Settings", "2", "allowed", "remember tea")], audited("evolution.commit")
            assert not machine.succeed("ls /ely/evolution").count("eval.sqlite")

        with subtest("Two proposals that each pass but score lower together make no generation, and both are discarded"):
            a = propose("L1", "pair a", memory("ely-pair-a"))
            b = propose("L1", "pair b", memory("ely-pair-b"))
            assert evolve() == 0
            found = proposals()
            assert found[a] == ("discarded", 1.0) and found[b] == ("discarded", 1.0), found
            assert [generation[-1] for generation in generations()] == ["past", "current"]
            assert memories() == [("The user drinks tea", 2)], memories()

        with subtest("Rollback restores an ancestor, and the undone generation can no longer be reached"):
            status, output = call("Settings", "Evolution", "Rollback", "t", "1")
            assert status == 0, output
            assert memories() == [], memories()
            assert [generation[-1] for generation in generations()] == ["current", "rolled_back"]
            status, output = call("Settings", "Evolution", "Rollback", "t", "2")
            assert status != 0 and "generation 2 is no ancestor of the current one" in output, output
            status, output = call("Settings", "Evolution", "Rollback", "t", "9")
            assert status != 0 and "no generation 9" in output, output
            assert [row[1:3] for row in audited("Evolution.Rollback")] == [("1", "allowed"), ("2", "allowed"), ("9", "allowed")], audited("Evolution.Rollback")

        with subtest("Switching L4 on lets its proposal through as a generation after the restored one"):
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L4", "true")
            assert status == 0, output
            status, output = call("Settings", "Evolution", "Layers")
            assert json.loads(output)["data"][0] == {"L1": True, "L2": False, "L3": True, "L4": True}, output
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L5", "true")
            assert status != 0 and "L5 is not one of L1 to L4" in output, output
            assert evolve() == 3
            assert generations()[-1][:3] == (3, 1, "remember coffee"), generations()
            assert memories() == [("The user drinks coffee", 3)], memories()

        with subtest("A layer switched off while a proposal of it is evaluated keeps that proposal and the next one of the layer pending"):
            first = propose("L1", "remember tea again", memory("The user drinks green tea"))
            second = propose("L1", "remember bread", memory("The user eats bread"))
            machine.succeed("touch ${hold}")
            machine.succeed(f"{as_app('Settings', 'busctl --system --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Evolve')} > /tmp/layer.out 2>&1 &")
            held(1)
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L1", "false")
            assert status == 0, output
            machine.succeed("rm ${hold}")
            machine.wait_until_succeeds("grep -qx 't 0' /tmp/layer.out")
            found = proposals()
            assert found[first] == ("pending", None) and found[second] == ("pending", None), found
            assert generations()[-1][:3] == (3, 1, "remember coffee"), generations()
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L1", "true")
            assert status == 0, output

        with subtest("Only evolution.manage evolves; the nightly timer runs Evolve as ely-evolve; elyd writes nothing outside /ely"):
            status, output = call("Viewer", "Evolution", "Evolve")
            assert status != 0 and "does not have the scope evolution.manage" in output, output
            assert audited("Evolution.Evolve")[-1][:3] == ("org.example.Viewer", "", "denied"), audited("Evolution.Evolve")
            assert "ely-evolve.service" in machine.succeed("systemctl list-timers --all --no-legend ely-evolve.timer")
            machine.succeed("systemctl start ely-evolve.service")
            assert audited("Evolution.Evolve")[-1][:3] == ("ely-evolve", "4", "allowed"), audited("Evolution.Evolve")
            assert machine.succeed("systemctl show -P ProtectSystem elyd.service").strip() == "strict"
            assert machine.succeed("systemctl show -P ReadWritePaths elyd.service").strip() == "/ely"

        with subtest("A wipe while the first of two evaluations is under way stops the evolution as cancelled"):
            for session, text in [("s2", "what do I read"), ("s3", "where do I walk")]:
                _, result = chat(session, text, "adopted")
                assert result == "ok", result
            propose("L1", "remember walks", memory("The user walks"))
            machine.succeed("touch ${hold}")
            machine.succeed(f"{as_app('Settings', 'busctl --system --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Evolve')} > /tmp/evolve.out 2>&1 &")
            held(2)
            status, output = call("Settings", "Evolution", "Wipe")
            assert status == 0, output
            machine.succeed("rm ${hold}")
            machine.wait_until_succeeds("grep -q cancelled /tmp/evolve.out")
            details = [json.loads(row[3]) for row in audited("Evolution.Evolve")]
            assert len(details) == 1 and list(details[0]) == ["error"] and "cancelled" in details[0]["error"], details
            assert evolution("SELECT COUNT(*) AS n FROM proposals") == [{"n": 0}]
            machine.fail("ls /ely/evolution/eval.sqlite")

        with subtest("An evaluation that fails after a wipe still ends the evolution as cancelled"):
            _, result = chat("s4", "ely-evolve-fail what do I play", "adopted")
            assert result == "ok", result
            propose("L1", "remember chess", memory("The user plays chess"))
            machine.succeed("touch ${hold}")
            machine.succeed(f"{as_app('Settings', 'busctl --system --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Evolve')} > /tmp/failed.out 2>&1 &")
            held(3)
            status, output = call("Settings", "Evolution", "Wipe")
            assert status == 0, output
            machine.succeed("rm ${hold}")
            machine.wait_until_succeeds("grep -q cancelled /tmp/failed.out")
            details = [json.loads(row[3]) for row in audited("Evolution.Evolve")]
            assert len(details) == 1 and list(details[0]) == ["error"] and "cancelled" in details[0]["error"], details

        with subtest("A turn's own words become one pending L1 proposal from its user entry, which Evolve commits; a kept memory is not proposed again, the newer of two memories that say the same is proposed for deletion, and nothing is drawn while L1 is off"):
            _, result = chat("s5", "ely-remember-tea what goes with it", "adopted")
            assert result == "ok", result
            machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'proposed memories \\[[0-9]+\\] of 2 drawn'")
            machine.succeed("journalctl --no-pager -o cat -u llama-cpp.service --grep 'answered a memories request for \"ely-remember-tea what goes with it\" with 2$'")
            user = [f"{date}/{row['id']}" for date, row in journal("SELECT id FROM entries WHERE kind = 'user' AND session = 's5'")]
            drawn = [json.loads(row["body"]) for row in evolution("SELECT body FROM proposals WHERE status = 'pending' AND layer = 'L1'")]
            assert drawn == [{"summary": "The user drinks tea", "changes": [{"target": "memory", "after": {"kind": "preference", "scope": "personal", "text": "The user drinks tea", "source_kind": "conversation", "source_ref": user[0]}}]}], (drawn, user)
            generation = evolve()
            assert memories() == [("The user drinks tea", generation)], memories()
            _, result = chat("s6", "ely-remember-tea and with cake", "adopted")
            assert result == "ok", result
            machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'proposed memories \\[\\] of 2 drawn'")
            status, output = call("Notes", "Memory", "Add", "sss", "personal", "preference", "'the user DRINKS TEA'")
            assert status == 0, output
            added = json.loads(output)["data"][0]
            assert evolve() == generation + 1
            assert memories() == [("The user drinks tea", generation)], memories()
            deleted = [(json.loads(row["body"]), row["status"]) for row in evolution("SELECT body, status FROM proposals WHERE instr(body, 'DRINKS TEA') > 0")]
            assert deleted == [({"summary": "the user DRINKS TEA", "changes": [{"target": f"memory:{added}", "after": None}]}, "accepted")], deleted
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L1", "false")
            assert status == 0, output
            _, result = chat("s7", "ely-remember-tea once more", "adopted")
            assert result == "ok", result
            machine.wait_until_succeeds("journalctl --no-pager -o cat -u elyd.service --grep 'L1 is off; no memories are drawn'")
            assert evolution("SELECT COUNT(*) AS n FROM proposals WHERE status = 'pending'") == [{"n": 0}]

        with subtest("With L2 on after the wipe, Evolve commits the profile the journal gives: local replies to easy questions adopted, the hours of the turns"):
            profile = {row["key"]: row["value"] for row in evolution("SELECT key, value FROM profile")}
            assert json.loads(profile.pop("route")) == {"easy": {"local": 1.0}}, profile
            hours = [int(hour) for hour in profile.pop("hours").split(",")]
            assert profile == {} and 1 <= len(hours) <= 3 and all(0 <= hour < 24 for hour in hours), (profile, hours)

        def last_reply(model):
            machine.wait_until_succeeds(f"journalctl --no-pager -o cat -u llama-cpp.service --grep 'streamed a reply with' | tail -1 | grep -qx 'streamed a reply with {model}'")

        with subtest("L4: a proposal activating a LoRA adapter of the chat model is evaluated with its preset section and becomes a generation that turns then name; a worse adapter and one of another model are discarded; a rollback goes back to the chat model"):
            declared = json.loads(machine.succeed("cat /etc/ely/models.json"))
            chat_model, embedding = declared["chat"]["sha256"], declared["embedding"]["sha256"]
            assert machine.succeed("stat -c '%a %U %G' /ely/models/models.ini").split() == ["640", "elyd", "ely-inference"]
            adapters = {}
            for name, base in [("good", chat_model), ("bad", chat_model), ("other", embedding)]:
                sha256 = hashlib.sha256(f"{name} adapter".encode()).hexdigest()
                adapters[name] = sha256
                machine.succeed(f"printf '{name} adapter' | runuser -u elyd -- tee /ely/models/{sha256}.gguf > /dev/null")
                rows("/ely/models/models.sqlite", f"INSERT INTO models VALUES ('{sha256}', '{sha256}.gguf', 'lora', '{name}', '{base}', 11, 'Apache-2.0', 0, 1)")
            machine.succeed("systemctl restart elyd.service")
            machine.wait_for_unit("elyd.service")
            machine.wait_for_file("${nodes.machine.ely.ai.socket}")
            preset = machine.succeed("cat /ely/models/models.ini")
            for name in ["good", "bad"]:
                assert f"[{chat_model}-{adapters[name]}]\nmodel = /ely/models/{chat_model}.gguf\nlora = /ely/models/{adapters[name]}.gguf\n" in preset, preset
            assert adapters["other"] not in preset, preset
            machine.succeed(f"echo {chat_model}-{adapters['bad']} > /run/ely-inference/bad-models")
            status, output = call("Settings", "Evolution", "SetLayer", "sb", "L4", "true")
            assert status == 0, output
            activate = lambda name: {"target": f"model:{adapters[name]}", "after": {"active": True}}
            good = propose("L4", "good adapter", activate("good"))
            bad = propose("L4", "bad adapter", activate("bad"))
            other = propose("L4", "other adapter", activate("other"))
            before = next(generation[0] for generation in generations() if generation[5] == "current")
            made = evolve()
            found = proposals()
            assert found[good][0] == "accepted" and found[bad][0] == "discarded" and found[other] == ("discarded", None), found
            assert generations()[-1][:3] == (made, before, "good adapter"), generations()
            assert evolution(f"SELECT target, before, after FROM changes WHERE generation = {made}") == [{"target": f"model:{adapters['good']}", "before": '{"active":false}', "after": '{"active":true}'}]
            assert rows("/ely/models/models.sqlite", "SELECT sha256 FROM active WHERE role = 'lora'") == [{"sha256": adapters["good"]}]
            machine.succeed(f"journalctl --no-pager -o cat -u llama-cpp.service --grep 'evaluated with {chat_model}-{adapters['good']}'")
            chat("s9", "hello again", "adopted")
            last_reply(f"{chat_model}-{adapters['good']}")
            status, output = call("Settings", "Evolution", "Rollback", "t", str(before))
            assert status == 0, output
            assert rows("/ely/models/models.sqlite", "SELECT sha256 FROM active WHERE role = 'lora'") == []
            chat("s9", "and once more", "adopted")
            last_reply(chat_model)
      '';
  }
else
  null
