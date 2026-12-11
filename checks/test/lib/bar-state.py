# The bar test's state readers (checks/test/bar.nix): colours, the bar's state over IPC, the shell's log, monitors, and the checks of the bar's layout and popout lines.

def rgb(name):
    value = TOKENS["color"][name]
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))

BG, FOCUS, DANGER = rgb("bg"), rgb("focus"), rgb("danger")

def near(pixel, color):
    return all(abs(pixel[i] - color[i]) <= 2 for i in range(3))

def screen_state(output):
    screens = json.loads(output)
    assert len(screens) == 1, screens
    return screens[0]

def wait_bar(predicate):
    state = screen_state(wait_ipc(lambda output: predicate(screen_state(output)), "bar", "state"))
    machine.log(f"bar: {json.dumps(state, ensure_ascii=False)}")
    return state

def bar_state():
    return screen_state(ipc("bar", "state"))

def active_workspace(state):
    active = [slot["id"] for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
    assert len(active) <= 1, state["workspaces"]
    return active[0] if active else None

# Once its edges have arrived the capsule covers the active slot exactly.
def capsule_settled(state):
    active = [slot for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
    return len(active) == 1 and state["workspaces"]["capsule"] == {"visible": True, "x": active[0]["x"], "width": active[0]["width"], "height": BAR["workspaceActive"], "settled": True}

def shell_log():
    return machine.succeed(user_shell(qs_line("log", "--no-color")))

# A popout is no wider than a preview and its lines end inside its padding; a line longer than its room elides, and a line starting with each text in `long` is among those.
def check_lines(popout, long):
    rect = popout["rect"]
    machine.log(f"{popout['item']} popout {rect}: {popout['lines']}")
    assert rect["width"] <= BAR["popoutPreview"] + 2 * GAP, popout
    for line in popout["lines"]:
        assert line["x"] + line["width"] <= rect["x"] + rect["width"] - GAP + 0.5 and line["truncated"] == (line["implicitWidth"] > line["width"] + 0.5), (line, rect)
    assert all(any(line["text"].startswith(text) and line["truncated"] for line in popout["lines"]) for text in long), (long, popout["lines"])

def popout_closed(state):
    return state["popout"]["engaged"] is False and state["popout"]["item"] == ""

def monitor():
    monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
    assert len(monitors) == 1, monitors
    return monitors[0]

# reserved is [left, top, right, bottom].
def wait_reserved(top):
    wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["reserved"] for m in monitors] == [[FRAME, top, FRAME, FRAME]])

# The bar's items left to right with their screen rects, without the ones not shown: an empty tray, the more item while nothing folds, DND while off.
def bar_items(state):
    hidden = {"tray"} if state["tray"] == [] or not any(not item["folded"] for item in state["tray"]) else set()
    hidden |= set() if state["folding"] else {"more"}
    hidden |= set() if state["status"]["dnd"] else {"dnd"}
    return [(name, state["rects"][name]) for name in ["ai", "workspaces", "title", "tray", "more", "status", "clock", "session"] if name not in hidden]

# Each item inside the bar and centred on its height, the left group and the right group each GAP apart, the title clear of the right group.
def check_bar(state):
    width = monitor()["width"] / monitor()["scale"]
    items = bar_items(state)
    for name, rect in items + [(name, state["rects"][name]) for name in ["network", "volume"]]:
        assert rect["x"] >= FRAME and rect["x"] + rect["width"] <= width - FRAME and rect["y"] >= 0 and rect["y"] + rect["height"] <= BAR_HEIGHT, (name, rect)
        assert abs(rect["y"] + rect["height"] / 2 - BAR_HEIGHT / 2) <= 0.5, (name, rect)
    names = [name for name, _ in items]
    assert names[:3] == ["ai", "workspaces", "title"] and names[-3:] == ["status", "clock", "session"], names
    for (left, a), (right, b) in zip(items, items[1:]):
        between = b["x"] - (a["x"] + a["width"])
        if left == "tray" and right == "more":
            assert abs(between - TOKENS["space"]["sm"]) <= 0.5, (left, a, right, b)
        elif left == "title":
            assert between >= GAP - 0.5, (left, a, right, b)
        else:
            assert abs(between - GAP) <= 0.5, (left, a, right, b)

def layer_namespaces():
    layers = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
    return [layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level]

def screenshot(name):
    path = os.path.join(os.environ["TMPDIR"], f"{name}.png")
    machine.screenshot(path)
    return Image.open(path).convert("RGB")

# A pixel at logical (x, y).
def pixel(picture, x, y):
    scale = monitor()["scale"]
    return picture.getpixel((round(x * scale), round(y * scale)))

def darker(a, b):
    return all(x <= y for x, y in zip(a, b)) and sum(a) < sum(b)
