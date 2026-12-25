# The boot splash (docs/design.md sections 2.6 and 3): the delivery host with ely.desktop.boot.enable cold-boots through Plymouth's ely theme to the login screen, the screen captured all the way.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "ely";
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "boot";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { config, ... }:
      {
        # QEMU's default virtio-gpu size.
        imports = [
          (import ./lib/delivery.nix {
            xres = 1280;
            yres = 800;
          })
        ];
        ely.desktop.boot.enable = true;
        # The test instrumentation's level 7 would print kernel messages on the screen this test looks at.
        boot.consoleLogLevel = lib.mkForce 3;
        # Who owns the framebuffer the primary plane shows, whether the CRTC is active and whether that framebuffer's pixels are all black, a line per change: the uptime the sample before it began at, the uptime this one was read by, the framebuffer, the state and the uptime the plane was read by, before the pixels; "end" and the uptime when stopped, any read error fails the unit.
        systemd.services.drm-probe = {
          wantedBy = [ "sysinit.target" ];
          unitConfig.DefaultDependencies = false;
          after = [ "sys-kernel-debug.mount" ];
          serviceConfig.ExecStart = pkgs.writeScript "drm-probe" ''
            #!${pkgs.python3.interpreter}
            import errno, fcntl, mmap, os, signal, struct, sys, time

            GETFB2 = (3 << 30) | (104 << 16) | (ord("d") << 8) | 0xCE
            MAP_DUMB = (3 << 30) | (16 << 16) | (ord("d") << 8) | 0xB3
            GEM_CLOSE = (1 << 30) | (8 << 16) | (ord("d") << 8) | 0x09
            # XR24 and AR24: bytes B, G, R and an unused or alpha byte.
            FORMATS = (0x34325258, 0x34325241)

            def plane():
                planes = 0
                section = fb = owner = active = None
                with open("/sys/kernel/debug/dri/0/state") as f:
                    for line in f:
                        if line.startswith("plane["):
                            planes += 1
                            section = "plane" if planes == 1 else None
                        elif line.startswith("crtc["):
                            section = "crtc"
                        elif not line.startswith("\t"):
                            section = None
                        elif section == "plane" and line.startswith("\tfb="):
                            fb = int(line.split("=")[1])
                        elif section == "plane" and "allocated by" in line:
                            owner = line.split()[-1]
                        elif section == "crtc" and line.startswith("\tactive="):
                            active = line.strip()
                return fb, owner, active

            ZEROS = {}

            def black(card, fb):
                cmd = bytearray(struct.pack("=17I4x4Q", fb, *[0] * 16, *[0] * 4))
                fcntl.ioctl(card, GETFB2, cmd)
                fields = struct.unpack("=17I4x4Q", cmd)
                width, height, form, handle, pitch, offset = fields[1], fields[2], fields[3], fields[5], fields[9], fields[13]
                assert handle, f"no handle for fb {fb}"
                row = width * 4
                try:
                    assert form in FORMATS, f"fb {fb} has format {form:#x}"
                    dumb = bytearray(struct.pack("=IIQ", handle, 0, 0))
                    fcntl.ioctl(card, MAP_DUMB, dumb)
                    with mmap.mmap(card, offset + pitch * height, mmap.MAP_SHARED, mmap.PROT_READ, offset=struct.unpack("=IIQ", dumb)[2]) as memory:
                        if width and height and memory[offset : offset + 3] != b"\0\0\0":
                            return False
                        if pitch == row:
                            buf = bytearray(memory[offset : offset + row * height])
                        else:
                            buf = bytearray(b"".join(memory[offset + y * pitch : offset + y * pitch + row] for y in range(height)))
                finally:
                    fcntl.ioctl(card, GEM_CLOSE, struct.pack("=II", handle, 0))
                pair = ZEROS.get(width * height)
                if pair is None:
                    pair = (bytes(width * height), bytes(row * height))
                    ZEROS[width * height] = pair
                alpha, frame = pair
                buf[3::4] = alpha
                return buf == frame

            def finish(signum, frame):
                with open("/run/drm-probe", "a") as out:
                    out.write(f"end {time.clock_gettime(time.CLOCK_BOOTTIME):.3f}\n")
                sys.exit(0)

            signal.signal(signal.SIGTERM, finish)
            card = os.open("/dev/dri/card0", os.O_RDWR | os.O_CLOEXEC)
            last = 0.0
            previous = None
            while True:
                now = time.clock_gettime(time.CLOCK_BOOTTIME)
                fb, owner, active = plane()
                planed = time.clock_gettime(time.CLOCK_BOOTTIME)
                try:
                    content = None if not fb else "black" if black(card, fb) else "drawn"
                except OSError as error:
                    if error.errno != errno.ENOENT:
                        raise
                    print(f"{now:.3f} fb {fb} removed before it was read", flush=True)
                    continue
                # What was read holds by the end of the reading, not yet at its start.
                read = time.clock_gettime(time.CLOCK_BOOTTIME)
                if (owner, active, content) != previous:
                    with open("/run/drm-probe", "a") as out:
                        out.write(f"{last} {read} {fb} {owner} {active} {content} {planed}\n")
                    previous = (owner, active, content)
                last = now
                time.sleep(0.005)
          '';
        };
        # Plymouth answers while the splash is up, before greetd starts.
        systemd.services.boot-probe = {
          wantedBy = [ "greetd.service" ];
          before = [
            "greetd.service"
            "ely-boot-handoff.service"
          ];
          after = [ "plymouth-start.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${lib.getExe' config.boot.plymouth.package "plymouth"} --ping";
          };
        };
      };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.greeterHelpers}

      import math
      import subprocess
      import threading

      TOKENS = json.load(open("${../../design/tokens.json}"))
      HANDOFF_TOLERANCE = 2
      interval = 0.1
      # The 16 colours of the kernel console; a frame of nothing else is console text or black.
      console_colours = {bytes.fromhex(c) for c in "000000 aa0000 00aa00 aa5500 0000aa aa00aa 00aaaa aaaaaa 555555 ff5555 55ff55 ffff55 5555ff ff55ff 55ffff ffffff".split()}
      frames = []
      stop_after = []
      failed = []
      began = {}
      start = time.monotonic()

      def capture():
          try:
              tick = 0
              while not (stop_after and frames and frames[-1][0] > stop_after[0]):
                  due = start + tick * interval
                  elapse(max(0.0, due - time.monotonic()))
                  path = os.path.join(machine.out_dir, f"raw-{tick:05d}.ppm")
                  began[path] = time.monotonic() - start
                  machine.send_monitor_command(f"screendump {path}")
                  frames.append((time.monotonic() - start, path))
                  tick = max(tick + 1, int((time.monotonic() - start) / interval) + 1)
          except BaseException as error:
              failed.append(error)
              raise

      def read_ppm(path):
          with open(path, "rb") as f:
              data = f.read()
          magic, width, height, depth, pixels = data.split(maxsplit=4)
          assert magic == b"P6" and depth == b"255", path
          return int(width), int(height), pixels

      machine.start()
      capturer = threading.Thread(target=capture, daemon=True)
      capturer.start()
      machine.wait_for_console_text("Starting Hand the boot splash over to the login screen", timeout=300)
      handoff_at = time.monotonic() - start
      machine.wait_for_console_text("greeter: first frame swapped", timeout=300)
      drawn_at = time.monotonic() - start
      machine.wait_for_console_text("Finished Quit the boot splash under the greeter's first frame", timeout=300)
      greeter_state(machine, ready, timeout=300)
      machine.fail("plymouth --ping")
      stop_after.append(time.monotonic() - start)
      capturer.join()
      if failed:
          raise failed[0]
      # The capture ran past the login screen's readiness.
      assert frames[-1][0] > stop_after[0], (frames[-1][0], stop_after[0])
      machine.log(f"handoff starts at {handoff_at:.3f} s, the greeter's first frame at {drawn_at:.3f} s, the login screen ready at {stop_after[0]:.3f} s")

      # The guest's uptime (10 ms steps) less the test clock: each of 50 round trips bounds it, and it is within all the bounds. Asked of the driver's shell itself, as the programs machine.succeed runs around a command alone take some 50 ms.
      least, most, trips = -math.inf, math.inf, []
      assert machine.shell
      for _ in range(50):
          asked = time.monotonic() - start
          machine.shell.send(b"read -r up _ < /proc/uptime && echo $up || echo /proc/uptime was not read\n")
          reply = b""
          while not reply.endswith(b"\n"):
              read = machine.shell.recv(64)
              assert read, "the machine's shell closed"
              reply += read
          answered = time.monotonic() - start
          uptime = float(reply)
          least, most = max(least, uptime - answered), min(most, uptime + 0.01 - asked)
          trips.append(answered - asked)
      assert least <= most, (least, most)
      machine.log(f"the guest's uptime is {least:.3f} to {most:.3f} s ahead of the test clock; 50 round trips, the shortest {min(trips):.3f} s, their median {sorted(trips)[len(trips) // 2]:.3f} s")
      machine.succeed("systemctl stop drm-probe.service")
      assert machine.succeed("systemctl show -p Result --value drm-probe.service").strip() == "success"

      machine.succeed("systemctl is-active boot-probe.service")
      machine.succeed("grep -qx Theme=ely /etc/plymouth/plymouthd.conf")
      cmdline = machine.succeed("cat /proc/cmdline").split()
      assert "quiet" in cmdline, cmdline
      assert "fbcon=vc:2-63" in cmdline, cmdline
      machine.log(" ".join(cmdline))

      # QEMU shows its own placeholder until the guest first sets a mode; the guest's frames start where the screen first changes.
      placeholder = read_ppm(frames[0][1])
      assert placeholder[:2] == (640, 480), placeholder[:2]
      first = next(i for i, (_, path) in enumerate(frames) if read_ppm(path) != placeholder)
      guest = frames[first:]
      machine.log(f"{len(frames)} frames every {interval} s, the guest's from {guest[0][0]:.3f} s: {len(guest)}")
      assert len(guest) >= 8, len(guest)

      kinds = {}
      seen = {}
      # Each distinct picture by the order it first showed, to follow the handoff frame by frame in the log.
      pictures = {}
      for at, path in guest:
          width, height, pixels = read_ppm(path)
          if pixels not in seen:
              colours = {pixels[i:i + 3] for i in range(0, len(pixels), 3)}
              seen[pixels] = "black" if colours == {bytes(3)} else "console" if colours <= console_colours else "picture"
          kinds[path] = seen[pixels]
          if kinds[path] == "picture":
              pictures.setdefault(pixels, len(pictures))
          machine.log(f"{at:8.3f} {os.path.basename(path)} {width}x{height} {kinds[path]} {pictures.get(pixels, "")}")
      splash = {read_ppm(path)[2] for at, path in guest if at < handoff_at and kinds[path] == "picture"}
      assert len(splash) >= 2, f"{len(splash)} distinct splash frames"
      # Before the splash's first frame the screen may be black, never the console.
      drawn = next(i for i, (_, path) in enumerate(guest) if kinds[path] == "picture")
      early = [f"{at:.3f}" for at, path in guest[:drawn] if kinds[path] == "console"]
      assert not early, f"console frames before the splash: {early}"

      # Section 2.6 (D18): from the splash's first drawn framebuffer on, plymouthd's framebuffers are never black; the login Hyprland's may be black only before its first drawn one.
      probe = [line.split() for line in machine.succeed("cat /run/drm-probe").splitlines()]
      machine.log("\n".join(" ".join(line) for line in probe))
      # The probe watched until after the login screen was ready.
      assert probe[-1][0] == "end" and float(probe[-1][1]) > uptime, probe[-1]
      probe = probe[:-1]
      assert all(line[4] == "active=1" for line in probe), probe
      splash_from = next(i for i, line in enumerate(probe) if line[3] == "plymouthd" and line[5] == "drawn")
      handover = [("Hyprland" if "Hyprland" in line[3] else line[3], line[5]) for line in probe[splash_from:]]
      assert handover in ([("plymouthd", "drawn"), ("Hyprland", "black"), ("Hyprland", "drawn")], [("plymouthd", "drawn"), ("Hyprland", "drawn")]), handover

      # The screen agrees: after the splash's first frame, black frames form one run and the console never shows.
      after = [kinds[path] for _, path in guest[drawn:]]
      console = [f"{at:.3f}" for at, path in guest[drawn:] if kinds[path] == "console"]
      assert not console, f"console frames from the splash on: {console}"
      runs = "".join("b" if kind == "black" else "p" for kind in after)
      black = [(began[path], at) for at, path in guest[drawn:] if kinds[path] == "black"]
      assert runs.count("pb") <= 1 and not runs.endswith("b"), f"black frames from the splash on: {black}"
      # Each black frame, mapped to the guest's uptime, lies inside the probe's login Hyprland black stretch between its first and last black samples, or else meets it (its outer bounds) with a slack, the width of the bounds on the clocks' difference, the screendump and the wider of the stretch's two ends (each from the start of the sample before it to the end of the reading that saw it), of at most one capture interval.
      if black:
          assert ("Hyprland", "black") in handover, black
          lines = probe[splash_from:]
          stretch = next(line for line in lines if line[5] == "black")
          drawn_again = lines[lines.index(stretch) + 1]
          low, high = float(stretch[0]), float(drawn_again[1])
          sampled = float(stretch[1]), float(drawn_again[0])
          for begun, ended in black:
              since, until = begun + least, ended + most
              slack = most - least + (ended - begun) + max(float(stretch[1]) - float(stretch[0]), float(drawn_again[1]) - float(drawn_again[0]))
              machine.log(f"black frame {begun:.3f}-{ended:.3f} s is uptime {since:.3f}-{until:.3f} s, the stretch {low:.3f}-{high:.3f} s, black samples {sampled[0]:.3f}-{sampled[1]:.3f} s, slack {slack:.3f} s")
              if sampled[0] <= since and until <= sampled[1]:
                  continue
              assert slack <= interval, f"slack {slack:.3f} s over {interval} s"
              assert until >= low and since <= high, (since, until, low, high)
      machine.log(f"black frames from the splash on: {len(black)}")

      # Section 2.6: inside the halo's circle at the screen's centre (S = 1 on this 800 px high screen), clear of the login Hyprland's pointer, every capture of the greeter's first frames, from the first capture after the probe saw the login Hyprland's framebuffer that is more than black and the pointer (the login Hyprland's background is black until the greeter's surface opens) until the card opens, is within HANDOFF_TOLERANCE per channel of the splash's last frame in each pixel's 3 x 3 neighbourhood: the two renderers anti-alias the ring and the dot up to a pixel apart.
      def monotonic(pattern):
          line = machine.succeed(f"journalctl -o short-monotonic --no-pager -g {shlex.quote(pattern)} | head -1")
          return float(line.split("]")[0].strip("[ "))

      def uptimes(at, path):
          return began[path] + least, at + most

      handed = next(line for line in probe[splash_from:] if line[3] != "plymouthd")
      takeover, taken = float(handed[0]), float(handed[6])
      swapped, opens = monotonic("greeter: first frame swapped"), monotonic("greeter: the card opens")
      last = [path for at, path in guest if kinds[path] == "picture" and uptimes(at, path)[1] < takeover][-1]
      width, height, splash_pixels = read_ppm(last)
      radius = TOKENS["size"]["boot"]["halo"] / 2
      # The pointer's image, from its hotspot: the cursor theme's arrow, drawn up to 42 px tall on the login Hyprland's first frames, with a margin.
      px, py = (round(float(n)) for n in machine.succeed(greeter_shell("hyprctl -i 0 cursorpos")).split(","))
      left_x, right_x, top_y, bottom_y = max(0, px - 8), min(width, px + 48), max(0, py - 8), min(height, py + 48)
      pointer = lambda x, y: left_x <= x < right_x and top_y <= y < bottom_y

      def blank(pixels):
          outside = bytearray(pixels)
          for y in range(top_y, bottom_y):
              outside[3 * (y * width + left_x) : 3 * (y * width + right_x)] = bytes(3 * (right_x - left_x))
          return outside.count(0) == len(outside)

      later = [(at, path) for at, path in guest if uptimes(at, path)[0] > taken]
      shown_at, shown = next((at, path) for at, path in later if kinds[path] == "picture" and not blank(read_ppm(path)[2]))
      firsts = [path for at, path in later if began[path] >= began[shown] and uptimes(at, path)[1] < opens]
      machine.log(f"handoff: the splash's last capture {os.path.basename(last)}, the first after the takeover more than black and the pointer {os.path.basename(shown)} (uptime from {uptimes(shown_at, shown)[0]:.3f} s), the greeter's first swap logged at {swapped:.3f} s, the card opens logged at {opens:.3f} s: the greeter's first frames {[os.path.basename(path) for path in firsts]}")
      assert firsts, (shown, opens)
      circle = [3 * (y * width + x) for y in range(height) for x in range(width) if (x + 0.5 - width / 2) ** 2 + (y + 0.5 - height / 2) ** 2 <= radius ** 2 and not pointer(x, y)]
      around = [3 * (dy * width + dx) for dy in (-1, 0, 1) for dx in (-1, 0, 1)]
      for path in firsts:
          pixels = read_ppm(path)[2]
          deltas = [max(max(0, min(splash_pixels[i + a + c] for a in around) - pixels[i + c], pixels[i + c] - max(splash_pixels[i + a + c] for a in around)) for c in range(3)) for i in circle]
          since, until = uptimes(*next(frame for frame in guest if frame[1] == path))
          machine.log(f"handoff: {os.path.basename(path)} (picture {pictures[pixels]}, uptime {since:.3f}-{until:.3f} s) against the splash, pointer at {px},{py} left out: largest channel difference {max(deltas)}, pixels over 0 {sum(d > 0 for d in deltas)} of {len(circle)}")
          assert max(deltas) <= HANDOFF_TOLERANCE, path

      picks = sorted({round(i * (len(guest) - 1) / 11) for i in range(12)})
      for n, i in enumerate(picks):
          subprocess.run(["pnmtopng", guest[i][1]], stdout=open(os.path.join(machine.out_dir, f"boot-{n:02d}.png"), "wb"), check=True)
      for _, path in frames:
          os.remove(path)

      # A greetd restart (a logout's path) and its greeter's first frame start neither the handoff nor the quit again.
      units = ["ely-boot-handoff.service", "ely-boot-quit.service"]
      invocations = {unit: machine.succeed(f"systemctl show -p InvocationID --value {unit}") for unit in units}
      machine.succeed("systemctl restart greetd.service")
      machine.wait_for_console_text("greeter: first frame swapped", timeout=300)
      greeter_state(machine, ready, timeout=300)
      for unit in units:
          machine.succeed(f"systemctl is-active {unit}")
          assert machine.succeed(f"systemctl show -p Result --value {unit}").strip() == "success", unit
          assert machine.succeed(f"systemctl show -p InvocationID --value {unit}") == invocations[unit], unit

      # Section 2.6: tty1 has no text console; tty2 gets a getty from logind.
      machine.send_key("ctrl-alt-f2")
      machine.wait_for_unit("autovt@tty2.service")
    '';
  }
else
  null
