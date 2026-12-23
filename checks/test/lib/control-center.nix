# Python helpers shared by the control-center VM tests, after desktop.nix's pythonHelpers, ipcHelpers and pointerHelpers: the control center's state, the shell's log, and commands replaced or made unable to start.
{
  pythonHelpers = ''
    # Sets the one monitor's scale, its mode staying 1280 by 800.
    def set_scale(scale):
        lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "%s" })' % (monitor()["name"], scale)
        machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}"))
        wait_json("hyprctl -i 0 -j monitors", lambda monitors: len(monitors) == 1 and abs(monitors[0]["scale"] - scale) < 0.001)

    def state():
        return json.loads(ipc("control-center", "state"))

    def wait_state(predicate):
        found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "control-center", "state"))
        machine.log(f"control center: {json.dumps(found, ensure_ascii=False)}")
        return found

    def button(down):
        pointer_button(down)

    # A rect of the control center's state, in screen logical pixels: its view is shown in the bar's popout.
    def on_screen(rect):
        [layer] = layers("ely-bar-popout")
        return {"x": layer["x"] + rect["x"], "y": layer["y"] + rect["y"], "width": rect["width"], "height": rect["height"]}

    def click(rect):
        click_rect(rect)

    def park_pointer():
        screen = monitor()
        pointer_at(1, screen["height"] / screen["scale"] - 1)

    def open_settled():
        ipc_void("control-center", "open")
        return wait_state(lambda found: found["open"] and found["settled"])

    def close_gone():
        ipc_void("control-center", "close")
        wait_state(lambda found: not found["shown"])
        wait_for_output(machine, "true", lambda _: bar_state()["popout"]["item"] == "")

    # Presses Tab until the control with objectName focused has the keyboard focus; returns the state that showed it.
    def tab_to(focused):
        found = state()
        for _ in range(8):
            if found["focused"] == focused:
                return found
            previous = found["focused"]
            machine.send_key("tab")
            found = wait_state(lambda found: found["focused"] != previous)
        assert found["focused"] == focused, found["focused"]
        return found

    # The shell's log lines that contain text.
    def log_lines(text):
        return [line for line in whole_output(machine, user_shell(qs_line("log", "--no-color"))).splitlines() if text in line]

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
