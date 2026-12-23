# L4 training (PRD 3, T64a, TASKS.md D68 (4) to (6)): Evolve trains no LoRA adapter while L4 is off, with fewer evaluation cases than ely.ai.finetune.minCases or while a session is not idle; on AC power (a VM has no Mains supply) and idle it trains one with ely-finetune on the adopted replies, installs and records it for the chat model, writes its preset section, has llama-server read the presets again and proposes activating it, and llama-server loads it; a wipe deletes it and its preset section.
{ pkgs, self, ... }:
let
  turn = import ./lib/turn.nix { inherit pkgs; };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "finetune";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, ... }:
      {
        imports = [
          self.nixosModules.default
          { ely.ai.models.chat.base = import ./lib/chat-base.nix { inherit pkgs; }; }
        ];
        ely.kernel.enable = true;
        virtualisation = {
          memorySize = 4096;
          cores = 4;
        };
        ely.ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
          finetune.minCases = 3;
          apps = {
            "org.example.Notes".scopes = [ "chat" ];
            "org.example.Settings".scopes = [ "evolution.manage" ];
          };
        };
        # The tiny chat model would otherwise write until its context is full.
        services.llama-cpp.settings.n-predict = 16;
        environment.systemPackages = [
          pkgs.sqlite
          turn
        ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript = ''
      import json
      import shlex
      ${builtins.readFile ./lib/whole-output.py}

      units = iter(f"{n:08x}" for n in range(1, 100000))

      def as_app(app, command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{next(units)} {command}"

      def call(app, interface, method, *args):
          return machine.execute(as_app(app, f"busctl --system --json=short --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.{interface} {method} {' '.join(args)}") + " 2>&1")

      def evolve():
          status, output = call("Settings", "Evolution", "Evolve")
          assert status == 0, output

      def rows(path, sql):
          return json.loads(machine.succeed(f"runuser -u elyd -- sqlite3 -cmd '.timeout 5000' -json {path} {shlex.quote(sql)}") or "[]")

      def adopted(text):
          status, output = machine.execute(as_app("Notes", f"ely-test-turn s {shlex.quote(text)} adopted"))
          assert status == 0, output
          lines = [json.loads(line) for line in output.splitlines()]
          assert lines[1:] == [{"end": "Done"}, {"feedback": "ok"}], lines

      def logged(unit, line):
          return whole_output(machine, f"journalctl -b --no-pager -o cat -u {unit}").count(line)

      def untrained(reason):
          line = f"elyd: no LoRA adapter is trained: {reason}"
          seen = logged("elyd.service", line)
          evolve()
          assert logged("elyd.service", line) == seen + 1, reason

      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("llama-cpp.service")
      chat_model = json.loads(machine.succeed("cat /etc/ely/models.json"))["chat"]["sha256"]

      with subtest("Evolve trains nothing while L4 is off, with fewer cases than minCases, or while a session is not idle"):
          adopted("my favourite colour is teal")
          adopted("what is my favourite colour")
          untrained("L4 is off")
          status, output = call("Settings", "Evolution", "SetLayer", "sb", "L4", "true")
          assert status == 0, output
          untrained("2 evaluation cases, fewer than 3")
          adopted("which colour do I like")
          assert machine.succeed("busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager IdleHint") == "b true\n"
          machine.succeed("systemd-run --unit=ely-test-busy systemd-inhibit --what=idle --who=test --why=busy ${pkgs.coreutils}/bin/sleep infinity")
          machine.wait_until_succeeds("busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager IdleHint | grep -Fx 'b false'")
          untrained("the sessions are not idle")
          machine.succeed("systemctl stop ely-test-busy")
          assert rows("/ely/models/models.sqlite", "SELECT sha256 FROM models WHERE role = 'lora'") == []

      with subtest("On AC power and idle with enough cases Evolve trains an adapter, records and installs it, writes its preset section, proposes activating it, and llama-server reads the presets again and loads it"):
          [current] = rows("/ely/evolution/evolution.sqlite", "SELECT id FROM generations WHERE state = 'current'")
          evolve()
          assert logged("elyd.service", "elyd: training a LoRA adapter on 3 cases") == 1
          [adapter] = rows("/ely/models/models.sqlite", "SELECT sha256, file, name, base, license, generation FROM models WHERE role = 'lora'")
          sha256 = adapter["sha256"]
          assert adapter == {"sha256": sha256, "file": f"{sha256}.gguf", "name": "LoRA on SmolLM2-135M-Instruct Q2_K", "base": chat_model, "license": "Apache-2.0", "generation": current["id"]}, adapter
          path = f"/ely/models/{sha256}.gguf"
          assert machine.succeed(f"stat -c '%a %U %G' {path}") == "640 elyd ely-inference\n"
          assert machine.succeed(f"sha256sum {path}").split()[0] == sha256
          section = f"[{chat_model}-{sha256}]\nmodel = /ely/models/{chat_model}.gguf\nlora = {path}\n"
          assert section in machine.succeed("cat /ely/models/models.ini")
          [proposal] = rows("/ely/evolution/evolution.sqlite", "SELECT id, layer, body, status FROM proposals WHERE layer = 'L4'")
          assert json.loads(proposal["body"]) == {"summary": f"lora {sha256}", "changes": [{"target": f"model:{sha256}", "after": {"active": True}}]}, proposal
          assert proposal["status"] in ("accepted", "discarded"), proposal
          assert logged("elyd.service", f"elyd: trained the LoRA adapter {sha256}; proposal {proposal['id']} activates it") == 1
          assert logged("elyd.service", "elyd: the inference service read the presets again") == 1
          # elyd's PrivateTmp holds no work directory after training.
          assert machine.succeed("find /tmp -path '*elyd.service*' -name 'ely-finetune-*'") == ""
          body = json.dumps({"model": f"{chat_model}-{sha256}", "messages": [{"role": "user", "content": "hi"}]})
          reply = json.loads(machine.succeed(f"curl -sf --unix-socket /run/ely-inference/llama.sock http://localhost/v1/chat/completions -H 'Content-Type: application/json' -d {shlex.quote(body)}"))
          assert reply["choices"][0]["message"]["role"] == "assistant", reply
          # The router starts the section's instance with --lora and the adapter, and the instance initializes it.
          llama = whole_output(machine, "journalctl -b --no-pager -o cat -u llama-cpp.service")
          assert f"load:   {path}" in llama and "llama_adapter_lora_init_impl" in llama

      with subtest("A wipe deletes the adapter and its preset section"):
          status, output = call("Settings", "Evolution", "Wipe")
          assert status == 0, output
          assert rows("/ely/models/models.sqlite", "SELECT sha256 FROM models WHERE role = 'lora'") == []
          machine.fail(f"test -e {path}")
          assert section not in machine.succeed("cat /ely/models/models.ini")
    '';
  }
else
  null
