# The launcher's settings (docs/design.md section 8, T84b, TASKS.md D95): opened, searched and left by real keys, they open the panels and change an option through the system configuration channel (its host flake's systems are this machine's own, no build inside the VM), prepared while the launcher is closed, thrown away, confirmed with an administrator's password typed into the launcher, and read by the shell without a restart; a place for the weather is searched for by name and the bar shows it at once, another font comes with the next login; a build that fails, a change the system has overtaken and a channel or a bridge that goes away say so and leave no proposal the user cannot throw away, nor does a shell that starts anew; another program's request for a password is answered there too, and one that breaks down says so.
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
  weather = import ./lib/weather-stub.nix { inherit pkgs; };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "settings";
    nodes.machine = {
      imports = [
        desktop.node
        weather.node
      ];
      ely = {
        config.enable = true;
        ai.owner = "alice";
      };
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
      # NixOS installs pkexec without its setuid bit; a user's systemctl asks through polkit too.
      systemd.services.touches = {
        serviceConfig.Type = "oneshot";
        script = "touch /srv/done";
      };
      environment.systemPackages = [
        pkgs.git
        pkgs.wtype
      ];
      specialisation = {
        changed.configuration.ely.desktop.lock.idleSeconds = 600;
        located.configuration.ely.desktop.weather.location = {
          latitude = 31.22;
          longitude = 121.46;
          name = "上海";
        };
        lettered.configuration.ely.desktop.font = "LXGW WenKai";
      };
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript =
      { nodes, ... }:
      ''
        from contextlib import contextmanager

        ${desktop.pythonHelpers}
        ${desktop.ipcHelpers}
        ${desktop.pointerHelpers}
        ${desktop.imageHelpers}

        STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
        original = "${nodes.machine.system.build.toplevel}"
        changed = "${nodes.machine.specialisation.changed.configuration.system.build.toplevel}"
        located = "${nodes.machine.specialisation.located.configuration.system.build.toplevel}"
        lettered = "${nodes.machine.specialisation.lettered.configuration.system.build.toplevel}"
        GIT = "git -c user.name=test -c user.email=test@localhost -C /etc/nixos"
        # Its system by the settings' idleSeconds: 5 minutes are refused, 10 and 30 wait for /srv/hold, 10 are `changed`; a login that is set waits too, in words of its own as Nix reuses what the minutes alone built; a place is `located`, a font `lettered`; exit 0 keeps sh from exec'ing ln (TASKS.md D73 (6)).
        HOST = '{ outputs = _: let settings = builtins.fromJSON (builtins.readFile ./ely-settings.json); seconds = settings.ely.desktop.lock.idleSeconds or null; in { nixosConfigurations.machine.config.system.build.toplevel = derivation { name = "system"; system = "${pkgs.stdenv.hostPlatform.system}"; builder = "/bin/sh"; args = [ "-c" "''${if settings.ely.desktop.autoLogin or null != null then "read login < /srv/hold; " else if seconds == 600 || seconds == 1800 then "read go < /srv/hold; " else ""}/run/current-system/sw/bin/ln -s ''${if seconds == 300 then throw "five is refused" else if seconds == 600 then "' + changed + '" else if settings.ely.desktop.weather.location or null != null then "' + located + '" else if settings.ely.desktop.font or null != null then "' + lettered + '" else "' + original + '"} $out; exit 0" ]; }; }; }'
        IDLE, LOGIN, THEME, FONT, PLACE = (STRINGS[f"settings.{name}.label"] for name in ["idle_lock", "auto_login", "apps_theme", "font", "weather"])
        PANELS = [STRINGS[f"settings.panel.{name}"] for name in ["control_center", "ai", "weather", "session"]]
        ROWS = [IDLE, LOGIN, THEME, FONT, PLACE, *PANELS]
        DEFAULT, NOWHERE = STRINGS["settings.font.default"], STRINGS["settings.weather.none"]
        ON, NEVER = STRINGS["settings.value.on"], STRINGS["settings.idle_lock.never"]

        def fill(key, **values):
            text = STRINGS[key]
            for name, value in values.items():
                text = text.replace("{" + name + "}", str(value))
            return text

        def minutes(count):
            return fill("settings.idle_lock.minutes", minutes=count)

        def summary(before, after, setting=IDLE):
            return fill("settings.change.summary", setting=setting, **{"from": before, "to": after})

        def wait_state(predicate, timeout=60):
            state = json.loads(wait_for_output(machine, ipc_command("launcher", "state"), lambda output: predicate(json.loads(output)), timeout))
            machine.log(f"launcher state: {json.dumps(state, ensure_ascii=False)}")
            return state

        def titles(state):
            return [row["title"] for row in state["rows"]]

        # Waits until the settings show exactly these titles from the capsule up, at rest and with the keyboard.
        def wait_rows(expected, timeout=60):
            return wait_state(lambda state: state["layer"] == "settings" and titles(state) == expected and state["focused"] and state["settled"], timeout)

        # The end of a system switch: 10 to 30 s here, over 60 s on a loaded host.
        def wait_switched(expected):
            return wait_rows(expected, timeout=300)

        # Moves the selection to the row with this title and presses Enter.
        def choose(title):
            state = wait_state(lambda state: title in titles(state) and state["focused"])
            for _ in range(titles(state).index(title) - state["selected"]):
                machine.send_key("up")
            wait_state(lambda state: title in titles(state) and state["selected"] == titles(state).index(title))
            machine.send_key("ret")

        def open_settings():
            machine.send_key("meta_l-spc")
            wait_state(lambda state: state["shown"] and state["focused"])
            machine.send_chars("settings")
            wait_state(lambda state: state["query"] == "settings" and STRINGS["settings.title"] in titles(state))
            choose(STRINGS["settings.title"])
            wait_state(lambda state: state["layer"] == "settings" and state["query"] == "" and state["focused"] and state["settled"])

        def closed():
            wait_state(lambda state: not state["shown"] and not state["visible"])

        def close():
            ipc_void("launcher", "close")
            closed()

        def proposals():
            return machine.succeed(f"{GIT} for-each-ref --format='%(refname:short)' refs/heads/proposal").split()

        # What ely-configd answers stays out while body runs.
        @contextmanager
        def channel_stopped():
            machine.succeed("systemctl kill --signal STOP ely-configd.service")
            yield
            machine.succeed("systemctl kill --signal CONT ely-configd.service")

        # Waits until the change's layer shows exactly these titles from the capsule up.
        def wait_change(expected):
            return wait_state(lambda state: state["layer"] == "settings" and titles(state) == expected)

        # Waits until the change from before to after can be applied.
        def wait_ready(before, after, setting=IDLE):
            return wait_state(lambda state: state["layer"] == "settings" and titles(state)[:2] == [STRINGS["settings.change.apply"], STRINGS["settings.change.discard"]] and titles(state)[-1] == summary(before, after, setting))

        # What the channel answers another client of the user's.
        def channel(method, arguments):
            return user_shell(f"busctl --system call org.elyos.Config /org/elyos/Config org.elyos.Config {method} {arguments} 2>&1")

        # The ID of the only open proposal.
        def proposal():
            [branch] = proposals()
            return branch.split("/")[1]

        def ask_password():
            dispatch('hl.dsp.exec_cmd("systemctl start touches.service")')

        def running():
            return machine.succeed("readlink -f /run/current-system").strip()

        def wait_news(key):
            expected = {"app": STRINGS["settings.title"], "summary": fill(key, setting=IDLE), "body": ""}
            wait_ipc(lambda output: json.loads(output) == expected, "notifications", "latest")

        def type_password(password):
            wait_state(lambda state: state["layer"] == "auth" and state["answerable"] and state["focused"] and state["placeholder"] == STRINGS["auth.password.placeholder"])
            machine.send_chars(f"{password}\n")

        start_all()
        wait_for_shell(machine)
        machine.succeed(user_shell(NO_KEY_REPEAT))

        with subtest("The installer's host flake with its settings"):
            machine.succeed("mkfifo -m 666 /srv/hold")
            machine.succeed(f"mkdir -p /etc/nixos && git -C /etc/nixos init -b main && printf '%s' {shlex.quote(HOST)} > /etc/nixos/flake.nix && echo '{{}}' > /etc/nixos/ely-settings.json && {GIT} add . && {GIT} commit -m install && {GIT} notes --ref ely-system add -m {original} main")
            machine.succeed("systemctl restart ely-configd.service")
            wait_for_output(machine, "journalctl -b -o cat -t ely-shell", lambda output: "launcher: is the session's polkit agent" in output)

        with subtest("The settings show the options with their values and the panels; Esc leaves layer by layer"):
            open_settings()
            state = wait_rows(ROWS)
            assert [texts[1:] for texts in state["rowTexts"]] == [[NEVER], [ON], [ON], [DEFAULT], [NOWHERE], [], [], [], []], state
            assert state["placeholder"] == STRINGS["settings.search.placeholder"], state
            screenshot("settings")
            choose(IDLE)
            wait_rows([minutes(5), minutes(10), minutes(30), NEVER])
            screenshot("settings-choices")
            machine.send_key("esc")
            wait_rows(ROWS)
            machine.send_key("esc")
            wait_state(lambda state: state["shown"] and state["layer"] == "apps" and state["query"] == "" and STRINGS["settings.title"] in titles(state))
            machine.send_key("esc")
            closed()

        with subtest("Typing filters the settings"):
            open_settings()
            machine.succeed(user_shell(f"wtype {STRINGS['settings.panel.weather']}"))
            wait_rows([PLACE, STRINGS["settings.panel.weather"]])
            machine.succeed(user_shell("wtype zz"))
            wait_rows([STRINGS["settings.empty"]])
            close()

        with subtest("The panels open and the launcher closes"):
            for title, face in zip(PANELS, ["control", "chat", "weather", "session"]):
                open_settings()
                choose(title)
                closed()
                wait_bar(lambda state: state["popout"]["shown"] and state["popout"]["item"] == face and state["popout"]["resting"])
                machine.send_key("esc")
                wait_bar(lambda state: not state["popout"]["shown"] and not state["popout"]["engaged"])

        with subtest("Choosing the value it has changes nothing"):
            open_settings()
            choose(IDLE)
            choose(NEVER)
            wait_rows(ROWS)
            assert proposals() == [], proposals()

        with subtest("A change that cannot be prepared says why and leaves nothing"):
            choose(IDLE)
            choose(minutes(5))
            state = wait_state(lambda state: state["error"] != "")
            assert titles(state) == [summary(NEVER, minutes(5))], state
            assert state["error"].startswith(fill("settings.error.prepare_failed", detail="")) and "five is refused" in state["error"], state
            screenshot("settings-failed")
            machine.send_key("esc")
            wait_rows(ROWS)
            assert proposals() == [], proposals()

        with subtest("A change is prepared while the launcher is closed, tells so and can be thrown away"):
            choose(IDLE)
            choose(minutes(10))
            wait_rows([STRINGS["settings.change.preparing"], summary(NEVER, minutes(10))])
            close()
            machine.succeed("echo go > /srv/hold")
            wait_news("settings.notify.ready")
            open_settings()
            wait_rows([summary(NEVER, minutes(10)), *ROWS])
            choose(summary(NEVER, minutes(10)))
            state = wait_state(lambda state: STRINGS["settings.change.apply"] in titles(state))
            assert titles(state)[:2] == [STRINGS["settings.change.apply"], STRINGS["settings.change.discard"]] and titles(state)[-1] == summary(NEVER, minutes(10)), state
            assert len(proposals()) == 1, proposals()
            screenshot("settings-ready")
            with channel_stopped():
                choose(STRINGS["settings.change.discard"])
                wait_change([summary(NEVER, minutes(10))])
            wait_rows(ROWS)
            assert proposals() == [] and running() == original, (proposals(), running())

        with subtest("A change whose channel goes away can still be thrown away"):
            choose(IDLE)
            choose(minutes(30))
            machine.wait_until_succeeds("pgrep -f '[r]ead go < /srv/hold'", timeout=60)
            machine.succeed("systemctl stop ely-configd.service")
            state = wait_change([STRINGS["settings.change.discard"], summary(NEVER, minutes(30))])
            assert state["error"] == STRINGS["settings.error.unreachable"], state
            assert len(proposals()) == 1, proposals()
            machine.succeed("systemctl start ely-configd.service")
            choose(STRINGS["settings.change.discard"])
            wait_rows(ROWS)
            assert proposals() == [], proposals()

        with subtest("Behind another program's request the change's news is a notification; what another client rejects is gone"):
            ipc_void("notifications", "clearAll")
            choose(IDLE)
            choose(minutes(30))
            wait_change([STRINGS["settings.change.preparing"], summary(NEVER, minutes(30))])
            ask_password()
            wait_state(lambda state: state["layer"] == "auth" and state["answerable"])
            machine.succeed("echo go > /srv/hold")
            wait_news("settings.notify.ready")
            machine.send_key("esc")
            wait_ready(NEVER, minutes(30))
            machine.succeed(channel("Reject", f"t {proposal()}"))
            wait_rows(ROWS)

        with subtest("A change whose bridge ends can still be thrown away"):
            choose(IDLE)
            choose(minutes(10))
            wait_ready(NEVER, minutes(10))
            machine.succeed("pkill -x ely-settings-br")
            wait_for_output(machine, "journalctl -b -o cat -t ely-shell", lambda output: "launcher: ely-settings-bridge is not running" in output)
            choose(STRINGS["settings.change.discard"])
            wait_rows(ROWS)
            assert proposals() == [], proposals()

        with subtest("Without the password the change waits; with it the system switches and the shell follows"):
            choose(IDLE)
            # Built for the change thrown away, so nothing waits for /srv/hold.
            choose(minutes(10))
            choose(STRINGS["settings.change.apply"])
            state = wait_state(lambda state: state["layer"] == "auth" and state["message"] != "" and state["settled"])
            assert state["rows"] == [] and f"版本路径：{changed}" in state["message"] and STRINGS["auth.account"].split("{")[0] not in state["message"], state
            screenshot("settings-password")
            type_password("wrong")
            wait_state(lambda state: state["layer"] == "auth" and state["error"] == STRINGS["auth.error.failed"])
            # Built again by another client while the password is asked for; no proposal 999 is told only once that is over.
            machine.succeed(channel("Build", f"t {proposal()}"))
            wait_for_output(machine, f"{channel('Reject', 't 999')} || true", lambda output: "no proposal 999" in output)
            with channel_stopped():
                machine.send_key("esc")
                wait_change([summary(NEVER, minutes(10))])
            state = wait_ready(NEVER, minutes(10))
            assert state["error"] == "" and running() == original, state
            choose(STRINGS["settings.change.apply"])
            type_password(PASSWORD)
            wait_switched([STRINGS["settings.change.applied"], summary(NEVER, minutes(10))])
            assert running() == changed, running()
            assert json.loads(machine.succeed("cat /etc/nixos/ely-settings.json")) == {"ely": {"desktop": {"lock": {"idleSeconds": 600}}}}
            wait_ipc(lambda output: json.loads(output)["idle"] == {"enabled": True, "timeout": 600, "isIdle": False}, "lock", "state")
            machine.send_key("esc")
            state = wait_rows(ROWS)
            assert state["rowTexts"][0] == [IDLE, minutes(10)], state

        with subtest("A change the system's settings have overtaken says so and can only be thrown away"):
            choose(IDLE)
            choose(NEVER)
            wait_state(lambda state: STRINGS["settings.change.apply"] in titles(state))
            machine.succeed(f"{GIT} commit --allow-empty -m other")
            choose(STRINGS["settings.change.apply"])
            state = wait_change([STRINGS["settings.change.discard"], summary(minutes(10), NEVER)])
            assert state["error"] == STRINGS["settings.error.stale"], state
            choose(STRINGS["settings.change.discard"])
            wait_rows(ROWS)
            assert proposals() == [], proposals()
            close()

        with subtest("The value a change replaces is the system's, also when the shell has missed a change of it"):
            open_settings()
            machine.succeed("pkill -x ely-settings-br")
            machine.wait_until_fails("pgrep -x ely-settings-br", timeout=60)
            machine.succeed(f"echo '{{}}' > /etc/nixos/ely-settings.json && {GIT} commit -a -m missed && {original}/bin/switch-to-configuration test")
            choose(IDLE)
            choose(minutes(30))
            wait_ready(NEVER, minutes(30))
            choose(STRINGS["settings.change.discard"])
            state = wait_rows(ROWS)
            assert state["rowTexts"][0] == [IDLE, NEVER], state
            close()

        # Applies the change just chosen, whose layer then shows these titles above its summary, and goes back to the settings; the system is `system` then.
        def apply(before, after, setting, system, *more):
            wait_ready(before, after, setting)
            choose(STRINGS["settings.change.apply"])
            type_password(PASSWORD)
            wait_switched([STRINGS["settings.change.applied"], *more, summary(before, after, setting)])
            assert running() == system, running()
            machine.send_key("esc")
            wait_rows(ROWS)

        def requests(kind):
            return [line for line in machine.succeed("cat ${weather.dir}/requests 2>/dev/null || true").splitlines() if line.startswith(f"/v1/{kind}?")]

        # The names Enter has asked for, in order.
        ENTERED: list[str] = []

        # The stub was asked for just these names, in order. Once the search it left unanswered has lost its connection Qt itself may send that one again (TASKS.md T84c): with resent, more of it than Enter asked for are passed over.
        def check_searches(resent=False):
            from urllib.parse import quote
            expected = [f"/v1/search?name={quote(name)}&count=6&language=zh" for name in ENTERED]
            lost, seen = f"/v1/search?name={quote('没有这里')}&count=6&language=zh", requests("search")
            if resent:
                seen = [path for i, path in enumerate(seen) if path != lost or seen[:i].count(lost) < expected.count(lost)]
            assert seen == expected, requests("search")

        # Asks for the name typed.
        def enter(name):
            ENTERED.append(name)
            machine.send_key("ret")

        # Types name in place of what is typed and asks for it: Enter sends it, nothing before.
        def search(name, resent=False):
            machine.succeed(user_shell(f"wtype -M ctrl a -m ctrl {name}"))
            wait_state(lambda state: state["query"] == name)
            check_searches(resent)
            enter(name)

        # Waits until the bar's weather popout, opened from the settings, shows this line.
        def wait_weather(line):
            open_settings()
            choose(STRINGS["settings.panel.weather"])
            wait_bar(lambda state: state["popout"]["shown"] and state["popout"]["item"] == "weather" and state["popout"]["resting"] and line in [shown["text"] for shown in state["popout"]["lines"]])
            machine.send_key("esc")
            wait_bar(lambda state: not state["popout"]["shown"] and not state["popout"]["engaged"])

        with subtest("A place is searched for only on Enter; a name no place has and a search that fails say so"):
            wait_weather(STRINGS["weather.unset"])
            assert requests("forecast") == [], requests("forecast")
            open_settings()
            choose(PLACE)
            state = wait_rows([NOWHERE, STRINGS["settings.weather.privacy"]])
            assert state["placeholder"] == STRINGS["settings.weather.search.placeholder"], state
            screenshot("settings-place")
            machine.succeed(user_shell("wtype 上海"))
            wait_rows([STRINGS["settings.weather.privacy"]])
            assert requests("search") == [], requests("search")
            search("没有这里")
            wait_rows([STRINGS["settings.weather.empty"]])
            machine.succeed("touch ${weather.dir}/fail")
            search("上海")
            wait_rows([STRINGS["settings.weather.error"]])
            machine.succeed("rm ${weather.dir}/fail")
            enter("上海")
            wait_rows(["上海", "上海"])
            check_searches()
            machine.succeed("touch ${weather.dir}/hang")
            search("没有这里")
            wait_rows([STRINGS["settings.weather.searching"]])
            wait_rows([STRINGS["settings.weather.error"]])
            check_searches()
            # Its connection closes only now.
            machine.succeed("rm ${weather.dir}/hang")
            search("上海", resent=True)
            state = wait_rows(["上海", "上海"])
            assert state["rowTexts"] == [["上海", "上海市 · 中国"], ["上海", "绍兴市 · 浙江 · 中国"]], state
            screenshot("settings-places")
            check_searches(resent=True)

        with subtest("The bar shows the weather of the place chosen at once, and none again without a place"):
            machine.send_key("ret")
            apply(NOWHERE, "上海", PLACE, located)
            assert json.loads(machine.succeed("cat /etc/nixos/ely-settings.json")) == {"ely": {"desktop": {"weather": {"location": {"latitude": 31.22, "longitude": 121.46, "name": "上海"}}}}}
            close()
            wait_weather("上海")
            [forecast] = requests("forecast")
            assert "latitude=31.22&longitude=121.46&" in forecast, forecast
            open_settings()
            choose(PLACE)
            wait_rows(["上海", NOWHERE, STRINGS["settings.weather.privacy"]])
            # The other place of the name: the change says which is which.
            search("上海", resent=True)
            wait_rows(["上海", "上海"])
            check_searches(resent=True)
            machine.send_key("up")
            wait_state(lambda state: state["selected"] == 1)
            machine.send_key("ret")
            wait_ready("上海 · 31.22, 121.46", "上海 · 29.33, 121.06", PLACE)
            choose(STRINGS["settings.change.discard"])
            wait_rows(ROWS)
            choose(PLACE)
            wait_rows(["上海", NOWHERE, STRINGS["settings.weather.privacy"]])
            choose(NOWHERE)
            apply("上海", NOWHERE, PLACE, original)
            close()
            wait_weather(STRINGS["weather.unset"])
            assert len(requests("forecast")) == 1, requests("forecast")
            check_searches(resent=True)

        with subtest("Neither the place nor what was typed is in the log, and what a failed change quotes only in the channel's own"):
            journal = machine.succeed("journalctl -b -o cat -t ely-shell -t ely-configd")
            assert "launcher: place search 6 found 2" in journal and "failed with HTTP status 500" in journal and "sets desktop.weather.location" in journal
            import re
            # Each search the shell sent is one Enter asked for: whatever more the stub got is not the shell's.
            sent = re.findall(r"launcher: place search (\d+) sent", journal)
            assert sent == [str(i + 1) for i in range(len(ENTERED))], sent
            found = [word for word in ["上海", "没有这里", "31.2", "121.4", "29.3", "121.0", "/v1/"] if word in journal]
            assert found == [], found
            quoting = [unit for unit in ["ely-shell", "ely-configd"] if "five is refused" in machine.succeed(f"journalctl -b -o cat -t {unit}")]
            assert quoting == ["ely-configd"], quoting

        with subtest("Another font is the system's at once and the desktop's when it starts next"):
            open_settings()
            choose(FONT)
            relogin = STRINGS["settings.font.relogin"]
            wait_rows([DEFAULT, "Noto Sans CJK SC", "LXGW WenKai", relogin])
            screenshot("settings-font")
            choose("LXGW WenKai")
            apply(DEFAULT, "LXGW WenKai", FONT, lettered, relogin)
            assert machine.succeed("fc-match -f '%{family[0]}' sans-serif") == "LXGW WenKai"
            machine.succeed("grep -qi 'SIL OPEN FONT LICENSE' /run/current-system/sw/share/licenses/lxgw-wenkai/OFL.txt")
            theme = machine.succeed("sed -n 's/^export QML_IMPORT_PATH=//p' $(readlink -f /run/current-system/sw/bin/ely-shell)").split("$")[0]
            machine.succeed(f"grep -rq 'LXGW WenKai' {theme} && grep -q 'LXGW WenKai' /etc/xdg/gtk-3.0/settings.ini")
            choose(FONT)
            choose(DEFAULT)
            apply("LXGW WenKai", DEFAULT, FONT, original, relogin)
            assert machine.succeed("fc-match -f '%{family[0]}' sans-serif") == "Inter"
            close()

        with subtest("A change that switched the system but could not be recorded fails, and the shell follows the system"):
            open_settings()
            choose(IDLE)
            choose(minutes(10))
            wait_ready(NEVER, minutes(10))
            machine.succeed("touch /etc/nixos/.git/refs/heads/main.lock")
            choose(STRINGS["settings.change.apply"])
            type_password(PASSWORD)
            wait_state(lambda state: state["layer"] == "settings" and state["error"].startswith(fill("settings.error.apply_failed", detail="")), timeout=300)
            machine.succeed("rm /etc/nixos/.git/refs/heads/main.lock")
            assert running() == changed, running()
            wait_ipc(lambda output: json.loads(output)["idle"]["timeout"] == 600, "lock", "state")
            machine.send_key("esc")
            state = wait_rows(ROWS)
            assert state["rowTexts"][0] == [IDLE, minutes(10)], state
            close()

        with subtest("Without the channel a change ends with an error"):
            open_settings()
            machine.succeed("systemctl stop ely-configd.service")
            choose(IDLE)
            choose(minutes(30))
            wait_state(lambda state: state["error"] == STRINGS["settings.error.unreachable"])
            close()
            open_settings()
            # The failure seen before the launcher closed is not listed again.
            wait_rows(ROWS)
            close()

        with subtest("Another program's request for a password opens the launcher, which closes with it"):
            ask_password()
            state = wait_state(lambda state: state["shown"] and state["layer"] == "auth" and state["answerable"] and state["focused"])
            assert "touches.service" in state["message"], state
            machine.send_key("esc")
            closed()
            machine.wait_until_fails("pgrep -x systemctl", timeout=60)
            machine.fail("test -e /srv/done")
            ask_password()
            type_password(PASSWORD)
            closed()
            machine.wait_until_succeeds("test -e /srv/done", timeout=60)

        with subtest("A request that breaks down before asking for a password says so until Esc"):
            machine.succeed("mv /etc/pam.d/polkit-1 /etc/pam.d/polkit-1.kept && echo 'auth required pam_deny.so' > /etc/pam.d/polkit-1")
            ask_password()
            broken = fill("auth.error.unavailable", detail="")
            wait_state(lambda state: state["shown"] and state["layer"] == "auth" and state["error"].startswith(broken) and state["focused"] and state["settled"])
            machine.wait_until_fails("pgrep -x systemctl", timeout=60)
            wait_state(lambda state: state["shown"] and state["layer"] == "auth" and state["error"].startswith(broken))
            machine.send_key("esc")
            closed()
            machine.succeed("mv /etc/pam.d/polkit-1.kept /etc/pam.d/polkit-1")

        # The launcher's QML of the shell that runs gave no warning.
        def check_warnings():
            journal = machine.succeed(user_shell(qs_line("log", "--no-color")))
            warnings = [line for line in journal.splitlines() if "modules/launcher/" in line and 'Signal detected: "shownChanged"' not in line]
            assert warnings == [], warnings

        def restart_shell():
            check_warnings()
            agents = "journalctl -b -o cat -t ely-shell | grep -c \"launcher: is the session's polkit agent\""
            before = int(machine.succeed(agents))
            machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
            machine.wait_until_fails(QUICKSHELL, timeout=60)
            dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
            wait_for_shell(machine)
            wait_for_output(machine, agents, lambda output: int(output) > before)

        with subtest("A shell that starts anew finds the change left open: it goes on once built, and can be thrown away"):
            machine.succeed("systemctl start ely-configd.service")
            left = summary(ON, STRINGS["settings.value.off"], LOGIN)
            open_settings()
            choose(LOGIN)
            choose(STRINGS["settings.value.off"])
            wait_change([STRINGS["settings.change.preparing"], left])
            machine.wait_until_succeeds("pgrep -f '[r]ead login < /srv/hold'", timeout=60)
            restart_shell()
            open_settings()
            choose(left)
            state = wait_change([STRINGS["settings.change.discard"], left])
            assert state["error"] == "", state
            machine.succeed("echo go > /srv/hold")
            wait_ready(ON, STRINGS["settings.value.off"], LOGIN)
            restart_shell()
            open_settings()
            wait_rows([left, *ROWS])
            choose(left)
            wait_change([STRINGS["settings.change.discard"], left])
            assert len(proposals()) == 1, proposals()
            choose(STRINGS["settings.change.discard"])
            wait_rows(ROWS)
            assert proposals() == [], proposals()
            close()
            check_warnings()

        assert_shell_kept(machine)
      '';
  }
else
  null
