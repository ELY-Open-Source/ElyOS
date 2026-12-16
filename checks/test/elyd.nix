# elyd (PRD 2.2, T47, T48): it runs as elyd and alone may own org.elyos.Ely, answers the owner's applications that hold the scope, denies other applications, the unknown one and other users, writes every call to the audit and serves it back, and refuses to start beside a stray entry in /ely; it keeps the local models under their digests, and the inference service in the capped slice answers only elyd and is killed with its models under memory pressure.
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "elyd";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, ... }:
      {
        imports = [ self.nixosModules.default ];
        ely.kernel.enable = true;
        virtualisation.memorySize = 2048;
        ely.ai = {
          enable = true;
          owner = "ely";
          # Small fixed models (TASKS.md D32): the replies are not checked, only that they come.
          models = {
            chat = {
              name = "SmolLM2-135M-Instruct Q2_K";
              license = "Apache-2.0";
              file = pkgs.fetchurl {
                url = "https://huggingface.co/unsloth/SmolLM2-135M-Instruct-GGUF/resolve/9e6855bc4be717fca1ef21360a1db4b29d5c559a/SmolLM2-135M-Instruct-Q2_K.gguf";
                hash = "sha256-xT/mYmxxZev9jeXbIu3D9xm4E9oAHmYrxctFPyVAoHY=";
              };
            };
            embedding = {
              name = "all-MiniLM-L6-v2 Q8_0";
              license = "Apache-2.0";
              file = pkgs.fetchurl {
                url = "https://huggingface.co/second-state/All-MiniLM-L6-v2-Embedding-GGUF/resolve/544f204f2eaa2d71361ffc74d6df7170285b286a/all-MiniLM-L6-v2-Q8_0.gguf";
                hash = "sha256-JjIVw8rdbhZ0B0GnYkq0y7bI53doi9UzHs+/VoHC+O0=";
              };
              dim = 384;
            };
          };
          apps = {
            "org.example.Audit-viewer".scopes = [ "audit.read" ];
            ely-shell.scopes = [ "audit.read" ];
            "org.example.Other".scopes = [ "chat" ];
            # Granted here so the test shows unknown gets nothing anyway.
            unknown.scopes = [ "audit.read" ];
          };
        };
        environment.systemPackages = [
          pkgs.dbus
          pkgs.sqlite
          pkgs.curl
        ];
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
    testScript =
      { nodes, ... }:
      let
        inherit (nodes.machine.ely) ai kernel;
      in
      ''
        import json
        import shlex

        machine.wait_for_unit("elyd.service")
        for user in ("ely", "guest"):
            machine.wait_for_unit(f"user@{machine.succeed(f'id -u {user}').strip()}.service")

        FOREVER = 2**63 - 1
        VIEWER = r"app-ely-org.example.Audit\x2dviewer-0000001f.service"
        SLICE = "${kernel.inferenceSlice}.slice"
        SOCKET = "${ai.socket}"
        DECLARED = json.loads(machine.succeed("cat /etc/ely/models.json"))

        def as_unit(user, unit, command):
            uid = machine.succeed(f"id -u {user}").strip()
            return f"runuser -u {user} -- env XDG_RUNTIME_DIR=/run/user/{uid} systemd-run --user --wait --pipe --quiet --collect '--unit={unit}' {command}"

        def query(user, unit, app="", action=""):
            output = machine.succeed(as_unit(user, unit, f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Audit Query xxssu 0 {FOREVER} '{app}' '{action}' 1000"))
            return [tuple(row) for row in json.loads(output)["data"][0]]

        def infer(user, path, body):
            return machine.execute(f"runuser -u {user} -- curl -sS --fail --unix-socket {SOCKET} http://localhost{path} -H 'Content-Type: application/json' -d '{json.dumps(body)}' 2>&1")

        def wait_for_inference():
            machine.wait_until_succeeds(f"runuser -u elyd -- curl -sS --fail --unix-socket {SOCKET} http://localhost/health")

        def chat(user):
            return infer(user, "/v1/chat/completions", {"model": DECLARED["chat"]["sha256"], "messages": [{"role": "user", "content": "Hi"}], "max_tokens": 8})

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

        with subtest("elyd keeps each declared model in /ely/models under the digest of its content and makes it active"):
            rows = machine.succeed("sqlite3 -separator ' ' /ely/models/models.sqlite 'SELECT active.role, sha256, file FROM active JOIN models USING (sha256) ORDER BY active.role'").split("\n")
            active = [row.split() for row in rows if row]
            assert [role for role, _, _ in active] == ["chat", "embedding"], active
            for role, sha256, file in active:
                digest = machine.succeed(f"sha256sum /ely/models/{file}").split()[0]
                assert file == f"{digest}.gguf" and sha256 == digest == DECLARED[role]["sha256"], (role, file, digest)
                assert machine.succeed(f"stat -c '%U %G %a' /ely/models/{file}").strip() == "elyd ely-inference 640", file

        with subtest(f"The inference service runs as ely-inference in {SLICE}, the slice ely.kernel caps"):
            values = dict(line.split("=", 1) for line in machine.succeed("systemctl show llama-cpp.service -p User -p ControlGroup").split())
            assert values == {"User": "ely-inference", "ControlGroup": f"/{SLICE}/llama-cpp.service"}, values
            weight = machine.succeed(f"cat /sys/fs/cgroup/{SLICE}/cpu.weight").strip()
            assert weight == "${
              toString nodes.machine.systemd.slices.${kernel.inferenceSlice}.sliceConfig.CPUWeight
            }", weight
            assert machine.succeed(f"systemctl show -P ManagedOOMMemoryPressure {SLICE}").strip() == "kill"

        with subtest("Only elyd reaches the inference service, whose model children listen only in its own network namespace; it replies and gives embeddings of the declared length"):
            wait_for_inference()
            status, output = chat("elyd")
            assert status == 0, output
            choices = json.loads(output)["choices"]
            assert len(choices) == 1 and isinstance(choices[0]["message"]["content"], str) and choices[0]["message"]["content"].strip(), choices
            status, output = infer("elyd", "/v1/embeddings", {"model": DECLARED["embedding"]["sha256"], "input": "Hi"})
            assert status == 0, output
            assert len(json.loads(output)["data"][0]["embedding"]) == DECLARED["embedding"]["dim"], output
            status, output = chat("ely")
            assert status == 7, (status, output)
            status, output = machine.execute(f"runuser -u ely -- stat {SOCKET} 2>&1")
            assert status != 0 and "Permission denied" in output, (status, output)
            procs = machine.succeed(f"cat /sys/fs/cgroup/{SLICE}/llama-cpp.service/cgroup.procs").split()
            assert len(procs) >= 3, f"want the router and a child per model, got {procs}"
            namespaces = {machine.succeed(f"readlink /proc/{pid}/ns/net").strip() for pid in procs}
            assert len(namespaces) == 1 and machine.succeed("readlink /proc/1/ns/net").strip() not in namespaces, namespaces
            inside = machine.succeed(f"nsenter --net=/proc/{procs[0]}/ns/net ss -ltnpH")
            assert inside.count('"llama-server"') >= 2, inside
            outside = machine.succeed("ss -ltnpH")
            assert '"llama-server"' not in outside, outside

        with subtest("The vector tables take the embedding model's digest and dimensions"):
            for path, table in (("/ely/memory/memory.sqlite", "memories_vec"), ("/ely/memory/index.sqlite", "chunks_vec")):
                meta = machine.succeed(f"sqlite3 {path} \"SELECT value FROM meta WHERE key IN ('embedding_dim', 'embedding_model') ORDER BY key\"").split()
                assert meta == [str(DECLARED["embedding"]["dim"]), DECLARED["embedding"]["sha256"]], (path, meta)
                assert machine.succeed(f"sqlite3 {path} \"SELECT count(*) FROM sqlite_master WHERE name = '{table}'\"").strip() == "1", path

        with subtest("ely-inference reads the models and nothing else under /ely"):
            machine.succeed(f"runuser -u ely-inference -- cat /ely/models/{DECLARED['chat']['sha256']}.gguf > /dev/null")
            for path in ("/ely/journal", "/ely/memory/memory.sqlite", "/ely/intents", "/ely/skills", "/ely/evolution"):
                machine.succeed(f"test -e {path}")
                status, output = machine.execute(f"runuser -u ely-inference -- ls {path} 2>&1")
                assert status != 0 and "Permission denied" in output, (path, status, output)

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

        with subtest("Memory pressure in the slice makes systemd-oomd kill the inference service and its loaded models"):
            machine.succeed("systemctl start llama-cpp.service")
            wait_for_inference()
            status, output = chat("elyd")
            assert status == 0, output
            chat_file = f"/ely/models/{DECLARED['chat']['sha256']}.gguf"
            machine.succeed(f"pgrep -u ely-inference -f {chat_file}")
            machine.succeed(f"systemctl set-property --runtime {SLICE} MemoryHigh=8M")
            body = json.dumps({"model": DECLARED["chat"]["sha256"], "messages": [{"role": "user", "content": "Tell a story"}], "max_tokens": 64})
            load = f"while curl -sS --fail --unix-socket {SOCKET} http://localhost/v1/chat/completions -H 'Content-Type: application/json' -d {shlex.quote(body)} > /dev/null; do :; done"
            machine.succeed(f"systemd-run -E PATH --unit=ely-test-pressure -p User=elyd sh -c {shlex.quote(load)}")
            machine.wait_until_succeeds("journalctl -u llama-cpp.service | grep -F 'llama-cpp.service: systemd-oomd killed'", timeout=300)
            machine.wait_until_succeeds(f"journalctl -u systemd-oomd.service | grep -F 'Marked /{SLICE}/llama-cpp.service for killing due to memory pressure'")
            machine.wait_until_succeeds(f"code=0; pgrep -u ely-inference -f {chat_file} || code=$?; test $code -eq 1")
            machine.succeed(f"systemctl set-property --runtime {SLICE} MemoryHigh=${
              nodes.machine.systemd.slices.${kernel.inferenceSlice}.sliceConfig.MemoryHigh
            }")
      '';
  }
else
  null
