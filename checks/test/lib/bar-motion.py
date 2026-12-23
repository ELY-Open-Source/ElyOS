# The bar test's motion helpers (checks/test/bar.nix), after recording.py: the edges in its screen recordings, the popout's frame log, and design.md 1.8 rule 6 judged with tools/lib/reference.mjs.

# Each frame's edge: the last color.bg pixel of the run from the start.
def edges(recording):
    result = []
    for row in recording["pixels"]:
        x = 0
        while x < len(row) and near(row[x], BG):
            x += 1
        result.append(x - 1)
    return result


# The bar's own motion logs in `log` (BarWindow.qml's FrameAnimation): kind ("open" or "close") and frames as [ms, edge].
def bar_motions(log):
    return [(kind, json.loads(frames)) for kind, frames in re.findall(r"bar: bar on \S+ motion (open|close) ended; frames (\[.*\])", log)]


# Toggles the bar once and returns the completed motion's [ms, edge] frame log.
def bar_toggle_motion(kind):
    cursor = log_cursor()
    ipc_void("bar", "toggle")
    log = wait_for_output(machine, log_since_cmd(cursor), lambda log: len(bar_motions(log)) >= 1, whole=True)
    motions = bar_motions(log)
    assert motions[0][0] == kind, motions
    return motions[0][1]


# Judges bar frame logs of one action by design.md 1.8 rule 6 with tools/lib/reference.mjs, on the driver's side; `ranges` names its export; the verdict, None when too few are usable, and the excluded count.
def judge_bar(logs, token, rebound, ranges, travel):
    assert_wallpaper_paused()
    motion = {"curve": MOTION["curve"][token], "ms": MOTION["duration"][token]}
    if rebound:
        motion["rebound"] = {"nudgePx": MOTION["distance"]["nudge"], "ms": MOTION["duration"]["fast"], "curve": MOTION["curve"]["decelerate"]}
    for frames in logs:
        machine.log(f"{token}: longest frame interval {max(b[0] - a[0] for a, b in zip(frames, frames[1:]))} ms: {frames}")
    script = (
        f"const r = await import({json.dumps(REFERENCE)});"
        "const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));"
        "const recordings = input.logs.map((frames) => frames.map((frame) => ({ ms: frame[0], edge: frame[1] })));"
        "const motion = r.tokenMotion(input.motion);"
        "console.log(JSON.stringify(r.judgeMotion(recordings, { ...r[input.ranges], peakOver: motion.peakOver, predicted: r.predictMotion(motion, input.travel), rests: true })));"
    )
    result = subprocess.run([NODE, "--input-type=commonjs", "-e", f"(async () => {{ {script} }})().catch((error) => {{ console.error(error); process.exitCode = 1; }})"], input=json.dumps({"logs": logs, "motion": motion, "ranges": ranges, "travel": travel}), capture_output=True, text=True)
    # Fewer than five usable recordings (D25): no verdict, so the caller records more.
    short = re.search(r"only (\d+) of (\d+) recordings are usable, rule 6 needs", result.stderr)
    if result.returncode != 0 and short:
        machine.log(f"{token}: {short.group(0)}")
        return None, int(short.group(2)) - int(short.group(1))
    assert result.returncode == 0, f"{token}: {result.stderr.strip()}"
    verdict = json.loads(result.stdout)
    return verdict, verdict["excluded"]


# Cross-checks one screen recording of `bar toggle` against the bar's own frame log: drawn edges match logged edges (±1 px) in order, from start to end, with at least 2 intermediate positions (design.md 1.8).
def bar_drawn_as_logged(kind):
    cursor = log_cursor()
    rec = record_toggle()
    log = wait_for_output(machine, log_since_cmd(cursor), lambda log: len(bar_motions(log)) >= 1, whole=True)
    motions = bar_motions(log)
    assert [m[0] for m in motions] == [kind], motions
    logged = [frame[1] for frame in motions[0][1]]
    drawn = [y + 1 for y in rec]
    origin, end = logged[0], logged[-1]
    machine.log(f"bar toggle {kind}: drawn {drawn}, logged {logged}")
    assert abs(drawn[0] - origin) <= 1 and abs(drawn[-1] - end) <= 1, (drawn, origin, end)
    assert len({place for place in drawn if min(origin, end) + 1 < place < max(origin, end) - 1}) >= 2, (drawn, origin, end)
    at = 0
    for place in drawn:
        while at < len(logged) and abs(place - logged[at]) > 1:
            at += 1
        assert at < len(logged), (place, drawn, logged)


