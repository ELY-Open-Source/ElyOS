# The boot splash disk-password state (docs/design.md section 3): LUKS-encrypted disks cold-boot into the ely Plymouth theme on 1280x800 (S=1) and 1024x1536 (S=2), show the lock icon and bullets below the mark at 1x and @2x, cap bullets to fit narrow screens, do not shake on backspace-to-empty or switching to a second disk, clear bullets and shake two full cycles on a wrong passphrase, and boot to the login screen on the right passphrases.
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
  tokens = lib.importJSON ../../design/tokens.json;
  plymouthTheme = import ../../boot/plymouth {
    inherit pkgs lib tokens;
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "boot-luks";
    node.specialArgs = { inherit self; };
    nodes = {
      machine = {
        imports = [
          (import ./lib/delivery.nix {
            xres = 1280;
            yres = 800;
          })
        ];
        ely.desktop.boot.enable = true;
        # The test instrumentation's level 7 would print kernel messages on the screen this test looks at.
        boot = {
          consoleLogLevel = lib.mkForce 3;
          loader = {
            systemd-boot.enable = true;
            timeout = 0;
          };
        };
        environment.systemPackages = with pkgs; [ cryptsetup ];
        virtualisation = {
          emptyDiskImages = [
            512
            512
          ];
          useBootLoader = true;
          mountHostNixStore = true;
          useEFIBoot = true;
        };
        specialisation.boot-luks.configuration = {
          boot.initrd = {
            luks.devices = lib.mkVMOverride {
              cryptroot.device = "/dev/vdb";
              cryptroot2.device = "/dev/vdc";
            };
            # Prompt for cryptroot2 only after cryptroot unlocks so the test checks a second disk's first prompt does not shake.
            systemd.services."systemd-cryptsetup@cryptroot2" = {
              overrideStrategy = "asDropin";
              after = [ "systemd-cryptsetup@cryptroot.service" ];
              requires = [ "systemd-cryptsetup@cryptroot.service" ];
            };
          };
          virtualisation = {
            rootDevice = "/dev/mapper/cryptroot";
            fileSystems."/cryptroot2" = {
              device = "/dev/mapper/cryptroot2";
              fsType = "ext4";
            };
          };
        };
      };
      # Minimal 1024x1536 (S=2, no desktop) node to exercise @2x rendering and dynamic bullet capping (< 32).
      narrow = {
        boot = {
          plymouth = {
            enable = true;
            theme = "ely";
            themePackages = [ plymouthTheme ];
            extraConfig = "DeviceScale=1";
          };
          consoleLogLevel = lib.mkForce 3;
          kernelParams = [
            "quiet"
            "udev.log_level=3"
            "plymouth.ignore-serial-consoles"
          ];
          loader = {
            systemd-boot.enable = true;
            timeout = 0;
          };
        };
        environment.systemPackages = with pkgs; [ cryptsetup ];
        virtualisation = {
          memorySize = 1024;
          cores = 2;
          emptyDiskImages = [ 512 ];
          useBootLoader = true;
          mountHostNixStore = true;
          useEFIBoot = true;
          qemu.options = [
            "-vga none"
            "-device virtio-gpu-pci,xres=1024,yres=1536"
          ];
        };
        specialisation.boot-luks.configuration = {
          boot.initrd.luks.devices = lib.mkVMOverride {
            cryptroot.device = "/dev/vdb";
          };
          virtualisation.rootDevice = "/dev/mapper/cryptroot";
        };
      };
    };
    testScript =
      { nodes, ... }:
      let
        bootLuks = nodes.machine.specialisation.boot-luks.configuration.system.build.toplevel;
        narrowLuks = nodes.narrow.specialisation.boot-luks.configuration.system.build.toplevel;
      in
      ''
        ${desktop.pythonHelpers}
        ${desktop.ipcHelpers}
        ${desktop.greeterHelpers}

        import subprocess

        TOKENS = json.load(open("${../../design/tokens.json}"))
        RING_SIZE = TOKENS["size"]["mark"]["boot"]
        ROW_GAP = TOKENS["space"]["xxxl"]
        ROW_MARGIN = TOKENS["space"]["lg"]
        LOCK_SIZE = TOKENS["size"]["icon"]["lg"]
        BULLET_SIZE = TOKENS["space"]["sm"]
        LOCK_GAP = TOKENS["space"]["md"]
        BULLET_GAP = TOKENS["space"]["sm"]
        NUDGE = TOKENS["motion"]["distance"]["nudge"]
        MAX_BULLETS = 32
        PASS1 = "supersecret"
        PASS2 = "secondsecret"

        def read_ppm(path):
            with open(path, "rb") as f:
                data = f.read()
            magic, width, height, depth, pixels = data.split(maxsplit=4)
            assert magic == b"P6" and depth == b"255", path
            return int(width), int(height), pixels

        def screendump(node, name):
            path = os.path.join(node.out_dir, f"{name}.ppm")
            node.send_monitor_command(f"screendump {path}")
            return path

        def dump(node, name):
            path = screendump(node, name)
            return path, *read_ppm(path)

        def scale_for(height):
            return 2 if height >= 1440 else 1

        def cap_for(width, scale):
            avail = width - 2 * (ROW_MARGIN + NUDGE) * scale
            fit = (avail - (LOCK_SIZE + LOCK_GAP - BULLET_GAP) * scale) // ((BULLET_SIZE + BULLET_GAP) * scale)
            return max(0, min(MAX_BULLETS, fit))

        # Contiguous horizontal runs of bright foreground pixels (R > 120, well above the background + halo ceiling <= 35) inside the password row band.
        def row_spans(width, height, pixels, expected_size, scale):
            if (width, height) != expected_size:
                return []
            row_y = height // 2 + (RING_SIZE // 2 + ROW_GAP) * scale
            lock_h = LOCK_SIZE * scale
            cols = [False] * width
            for y in range(row_y, row_y + lock_h):
                row = y * width * 3
                for x in range(width):
                    if pixels[row + x * 3] > 120:
                        cols[x] = True
            spans = []
            start = None
            for x, lit in enumerate(cols):
                if lit and start is None:
                    start = x
                elif not lit and start is not None:
                    spans.append((start, x))
                    start = None
            if start is not None:
                spans.append((start, width))
            return spans

        def expected_row_width(bullets, scale):
            base = LOCK_SIZE if bullets == 0 else LOCK_SIZE + LOCK_GAP + bullets * BULLET_SIZE + (bullets - 1) * BULLET_GAP
            return base * scale

        def is_prompt(spans, bullets, scale):
            if len(spans) != 1 + bullets:
                return False
            lock_w = spans[0][1] - spans[0][0]
            if not (14 * scale <= lock_w <= LOCK_SIZE * scale):
                return False
            for left, right in spans[1:]:
                if not (BULLET_SIZE * scale - 2 <= right - left <= BULLET_SIZE * scale + 2):
                    return False
            return True

        def wait_prompt(node, expected_size, scale, bullets, tag, timeout=180):
            found: list[Any] = []

            def check(last_try):
                path, width, height, pixels = dump(node, tag)
                spans = row_spans(width, height, pixels, expected_size, scale)
                if is_prompt(spans, bullets, scale):
                    found[:] = [path, width, height, pixels, spans]
                    return True
                os.remove(path)
                if last_try:
                    raise AssertionError(f"timed out waiting for prompt with {bullets} bullets at {expected_size} (scale={scale}); last size {(width, height)}, spans ({len(spans)}): {spans[:6]}")
                return False

            retry(check, timeout=dt.timedelta(seconds=timeout))
            return tuple(found)

        def save_png(ppm_path, name):
            out = os.path.join(machine.out_dir, f"{name}.png")
            subprocess.run(["pnmtopng", ppm_path], stdout=open(out, "wb"), check=True)

        # Runs action(), waits up to 60 s for the first 0-bullet prompt frame and captures frames for duration s after it, read only then so that reading slows no capture; returns (offsets, spans_list) of every 0-bullet prompt frame.
        def capture_offsets(node, expected_size, scale, prefix, duration, action):
            def prompt_spans(path):
                spans = row_spans(*read_ppm(path), expected_size, scale)
                os.remove(path)
                return spans if is_prompt(spans, 0, scale) else None

            action()
            first = None
            limit = time.monotonic() + 60
            while first is None and time.monotonic() < limit:
                first = prompt_spans(screendump(node, prefix))
            assert first is not None, f"{prefix}: no 0-bullet prompt in 60 s"
            paths = []
            end = time.monotonic() + duration
            while time.monotonic() < end:
                paths.append(screendump(node, f"{prefix}-{len(paths):04d}"))
            node.log(f"{prefix}: {len(paths)} frames in {duration} s")
            all_spans = [first] + [spans for spans in map(prompt_spans, paths) if spans is not None]
            return [round((spans[0][0] + spans[0][1]) / 2 - expected_size[0] // 2) for spans in all_spans], all_spans

        def sign_runs(offsets, threshold=2):
            runs = []
            for offset in offsets:
                if abs(offset) < threshold:
                    continue
                sign = "+" if offset > 0 else "-"
                if not runs or runs[-1] != sign:
                    runs.append(sign)
            return runs

        # Boot 1 on machine (1280x800, S=1): create two LUKS2 volumes with distinct passphrases and configure boot-luks.
        WIDTH, HEIGHT = 1280, 800
        CENTRE_X, CENTRE_Y = WIDTH // 2, HEIGHT // 2
        machine.wait_for_unit("multi-user.target", timeout=300)
        for dev, name, secret in [("/dev/vdb", "cryptroot", PASS1), ("/dev/vdc", "cryptroot2", PASS2)]:
            machine.succeed(f"printf %s {shlex.quote(secret)} | cryptsetup luksFormat -q --iter-time=1 {dev} -")
            machine.succeed(f"printf %s {shlex.quote(secret)} | cryptsetup luksOpen -q {dev} {name}")
            machine.succeed(f"mkfs.ext4 /dev/mapper/{name}")
        machine.succeed("${bootLuks}/bin/switch-to-configuration boot")
        machine.succeed("sync")
        machine.crash()

        # Boot 2 on machine: cold-boot the encrypted root disk into Plymouth's ely theme.
        machine.start()
        ppm, width, height, pixels, spans = wait_prompt(machine, (WIDTH, HEIGHT), 1, 0, "empty")
        assert (width, height) == (WIDTH, HEIGHT) and scale_for(height) == 1, (width, height)
        lock_centre = (spans[0][0] + spans[0][1]) / 2
        assert abs(lock_centre - CENTRE_X) <= 1.5, (spans, CENTRE_X)
        os.remove(ppm)
        # Wait for the 600 ms entry fade-in to finish so both the mark ring and its orbiting dot are visible while the prompt waits.
        def lit(last_try):
            ppm, width, height, pixels = dump(machine, "ring")
            ring_lit = dot_lit = 0
            for y in range(CENTRE_Y - RING_SIZE // 2 - 8, CENTRE_Y + RING_SIZE // 2 + 8):
                for x in range(CENTRE_X - RING_SIZE // 2 - 8, CENTRE_X + RING_SIZE // 2 + 8):
                    i = (y * width + x) * 3
                    r, g = pixels[i], pixels[i + 1]
                    if r > 200:
                        ring_lit += 1
                    elif g > 140 and g - r > 40:
                        dot_lit += 1
            os.remove(ppm)
            if last_try:
                assert ring_lit > 200 and dot_lit > 40, (ring_lit, dot_lit)
            return ring_lit > 200 and dot_lit > 40

        retry(lit, timeout=dt.timedelta(seconds=10))

        # Typing 5 characters shows the lock icon and 5 centred bullets.
        machine.send_chars("wrong")
        ppm, _, _, _, spans = wait_prompt(machine, (WIDTH, HEIGHT), 1, 5, "typed")
        row_w = expected_row_width(5, 1)
        start_x = round(CENTRE_X - row_w / 2)
        assert abs((spans[0][0] + spans[0][1]) / 2 - (start_x + LOCK_SIZE / 2)) <= 1.5, (spans, start_x)
        for i, (left, right) in enumerate(spans[1:]):
            expected_centre = start_x + LOCK_SIZE + LOCK_GAP + i * (BULLET_SIZE + BULLET_GAP) + BULLET_SIZE / 2
            assert abs((left + right) / 2 - expected_centre) <= 1.5, (i, spans[1 + i], expected_centre)
        save_png(ppm, "boot-password")
        os.remove(ppm)

        # Backspacing all the way to empty removes every bullet and does not shake.
        machine.send_key("backspace")
        ppm, _, _, _, _ = wait_prompt(machine, (WIDTH, HEIGHT), 1, 4, "backspace")
        os.remove(ppm)
        bs_offsets, _ = capture_offsets(machine, (WIDTH, HEIGHT), 1, "bs", 0.8, lambda: [machine.send_key("backspace") for _ in range(4)])
        machine.log(f"backspace-to-empty lock offsets (px from centre): {bs_offsets}")
        assert bs_offsets and all(abs(offset) <= 1 for offset in bs_offsets), bs_offsets

        # Past 32 characters the display caps at 32 bullets inside the screen.
        machine.send_chars("a" * 34)
        ppm, _, _, _, spans = wait_prompt(machine, (WIDTH, HEIGHT), 1, cap_for(WIDTH, 1), "capped")
        assert spans[0][0] >= ROW_MARGIN and spans[-1][1] <= WIDTH - ROW_MARGIN, (spans[0], spans[-1])
        os.remove(ppm)

        # Submitting a wrong passphrase clears the bullets and shakes two full cycles (+, -, +, -) before settling at centre.
        offsets, _ = capture_offsets(machine, (WIDTH, HEIGHT), 1, "shake", 2.5, lambda: machine.send_key("ret"))
        runs = sign_runs(offsets)
        machine.log(f"wrong-passphrase retry lock offsets (px from centre): {offsets}; sign runs: {runs}")
        assert offsets and runs == ["+", "-", "+", "-"], (offsets, runs)
        assert max(offsets) >= NUDGE - 1 and min(offsets) <= -(NUDGE - 1) and offsets[-1] == 0, offsets

        ppm, _, _, _, spans = wait_prompt(machine, (WIDTH, HEIGHT), 1, 0, "cleared")
        assert abs((spans[0][0] + spans[0][1]) / 2 - CENTRE_X) <= 1.5, spans
        save_png(ppm, "boot-password-cleared")
        os.remove(ppm)

        # Unlocking cryptroot moves to cryptroot2's first prompt without shaking.
        machine.send_chars(PASS1)
        ppm, _, _, _, _ = wait_prompt(machine, (WIDTH, HEIGHT), 1, len(PASS1), "right1")
        os.remove(ppm)
        disk2_offsets, _ = capture_offsets(machine, (WIDTH, HEIGHT), 1, "disk2", 2.5, lambda: machine.send_key("ret"))
        machine.log(f"second-disk first prompt lock offsets (px from centre): {disk2_offsets}")
        assert disk2_offsets and all(abs(offset) <= 1 for offset in disk2_offsets), disk2_offsets

        # Unlocking cryptroot2 boots cleanly through handoff to the login screen with both encrypted volumes mounted.
        machine.send_chars(PASS2)
        ppm, _, _, _, _ = wait_prompt(machine, (WIDTH, HEIGHT), 1, len(PASS2), "right2")
        os.remove(ppm)
        machine.send_key("ret")
        machine.wait_for_unit("multi-user.target", timeout=300)
        mounts = machine.succeed("mount")
        assert "/dev/mapper/cryptroot on / type ext4" in mounts, mounts
        assert "/dev/mapper/cryptroot2 on /cryptroot2 type ext4" in mounts, mounts
        greeter_state(machine, ready, timeout=300)
        machine.fail("plymouth --ping")

        # Verify both 1x and @2x lock and bullet assets exist at their token sizes.
        for name, expected in [("lock.png", (LOCK_SIZE, LOCK_SIZE)), ("lock@2x.png", (2 * LOCK_SIZE, 2 * LOCK_SIZE)), ("bullet.png", (BULLET_SIZE, BULLET_SIZE)), ("bullet@2x.png", (2 * BULLET_SIZE, 2 * BULLET_SIZE))]:
            dims = machine.succeed(f"${lib.getExe pkgs.python3} -c 'import struct; d=open(\"/etc/plymouth/themes/ely/{name}\",\"rb\").read(24); print(*struct.unpack(\">II\", d[16:24]))'").split()
            assert tuple(int(v) for v in dims) == expected, (name, dims, expected)
        machine.shutdown()

        # Narrow 1024x1536 (S=2) LUKS cold boot: verifies @2x sprite rendering and dynamic bullet cap (< 32) stay in bounds including shake frames.
        NARROW_W, NARROW_H = 1024, 1536
        NARROW_S = scale_for(NARROW_H)
        NARROW_CAP = cap_for(NARROW_W, NARROW_S)
        assert NARROW_S == 2 and NARROW_CAP < MAX_BULLETS, (NARROW_S, NARROW_CAP)
        narrow.wait_for_unit("multi-user.target", timeout=300)
        narrow.succeed(f"printf %s {shlex.quote(PASS1)} | cryptsetup luksFormat -q --iter-time=1 /dev/vdb -")
        narrow.succeed(f"printf %s {shlex.quote(PASS1)} | cryptsetup luksOpen -q /dev/vdb cryptroot")
        narrow.succeed("mkfs.ext4 /dev/mapper/cryptroot")
        narrow.succeed("${narrowLuks}/bin/switch-to-configuration boot")
        narrow.succeed("sync")
        narrow.crash()

        narrow.start()
        ppm, nw, nh, _, nspans = wait_prompt(narrow, (NARROW_W, NARROW_H), NARROW_S, 0, "narrow-empty")
        narrow.log(f"narrow display: {nw}x{nh}, S={NARROW_S}, expected_cap={NARROW_CAP}, lock_span={nspans[0]}")
        assert (nw, nh) == (NARROW_W, NARROW_H), (nw, nh)
        assert nspans[0][1] - nspans[0][0] > LOCK_SIZE, nspans[0]
        os.remove(ppm)

        narrow.send_chars("a" * 34)
        ppm, _, _, _, nspans = wait_prompt(narrow, (NARROW_W, NARROW_H), NARROW_S, NARROW_CAP, "narrow-capped", timeout=20)
        narrow.log(f"narrow capped: {len(nspans) - 1} bullets, lock={nspans[0]}, first={nspans[1]}, last={nspans[-1]}")
        assert len(nspans) - 1 == NARROW_CAP and NARROW_CAP < MAX_BULLETS, (len(nspans) - 1, NARROW_CAP)
        assert nspans[0][1] - nspans[0][0] > LOCK_SIZE, nspans[0]
        assert all(BULLET_SIZE * NARROW_S - 2 <= r - l <= BULLET_SIZE * NARROW_S + 2 for l, r in nspans[1:]), nspans[1:]
        margin_2x = ROW_MARGIN * NARROW_S
        shake_2x = NUDGE * NARROW_S
        assert nspans[0][0] >= margin_2x + shake_2x and nspans[-1][1] <= NARROW_W - margin_2x - shake_2x, (nspans[0], nspans[-1])
        os.remove(ppm)

        narrow_offsets, narrow_frames = capture_offsets(narrow, (NARROW_W, NARROW_H), NARROW_S, "narrow-shake", 2.5, lambda: narrow.send_key("ret"))
        narrow_runs = sign_runs(narrow_offsets, threshold=NARROW_S * 2)
        narrow.log(f"narrow wrong-passphrase lock offsets (px from centre): {narrow_offsets}; sign runs: {narrow_runs}")
        assert narrow_offsets and narrow_runs == ["+", "-", "+", "-"], (narrow_offsets, narrow_runs)
        assert max(narrow_offsets) >= shake_2x - 1 and min(narrow_offsets) <= -(shake_2x - 1) and narrow_offsets[-1] == 0, narrow_offsets
        for frame_spans in narrow_frames:
            assert frame_spans[0][0] >= margin_2x and frame_spans[-1][1] <= NARROW_W - margin_2x, frame_spans
      '';
  }
else
  null
