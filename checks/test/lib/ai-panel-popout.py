# The ai-panel in the bar's popout (checks/test/ai-panel.nix, T34): the tablet pointer and clicks on its controls, where the popout puts it, its growth from the AI entry's preview, the fade of its secondary controls (docs/design.md 2.10) and the provider menu's look and spring (A3).

def rgb(name):
    value = TOKENS["color"][name]
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))

def near(pixel, color):
    return all(abs(pixel[i] - color[i]) <= 2 for i in range(3))

def screen():
    monitors = json.loads(hypr("-j monitors"))
    assert len(monitors) == 1, monitors
    return monitors[0]

def bar():
    screens = json.loads(one_line(machine.succeed(user_shell(f"{QS} ipc call bar state 2>&1"))))
    assert len(screens) == 1, screens
    return screens[0]

def wait_bar(predicate):
    found = json.loads(one_line(wait_for_output(machine, user_shell(f"{QS} ipc call bar state 2>&1"), lambda output: predicate(json.loads(one_line(output))[0]))))[0]
    machine.log(f"bar: {json.dumps(found['popout'], ensure_ascii=False)[:2000]}")
    return found

def control(name):
    x, y, width, height = (float(value) for value in one_line(machine.succeed(ipc_command("rect", name))).split())
    return {"x": x, "y": y, "width": width, "height": height}

def wait_opacity(name, value):
    wait_for_output(machine, ipc_command("shown", name), lambda output: float(one_line(output)) == value)

def screenshot(name):
    path = os.path.join(os.environ["TMPDIR"], f"{name}.png")
    machine.screenshot(path)
    return Image.open(path).convert("RGB")

# The pixel at logical (x, y), the centre of the physical pixel covering it.
def pixel(picture, x, y):
    scale = screen()["scale"]
    return picture.getpixel((int(x * scale), int(y * scale)))

# Where the drawer may be (Popout.qml bounds), in logical pixels.
def popout_bounds():
    found = screen()
    corner = FRAME + 2 * RADIUS
    return {"left": corner, "right": round(found["width"] / found["scale"] - corner), "reach": round(found["height"] / found["scale"] - BAR_HEIGHT - corner)}

# The popout's motions in `log` (Popout.qml's frame log): kind, how it ended and its frames as [ms, reach, left, right].
def popout_motions(log):
    return [(kind, how, json.loads(frames)) for kind, how, frames in re.findall(r"bar: popout (\w+) motion (\w+) at left -?\d+, right -?\d+, reach -?\d+; frames (\[.*\])", log)]

# The popout under the AI entry, at the ai-panel's width, from the bar's bottom edge, no taller than its bounds.
def check_placed(popout, entry):
    bounds = popout_bounds()
    rect = popout["rect"]
    left = round(max(bounds["left"], min(bounds["right"] - rect["width"], entry["x"] + entry["width"] / 2 - rect["width"] / 2)))
    assert popout["item"] == "chat" and popout["pinned"] is True, popout
    assert rect["y"] == BAR_HEIGHT and rect["width"] == TOKENS["size"]["aiPanel"]["width"] and rect["x"] == left, (rect, entry, bounds)
    assert 0 < rect["height"] <= bounds["reach"], (rect, bounds)

# An edge of the drawer that moves from `start` towards `end` passes at least two positions between them, never goes back behind `start`, and does not turn back before it first reaches `end`.
def check_growth(values, start, end):
    sign = 1 if end >= start else -1
    assert start == end or len({value for value in values if min(start, end) < value < max(start, end)}) >= 2, (values, start, end)
    assert all(sign * (value - start) >= 0 for value in values), (values, start, end)
    first = next((i for i, value in enumerate(values) if sign * (value - end) >= 0), len(values) - 1)
    assert all(sign * (b - a) >= 0 for a, b in zip(values[:first + 1], values[1:first + 1])), (values, start, end)

# Judges the provider menu's opening motions, [ms, drawn height] frames, by design.md 1.8 rule 6 for the liquid motion (tools/lib/reference.mjs judgeSpring); the verdict, None when fewer than 5 are usable (D25), and the excluded count.
def judge_menu(logs):
    script = (
        f"const r = await import({json.dumps(REFERENCE)});"
        "const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));"
        "const recordings = input.logs.map((frames) => frames.map((frame) => ({ ms: frame[0], edge: frame[1] })));"
        "console.log(JSON.stringify(r.judgeSpring(recordings, { spring: input.spring })));"
    )
    result = subprocess.run([NODE, "--input-type=commonjs", "-e", f"(async () => {{ {script} }})().catch((error) => {{ console.error(error); process.exitCode = 1; }})"], input=json.dumps({"logs": logs, "spring": TOKENS["motion"]["spring"]}), capture_output=True, text=True)
    short = re.search(r"only (\d+) of (\d+) recordings are usable, rule 6 needs", result.stderr)
    if result.returncode != 0 and short:
        machine.log(f"provider menu: {short.group(0)}")
        return None, int(short.group(2)) - int(short.group(1))
    assert result.returncode == 0, result.stderr.strip()
    verdict = json.loads(result.stdout)
    machine.log(f"provider menu: {json.dumps(verdict)}")
    return verdict, verdict["excluded"]

# The bar's popout surface that shows the ai-panel.
def panel_origin():
    layers = json.loads(hypr("-j layers"))
    found = [(layer["x"], layer["y"]) for monitor in layers.values() for level in monitor["levels"].values() for layer in level if layer["namespace"] == "ely-bar-popout"]
    assert len(found) == 1, layers
    return found[0]

def centre(name):
    wait_state(lambda found: found["settled"])
    x, y, width, height = (float(value) for value in one_line(machine.succeed(ipc_command("rect", name))).split())
    left, top = panel_origin()
    return round(left + x + width / 2), round(top + y + height / 2)

# A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen in physical pixels); a hyprctl cursor warp inside one surface sends the shell no motion, so hover never updates (TASKS.md T34).
def pointer_to(x, y):
    monitor = screen()
    events: Any = {"events": [{"type": "abs", "data": {"axis": axis, "value": round(position * monitor["scale"] / size * 0x7FFF)}} for axis, position, size in [("x", x, monitor["width"]), ("y", y, monitor["height"])]]}
    qmp = machine.qmp_client
    assert qmp is not None
    qmp.send("input-send-event", events)

# A real click: the tablet moves the pointer onto the control's centre, then QEMU presses and releases the left button.
def click(name):
    pointer_to(*centre(name))
    machine.send_monitor_command("mouse_button 1")
    machine.send_monitor_command("mouse_button 0")
