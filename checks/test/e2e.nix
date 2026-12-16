# End-to-end delivery check (TASKS.md T20): cold-boots the delivery host with Plymouth, login screen and a local AI stub behind elyd, and walks all 10 user flows in one continuous session with real keyboard and mouse input, exporting e2e-01.png through e2e-10.png.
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
  aiPort = 8410;
  # Minimal OpenAI-compatible SSE stub keeping received user prompts in memory for GET /prompts.
  aiStub = pkgs.writers.writePython3 "e2e-ai-stub" { flakeIgnore = [ "E501" ]; } ''
    import json
    import sys
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    LOCK = threading.Lock()
    PROMPTS = []


    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/prompts":
                self.send_error(404)
                return
            with LOCK:
                data = json.dumps(PROMPTS, ensure_ascii=False).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            if self.path != "/v1/chat/completions":
                self.send_error(404)
                return
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
            prompt = body["messages"][-1]["content"]
            with LOCK:
                PROMPTS.append(prompt)
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for piece in ["收到：", prompt]:
                chunk = {"id": "e2e", "object": "chat.completion.chunk", "created": 0, "model": "ely-e2e", "choices": [{"index": 0, "delta": {"content": piece}, "finish_reason": None}]}
                self.wfile.write(f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode())
                self.wfile.flush()
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()


    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "e2e";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { config, ... }:
      {
        imports = [
          (import ./lib/delivery.nix {
            xres = 1280;
            yres = 800;
          })
        ];
        ely = {
          desktop = {
            boot.enable = true;
            ai.defaultProvider = "local";
          };
          ai = {
            enable = true;
            owner = "ely";
            models = import ./lib/models.nix { inherit pkgs; };
            providers.local = {
              kind = "local";
              endpoint = "http://127.0.0.1:${toString aiPort}/v1";
              model = "ely-e2e";
            };
          };
        };
        boot.consoleLogLevel = lib.mkForce 3;
        environment.systemPackages = [
          pkgs.foot
          pkgs.libnotify
        ];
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
        systemd.services.e2e-ai-stub = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${aiStub} ${toString aiPort}";
        };
      };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.greeterHelpers}

      import threading
      from PIL import Image, ImageChops

      TOKENS = json.load(open("${../../design/tokens.json}"))
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      CURL = "${lib.getExe pkgs.curl}"
      GREETER = "pgrep -f '^[^ ]*/bin/quickshell .*--path /etc/ely/greeter$'"
      LOCK = "pgrep -f '^[^ ]*/bin/quickshell .*--path /etc/ely/lock$'"
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      SPLASH_BG = tuple(int(TOKENS["color"]["wallpaper"]["base"][i:i + 2], 16) for i in (1, 3, 5))
      HALO = TOKENS["size"]["boot"]["halo"]
      AI_PORT = ${toString aiPort}

      boot_frames: list[tuple[float, str]] = []
      stop_capture: list[float] = []
      capture_failed: list[BaseException] = []
      boot_start = time.monotonic()

      def capture_boot():
          try:
              tick = 0
              while not (stop_capture and boot_frames and boot_frames[-1][0] > stop_capture[0]):
                  due = boot_start + tick * 0.1
                  elapse(max(0.0, due - time.monotonic()))
                  path = os.path.join(os.environ["TMPDIR"], f"boot-{tick:05d}.ppm")
                  machine.send_monitor_command(f"screendump {path}")
                  boot_frames.append((time.monotonic() - boot_start, path))
                  tick = max(tick + 1, int((time.monotonic() - boot_start) / 0.1) + 1)
          except BaseException as error:
              capture_failed.append(error)
              raise

      def layer_namespaces():
          data = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          return {layer["namespace"] for screen in data.values() for level in screen["levels"].values() for layer in level}

      def clients():
          return json.loads(machine.succeed(user_shell("hyprctl -i 0 -j clients")))

      def wait_ai(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "ai-panel", "state"))
          machine.log(f"ai-panel: open={found['aiPanelOpen']} settled={found['settled']} mode={found['mode']} msgs={len(found['messages'])}")
          return found

      def wait_control(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "control-center", "state"))
          machine.log(f"control-center: open={found['open']} settled={found['settled']} tab={found['tab']}")
          return found

      def wait_launcher(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "launcher", "state"))
          machine.log(f"launcher: shown={found['shown']} settled={found['settled']} query={found['query']!r}")
          return found

      def wait_session(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "session", "state"))
          machine.log(f"session: shown={found['shown']} settled={found['settled']} focused={found['focused']}")
          return found

      def wait_bubbles(predicate):
          return json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "notifications", "bubbles"))

      def wait_locked(locked):
          wait_for_output(machine, user_shell("hyprctl -i 0 locked"), lambda output: output == ("true\n" if locked else "false\n"))

      def parse_json(output):
          try:
              return json.loads(output)
          except json.JSONDecodeError:
              return None

      def wait_lock_state(predicate):
          command = user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))
          output = wait_for_output(machine, command, lambda output: parse_json(output) is not None and predicate(parse_json(output)))
          found = json.loads(output)
          machine.log(f"lock: locked={found['locked']} secure={found['secure']}")
          return found

      # Step 1: Boot splash (Plymouth ely theme) -> handoff to login screen.
      with subtest("1. Boot splash draws the ely Plymouth theme and hands off to the login screen"):
          machine.start()
          capturer = threading.Thread(target=capture_boot, daemon=True)
          capturer.start()
          machine.wait_for_console_text("Starting Hand the boot splash over to the login screen", timeout=300)
          handoff_at = time.monotonic() - boot_start
          machine.wait_for_console_text("Finished Quit the boot splash under the greeter's first frame", timeout=300)
          greeter = greeter_state(machine, ready, timeout=300)
          stop_capture.append(time.monotonic() - boot_start)
          capturer.join()
          if capture_failed:
              raise capture_failed[0]
          machine.succeed("systemctl is-active boot-probe.service")
          machine.succeed("grep -qx Theme=ely /etc/plymouth/plymouthd.conf")
          machine.fail("plymouth --ping")
          placeholder_bytes = Image.open(boot_frames[0][1]).convert("RGB").tobytes()
          first_guest = next(i for i, (_, path) in enumerate(boot_frames) if Image.open(path).convert("RGB").tobytes() != placeholder_bytes)
          bg_tile = Image.new("RGB", (HALO, HALO), SPLASH_BG)
          drawn_splash = []
          for at, path in boot_frames[first_guest:]:
              if at >= handoff_at:
                  break
              img = Image.open(path).convert("RGB")
              if img.size != (1280, 800):
                  continue
              if img.getpixel((0, 0)) != SPLASH_BG or img.getpixel((img.width - 1, img.height - 1)) != SPLASH_BG:
                  continue
              cx, cy = img.width // 2, img.height // 2
              crop = img.crop((cx - HALO // 2, cy - HALO // 2, cx + HALO // 2, cy + HALO // 2))
              diff_bg = ImageChops.difference(crop, bg_tile)
              # Exclude solid #141312 background frames: require a visibly drawn central mark.
              if sum(diff_bg.convert("L").histogram()[40:]) >= 100:
                  drawn_splash.append((path, crop))
          distinct_marks = {crop.tobytes() for _, crop in drawn_splash}
          assert len(distinct_marks) >= 2, f"expected animated splash mark frames, got {len(distinct_marks)} distinct of {len(drawn_splash)} drawn"
          first_crop = drawn_splash[0][1]
          max_changed = max(sum(ImageChops.difference(first_crop, crop).convert("L").histogram()[20:]) for _, crop in drawn_splash[1:])
          peak_mark = max(i for i, count in enumerate(ImageChops.difference(drawn_splash[-1][1], bg_tile).convert("L").histogram()) if count)
          machine.log(f"boot splash: {len(drawn_splash)} drawn mark frames, {len(distinct_marks)} distinct, max {max_changed} pixels changed, peak {peak_mark}")
          assert max_changed >= 50, f"expected visible splash animation, only {max_changed} pixels changed across drawn frames"
          assert peak_mark >= 180, f"expected bright splash mark on final frame, got peak delta {peak_mark}"
          Image.open(drawn_splash[-1][0]).save(os.path.join(machine.out_dir, "e2e-01.png"))

      # Step 2: Login screen -> type password -> enter desktop.
      with subtest("2. Login screen accepts ely password with real keyboard input"):
          assert greeter["user"] == "ely" and greeter["settled"] and greeter["card"]["focused"], greeter
          assert "namespace: ely-greeter" in machine.succeed(greeter_shell("hyprctl -i 0 layers"))
          machine.screenshot("e2e-02")
          greeter_type(machine, "ely\n")

      # Step 3: Desktop ready (Hyprland + Quickshell + top bar + wallpaper).
      with subtest("3. Desktop session starts as ely with top bar and wallpaper"):
          wait_for_shell(machine)
          machine.fail(GREETER)
          machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote('hl.config({ input = { repeat_delay = 2000 } })')}"))
          bar = wait_bar(lambda b: b["edge"] == BAR_HEIGHT and b["ai"]["label"] != "")
          ns = layer_namespaces()
          assert "ely-background" in ns and "ely-bar" in ns, ns
          assert bar["edge"] == BAR_HEIGHT, bar
          machine.screenshot("e2e-03")

      # Step 4: Click top bar AI entry -> AI popout opens.
      with subtest("4. Clicking the bar AI entry opens the AI popout"):
          bar = bar_state()
          click_rect(bar["rects"]["ai"])
          ai = wait_ai(lambda s: s["aiPanelOpen"] and s["settled"] and s["inputFocused"] and s["mode"] == "local")
          assert ai["selected"] == "local", ai
          assert bar_state()["popout"]["item"] == "chat" and bar_state()["popout"]["shown"]
          machine.screenshot("e2e-04")

      # Step 5: Click top bar status capsule -> control center opens (and AI panel closes).
      with subtest("5. Clicking the bar status capsule opens the control center and closes AI panel"):
          bar = bar_state()
          click_rect(bar["rects"]["status"])
          cc = wait_control(lambda s: s["open"] and s["shown"] and s["settled"] and s["tab"] == "overview")
          ai = wait_ai(lambda s: not s["aiPanelOpen"])
          assert cc["tab"] == "overview" and not ai["aiPanelOpen"], (cc, ai)
          assert bar_state()["popout"]["item"] == "control" and bar_state()["popout"]["shown"]
          machine.screenshot("e2e-05")
          machine.send_key("esc")
          wait_control(lambda s: not s["open"] and not s["shown"])
          wait_bar(lambda b: not b["popout"]["shown"])

      # Step 6: Shortcut opens launcher and launches an application (foot).
      with subtest("6. SUPER+Space opens the launcher and launches foot"):
          foot_name = next(line[len("Name="):] for line in machine.succeed("cat /run/current-system/sw/share/applications/foot.desktop").splitlines() if line.startswith("Name="))
          machine.send_key("meta_l-spc")
          wait_launcher(lambda s: s["shown"] and s["focused"] and s["settled"] and s["query"] == "")
          machine.send_chars("foot")
          state = wait_launcher(lambda s: s["query"] == "foot" and s["settled"] and s["rows"] and s["rows"][0]["kind"] == "app" and s["rows"][0]["title"] == foot_name)
          assert state["selected"] == 0, state
          machine.screenshot("e2e-06")
          machine.send_key("ret")
          wait_launcher(lambda s: not s["shown"] and not s["visible"])
          wait_json("hyprctl -i 0 -j clients", lambda found: any(c["class"] == "foot" for c in found))

      # Step 7: Launcher AI prefix hands text to AI panel.
      with subtest("7. Launcher ? prefix sends the prompt to the AI panel and receives a reply"):
          prompt = "hello elyos"
          machine.send_key("meta_l-spc")
          wait_launcher(lambda s: s["shown"] and s["focused"] and s["settled"] and s["query"] == "")
          machine.send_chars(f"?{prompt}")
          wait_launcher(lambda s: s["query"] == f"?{prompt}" and len(s["rows"]) == 1 and s["rows"][0]["kind"] == "ask" and s["rows"][0]["enabled"])
          machine.send_key("ret")
          wait_launcher(lambda s: not s["shown"] and not s["visible"])
          ai = wait_ai(lambda s: s["aiPanelOpen"] and s["settled"] and len(s["messages"]) == 2 and s["messages"][0]["author"] == "user" and s["messages"][0]["body"] == prompt and s["messages"][1]["author"] == "assistant" and s["messages"][1]["phase"] == "done" and s["messages"][1]["body"] == f"收到：{prompt}")
          prompts = json.loads(machine.succeed(f"{CURL} -sSf http://127.0.0.1:{AI_PORT}/prompts"))
          assert prompts == [prompt], prompts
          machine.screenshot("e2e-07")
          machine.send_key("esc")
          wait_ai(lambda s: not s["aiPanelOpen"])
          wait_bar(lambda b: not b["popout"]["shown"])

      # Step 8: Send a notification -> bubble appears in top-right drawer.
      with subtest("8. Sending a notification shows the bubble in ely-notifications"):
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--expire-time", "60000", "--app-name", "ElyOS", "全流程通知", "端到端检查正在运行。"])))
          [bubble] = wait_bubbles(lambda bs: len(bs) == 1 and bs[0]["settled"] and bs[0]["summary"] == "全流程通知")
          assert bubble["body"] == "端到端检查正在运行。" and ipc_prop("notifications", "popupCount") == "1", bubble
          [notif_layer] = layers("ely-notifications")
          machine.screenshot("e2e-08")
          # Dismiss the bubble by clicking it so the top-right session menu is unobstructed.
          card = bubble["card"]
          click_at(notif_layer["x"] + card["x"] + TOKENS["space"]["xl"], notif_layer["y"] + card["y"] + card["h"] - TOKENS["space"]["md"] / 2)
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "popupCount") == "0" and layers("ely-notifications") == [])

      # Step 9: Click bar session button -> click Lock in session menu -> screen locks.
      with subtest("9. Clicking Lock in the session menu locks the session"):
          bar = bar_state()
          click_rect(bar["rects"]["session"])
          sess = wait_session(lambda s: s["shown"] and s["settled"] and s["windowActive"])
          lock_btn = next(b for b in sess["buttons"] if b["name"] == "lock")
          click_rect(lock_btn["rect"])
          wait_locked(True)
          lock = wait_lock_state(lambda s: s["locked"] and s["secure"] and s["card"] is not None and s["card"]["visible"] and s["card"]["focused"] and s["card"]["windowActive"] and s["card"]["settled"])
          assert lock["locked"] and lock["card"]["settled"], lock
          wait_session(lambda s: not s["shown"])
          machine.screenshot("e2e-09")

      # Step 10: Type password to unlock -> desktop restored with shell intact.
      with subtest("10. Typing ely password unlocks back to the desktop"):
          machine.send_chars("ely\n")
          wait_locked(False)
          machine.wait_until_fails(LOCK, timeout=60)
          bar = wait_bar(lambda b: b["edge"] == BAR_HEIGHT)
          assert any(c["class"] == "foot" for c in clients()), clients()
          assert bar["edge"] == BAR_HEIGHT, bar
          machine.screenshot("e2e-10")
          assert_shell_kept(machine)

      exported = sorted(name for name in os.listdir(machine.out_dir) if name.endswith(".png"))
      assert exported == [f"e2e-{i:02d}.png" for i in range(1, 11)], exported
    '';
  }
else
  null
