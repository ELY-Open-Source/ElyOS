# Shared by desktop VM tests: a node module that cold-boots ely.desktop for `user`, and Python helpers.
{
  pkgs,
  self,
  user,
}:
{
  node = {
    imports = [ self.nixosModules.default ];
    system.stateVersion = "26.11";
    users.users.${user} = {
      isNormalUser = true;
      password = "ely-test";
    };
    ely.desktop = {
      enable = true;
      autoLogin.user = user;
      # Long desktop VM tests run over 300 s without real input on slower CI hosts; idle-lock tests set idleSeconds explicitly.
      lock.idleSeconds = pkgs.lib.mkDefault null;
    };
    virtualisation = {
      memorySize = 4096;
      cores = 4;
      # home-manager activation builds into the store; a tmpfs store layer would lose that at reboot while the Nix database on the disk keeps it.
      writableStoreUseTmpfs = false;
      qemu.options = [
        "-vga none"
        "-device virtio-gpu-pci"
      ];
    };
  };

  # With the login screen off, greetd's agreety prompts on tty1; kernel messages go to tty12 so they cannot hide the prompt.
  promptNode =
    { pkgs, ... }:
    {
      ely.desktop.greeter.enable = false;
      systemd.services.ely-test-kmsg-console = {
        requiredBy = [ "greetd.service" ];
        before = [ "greetd.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.busybox}/bin/setlogcons 12";
        };
      };
    };

  # After pythonHelpers, for promptNode: login types one agreety login on tty1; fail_logins_until_greetd_restarts fails logins until agreety gives up and greetd restarts.
  agreetyHelpers = ''
    def wait_for_prompt(machine, prompt):
        machine.wait_until_tty_matches("1", rf"{prompt}\s*$", timeout=60)

    def login(machine, password, then):
        wait_for_prompt(machine, "login: ")
        machine.send_chars(f"{USER}\n")
        wait_for_prompt(machine, "Password: ")
        machine.send_chars(f"{password}\n")
        if then:
            wait_for_prompt(machine, then)

    def greetd_restarts(machine):
        return int(machine.succeed("systemctl show -p NRestarts --value greetd.service"))

    def fail_logins_until_greetd_restarts(machine, failures):
        restarts = greetd_restarts(machine)
        for attempt in range(1, failures + 1):
            login(machine, "wrong", "login: " if attempt < failures else None)
        machine.wait_until_succeeds(f"test $(systemctl show -p NRestarts --value greetd.service) -gt {restarts}", timeout=60)
        machine.wait_for_unit("greetd.service")
        wait_for_prompt(machine, "login: ")
        assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
        machine.fail(HYPRLAND)
  '';

  # user_shell runs a command in the user's Wayland session; wait_for_output waits for a command's output to satisfy a Python check; owners lists who runs an executable; wait_for_shell waits for the user's session with its background.
  pythonHelpers = ''
    import datetime as dt
    import shlex
    import time
    from typing import Any

    USER = "${user}"
    PASSWORD = "ely-test"
    HYPRLAND = "pgrep -f '^([^ ]*/)?Hyprland( |$)'"
    QUICKSHELL = "pgrep -f '^[^ ]*/bin/quickshell( |$)'"
    QS = "${pkgs.lib.getExe' pkgs.quickshell "qs"}"
    # Under load a client's main thread can stall past any repeat delay, so Qt's own repeat timer fires before it reads the release; typing tests turn repeat off.
    NO_KEY_REPEAT = "hyprctl -i 0 eval " + shlex.quote("hl.config({ input = { repeat_rate = 0 } })")

    ${builtins.readFile ./elapse.py}
    ${builtins.readFile ./whole-output.py}

    def user_shell(command):
        env = "export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; "
        return f"su - {USER} -c {shlex.quote(env + command)}"

    def wait_for_output(machine, command, predicate, timeout=60, whole=False):
        """Run command until it exits 0 and predicate(output) holds, then return that output.

        A failing command never matches, whatever it printed. Comparisons belong in predicate, in Python:
        parse JSON with json.loads and compare values exactly; compare text as whole strings or fields.
        A log, or another output of many kilobytes, is read with whole=True (whole_execute).
        On timeout the error carries the command's last exit status and output.
        """
        status, output = None, ""

        def check(last_try):
            nonlocal status, output
            status, output = whole_execute(machine, command) if whole else machine.execute(command)
            matched = status == 0 and predicate(output)
            if last_try and not matched:
                raise AssertionError(f"timed out after {timeout}s waiting on {command!r}: last exit status {status}, output {output!r}")
            return matched

        with machine.nested(f"waiting for output: {command}"):
            retry(check, timeout=dt.timedelta(seconds=timeout))
        return output

    # A real pointer or key event on `node`: QEMU's USB tablet/keyboard over QMP (`input-send-event`).
    def send_events(events, node=None):
        target = machine if node is None else node
        qmp = target.qmp_client
        assert qmp is not None
        arguments: Any = {"events": events}
        qmp.send("input-send-event", arguments)

    def pointer_at_on(x, y, screen, node=None):
        send_events([{"type": "abs", "data": {"axis": axis, "value": round(position * screen["scale"] / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]], node)

    def pointer_button(down, button="left", node=None):
        send_events([{"type": "btn", "data": {"down": down, "button": button}}], node)

    def click_at_on(x, y, screen, button="left", node=None):
        pointer_at_on(x, y, screen, node)
        pointer_button(True, button, node)
        pointer_button(False, button, node)

    def owners(machine, executable):
        found = set()
        for line in machine.succeed("ps -eo user=,args=").splitlines():
            owner, args = line.split(maxsplit=1)
            if os.path.basename(args.split()[0]) == executable:
                found.add(owner)
        return sorted(found)

    def wait_for_shell(machine):
        try:
            machine.wait_until_succeeds(HYPRLAND, timeout=300)
            machine.wait_until_succeeds(QUICKSHELL, timeout=300)
            machine.wait_until_succeeds(user_shell("hyprctl -i 0 version"), timeout=60)
        except AssertionError:
            # A compositor that crashed left its report; its own log went with the session.
            machine.log(whole_output(machine, f"tail -n +1 /home/{USER}/.cache/hyprland/*.txt 2>&1 || true"))
            raise
        for executable in ["Hyprland", "quickshell"]:
            found = owners(machine, executable)
            machine.log(f"{executable} runs as {found}")
            assert found == [USER], f"{executable} runs as {found}, expected [{USER!r}]"
        # The session starts on color.wallpaper.base: the running shell is ready once the wallpaper on every screen has appeared (TASKS.md T35).
        wait_for_output(machine, user_shell(shlex.join([QS, "ipc", "call", "--", "background", "appearing"]) + " 2>&1"), lambda output: output == "\n", timeout=120)

    # Each test but shell-supervision's calls it for every session of the main shell, before the machine stops or the session's compositor exits (the end of a session can cut the connection legally): in the journal of ely-shell and the shell after the cursor since, or else of this boot, the shell never lost its Wayland connection, and ely-shell restarted it only after the `killed` SIGKILLs the test sent it.
    def assert_shell_kept(node, killed=0, since=None):
        start = f"--after-cursor={shlex.quote(since)}" if since else "-b"
        lines = whole_output(node, f"journalctl --no-pager -o cat -t ely-shell {start}").splitlines()
        lost = [line for line in lines if "experienced a fatal error" in line or line.endswith(", starting it again")]
        node.log(f"shell connection losses and restarts in {len(lines)} lines since {since or 'the boot'}: {lost}")
        assert lines, f"{node.name}: no shell output since {since or 'the boot'}"
        assert lost == ["ely-shell: the shell exited with 137, starting it again"] * killed, f"{node.name}: {lost}"

    # After a session's compositor exits, once journald has read ely-shell's stream to its end: the cursor the next session's assert_shell_kept starts after.
    def shell_ended(node):
        # Under the driver's set -euo pipefail only grep's 1 (every stream file read, none matched) ends the wait; its 2 (a file gone mid-read) keeps waiting, with grep's error in the log.
        node.wait_until_fails("grep -rqx IDENTIFIER=ely-shell /run/systemd/journal/streams || test $? -ne 1", timeout=60)
        cursor = node.succeed("journalctl --no-pager -n 1 -o cat --show-cursor").splitlines()[-1]
        assert cursor.startswith("-- cursor: "), cursor
        node.log(f"the session's shell ended at {cursor}")
        return cursor.removeprefix("-- cursor: ")
  '';

  # The shell's IPC through `qs` (QS of pythonHelpers), after pythonHelpers: qs_line and ipc_line build quoted command lines, ipc, ipc_void, ipc_prop and wait_ipc call a target's function or read a property, wait_prop waits for a property, wait_json waits for a command's JSON, dispatch runs one Hyprland dispatch.
  ipcHelpers = ''
    import json

    def one_line(output):
        assert output.endswith("\n") and output.count("\n") == 1, repr(output)
        return output[:-1]

    # One `qs` command line, each argument quoted on its own; stderr joins stdout.
    def qs_line(*args):
        return shlex.join([QS, *args]) + " 2>&1"

    # Quickshell 0.3.2 `qs ipc` exits 0 even for a missing target or function and reports it on stderr, so stderr is part of the checked output. `--` ends CLI11's options, so arguments starting with `-` arrive as they are.
    def ipc_line(target, *args):
        return qs_line("ipc", "call", "--", target, *args)

    def ipc_command(target, *args):
        return user_shell(ipc_line(target, *args))

    def ipc_void(target, *args):
        output = machine.succeed(ipc_command(target, *args))
        assert output == "", repr(output)

    def ipc(target, *args):
        return one_line(machine.succeed(ipc_command(target, *args)))

    # Rule 6 judges motion with the wallpaper paused (docs/design.md 1.8); `background toggle` does not tell which way it went.
    def assert_wallpaper_paused():
        assert ipc("background", "pausedScreens") != "", "rule 6 judges a motion while the wallpaper drifts"

    def ipc_prop(target, name):
        return one_line(machine.succeed(user_shell(qs_line("ipc", "prop", "get", "--", target, name))))

    def wait_ipc(predicate, target, *args):
        return one_line(wait_for_output(machine, ipc_command(target, *args), lambda output: predicate(one_line(output))))

    def wait_prop(expected, target, name, timeout=60):
        wait_for_output(machine, user_shell(qs_line("ipc", "prop", "get", "--", target, name)), lambda output: one_line(output) == expected, timeout)

    def wait_json(command, predicate):
        return json.loads(wait_for_output(machine, user_shell(command), lambda output: predicate(json.loads(output))))

    def dispatch(lua):
        reply = machine.succeed(user_shell(f"hyprctl -i 0 dispatch {shlex.quote(lua)}")).strip()
        assert reply == "ok", f"{lua}: {reply}"

    def screen_state(output):
        screens = json.loads(output)
        assert len(screens) == 1, screens
        return screens[0]

    def bar_state():
        return screen_state(ipc("bar", "state"))

    def wait_bar(predicate):
        state = screen_state(wait_ipc(lambda output: predicate(screen_state(output)), "bar", "state"))
        machine.log(f"bar: {json.dumps(state, ensure_ascii=False)}")
        return state
  '';

  # Single-machine desktop helpers after pythonHelpers and ipcHelpers: monitor/layer queries, QMP tablet pointer and clicks, colour tokens and popout motion log parsing.
  pointerHelpers = ''
    _COLORS = json.load(open("${../../../design/tokens.json}"))["color"]

    def monitor():
        monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
        assert len(monitors) == 1, monitors
        return monitors[0]

    def layers(namespace):
        data = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
        return [layer for screen in data.values() for level in screen["levels"].values() for layer in level if layer["namespace"] == namespace]

    def pointer_at(x, y):
        pointer_at_on(x, y, monitor())

    def click_at(x, y, button="left"):
        click_at_on(x, y, monitor(), button)

    def centre(rect):
        return rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2

    def click_rect(rect, button="left"):
        click_at(*centre(rect), button)

    # A colour token of design/tokens.json as (r, g, b), and whether a pixel is within 2 of it per channel.
    def rgb(name):
        value = _COLORS[name]
        return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))

    def near(pixel, color):
        return all(abs(pixel[i] - color[i]) <= 2 for i in range(3))

    # The popout's motions in `log` (Popout.qml's frame log): kind, how it ended and its frames as [ms, reach, left, right].
    def popout_motions(log):
        import re
        return [(kind, how, json.loads(frames)) for kind, how, frames in re.findall(r"bar: popout (\w+) motion (\w+) at left -?\d+, right -?\d+, reach -?\d+; frames (\[.*\])", log)]
  '';

  # Screenshot and logical-pixel readers after pointerHelpers, for tests with Pillow in extraPythonPackages.
  imageHelpers = ''
    def screenshot(name):
        from PIL import Image
        path = os.path.join(os.environ["TMPDIR"], f"{name}.png")
        machine.screenshot(path)
        return Image.open(path).convert("RGB")

    # The screenshot pixel at logical (x, y) on the only monitor.
    def pixel(picture, x, y):
        scale = monitor()["scale"]
        return picture.getpixel((int(x * scale), int(y * scale)))

    # The screenshot once the logical rectangle (x, y, width, height) matches the screenshot before it and, with a baseline, differs from that: drawn and still.
    def wait_for_drawn(baseline, rect, timeout=60):
        from PIL import ImageChops
        scale = monitor()["scale"]
        box = tuple(round(value * scale) for value in (rect[0], rect[1], rect[0] + rect[2], rect[1] + rect[3]))
        previous, picture, changed, moving = None, None, None, None

        def check(last_try):
            nonlocal previous, picture, changed, moving
            picture = screenshot("drawn")
            region = picture.crop(box)
            changed = box if baseline is None else ImageChops.difference(region, baseline.crop(box)).getbbox()
            moving = None if previous is None else ImageChops.difference(region, previous).getbbox()
            drawn = changed is not None and previous is not None and moving is None
            previous = region
            if last_try and not drawn:
                raise AssertionError(f"timed out after {timeout}s waiting for {rect} to be drawn: last change from the baseline at {changed}, from the screenshot before at {moving}")
            return drawn

        with machine.nested(f"waiting for {rect} to be drawn"):
            retry(check, timeout=dt.timedelta(seconds=timeout))
        return picture
  '';

  # Rule 6 (docs/design.md 1.8) through node (its path is the argument) on frame logs of one travel, [ms, edge] frames that end where the motion stopped, after ipcHelpers with TOKENS loaded: judge by tools/lib/reference.mjs judgeSpring for the liquid motion, judge_curve by judgeMotion for a bezier token against an export of its ranges; each gives the verdict, None when fewer than 5 are usable (D25), and the excluded count.
  motionHelpers = node: ''
    import re
    import subprocess

    REFERENCE = "${../../../tools/lib}/reference.mjs"

    def judge_frames(name, script, payload):
        result = subprocess.run(["${node}", "--input-type=commonjs", "-e", f"(async () => {{ const r = await import({json.dumps(REFERENCE)}); const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8')); const recordings = input.recordings.map((frames) => frames.map((frame) => ({{ ms: frame[0], edge: frame[1] }}))); {script} }})().catch((error) => {{ console.error(error); process.exitCode = 1; }})"], input=json.dumps(payload), capture_output=True, text=True)
        for frames in payload["recordings"]:
            machine.log(f"{name}: longest frame interval {max(b[0] - a[0] for a, b in zip(frames, frames[1:]))} ms: {frames}")
        short = re.search(r"only (\d+) of (\d+) recordings are usable, rule 6 needs", result.stderr)
        if result.returncode != 0 and short:
            machine.log(f"{name}: {short.group(0)}")
            return None, int(short.group(2)) - int(short.group(1))
        assert result.returncode == 0, result.stderr.strip()
        verdict = json.loads(result.stdout)
        machine.log(f"{name}: {json.dumps(verdict)}")
        return verdict, verdict["excluded"]

    def judge(recordings, **options):
        assert_wallpaper_paused()
        return judge_frames("spring motion", "console.log(JSON.stringify(r.judgeSpring(recordings, { ...input.options, spring: input.spring })));", {"recordings": recordings, "options": options, "spring": TOKENS["motion"]["spring"]})

    def judge_curve(recordings, token, ranges, travel):
        motion = {"curve": TOKENS["motion"]["curve"][token], "ms": TOKENS["motion"]["duration"][token]}
        return judge_frames(token, "const motion = r.tokenMotion(input.motion); console.log(JSON.stringify(r.judgeMotion(recordings, { ...r[input.ranges], peakOver: motion.peakOver, predicted: r.predictMotion(motion, input.travel), rests: true })));", {"recordings": recordings, "motion": motion, "ranges": ranges, "travel": travel})
  '';

  # The login screen (greeter/), after ipcHelpers: greeter_shell runs a command as the greeter user in its runtime directory, greeter_state waits for the greeter's state (its IPC reader) to satisfy a check, greeter_login types a password once the card has the keyboard.
  greeterHelpers = ''
    def greeter_shell(command):
        return f"runuser -u greeter -- env -u DISPLAY XDG_RUNTIME_DIR=/run/user/$(id -u greeter) WAYLAND_DISPLAY=wayland-1 {command}"

    def greeter_json(output):
        try:
            return json.loads(one_line(output))
        except (AssertionError, json.JSONDecodeError):
            return None

    def greeter_state(node, predicate, timeout=120):
        """Wait for the greeter's state to satisfy predicate; while no greeter runs, `qs ipc` answers with an error, which never matches."""
        command = greeter_shell(qs_line("ipc", "-p", "/etc/ely/greeter", "call", "--", "greeter", "state"))
        state = greeter_json(wait_for_output(node, command, lambda output: greeter_json(output) is not None and predicate(greeter_json(output)), timeout))
        node.log(f"greeter: {json.dumps(state, ensure_ascii=False)}")
        return state

    def ready(state):
        return state["ui"] == "submit" and state["settled"] and state["card"] is not None and state["card"]["focused"]

    def greeter_type(node, text):
        """Type text into the login screen with key repeat off in the login Hyprland, which a greeter restart starts anew."""
        node.succeed(greeter_shell(NO_KEY_REPEAT))
        node.send_chars(text)

    def greeter_login(node, password):
        greeter_state(node, ready, timeout=300)
        greeter_type(node, f"{password}\n")
  '';
}
