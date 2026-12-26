# A sentence typed into the launcher's settings (docs/design.md section 8, PRD 4.3, 4.6, T85c, TASKS.md D97, D98), with a stub of the model: where no setting matches it is given to elyd, whose answer is only shown; prepared by the user it is built, confirmed with an administrator's password and switched to, for an option and for programs; one that is dropped, left while elyd thinks, asks for nothing the settings have, is so already, is answered with something else or finds elyd gone changes nothing and says so; one that cannot be built or that others have overtaken fails with the system as it was; the log has none of the words.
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
    name = "settings-ai";
    nodes.machine =
      { config, ... }:
      {
        imports = [ desktop.node ];
        ely = {
          config.enable = true;
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
          };
        };
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} /run/ely-inference/hold";
        users.users.alice.extraGroups = [ "wheel" ];
        nix = {
          enable = true;
          settings = {
            # The stand-in's system is a symlink made by /bin/sh, which a sandbox would not have.
            sandbox = false;
            substituters = lib.mkForce [ ];
            flake-registry = "";
          };
        };
        system.switch.enable = true;
        # As its specialisations have it: the disk has no room for GRUB, which switching back to this system would install.
        boot.loader.grub.device = lib.mkOverride 0 "nodev";
        environment.systemPackages = [
          pkgs.git
          pkgs.wtype
        ];
        specialisation = {
          changed.configuration.ely.desktop.lock.idleSeconds = 600;
          equipped.configuration = {
            ely.desktop.lock.idleSeconds = 600;
            environment.systemPackages = [ (pkgs.writeShellScriptBin "blender" "echo a stand-in") ];
          };
        };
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
        ${builtins.readFile ./lib/settings.py}
        original = "${nodes.machine.system.build.toplevel}"
        changed = "${nodes.machine.specialisation.changed.configuration.system.build.toplevel}"
        equipped = "${nodes.machine.specialisation.equipped.configuration.system.build.toplevel}"
        # Its system by the settings: `equipped` with blender, else `changed` with 10 minutes; with nosuch the build waits for /srv/hold and fails; exit 0 keeps sh from exec'ing ln (TASKS.md D73 (6)).
        HOST = '{ outputs = _: let settings = builtins.fromJSON (builtins.readFile ./ely-settings.json); packages = settings.ely.packages or [ ]; in { nixosConfigurations.machine.config.system.build.toplevel = derivation { name = "system"; system = "${pkgs.stdenv.hostPlatform.system}"; builder = "/bin/sh"; args = [ "-c" "''${if builtins.elem "nosuch" packages then "read go < /srv/hold; echo nosuch is refused; exit 1; " else ""}/run/current-system/sw/bin/ln -s ''${if builtins.elem "blender" packages then "' + equipped + '" else if settings.ely.desktop.lock.idleSeconds or null == 600 then "' + changed + '" else "' + original + '"} $out; exit 0" ]; }; }; }'
        ASK, EMPTY, DRAFTING, PREPARE = (STRINGS[key] for key in ["settings.ai.ask", "settings.empty", "settings.ai.drafting", "settings.ai.prepare"])
        APPLY, DISCARD = STRINGS["settings.change.apply"], STRINGS["settings.change.discard"]
        PROGRAMS = STRINGS["settings.packages.label"]
        HOLD = "/run/ely-inference/hold"

        def installs(names):
            return fill("settings.packages.install", names=names)

        def removes(names):
            return fill("settings.packages.remove", names=names)

        def answered():
            return machine.succeed("journalctl -u llama-cpp -o cat").count("answered a settings request")

        # Types the sentence into the settings and gives it to the AI.
        def ask(sentence):
            wait_state(lambda state: state["layer"] == "settings" and state["query"] == "" and state["focused"] and state["settled"])
            machine.succeed(user_shell(f"wtype {shlex.quote(sentence)}"))
            state = wait_state(lambda state: state["query"] == sentence and titles(state) == [ASK, EMPTY] and state["settled"])
            assert state["rowTexts"][0] == [ASK, STRINGS["common.ai.mode.local"]], state
            choose(ASK)

        # Waits until the settings offer the change they tell so, which nothing has begun.
        def wait_drafted(telling):
            before = proposals()
            state = wait_rows([PREPARE, DISCARD, telling])
            assert state["error"] == "" and proposals() == before, (state, proposals())

        # Applies the change under way that the settings tell so and goes back to their list; the system is `system` then.
        def apply(telling, system):
            wait_applicable(telling)
            choose(APPLY)
            type_password(PASSWORD)
            wait_switched([STRINGS["settings.change.applied"], telling])
            assert running() == system, running()
            machine.send_key("esc")
            wait_rows(ROWS)

        # Gives the sentence to the AI, which comes to no change for this reason.
        def refused(sentence, reason):
            ask(sentence)
            state = wait_state(lambda state: state["error"] != "" and state["settled"])
            assert state["error"] == STRINGS[f"settings.ai.error.{reason}"] and titles(state) == [], state
            assert proposals() == [], proposals()

        def set_scale(scale):
            name = monitor()["name"]
            lua = f'hl.monitor({{ output = "{name}", mode = "preferred", position = "auto", scale = {scale} }})'
            machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}"))
            wait_for_output(machine, user_shell("hyprctl -i 0 -j monitors"), lambda output: [m["scale"] for m in json.loads(output)] == [scale])

        # The rows the list shows from edge to edge.
        def in_view(state):
            view = state["list"]
            return [i for i, rect in enumerate(state["rowRects"]) if rect is not None and view["y"] <= rect["y"] and rect["y"] + rect["height"] <= view["y"] + view["height"]]

        def leave():
            machine.send_key("esc")
            wait_rows(ROWS)

        start_all()
        wait_for_shell(machine)
        machine.succeed(user_shell(NO_KEY_REPEAT))
        machine.succeed("mkfifo -m 666 /srv/hold")
        install(HOST, original)
        wait_for_output(machine, "journalctl -b -o cat -t ely-shell", lambda output: "registered with elyd" in output)
        ten = summary(NEVER, minutes(10))

        with subtest("Only what matches no setting can be given to the AI"):
            open_settings()
            machine.succeed(user_shell(f"wtype {STRINGS['settings.panel.weather']}"))
            wait_rows([PLACE, STRINGS["settings.panel.weather"]])
            machine.succeed(user_shell("wtype -M ctrl a -m ctrl -k BackSpace"))
            wait_rows(ROWS)
            machine.succeed(user_shell("wtype 十分钟不动就锁屏"))
            wait_rows([ASK, EMPTY])
            screenshot("settings-ai-ask")
            machine.succeed(user_shell("wtype -M ctrl a -m ctrl -k BackSpace"))
            wait_rows(ROWS)

        with subtest("What the AI makes of a sentence is only shown, and can be dropped"):
            machine.succeed(f"touch {HOLD}")
            ask("十分钟不动就锁屏")
            wait_rows([DRAFTING])
            screenshot("settings-ai-drafting")
            machine.succeed(f"rm {HOLD}")
            wait_drafted(ten)
            screenshot("settings-ai-drafted")
            choose(DISCARD)
            wait_rows(ROWS)
            assert proposals() == [], proposals()

        with subtest("Enter held down gives the sentence to the AI and does not go on to prepare what the user has not seen"):
            machine.succeed(user_shell("hyprctl -i 0 eval " + shlex.quote("hl.config({ input = { repeat_rate = 25, repeat_delay = 200 } })")))
            machine.send_monitor_command("sendkey a 1500")
            wait_state(lambda state: state["query"].startswith("aaaaa"))
            elapse(2)
            machine.succeed(user_shell("wtype -M ctrl a -m ctrl 十分钟不动就锁屏"))
            wait_rows([ASK, EMPTY])
            machine.send_monitor_command("sendkey ret 10000")
            wait_drafted(ten)
            # The key is still down for longer than its next repeats take, and then up.
            elapse(12)
            wait_drafted(ten)
            assert proposals() == [], proposals()
            machine.succeed(user_shell(NO_KEY_REPEAT))
            leave()

        with subtest("An answer that comes once the launcher is closed is dropped"):
            machine.succeed(f"touch {HOLD}")
            ask("十分钟不动就锁屏")
            wait_rows([DRAFTING])
            close()
            machine.succeed(f"rm {HOLD}")
            journal = machine.succeed("journalctl -b -o cat -t ely-shell")
            tag = journal.count("asks elyd for a change of the settings") - 1
            wait_for_output(machine, "journalctl -b -o cat -t ely-shell", lambda output: f"ely-shell-bridge: draft {tag} is a change" in output)
            state = wait_state(lambda state: not state["shown"])
            assert state["rows"] == [] and state["error"] == "", state
            open_settings()
            wait_rows(ROWS)
            assert f"launcher: draft {tag} is " not in machine.succeed("journalctl -b -o cat -t ely-shell")

        with subtest("On the smallest screen the longest text of the widest letter is shown whole beside the step it is for, and a longer one is no change"):
            close()
            set_scale(2)
            open_settings()
            ask("ely-draft-long")
            wait_drafted(installs("W" * 93))
            state = wait_state(lambda state: state["settled"])
            assert (state["screen"]["width"], state["screen"]["height"]) == (640, 400) and state["rowsWhole"] == [True] * 3 and in_view(state) == [0, 1, 2], (in_view(state), state)
            screenshot("settings-ai-long")
            leave()
            refused("ely-draft-over", "failed")
            leave()
            ask("帮我装 Blender")
            wait_drafted(installs("blender"))
            choose(PREPARE)
            state = wait_applicable(installs("blender"))
            machine.log(f"in view when it can be applied: {in_view(state)} of {titles(state)}")
            screenshot("settings-ai-smallest-ready")
            choose(DISCARD)
            wait_rows(ROWS)
            close()
            set_scale(1)
            open_settings()

        with subtest("An answer to a sentence the user has left is dropped"):
            machine.succeed(f"touch {HOLD}")
            count = answered()
            ask("帮我装 Blender")
            wait_rows([DRAFTING])
            leave()
            machine.succeed(f"rm {HOLD}")
            machine.wait_until_succeeds(f"test $(journalctl -u llama-cpp -o cat | grep -c 'answered a settings request') -gt {count}")
            # The next answer comes after it.
            ask("九十秒不动就锁屏")
            wait_drafted(summary(NEVER, fill("settings.idle_lock.seconds", seconds=90)))
            leave()
            assert proposals() == [], proposals()

        with subtest("Prepared by the user, the change is built, confirmed and switched to"):
            ask("十分钟不动就锁屏")
            wait_drafted(ten)
            choose(PREPARE)
            apply(ten, changed)
            assert json.loads(machine.succeed("cat /etc/nixos/ely-settings.json")) == {"ely": {"desktop": {"lock": {"idleSeconds": 600}}}}

        with subtest("A sentence that comes to no change says why"):
            refused("十分钟不动就锁屏", "same")
            leave()
            refused("今天天气怎么样", "not_found")
            screenshot("settings-ai-not-found")
            leave()
            refused("ely-draft-other", "failed")
            leave()

        with subtest("A program is installed by a sentence, and removed by another"):
            machine.fail("test -e /run/current-system/sw/bin/blender")
            ask("帮我装 Blender")
            wait_drafted(installs("blender"))
            screenshot("settings-ai-install")
            choose(PREPARE)
            wait_applicable(installs("blender"))
            screenshot("settings-ai-ready")
            apply(installs("blender"), equipped)
            assert machine.succeed("/run/current-system/sw/bin/blender") == "a stand-in\n"
            assert json.loads(machine.succeed("cat /etc/nixos/ely-settings.json"))["ely"] == {"desktop": {"lock": {"idleSeconds": 600}}, "packages": ["blender"]}
            ask("ely-draft-remove")
            wait_drafted(removes("blender"))
            choose(PREPARE)
            apply(removes("blender"), changed)
            machine.fail("test -e /run/current-system/sw/bin/blender")

        with subtest("A program that cannot be built fails, told while the launcher is closed, with the system as it was"):
            before = machine.succeed(f"{GIT} rev-parse main")
            ask("ely-draft-nosuch")
            wait_drafted(installs("nosuch"))
            choose(PREPARE)
            wait_rows([STRINGS["settings.change.preparing"], installs("nosuch")])
            close()
            machine.succeed("echo go > /srv/hold")
            wait_news("settings.notify.failed", PROGRAMS)
            assert proposals() == [] and running() == changed and machine.succeed(f"{GIT} rev-parse main") == before, (proposals(), running())
            open_settings()
            wait_rows([installs("nosuch"), *ROWS])
            choose(installs("nosuch"))
            state = wait_change([installs("nosuch")])
            assert state["error"].startswith(fill("settings.error.prepare_failed", detail="")), state
            leave()

        with subtest("A change of the programs others have overtaken is refused, and theirs stays"):
            ask("帮我装 Blender")
            wait_drafted(installs("blender"))
            machine.succeed(f"echo '{{\"ely\": {{\"packages\": [\"vlc\"]}}}}' > /etc/nixos/ely-settings.json && {GIT} commit -a -m other")
            choose(PREPARE)
            state = wait_state(lambda state: state["error"] != "")
            assert titles(state) == [installs("blender")] and state["error"].startswith(fill("settings.error.refused", detail="")), state
            assert proposals() == [] and json.loads(machine.succeed("cat /etc/nixos/ely-settings.json")) == {"ely": {"packages": ["vlc"]}}, proposals()
            leave()

        with subtest("With elyd gone the settings say so"):
            machine.succeed("systemctl stop elyd.service")
            refused("十分钟不动就锁屏", "failed")
            leave()
            close()

        with subtest("Neither a sentence nor the model's answer is in the log"):
            journal = machine.succeed("journalctl -b -o cat -t ely-shell -t ely-configd && journalctl -b -o cat -u elyd")
            assert "asks elyd for a change of the settings" in journal and "is a change of packages" in journal, journal
            found = [word for word in ["十分钟", "九十秒", "帮我装", "ely-draft-", "今天天气", "ely-secret-device"] if word in journal]
            assert found == [], found
            check_warnings()

        assert_shell_kept(machine)
      '';
  }
else
  null
