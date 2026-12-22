# SDK (PRD 2.3, T66, TASKS.md D70): elyd's introspection is pkgs/ely-sdk/org.elyos.Ely.xml, from which the three SDKs are made; the Python and TypeScript SDKs each add and find a memory, make an intent current and read it back, and see a chat turn end, as their own applications. The Rust SDK's proxies are what elyd's own clients call (ely-mcp, ely-shell-bridge, ely-agent), so test-mcp, test-ai-panel and test-skill-sandbox run it.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
  system = pkgs.stdenv.hostPlatform.system;
  python = pkgs.writers.writePython3Bin "ely-sdk-python-probe" {
    libraries = [ self.packages.${system}.ely-sdk-python ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./lib/sdk-probe.py);
  typescript = "${
    self.packages.${system}.ely-sdk-typescript
  }/lib/node_modules/@elyos/sdk/dist/index.js";
  scopes = [
    "chat"
    "memory.read:work"
    "memory.write:work"
    "intents.read"
    "intents.write"
  ];
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "sdk";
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
              "org.example.Python".scopes = scopes;
              "org.example.Node".scopes = scopes;
            };
          };
        };
        virtualisation.memorySize = 2048;
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        environment.systemPackages = [
          pkgs.nodejs
          python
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
        import xml.etree.ElementTree as ET

        machine.wait_for_unit("elyd.service")
        machine.wait_for_file("${nodes.machine.ely.ai.socket}")
        machine.wait_for_unit("user@1000.service")
        units = iter(f"{n:08x}" for n in range(1, 100))

        def as_app(app, command):
            return json.loads(machine.succeed(f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{next(units)} {command}"))

        def canonical(xml):
            return ET.canonicalize(xml, strip_text=True)

        def probed(result, word):
            assert [result["memory"], f"the {word} report is due on {'Friday' if word == 'python' else 'Monday'}"] in result["hits"], result
            assert result["current"] == result["intent"] and result["ended"] == ["Done", "local"], result

        with subtest("elyd's introspection is the SDKs' org.elyos.Ely.xml"):
            with open("${../../pkgs/ely-sdk/org.elyos.Ely.xml}") as contract:
                expected = contract.read()
            live = machine.succeed("busctl --system introspect --xml-interface org.elyos.Ely /org/elyos/Ely")
            assert canonical(live) == canonical(expected), live

        with subtest("The Python SDK adds and finds a memory, makes an intent current, reads Intents.Current and sees a turn end"):
            probed(as_app("Python", "ely-sdk-python-probe"), "python")

        with subtest("The TypeScript SDK does the same"):
            probed(as_app("Node", "node ${./lib/sdk-probe.mjs} ${typescript}"), "node")
      '';
  }
else
  null
