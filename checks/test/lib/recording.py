# Screen recordings for the motion tests, after desktop.nix's helpers with RECORDING set to a guest path; the guest needs wf-recorder and ffmpeg.
import math

# One recording (the VM's scale is 1) of the screen area `geometry` ("x,y wxh") from at least 300 ms before `action` until `seconds` after it, through `shell` into the compositor: framemd5 text and each frame's first column (`column`) or first row as RGB pixels.
def record(geometry, action, seconds, column=False, shell=user_shell):
    machine.succeed(shell(f"rm -f {RECORDING}; WAYLAND_DEBUG=1 setsid -f wf-recorder -D -y -c rawvideo -g '{geometry}' -f {RECORDING} >{RECORDING}.log 2>&1 </dev/null"))
    # The recorder starts late on a loaded machine: its first frame has to be the screen at rest (TASKS.md T77b).
    machine.succeed(f"timeout 60 sh -c 'until grep -q \"screencopy_frame.*[.]ready(\" {RECORDING}.log; do sleep 0.05; done'")
    stolen = int(machine.succeed("head -1 /proc/stat").split()[8])
    elapse(0.3)
    action()
    elapse(seconds)
    # A recording's timing depends on the host: its load and the VM's CPU time taken by it (steal, in ticks of 10 ms) while it ran.
    machine.log(f"recording: host load {os.getloadavg()}, VM steal {int(machine.succeed('head -1 /proc/stat').split()[8]) - stolen} ticks")
    md5 = machine.succeed(shell(f"pkill -INT -x wf-recorder; while pgrep -x wf-recorder >/dev/null; do sleep 0.05; done; sed '/^\\[/d' {RECORDING}.log >&2; ffmpeg -v error -i {RECORDING} -fps_mode passthrough -f framemd5 -"))
    rows = [line.split(",") for line in md5.splitlines() if line.startswith("0,")]
    frames = len(rows)
    tb = re.search(r"^#tb 0: (\d+)/(\d+)$", md5, re.M)
    assert tb is not None, md5[:500]
    machine.log(f"recording: frames at {[round((int(row[2]) - int(rows[0][2])) * int(tb.group(1)) * 1000 / int(tb.group(2))) for row in rows]} ms")
    width, height = (int(n) for n in geometry.split()[1].split("x"))
    crop = f"1:{height}:0:0" if column else f"{width}:1:0:0"
    written = int(machine.succeed(shell(f"ffmpeg -v error -y -i {RECORDING} -fps_mode passthrough -vf crop={crop} -f rawvideo -pix_fmt rgb24 {RECORDING}.rgb; wc -c <{RECORDING}.rgb")))
    # The bytes come through the shared directory: a text dump on the command output arrived short (TASKS.md T27).
    machine.copy_from_machine(f"{RECORDING}.rgb", "recording")
    copied = os.path.join(machine.out_dir, "recording", os.path.basename(f"{RECORDING}.rgb"))
    with open(copied, "rb") as file:
        values = file.read()
    os.remove(copied)
    os.rmdir(os.path.dirname(copied))
    size = height if column else width
    # The packet sizes and the decoded byte count tell a short recording from a short transfer.
    assert len(values) == frames * size * 3, (len(values), written, frames, sorted({line.split(",")[4].strip() for line in md5.splitlines() if line.startswith("0,")}))
    machine.succeed(f"rm -f {RECORDING} {RECORDING}.log {RECORDING}.rgb")
    return {"md5": md5, "pixels": [[tuple(values[(f * size + i) * 3:(f * size + i) * 3 + 3]) for i in range(size)] for f in range(frames)]}


# The turning square (size.lock.seed, color.bg) as drawn on a recording of the screen's middle row, a frame drawing it when bg runs from `clear` px either side of the centre outwards no wider than the square at 45°: the first run of such frames straight after one without, frame by frame from its first, centred, tilted, each between two neighbouring logged widths (seed / cos rotation, ±3 px) in the log's order, at least 2 of them tilted, down to the seed, and then wider as the card opens.
def assert_square_turn(rows, bg, seed, rotations, clear, name):
    middle = len(rows[0]) // 2
    ends: list[tuple[int, int] | None] = []
    for row in rows:
        on = lambda x: all(abs(row[x][i] - bg[i]) <= 2 for i in range(3))
        left, right = middle - clear, middle + clear
        if not (on(left) and on(right)):
            ends.append(None)
            continue
        while left > 0 and on(left - 1):
            left -= 1
        while right < len(row) - 1 and on(right + 1):
            right += 1
        ends.append((left, right))
    # Width 0: no bg either side of the centre.
    widths = [0 if end is None else end[1] - end[0] + 1 for end in ends]
    expected = [seed / math.cos(math.radians(rotation)) for rotation in [45] + rotations]
    machine.log(f"{name} square: drawn widths {widths}, logged {[round(width) for width in expected]}")
    drawn = [0 < width <= expected[0] + 3 for width in widths]
    first = next((i for i in range(1, len(widths)) if drawn[i] and not drawn[i - 1]), None)
    assert first is not None, widths
    last = next((i for i in range(first + 1, len(widths)) if not drawn[i] or widths[i] > widths[i - 1] + 1), len(widths))
    assert last < len(widths) and widths[last] > widths[last - 1] + 1, (widths, expected)
    turn = widths[first:last]
    assert turn[0] > seed + 3, (widths, expected)
    assert len([width for width in turn if width > seed + 3]) >= 2 and abs(turn[-1] - seed) <= 3, (widths, expected)
    assert all(end is not None and abs(end[0] + end[1] + 1 - len(rows[0])) <= 2 for end in ends[first:last]), ends
    at = 0
    for width in turn:
        while at + 1 < len(expected) and width < expected[at + 1] - 3:
            at += 1
        assert expected[min(at + 1, len(expected) - 1)] - 3 <= width <= expected[at] + 3, (width, widths, expected)
