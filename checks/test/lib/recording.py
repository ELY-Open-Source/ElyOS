# Screen recordings for the motion tests, after desktop.nix's helpers with RECORDING set to a guest path; the guest needs wf-recorder and ffmpeg.

# One recording (the VM's scale is 1) of the screen area `geometry` ("x,y wxh") from 300 ms before `action` until `seconds` after it: framemd5 text and each frame's first column (`column`) or first row as RGB pixels.
def record(geometry, action, seconds, column=False):
    machine.succeed(user_shell(f"rm -f {RECORDING}; setsid -f wf-recorder -D -y -c rawvideo -g '{geometry}' -f {RECORDING} >{RECORDING}.log 2>&1 </dev/null"))
    stolen = int(machine.succeed("head -1 /proc/stat").split()[8])
    time.sleep(0.3)
    action()
    time.sleep(seconds)
    # A recording's timing depends on the host: its load and the VM's CPU time taken by it (steal, in ticks of 10 ms) while it ran.
    machine.log(f"recording: host load {os.getloadavg()}, VM steal {int(machine.succeed('head -1 /proc/stat').split()[8]) - stolen} ticks")
    md5 = machine.succeed(user_shell(f"pkill -INT -x wf-recorder; while pgrep -x wf-recorder >/dev/null; do sleep 0.05; done; cat {RECORDING}.log >&2; ffmpeg -v error -i {RECORDING} -fps_mode passthrough -f framemd5 -"))
    frames = sum(1 for line in md5.splitlines() if line.startswith("0,"))
    width, height = (int(n) for n in geometry.split()[1].split("x"))
    crop = f"1:{height}:0:0" if column else f"{width}:1:0:0"
    written = int(machine.succeed(user_shell(f"ffmpeg -v error -y -i {RECORDING} -fps_mode passthrough -vf crop={crop} -f rawvideo -pix_fmt rgb24 {RECORDING}.rgb; wc -c <{RECORDING}.rgb")))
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