# Where the popout may be (Popout.qml's bounds): its sides between the frame's corners, its bottom edge down to the bottom frame's corners.
def popout_bounds():
    screen = monitor()
    corner = FRAME + 2 * RADIUS
    return {"left": corner, "right": round(screen["width"] / screen["scale"] - corner), "reach": round(screen["height"] / screen["scale"] - BAR_HEIGHT - corner)}



# The edges each popout motion in `log` starts from (Popout.qml's run): kind and {edge: px}.
def popout_starts(log):
    return [(kind, json.loads(start)) for kind, start in re.findall(r"bar: popout (\w+) motion starts from (\{[^}]*\})", log)]


# Runs `action` and returns the frames of the first popout motion after it, a motion of `kind` that ran to its end.
def popout_motion(action, kind):
    cursor = log_cursor()
    action()
    log = wait_for_output(machine, log_since_cmd(cursor), lambda log: any(how == "ended" for _, how, _ in popout_motions(log)), whole=True)
    motions = popout_motions(log)
    assert motions[0][:2] == (kind, "ended"), motions
    return motions[0][2]


# The edge rule 6 judges in a popout motion's frames (design.md 1.8): the bottom one (1), or for a move whose bottom edge travels under the timing threshold the side (2 left, 3 right) that travels further; with its room to the bound it moves toward (the bar for a bottom edge moving up), None for a right edge moving left.
def judged_edge(frames, bounds):
    travel = {i: frames[-1][i] - frames[0][i] for i in [1, 2, 3]}
    edge = 1 if abs(travel[1]) >= 5 else max([2, 3], key=lambda i: abs(travel[i]))
    end = frames[-1][edge]
    least = min(frames[0][3] - frames[0][2], frames[-1][3] - frames[-1][2]) / 2
    rooms = {(1, True): bounds["reach"] - end, (1, False): end, (2, False): end - bounds["left"], (2, True): bounds["right"] - least - end, (3, True): bounds["right"] - end}
    return edge, rooms.get((edge, travel[edge] > 0))


# Judges the popout's frame logs of one action by design.md 1.8 rule 6 for the liquid motion (tools/lib/reference.mjs judgeSpring) on the edge judged_edge picks, on the driver's side; the verdict with its edge, None when too few are usable, and the excluded count.
def judge_spring(name, logs, closing, bounds):
    assert_wallpaper_paused()
    edge, room = judged_edge(logs[0], bounds)
    for frames in logs:
        machine.log(f"{name}: longest frame interval {max(b[0] - a[0] for a, b in zip(frames, frames[1:]))} ms: {frames}")
    script = (
        f"const r = await import({json.dumps(REFERENCE)});"
        "const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));"
        "const recordings = input.logs.map((frames) => frames.map((frame) => ({ ms: frame[0], edge: frame[input.edge] })));"
        "console.log(JSON.stringify(r.judgeSpring(recordings, { spring: input.spring, closing: input.closing, roomPx: input.room ?? Infinity })));"
    )
    result = subprocess.run([NODE, "--input-type=commonjs", "-e", f"(async () => {{ {script} }})().catch((error) => {{ console.error(error); process.exitCode = 1; }})"], input=json.dumps({"logs": logs, "edge": edge, "spring": MOTION["spring"], "closing": closing, "room": room}), capture_output=True, text=True)
    # Fewer than five usable recordings (D25): no edge, so the caller records more.
    short = re.search(r"only (\d+) of (\d+) recordings are usable, rule 6 needs", result.stderr)
    if result.returncode != 0 and short:
        machine.log(f"{name}: {short.group(0)}")
        return None, int(short.group(2)) - int(short.group(1))
    assert result.returncode == 0, f"{name}: {result.stderr.strip()}"
    verdict = json.loads(result.stdout)
    machine.log(f"{name}: edge {edge}, room {room}: {json.dumps(verdict)}")
    return verdict | {"edge": edge}, verdict["excluded"]


