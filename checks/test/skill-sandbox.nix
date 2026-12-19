# Skill runs (PRD 1, 2.2, 2.4, T58, TASKS.md D61): Skills.Run hands a sealed system Skill to ely-agent, which runs the command in ely-skill-<run>.service under bubblewrap, Landlock and seccomp with the Skill's own UID, only the manifest's paths, programs and network, and a D-Bus proxy through which elyd grants only the manifest's memory categories and intents to skill:<name>:<run>; a program outside the manifest is refused and audited, and RunFinished brings the exit code and the output back to the caller.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
  clone =
    if pkgs.stdenv.hostPlatform.isx86_64 then
      56
    else if pkgs.stdenv.hostPlatform.isAarch64 then
      220
    else
      throw "skill-sandbox: no clone system call number for ${pkgs.stdenv.hostPlatform.system}";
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
    name = "skill-sandbox";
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
              "org.example.Skills".scopes = [ "skills.run" ];
              "org.example.Viewer".scopes = [ "audit.read" ];
              "org.example.Settings".scopes = [ "evolution.manage" ];
            };
          };
          skills = {
            directory = ./skills;
            enable = [
              "sandbox-probe"
              "net-probe"
            ];
          };
        };
        virtualisation.memorySize = 2048;
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        systemd.services.ely-test-listener = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${pkgs.python3.interpreter} -m http.server --bind 127.0.0.1 8091";
        };
        environment.systemPackages = [
          pkgs.btrfs-progs
          pkgs.perl
          pkgs.sqlite
          run
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript = ''
      import hashlib
      import json
      import shlex

      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("user@1000.service")
      machine.wait_for_unit("ely-test-listener.service")
      machine.wait_until_succeeds("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'registered with elyd'")
      FOREVER = 2**63 - 1
      HOME = "/home/alice"
      WORK = f"{HOME}/work"
      OUT = f"{HOME}/out"
      units = iter(f"{n:08x}" for n in range(1, 1000))

      def as_app(app, command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --expand-environment=no --unit=app-ely-org.example.{app}-{next(units)} {command}"

      def run_command(skill, command, cwd=WORK):
          return as_app("Skills", f"ely-test-run {skill} {shlex.quote(json.dumps(command))} {cwd}")

      def started(skill, command, cwd=WORK):
          status, output = machine.execute(run_command(skill, command, cwd))
          return status, json.loads(output.splitlines()[-1])

      def ran(skill, command, cwd=WORK):
          status, result = started(skill, command, cwd)
          assert status == 0, (command, result)
          return result

      def probe(script):
          return ran("sandbox-probe", ["bash", "-c", script])

      def query(action):
          output = machine.succeed(as_app("Viewer", f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Audit Query xxssu 0 {FOREVER} \"\" \"{action}\" 1000"))
          return [tuple(row) for row in json.loads(output)["data"][0]]

      # A run's skill_run entry and the signal that names it (docs/ely-data.md section 4); the journal is one shard a day.
      def journaled(run):
          shards = sorted(machine.succeed("ls /ely/journal/*.sqlite").split())
          sql = "SELECT id, kind, app, body FROM entries WHERE kind IN ('skill_run', 'signal') ORDER BY id"
          found = [(shard.removeprefix("/ely/journal/").removesuffix(".sqlite"), row) for shard in shards for row in json.loads(machine.succeed(f"sqlite3 -cmd '.timeout 5000' -json {shard} {shlex.quote(sql)}") or "[]")]
          entry = [(f"{date}/{row['id']}", row) for date, row in found if row["kind"] == "skill_run" and json.loads(row["body"])["run"] == run]
          assert len(entry) == 1 and entry[0][1]["app"] == "org.example.Skills", entry
          signals = [json.loads(row["body"]) for _, row in found if row["kind"] == "signal" and json.loads(row["body"])["entry"] == entry[0][0]]
          assert len(signals) == 1, signals
          return json.loads(entry[0][1]["body"]), signals[0]["signal"]

      def user_systemctl(command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemctl --user {command}"

      # A run that waits, without spinning, until the test creates its stop file.
      def long_run(n):
          stop, out = f"{OUT}/stop-{n}", f"/tmp/long-{n}.out"
          script = f"exec 3<> <(:); until [ -e {stop} ]; do read -t 0.2 -u 3; done; echo stopped"
          machine.execute(f"{run_command('sandbox-probe', ['bash', '-c', script])} > {out} 2>&1 &")
          machine.wait_until_succeeds(f"grep -q run {out}")
          run = json.loads(machine.succeed(f"head -n 1 {out}"))["run"]
          machine.wait_until_succeeds(user_systemctl(f"is-active ely-skill-{run}.service"))
          return run, stop, out

      def long_result(out):
          machine.wait_until_succeeds(f"test $(wc -l < {out}) -ge 2")
          return json.loads(machine.succeed(f"tail -n 1 {out}"))

      def uid(skill):
          return 100000 + int.from_bytes(hashlib.sha256(skill.encode()).digest()[:4], "big") % 900000

      with subtest("The Skills are sealed from a read-only Btrfs store, as in system-skills, and elyd lists them"):
          skills = json.loads(machine.succeed("cat /etc/ely/skills.json"))
          machine.succeed("truncate -s 256M /var/store.img", "mkfs.btrfs -q /var/store.img", "mkdir /var/store", "mount -o loop /var/store.img /var/store")
          for declared in skills.values():
              backing = "/var/store/" + declared["path"].removeprefix("/nix/store/")
              machine.succeed(f"cp -a {declared['path']} /var/store/", f"mount --bind {backing} {declared['path']}", f"mount -o remount,bind,ro {declared['path']}")
          machine.succeed("systemctl restart ely-skills-verity.service")
          listed = json.loads(machine.succeed(as_app("Skills", "busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Skills List")))["data"][0]
          assert sorted(row[0] for row in listed) == ["net-probe", "sandbox-probe"], listed
          machine.succeed(f"runuser -u alice -- mkdir -p {WORK} {OUT} {HOME}/secret", f"runuser -u alice -- sh -c 'echo first-line > {WORK}/notes.txt'")

      with subtest("A Skill's script runs in its own unit as its own UID, reads the working directory, writes files.write, and RunFinished brings its exit code and output"):
          result = ran("sandbox-probe", ["scripts/notes", OUT])
          assert result["exit"] == 0 and result["output"] == "read: first-line\n", result
          assert machine.succeed(f"cat {OUT}/copied.txt") == "first-line\n"
          assert machine.succeed(f"stat -c %U {OUT}/copied.txt").strip() == "alice"
          machine.succeed(f"journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'run {result['run']} of sandbox-probe'")
          assert probe("echo $UID")["output"] == f"{uid('sandbox-probe')}\n"
          assert probe("exit 7")["exit"] == 7
          rows = [row for row in query("Skills.Run") if json.loads(row[5])["run"] == result["run"]]
          assert [(row[1], row[3], row[4]) for row in rows] == [("org.example.Skills", "sandbox-probe", "allowed")] * 2, rows
          handed = {"run": result["run"], "input": json.dumps(["scripts/notes", OUT]), "cwd": WORK}
          assert [json.loads(row[5]) for row in rows] == [handed, handed | {"exit": 0}], rows
          assert journaled(result["run"]) == ({"run": result["run"], "skill": "sandbox-probe"} | handed | {"exit": 0}, "succeeded")
          assert journaled(probe("exit 7")["run"])[1] == "failed"

      with subtest("Only the manifest's programs run: a file in files.write and another file of the closure are denied, and the command line reaches the sandbox unexpanded"):
          tool = "#!/bin/bash\necho ran\n"
          machine.succeed(f"runuser -u alice -- sh -c {shlex.quote(f'printf {shlex.quote(tool)} > {OUT}/tool && chmod +x {OUT}/tool')}")
          output = probe(f"{OUT}/tool; echo status=$?")["output"]
          assert "Permission denied" in output and "status=126" in output and "ran" not in output, output
          agent = machine.succeed(user_systemctl("show -P ExecStart ely-agent.service"))
          elyd = agent[agent.index("/nix/store/"):agent.index("/bin/ely-agent")]
          output = probe(f"{elyd}/bin/elyd; echo status=$?")["output"]
          assert "Permission denied" in output and "status=126" in output, output
          literal = "$" + "{HOME}"
          output = probe(f"printf %s {shlex.quote(literal)}")["output"]
          assert output == literal, output

      with subtest("A working directory under /tmp that the manifest grants stays visible over the sandbox's /tmp"):
          machine.succeed("runuser -u alice -- mkdir /tmp/project", "runuser -u alice -- sh -c 'echo first-line > /tmp/project/notes.txt'")
          result = ran("sandbox-probe", ["bash", "-c", "read -r line < notes.txt; echo $line"], cwd="/tmp/project")
          assert result["exit"] == 0 and result["output"] == "first-line\n", result

      with subtest("The sandbox holds only the manifest's paths and programs: the working directory is read-only, other paths are missing, Landlock denies writes elsewhere, and seccomp denies new namespaces"):
          output = probe(f"echo x > {WORK}/written; echo x > /dev/shm/written; test -e {HOME}/secret || echo no-secret; test -e /etc/passwd || echo no-passwd; type -P cat || echo no-cat; unshare -U true; echo x > /tmp/written && echo tmp-written")["output"]
          assert f"{WORK}/written: Read-only file system" in output, output
          assert "/dev/shm/written: Permission denied" in output, output
          assert "no-secret" in output and "no-passwd" in output and "no-cat" in output, output
          assert "unshare failed: Operation not permitted" in output, output
          assert "tmp-written" in output, output
          machine.fail(f"test -e {WORK}/written")
          cloning = "my $r = syscall(${toString clone}, 0x10000000 | 17, 0, 0, 0, 0); exit 0 if $r == 0; print $r < 0 ? \"clone: $!\\n\" : \"cloned\\n\"; $r = syscall(435, 0, 0); print $r < 0 ? \"clone3: $!\\n\" : \"cloned3\\n\";"
          output = ran("sandbox-probe", ["perl", "-e", cloning])["output"]
          assert output == "clone: Operation not permitted\nclone3: Function not implemented\n", output

      with subtest("Without network in the manifest the run has no network; with it the run reaches the machine's own listener"):
          connect = "exec 3<>/dev/tcp/127.0.0.1/8091 && echo connected"
          assert "connected" not in probe(connect)["output"]
          assert ran("net-probe", ["bash", "-c", connect])["output"] == "connected\n"

      with subtest("A program outside the manifest is asked for, refused and audited, and the run ends with 126"):
          result = ran("sandbox-probe", ["cat", f"{WORK}/notes.txt"])
          assert result["exit"] == 126 and "first-line" not in result["output"], result
          rows = [row for row in query("Agent.RequestPermission") if json.loads(row[5])["run"] == result["run"]]
          assert [(row[1], row[3], row[4], json.loads(row[5])["permission"]) for row in rows] == [("ely-agent", "sandbox-probe", "refused", "programs:cat")], rows

      with subtest("Through the proxy the run reaches only org.elyos.Ely, and elyd grants it only the manifest's memory category and intents as skill:sandbox-probe:<run>"):
          call = "busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely"
          result = probe(f"{call}.Memory List suu terminal 0 10 && echo memory-ok; {call}.Intents List as 0 && echo intents-ok; {call}.Memory List suu chat 0 10; {call}.Audit Query xxssu 0 1 \"\" \"\" 1; busctl --system call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.DBus.Peer Ping || echo no-systemd")
          output = result["output"]
          assert "memory-ok" in output and "intents-ok" in output, output
          assert "does not have the scope memory.read:chat" in output and "does not have the scope audit.read" in output, output
          assert "no-systemd" in output, output
          app = f"skill:sandbox-probe:{result['run']}"
          decisions = [(row[1], row[2], row[4]) for row in query("") if row[1] == app]
          assert decisions == [(app, "Memory.List", "allowed"), (app, "Intents.List", "allowed"), (app, "Memory.List", "denied"), (app, "Audit.Query", "denied")], decisions

      with subtest("Output past 64 KiB is cut at a character, a NUL becomes U+FFFD, and a script outside scripts/ does not start"):
          result = probe("for ((i = 0; i < 70000; i++)); do printf x; done")
          assert result["exit"] == 0 and result["output"] == "x" * 65536, (result["exit"], len(result["output"]))
          result = probe("for ((i = 0; i < 65535; i++)); do printf x; done; printf '\\303\\251'")
          assert result["output"] == "x" * 65535, len(result["output"].encode())
          assert probe("printf 'a\\0b'")["output"] == "a\ufffdb"
          result = ran("sandbox-probe", ["scripts/../SKILL.md"])
          assert result["exit"] == 125 and "is not a script of sandbox-probe" in result["output"], result

      with subtest("A working directory the owner cannot enter, and a sandbox that cannot be set up, end the run with 125"):
          machine.succeed(f"runuser -u alice -- mkdir -m 0600 {HOME}/closed")
          result = ran("sandbox-probe", ["bash", "-c", "exit 1"], cwd=f"{HOME}/closed")
          assert result["exit"] == 125 and f"the owner cannot enter {HOME}/closed" in result["output"], result
          machine.succeed(f"mv {OUT} {OUT}.away")
          result = probe("exit 1")
          machine.succeed(f"mv {OUT}.away {OUT}")
          assert result["exit"] == 125, result

      with subtest("A run under way ends only by the ely-agent that took it, and both RunDone calls are audited"):
          run, stop, out = long_run(1)
          status, output = machine.execute(as_app("Skills", f"busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Agent RunDone sis {run} 0 forged 2>&1"))
          assert status != 0 and f"was not handed run {run}" in output, output
          machine.succeed(f"runuser -u alice -- touch {stop}")
          assert long_result(out) == {"run": run, "exit": 0, "output": "stopped\n"}
          rows = [(row[1], row[4], row[5]) for row in query("Agent.RunDone") if row[3] == run]
          assert rows == [("org.example.Skills", "denied", ""), ("ely-agent", "allowed", "0")], rows

      with subtest("When ely-agent stops, its run's unit stops with it, elyd ends the run with -1 and audits it, and the next ely-agent removes what the run left"):
          run, stop, out = long_run(2)
          assert machine.succeed(user_systemctl(f"show -P Description ely-skill-{run}.service")) == f"Skill run {run}\n"
          machine.succeed(f"test -d /run/user/1000/ely-skills/{run}")
          machine.succeed(user_systemctl("stop ely-agent.service"))
          assert long_result(out) == {"run": run, "exit": -1, "output": "ely-agent left the bus"}
          machine.wait_until_fails(user_systemctl(f"is-active ely-skill-{run}.service"))
          rows = [json.loads(row[5]) for row in query("Skills.Run") if json.loads(row[5])["run"] == run]
          assert [row.get("exit") for row in rows] == [None, -1], rows
          machine.succeed(f"test -d /run/user/1000/ely-skills/{run}")
          machine.succeed(user_systemctl("start ely-agent.service"))
          machine.wait_until_succeeds(run_command("sandbox-probe", ["bash", "-c", "true"]))
          machine.fail(f"test -e /run/user/1000/ely-skills/{run}")
          machine.succeed("journalctl --no-pager -o cat _SYSTEMD_USER_UNIT=ely-agent.service --grep 'removed what earlier runs left'")

      with subtest("Evolution.Wipe cancels a run under way, its later RunDone is denied, and the new audit holds nothing of its input"):
          run, stop, out = long_run(3)
          machine.succeed(as_app("Settings", "busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Wipe"))
          assert long_result(out) == {"run": run, "exit": -1, "output": "cancelled"}
          machine.succeed(f"runuser -u alice -- touch {stop}")
          machine.wait_until_succeeds(f"journalctl --no-pager -o cat -u elyd.service --grep 'was not handed run {run}'")
          rows = query("")
          assert not [row for row in rows if row[2] == "Skills.Run" or stop in row[5]], rows

      with subtest("After elyd restarts, ely-agent registers again and runs go on"):
          machine.succeed("systemctl restart elyd.service")
          machine.wait_until_succeeds(run_command("sandbox-probe", ["bash", "-c", "true"]))

      with subtest("With the registered ely-agent off the bus Run fails, and the failure is audited"):
          machine.succeed(user_systemctl("stop ely-agent.service"))
          status, result = started("sandbox-probe", ["bash", "-c", "true"])
          assert status == 3 and result["error"] == "org.elyos.Ely.Error.Failed" and "ely-agent left the bus before run" in result["message"], result
          detail = json.loads(query("Skills.Run")[-1][5])
          assert detail["input"] == json.dumps(["bash", "-c", "true"]) and "ely-agent left the bus before run" in detail["error"], detail
    '';
  }
else
  null
