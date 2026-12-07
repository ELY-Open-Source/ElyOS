# Python helpers shared by the control-center VM tests, after desktop.nix's pythonHelpers and ipcHelpers: the control center's state, real pointer input through QMP, the shell's log, and commands replaced or made unable to start.
{
  pythonHelpers = ''
    from typing import Any

    def monitor():
        monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
        assert len(monitors) == 1, monitors
        return monitors[0]

    def layers(namespace):
        data = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
        return [layer for screen in data.values() for level in screen["levels"].values() for layer in level if layer["namespace"] == namespace]

    def state():
        return json.loads(ipc("control-center", "state"))

    def wait_state(predicate):
        found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "control-center", "state"))
        machine.log(f"control center: {json.dumps(found, ensure_ascii=False)}")
        return found

    def bar():
        [found] = json.loads(ipc("bar", "state"))
        return found

    def prop(target, name):
        return one_line(machine.succeed(user_shell(qs_line("ipc", "prop", "get", "--", target, name))))

    # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen in physical pixels).
    # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
    def send_events(events):
        qmp = machine.qmp_client
        assert qmp is not None
        arguments: Any = {"events": events}
        qmp.send("input-send-event", arguments)

    def pointer_at(x, y):
        screen = monitor()
        send_events([{"type": "abs", "data": {"axis": axis, "value": round(position * screen["scale"] / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]])

    def button(down):
        send_events([{"type": "btn", "data": {"down": down, "button": "left"}}])

    def centre(rect):
        return rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2

    # A rect of the control center's state, in screen logical pixels.
    def on_screen(rect):
        [layer] = layers("ely-control-center")
        return {"x": layer["x"] + rect["x"], "y": layer["y"] + rect["y"], "width": rect["width"], "height": rect["height"]}

    def click(rect):
        pointer_at(*centre(rect))
        button(True)
        button(False)

    def park_pointer():
        screen = monitor()
        pointer_at(1, screen["height"] / screen["scale"] - 1)

    def open_settled():
        ipc_void("control-center", "open")
        return wait_state(lambda found: found["open"] and found["settled"])

    def close_gone():
        ipc_void("control-center", "close")
        wait_state(lambda found: not found["shown"])
        wait_for_output(machine, "true", lambda _: layers("ely-control-center") == [])

    # Presses Tab until the control with objectName focused has the keyboard focus.
    def tab_to(focused):
        for _ in range(8):
            if state()["focused"] == focused:
                return
            previous = state()["focused"]
            machine.send_key("tab")
            wait_state(lambda found: found["focused"] != previous)
        assert state()["focused"] == focused, state()["focused"]

    # The shell's log lines that contain text.
    def log_lines(text):
        return [line for line in machine.succeed(user_shell(qs_line("log", "--no-color"))).splitlines() if text in line]

    # Mounts replacement over the executable the session finds as name, until restore_command.
    def replace_command(name, replacement):
        target = machine.succeed(user_shell(f"readlink -f \"$(command -v {name})\"")).strip()
        machine.succeed(f"mount --bind {replacement} {target}")
        return target

    # Makes the executable the session finds as name unable to start (no execute bit), until restore_command.
    def break_command(name):
        machine.succeed("install -m 644 /dev/null /run/ely-test-unstartable")
        return replace_command(name, "/run/ely-test-unstartable")

    def restore_command(target):
        machine.succeed(f"umount {target}")
  '';
}
