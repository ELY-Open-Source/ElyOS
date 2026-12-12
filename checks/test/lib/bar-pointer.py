# The bar test's real pointer (checks/test/bar.nix): the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen).

# QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
def send_events(events):
    qmp = machine.qmp_client
    assert qmp is not None
    arguments: Any = {"events": events}
    qmp.send("input-send-event", arguments)

# The middle of `rect` in logical pixels of `screen` (a monitor of hyprctl, by default the only one); the tablet spans `layout`, all the monitors (Hyprland's CPointerManager::warpAbsolute), by default `screen` alone.
def pointer_events(rect, screen=None, layout=None):
    layout = layout or ([screen] if screen else json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors"))))
    screen = screen or screen_state(json.dumps(layout))
    boxes = [(m["x"], m["y"], m["x"] + m["width"] / m["scale"], m["y"] + m["height"] / m["scale"]) for m in layout]
    left, top = min(box[0] for box in boxes), min(box[1] for box in boxes)
    at = {"x": (screen["x"] + rect["x"] + rect["width"] / 2 - left) / (max(box[2] for box in boxes) - left), "y": (screen["y"] + rect["y"] + rect["height"] / 2 - top) / (max(box[3] for box in boxes) - top)}
    return [{"type": "abs", "data": {"axis": axis, "value": round(at[axis] * 0x7FFF)}} for axis in ["x", "y"]]

def pointer_to(rect, screen=None, layout=None):
    send_events(pointer_events(rect, screen, layout))

# The desktop's middle, away from the bar, where a click dismisses an open popout; waits until no popout is left.
def pointer_away():
    pointer_to({"x": 640, "y": 400, "width": 0, "height": 0})
    if bar_state()["popout"]["shown"]:
        press("left")
    return wait_bar(popout_closed)

def press(button):
    for down in [True, False]:
        send_events([{"type": "btn", "data": {"down": down, "button": button}}])

def click(rect):
    pointer_to(rect)
    press("left")
