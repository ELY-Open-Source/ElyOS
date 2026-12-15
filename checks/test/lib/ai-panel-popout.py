# The ai-panel in the bar's popout (checks/test/ai-panel.nix, T34): clicks on its controls, where the popout puts it, its growth from the AI entry's preview and the fade of its secondary controls (docs/design.md 2.10).

def control(name):
    x, y, width, height = (float(value) for value in ipc("ai-panel", "rect", name).split())
    return {"x": x, "y": y, "width": width, "height": height}

def wait_opacity(name, value):
    wait_for_output(machine, ai_command("shown", name), lambda output: float(one_line(output)) == value)

# Where the drawer may be (Popout.qml bounds), in logical pixels.
def popout_bounds():
    found = monitor()
    corner = FRAME + 2 * RADIUS
    return {"left": corner, "right": round(found["width"] / found["scale"] - corner), "reach": round(found["height"] / found["scale"] - BAR_HEIGHT - corner)}

# The popout under the AI entry, at the ai-panel's width, from the bar's bottom edge, no taller than its bounds.
def check_placed(popout, entry):
    bounds = popout_bounds()
    rect = popout["rect"]
    left = round(max(bounds["left"], min(bounds["right"] - rect["width"], entry["x"] + entry["width"] / 2 - rect["width"] / 2)))
    assert popout["item"] == "chat" and popout["shown"] is True, popout
    assert rect["y"] == BAR_HEIGHT and rect["width"] == TOKENS["size"]["aiPanel"]["width"] and rect["x"] == left, (rect, entry, bounds)
    assert 0 < rect["height"] <= bounds["reach"], (rect, bounds)

# An edge of the drawer that moves from `start` towards `end` passes at least two positions between them, never goes back behind `start`, and does not turn back before it first reaches `end`.
def check_growth(values, start, end):
    sign = 1 if end >= start else -1
    assert start == end or len({value for value in values if min(start, end) < value < max(start, end)}) >= 2, (values, start, end)
    assert all(sign * (value - start) >= 0 for value in values), (values, start, end)
    first = next((i for i, value in enumerate(values) if sign * (value - end) >= 0), len(values) - 1)
    assert all(sign * (b - a) >= 0 for a, b in zip(values[:first + 1], values[1:first + 1])), (values, start, end)

# The bar's popout surface that shows the ai-panel.
def panel_origin():
    [found] = layers("ely-bar-popout")
    return found["x"], found["y"]

def control_centre(name):
    wait_state(lambda found: found["settled"])
    x, y, width, height = (float(value) for value in ipc("ai-panel", "rect", name).split())
    left, top = panel_origin()
    return round(left + x + width / 2), round(top + y + height / 2)

# A real click: the tablet moves the pointer onto the control's centre, then QEMU presses and releases the left button.
def click(name):
    click_at(*control_centre(name))

def reply_actions(found):
    return {i: message["actions"] for i, message in enumerate(found["messages"]) if message["actions"] is not None}

# Continuously sends real wheel notches over QMP while reading IPC state, so Flickable stays moving across su+qs IPC latency.
def scroll_replies(step_s=0.08, max_reads=25):
    import threading
    seen: set[int] = set()
    reads: list[tuple[bool, dict[int, bool]]] = []

    def run_wheel(pattern, done_when, interval_s=step_s):
        stop = threading.Event()
        errors: list[BaseException] = []

        def wheel():
            try:
                i = 0
                while not stop.is_set():
                    machine.send_monitor_command(f"mouse_move 0 0 {pattern[i % len(pattern)]}")
                    i += 1
                    stop.wait(interval_s)
            except BaseException as error:
                errors.append(error)

        ticker = threading.Thread(target=wheel, daemon=True)
        ticker.start()
        try:
            for _ in range(max_reads):
                if errors:
                    break
                found = state()
                current = reply_actions(found)
                reads.append((found["moving"], current))
                if found["moving"]:
                    assert all(current.values()), (reads, found)
                    seen.update(current.keys())
                if done_when(found, current):
                    break
        finally:
            stop.set()
            ticker.join(timeout=5)
            assert not ticker.is_alive(), "wheel thread did not stop"
        if errors:
            raise errors[0]

    # Oscillate near the bottom reply, scroll up to the top reply, then oscillate one notch at a time so reply 1 stays in cacheBuffer.
    run_wheel((1, 1, -1, -1), lambda _, __: len(seen) >= 1)
    run_wheel((1,), lambda _, current: len(seen) >= 2 or 1 in current)
    if len(seen) < 2:
        run_wheel((-1, 1), lambda _, __: len(seen) >= 2, interval_s=0.12)
    return seen, reads
