# MCP (PRD 2.3, T65, TASKS.md D69): /etc/ely/mcp.json lists elyd's server ely and every server ely.mcp.servers declares; an MCP client starts ely-mcp from it, lists the ten tools and calls each, with the scopes of the client's own application ID: elyd's errors come back as tool results, bad arguments and unknown tools as JSON-RPC errors, and skill_run waits for the run's end.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
  client =
    pkgs.writers.writePython3Bin "ely-test-mcp"
      {
        flakeIgnore = [ "E501" ];
      }
      ''
        import json
        import subprocess
        import sys

        name, calls = sys.argv[1], json.loads(sys.argv[2])
        with open("/etc/ely/mcp.json") as registry:
            server = json.load(registry)["mcpServers"][name]
        process = subprocess.Popen([server["command"], *server["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


        def send(message):
            process.stdin.write(json.dumps(message) + "\n")
            process.stdin.flush()


        def request(id, method, params):
            send({"jsonrpc": "2.0", "id": id, "method": method, "params": params})
            while True:
                message = json.loads(process.stdout.readline())
                if message.get("id") == id:
                    return message


        replies = [request(0, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "ely-test-mcp", "version": "1"}})]
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        replies += [request(n, method, params) for n, (method, params) in enumerate(calls, 1)]
        process.stdin.close()
        print(json.dumps({"replies": replies, "exit": process.wait()}))
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "mcp";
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
            apps = {
              "org.example.Agent".scopes = [
                "memory.read:work"
                "memory.write:work"
                "intents.read"
                "intents.write"
                "skills.run"
              ];
              "org.example.Viewer".scopes = [ "audit.read" ];
            };
          };
          mcp.servers.example = {
            command = "/run/current-system/sw/bin/example-mcp";
            args = [ "--stdio" ];
          };
          skills = {
            directory = ./skills;
            enable = [ "net-probe" ];
          };
        };
        virtualisation.memorySize = 2048;
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        environment.systemPackages = [
          pkgs.btrfs-progs
          client
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript =
      { nodes, ... }:
      ''
        import json
        import shlex

        machine.wait_for_unit("elyd.service")
        machine.wait_for_file("${nodes.machine.ely.ai.socket}")
        machine.wait_for_unit("user@1000.service")
        machine.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'registered with elyd'")
        FOREVER = 2**63 - 1
        TOOLS = ["memory_search", "memory_add", "memory_edit", "memory_forget", "intents_list", "intents_current", "intent_add", "intent_update", "skills_list", "skill_run"]
        units = iter(f"{n:08x}" for n in range(1, 1000))

        def as_app(app, command):
            return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --expand-environment=no --unit=app-ely-org.example.{app}-{next(units)} {command}"

        # The replies to initialize and to each call, in order; the server exits 0 once the client closes its stdin.
        def session(app, calls):
            result = json.loads(machine.succeed(as_app(app, f"ely-test-mcp ely {shlex.quote(json.dumps(calls))}")))
            assert result["exit"] == 0, result
            return result["replies"]

        def tool(name, arguments):
            return ["tools/call", {"name": name, "arguments": arguments}]

        def done(reply):
            result = reply["result"]
            assert result["isError"] is False and json.loads(result["content"][0]["text"]) == result["structuredContent"], reply
            return result["structuredContent"]

        def failed(reply):
            result = reply["result"]
            assert result["isError"] is True and len(result["content"]) == 1, reply
            return result["content"][0]["text"]

        def calls(app, *called):
            return session(app, list(called))[1:]

        def audited(action):
            output = machine.succeed(as_app("Viewer", f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Audit Query xxssu 0 {FOREVER} \"\" \"{action}\" 1000"))
            return [(row[1], row[4]) for row in json.loads(output)["data"][0]]

        with subtest("The registry lists elyd's server ely and the declared one"):
            registry = json.loads(machine.succeed("cat /etc/ely/mcp.json"))
            ely = registry["mcpServers"]["ely"]
            assert registry == {"mcpServers": {"ely": {"command": ely["command"], "args": []}, "example": {"command": "/run/current-system/sw/bin/example-mcp", "args": ["--stdio"]}}}, registry
            assert ely["command"].startswith("/nix/store/") and ely["command"].endswith("/bin/ely-mcp"), ely
            machine.succeed(f"test -x {ely['command']}")

        with subtest("A client initializes the server and lists the ten tools, each with an object schema"):
            initialized, listed = session("Agent", [["tools/list", {}]])
            assert initialized["result"]["serverInfo"]["name"] == "ely" and "tools" in initialized["result"]["capabilities"], initialized
            tools = listed["result"]["tools"]
            assert [t["name"] for t in tools] == TOOLS, tools
            assert all(t["inputSchema"]["type"] == "object" and t["description"] for t in tools), tools

        with subtest("The memory tools add, find, edit and forget a memory of a category the client's application may write, and elyd audits the client's application ID"):
            added = done(calls("Agent", tool("memory_add", {"scope": "work", "kind": "fact", "text": "the report is due on Friday"}))[0])
            memory = added["id"]
            found = done(calls("Agent", tool("memory_search", {"query": "report", "limit": 5}))[0])["hits"]
            assert [(hit["id"], hit["scope"], hit["kind"], hit["text"]) for hit in found] == [(memory, "work", "fact", "the report is due on Friday")], found
            edited, after = calls("Agent", tool("memory_edit", {"id": memory, "text": "the report is due on Monday"}), tool("memory_search", {"query": "report", "scopes": ["work"], "limit": 5}))
            assert done(edited) == {}
            assert [hit["text"] for hit in done(after)["hits"]] == ["the report is due on Monday"], after
            forgot, gone = calls("Agent", tool("memory_forget", {"id": memory}), tool("memory_search", {"query": "report", "limit": 5}))
            assert done(forgot) == {} and done(gone) == {"hits": []}, (forgot, gone)
            assert ("org.example.Agent", "allowed") in audited("Memory.Add"), audited("Memory.Add")

        with subtest("The intent tools add an intent, list it, rewrite it and make it current"):
            intent = done(calls("Agent", tool("intent_add", {"title": "write the report"}))[0])["id"]
            listed, current = calls("Agent", tool("intents_list", {}), tool("intents_current", {}))
            assert [(i["id"], i["title"], i["status"], i["detail"], i["due"]) for i in done(listed)["intents"]] == [(intent, "write the report", "open", "", 0)], listed
            assert done(current) == {"id": 0}, current
            updated, doing, current = calls(
                "Agent",
                tool("intent_update", {"id": intent, "title": "write the report", "detail": "for Monday", "due": 1767225600000, "status": "doing"}),
                tool("intents_list", {"statuses": ["doing"]}),
                tool("intents_current", {}),
            )
            assert done(updated) == {}, updated
            assert [(i["id"], i["detail"], i["due"], i["status"]) for i in done(doing)["intents"]] == [(intent, "for Monday", 1767225600000, "doing")], doing
            assert done(current) == {"id": intent}, current

        with subtest("With the Skill sealed, skills_list lists it and skill_run returns the run's exit code and output once it ends"):
            skills = json.loads(machine.succeed("cat /etc/ely/skills.json"))
            machine.succeed("truncate -s 256M /var/store.img", "mkfs.btrfs -q /var/store.img", "mkdir /var/store", "mount -o loop /var/store.img /var/store")
            for declared in skills.values():
                backing = "/var/store/" + declared["path"].removeprefix("/nix/store/")
                machine.succeed(f"cp -a {declared['path']} /var/store/", f"mount --bind {backing} {declared['path']}", f"mount -o remount,bind,ro {declared['path']}")
            machine.succeed("systemctl restart ely-skills-verity.service")
            listed, ran, exited = calls(
                "Agent",
                tool("skills_list", {}),
                tool("skill_run", {"name": "net-probe", "input": ["bash", "-c", "echo ran"], "cwd": "/home/alice"}),
                tool("skill_run", {"name": "net-probe", "input": ["bash", "-c", "exit 3"], "cwd": "/home/alice"}),
            )
            assert done(listed) == {"skills": [{"name": "net-probe", "layer": "system", "state": "active", "firstRunConfirmed": True, "system": True}]}, listed
            ran = done(ran)
            assert len(ran["run"]) == 32 and (ran["exit"], ran["output"]) == (0, "ran\n"), ran
            exited = done(exited)
            assert exited["exit"] == 3 and exited["run"] != ran["run"], exited

        with subtest("elyd's errors are tool results, bad arguments and unknown tools JSON-RPC errors"):
            denied = calls("Other", tool("memory_search", {"query": "report", "limit": 5}), tool("intents_list", {}))
            assert all(failed(reply).startswith("org.elyos.Ely.Error.Denied: ") for reply in denied), denied
            missing, invalid, unknown_field, absent, unknown = calls(
                "Agent",
                tool("skill_run", {"name": "no-such-skill", "input": ["bash"], "cwd": "/home/alice"}),
                tool("memory_add", {"scope": "work", "kind": "fact", "text": ""}),
                tool("intents_list", {"statuses": [], "limit": 1}),
                tool("memory_add", {"scope": "work", "kind": "fact"}),
                tool("memory_delete", {"id": 1}),
            )
            assert failed(missing).startswith("org.elyos.Ely.Error.NotFound: "), missing
            assert failed(invalid).startswith("org.elyos.Ely.Error.Invalid: "), invalid
            for reply in (unknown_field, absent, unknown):
                assert reply["error"]["code"] == -32602, reply
            assert ("org.example.Other", "denied") in audited("Memory.Search"), audited("Memory.Search")
      '';
  }
else
  null