# Whether `pixel` is `under` darkened by shadow.frame, black at some opacity over it.
def shaded(pixel, under):
    k = sum(pixel) / max(sum(under), 1)
    return k <= 1.02 and all(abs(pixel[i] - under[i] * k) <= 3 for i in range(3))


# One screen recording of `action`: the bottom edge (1) on the column `line` from the bar's last row, the lowest pixel that is not the paused desktop in `bare` (a screenshot without the popout) or its shadow, so content the drawer cuts does not hide it, or the left (2) or right (3) edge on the row `line` between the bounds. Each drawn edge is a logged one (±1 px) in the log's order, from where the motion starts to where it ends, with at least 2 places strictly between the two: what it draws is what it logs (design.md 1.8, the timing of rule 6).
def drawn_as_logged(edge, line, action, seconds, kind, bounds, bare):
    cursor = log_cursor()
    if edge == 1:
        under = [bare.getpixel((line, BAR_HEIGHT - 1 + y)) for y in range(POPOUT_SPAN)]
        drawn = []
        for column in record(f"{line},{BAR_HEIGHT - 1} 2x{POPOUT_SPAN}", action, seconds, column=True)["pixels"]:
            y = POPOUT_SPAN - 1
            while y >= 0 and not near(column[y], BG) and shaded(column[y], under[y]):
                y -= 1
            drawn.append(y)
    else:
        rows = record(f"{bounds['left']},{line} {bounds['right'] - bounds['left']}x2", action, seconds)["pixels"]
        on = [[x for x, pixel in enumerate(row) if near(pixel, BG)] for row in rows]
        assert all(on), "a frame without the drawer on the row"
        drawn = [bounds["left"] + (xs[0] if edge == 2 else xs[-1] + 1) for xs in on]
    log = wait_for_output(machine, log_since_cmd(cursor), lambda log: any(how == "ended" for _, how, _ in popout_motions(log)), whole=True)
    motions, starts = popout_motions(log), popout_starts(log)
    assert [motion[:2] for motion in motions] == [(kind, "ended")] and [kind for kind, _ in starts] == [kind], (motions, starts)
    frames = motions[0][2]
    if edge == 1:
        # The column clear of the drawer's corners all through the motion, where the bottom edge is a whole row.
        assert all(left + RADIUS <= line and line + 2 <= right - RADIUS for _, _, left, right in frames), (line, frames)
    else:
        # The row where the side is a column to within 0.01 px: at most 1 px into the drawer's corners, min(RADIUS, reach / 2) at its top and bottom (motion.mjs neckAt), so a one-line popout has one.
        assert all(min(RADIUS, reach / 2) - 1 <= line - BAR_HEIGHT and line + 1 - BAR_HEIGHT <= reach - min(RADIUS, reach / 2) + 1 for _, reach, _, _ in frames), (line, frames)
    origin, end = starts[0][1][["reach", "left", "right"][edge - 1]], frames[-1][edge]
    logged = [origin] + [frame[edge] for frame in frames]
    machine.log(f"popout {kind}, edge {edge}: drawn {drawn}, logged {logged}")
    assert abs(drawn[0] - origin) <= 1 and abs(drawn[-1] - end) <= 1, (drawn, origin, end)
    assert len({place for place in drawn if min(origin, end) + 1 < place < max(origin, end) - 1}) >= 2, (drawn, origin, end)
    at = 0
    for place in drawn:
        while at < len(logged) and abs(place - logged[at]) > 1:
            at += 1
        assert at < len(logged), (place, drawn, logged)


# One recording of `bar toggle`: the screen column EDGE_COLUMN from 300 ms before the toggle until 1500 ms after it.
def record_toggle():
    def toggle():
        # At the lowest priority, the IPC client and su take less of the VM's CPU from the shell and the compositor while the motion starts.
        output = machine.succeed(f"nice -n 19 {ipc_command('bar', 'toggle')}")
        assert output == "", repr(output)
    return edges(record(f"{EDGE_COLUMN},0 2x{EDGE_SPAN}", toggle, 1.5, column=True))
