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
