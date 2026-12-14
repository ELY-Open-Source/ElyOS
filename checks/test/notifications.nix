# Boots ely.desktop with the delivered tokens and drives the notification daemon: the drawer and its cards, timeout, expanding and closing by mouse, drag, DND, the "more" capsule, icons, actions and replacement, unknown apps, unreadCount, the grouped history component (mounted by a test-only shell root) with keyboard and clear-all, and another daemon holding the bus name. The races that need long animations are in notifications-race.nix.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  notifications = import ./lib/notifications.nix { inherit pkgs lib; };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "notifications";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.etc."ely/shell".source = lib.mkForce notifications.testShell;
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''

      ${desktop.pythonHelpers}

      ${notifications.pythonHelpers}

      from PIL import Image

      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]

      def hex_rgb(value):
          return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))

      # The screenshot pixel at logical (x, y) on the only monitor.
      def pixel(picture, x, y):
          [monitor] = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          return picture.getpixel((int(x * monitor["scale"]), int(y * monitor["scale"])))

      def near(found, expected):
          return all(abs(a - b) <= 2 for a, b in zip(found, expected))

      def texts(sent):
          return {key: sent[key] for key in ["summary", "body"]}

      def groups():
          return json.loads(ipc("test-history", "groups"))

      start_all()
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-test-history'", timeout=120)
      park_pointer()

      with subtest("This shell owns org.freedesktop.Notifications"):
          machine.wait_until_succeeds(user_shell("busctl --user status " + BUS), timeout=60)
          assert owner_pid() == int(machine.succeed(QUICKSHELL).strip())
          wait_prop("false", "serviceTaken")
          assert ipc("test-history", "errorText") == ""

      with subtest("notify-send shows a bubble whose app, title and body are what was sent"):
          sent = {"app": "Ely Test", "summary": "第一条标题", "body": "第一条正文"}
          # A long explicit timeout, so a slow host cannot make the bubble expire before it is read.
          first = notify("--expire-time", "600000", "--app-name", sent["app"], sent["summary"], sent["body"])
          wait_layers(lambda found: len(found) == 1)
          assert latest() == sent, latest()
          shown = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          assert bubble_texts(shown[0]) == texts(sent) and shown[0]["critical"] is False, shown
          height = shown[0]["card"]["h"] + SPACE["sm"]
          assert_sprung([motion for motion in bubble_motions() if motion[0] == sent["summary"]][0], 0, height)
          close_notification(first)
          wait_layers(lambda found: found == [])
          [opened, closed] = [motion for motion in bubble_motions() if motion[0] == sent["summary"]]
          assert opened[1] == "open" and closed[1] == "close", (opened, closed)
          assert_sprung(closed, height, 0)
          assert prop("lastExpiredLifetime") == "-1"

      with subtest("Without a timeout from the sender the bubble expires after motion.duration.notificationTimeout and stays in the history"):
          timed = {"app": "Ely Test", "summary": "会超时的标题", "body": "会超时的正文"}
          notify("--app-name", timed["app"], timed["summary"], timed["body"])
          wait_prop("2", "historyCount")
          wait_layers(lambda found: found == [])
          wait_prop("0", "popupCount")
          lifetime = float(prop("lastExpiredLifetime"))
          machine.log(f"the bubble expired after {lifetime} ms, timeout token {TIMEOUT_MS} ms")
          assert lifetime >= TIMEOUT_MS, lifetime
          assert latest() == timed, latest()

      with subtest("With DND on a normal notification goes to the history without a bubble"):
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
          quiet = {"app": "Ely Test", "summary": "勿扰时的标题", "body": "勿扰时的正文"}
          notify("--app-name", quiet["app"], quiet["summary"], quiet["body"])
          wait_prop("3", "historyCount")
          # The bubble queue is filled in the same handler that adds the history entry, and the layer exists exactly while the queue is non-empty.
          assert prop("popupCount") == "0"
          assert layers_now() == [], layers_now()
          assert latest() == quiet, latest()
          ipc_void("notifications", "toggleDnd")
          wait_prop("false", "dnd")

      def expand_and_close():
          urgent = {"app": "Ely Test", "summary": "紧急标题", "body": "紧急正文。" * 40}
          notify("--urgency", "critical", "--app-name", urgent["app"], urgent["summary"], urgent["body"])
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          folded = bubble["card"]["h"] + SPACE["sm"]
          assert bubble_texts(bubble) == texts(urgent) and bubble["critical"] is True, bubble
          assert bubble["iconBase"]["color"] == TOKENS["color"]["danger"], bubble
          # The card has no close button; its expand button stays hidden until the pointer is on the card.
          assert bubble["lines"] == 1 and bubble["expand"]["shown"] is False, bubble
          found = layer("ely-notifications")
          button = bubble["expand"]
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"] and found[0]["expand"]["shown"])
          # The tooltip appears after motion.duration.tooltipDelay of hovering.
          wait_bubbles(lambda found: len(found) == 1 and found[0]["expand"]["tooltip"] == STRINGS["notifications.expand"])
          click()
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["expanded"] and found[0]["lines"] > 1 and found[0]["expand"]["tooltip"] == STRINGS["notifications.collapse"])
          machine.log(f"expanded body: {bubble['lines']} lines")
          # Expanding retargets the height on the spring from the folded card's height, with no jump.
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          [resized] = [motion for motion in bubble_motions() if motion[0] == urgent["summary"] and motion[1] == "resize"]
          assert_sprung(resized, folded, bubble["card"]["h"] + SPACE["sm"])
          card = bubble["card"]
          pointer_to(found["x"] + card["x"] + SPACE["xxl"], found["y"] + card["y"] + card["h"] - SPACE["md"] / 2)
          click()
          wait_layers(lambda found: found == [])
          assert prop("historyCount") == "4"
          assert latest() == urgent, latest()
          park_pointer()

      check("A critical card has the danger icon base and no close button; its expand button shows on hover with its tooltip and expands the body; a click on the card closes it, and it stays in the history", expand_and_close)

      def drag(summary, steps, step):
          notification_id = bus_notify(summary, "拖动", timeout=0)
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"] and found[0]["summary"] == summary)
          found = layer("ely-notifications")
          # Inside the card's bottom padding, clear of the expand button and the text.
          x = found["x"] + bubble["card"]["x"] + SPACE["xxl"]
          y = found["y"] + bubble["card"]["y"] + bubble["card"]["h"] - SPACE["md"] / 2
          pointer_to(x, y)
          press(True)
          for i in range(1, steps + 1):
              pointer_to(x + i * step, y)
          [held] = wait_bubbles(lambda found: len(found) == 1 and abs(found[0]["offset"] - steps * step) <= 2)
          machine.log(f"held at offset {held['offset']}")
          press(False)
          park_pointer()
          return notification_id

      def drag_to_dismiss():
          count = int(prop("historyCount"))
          # Seven steps of 20 px: 140 px, past the card width times motion.distance.dismissRatio (129 px).
          drag("拖动关闭", 7, 20)
          wait_prop("0", "popupCount")
          wait_layers(lambda found: found == [])
          assert prop("historyCount") == str(count + 1)
          assert latest()["summary"] == "拖动关闭", latest()
          # Six steps of 20 px: 120 px, short of the threshold, so it springs back.
          notification_id = drag("拖回原位", 6, 20)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["offset"] == 0 and found[0]["settled"])
          close_notification(notification_id)
          wait_layers(lambda found: found == [])

      check("Dragging a card in several steps follows the pointer; past its width times motion.distance.dismissRatio it closes, short of it it springs back", drag_to_dismiss)

      with subtest("More cards than size.notification.maxVisible show a capsule with the hidden count in the drawer under the bar at the right edge; cards are opaque color.surface with radius.xxl and a round icon base; closing them on the bus removes the layer"):
          ids = [
              notify("--expire-time", "0", "--app-name", "Ely 文件", "下载完成", "报告.pdf 已保存到“下载”。"),
              notify("--expire-time", "0", "--app-name", "Ely 日历", "10 分钟后开会", "设计评审，三楼会议室。"),
              notify("--expire-time", "0", "--app-name", "Ely 邮件", "周报已发送", "本周的周报已发送给团队的 6 位成员，其中 2 位已读。下周一上午前请补充各自负责部分的进度。", "--hint", f"string:image-path:{IMAGE}"),
              notify("--expire-time", "0", "--app-name", "Ely 构建", "构建成功", "elyos-desktop 用时 3 分 12 秒。"),
              notify("--urgency", "critical", "--app-name", "Ely 电源", "电量低", "剩余 5%，请连接电源。"),
          ]
          wait_prop("5", "popupCount")
          expected = STRINGS["notifications.more"].replace("{count}", str(5 - MAX_VISIBLE))
          more = wait_ipc(lambda text: text == expected, "notifications", "more")
          machine.log(f"more capsule: {more}")
          shown = wait_bubbles(lambda found: len(found) == MAX_VISIBLE and all(bubble["settled"] for bubble in found))
          assert [bubble["summary"] for bubble in shown] == ["电量低", "构建成功", "周报已发送"], shown
          found = layer("ely-notifications")
          drawer = json.loads(ipc("notifications", "drawer"))
          width, _ = screen_size()
          machine.log(f"drawer {drawer} in layer {found}")
          assert found["x"] + drawer["x"] + drawer["w"] == width and found["y"] + drawer["y"] == BAR_HEIGHT, (drawer, found)
          for bubble in shown:
              assert bubble["card"]["w"] == TOKENS["size"]["notification"]["width"] and bubble["card"]["radius"] == TOKENS["radius"]["xxl"], bubble
              assert bubble["card"]["color"] == TOKENS["color"]["surface"], bubble
              base = bubble["iconBase"]
              assert base["w"] == base["h"] == TOKENS["size"]["notification"]["image"] and base["radius"] >= base["w"] / 2, bubble
              # Only the mail notification carries an image, which fills its round base.
              assert base["image"] is (bubble["summary"] == "周报已发送"), bubble
          ipc_void("background", "toggle")
          machine.screenshot("notifications")
          picture = Image.open(os.path.join(machine.out_dir, "notifications.png")).convert("RGB")
          ipc_void("background", "toggle")
          surface = hex_rgb(TOKENS["color"]["surface"])
          for bubble in shown:
              card = bubble["card"]
              bottom = pixel(picture, found["x"] + card["x"] + card["w"] / 2, found["y"] + card["y"] + card["h"] - 2)
              base = bubble["iconBase"]
              corner = pixel(picture, found["x"] + base["x"] + 1, found["y"] + base["y"] + 1)
              assert near(bottom, surface) and near(corner, surface), (bubble["summary"], bottom, corner)
          for notification_id in ids:
              close_notification(notification_id)
          wait_layers(lambda found: found == [])
          assert prop("popupCount") == "0"
          assert ipc("notifications", "more") == ""

      with subtest("A notification without an app name shows notifications.app.unknown in its history group"):
          unknown = STRINGS["notifications.app.unknown"]
          # Critical (urgency hint 2), so it stays until closed here.
          notification_id = bus_notify("无名标题", "无名正文", app="", hints=[("urgency", "y", "2")])
          shown = wait_bubbles(lambda found: len(found) == 1)
          assert bubble_texts(shown[0]) == {"summary": "无名标题", "body": "无名正文"}, shown
          assert latest() == {"app": unknown, "summary": "无名标题", "body": "无名正文"}, latest()
          assert groups()[0]["app"] == unknown, groups()
          close_notification(notification_id)
          wait_layers(lambda found: found == [])

      def icons():
          secret = "ely-secret-7f3a9c"
          remote = bus_notify("远程图标", icon=f"http://127.0.0.1:9/icon.png?token={secret}", timeout=0)
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          assert bubble["icon"] == "", bubble
          # The refusal is logged without the URL, which may carry credentials.
          log = wait_for_output(machine, user_shell(f"{QS} log --no-color 2>&1"), lambda output: "is neither a file nor an icon name" in output)
          assert secret not in log
          machine.fail(f"journalctl --no-pager | grep -F {secret}")
          local = bus_notify("本地图标", icon=IMAGE, timeout=0)
          uri = bus_notify("文件 URI 图标", icon=f"file://{IMAGE}", timeout=0)
          shown = wait_bubbles(lambda found: len(found) == 3)
          assert [bubble["icon"] for bubble in shown] == [f"file://{IMAGE}", f"file://{IMAGE}", ""], shown
          for notification_id in [remote, local, uri]:
              close_notification(notification_id)
          wait_layers(lambda found: found == [])

      check("An app icon is only a theme name, an absolute path or a file URI; other URLs are not loaded", icons)

      def action_text():
          notification_id = bus_notify("动作文案", actions=[("act", "旧文案")], timeout=0)
          wait_bubbles(lambda found: len(found) == 1 and [action["text"] for action in found[0]["actions"]] == ["旧文案"])
          assert bus_notify("动作文案", replaces=notification_id, actions=[("act", "新文案")], timeout=0) == notification_id
          wait_bubbles(lambda found: len(found) == 1 and [action["text"] for action in found[0]["actions"]] == ["新文案"])
          close_notification(notification_id)
          wait_layers(lambda found: found == [])

      check("Replacing a notification with only new action text updates the button", action_text)

      def watched_actions():
          notification_id = bus_notify("动作替换", actions=[("a1", "甲"), ("a2", "乙")], timeout=0)
          wait_bubbles(lambda found: len(found) == 1 and [action["text"] for action in found[0]["actions"]] == ["甲", "乙"])
          for prefix, texts in [("b", ["丙", "丁"]), ("c", ["戊", "己"]), ("d", ["庚", "辛"])]:
              actions = [(f"{prefix}{i}", text) for i, text in enumerate(texts)]
              assert bus_notify("动作替换", replaces=notification_id, actions=actions, timeout=0) == notification_id
              wait_bubbles(lambda found: len(found) == 1 and [action["text"] for action in found[0]["actions"]] == texts)
          assert json.loads(ipc("notifications", "watchedActions")) == [2], ipc("notifications", "watchedActions")
          close_notification(notification_id)
          wait_layers(lambda found: found == [])

      check("Replacing a notification's actions several times keeps watching only its current actions", watched_actions)

      def resident():
          watch_actions()
          notification_id = click_resident_action("常驻通知")
          wait_prop("0", "popupCount")
          wait_for_output(machine, "cat /tmp/actions", lambda output: f"uint32 {notification_id}" in output and 'string "act"' in output)
          assert latest()["summary"] == "常驻通知", latest()
          count = prop("historyCount")
          assert bus_notify("常驻已更新", replaces=notification_id, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0) == notification_id
          wait_ipc(lambda output: json.loads(output)["summary"] == "常驻已更新", "notifications", "latest")
          assert prop("historyCount") == count
          wait_bubbles(lambda found: len(found) == 1 and found[0]["summary"] == "常驻已更新")
          close_notification(notification_id)
          wait_layers(lambda found: found == [])
          stop_watching_actions()

      check("An action on a resident notification closes the bubble but keeps it on the bus; a later replacement updates its history entry and shows it again", resident)


      def unread():
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
          unread_before = int(prop("unreadCount"))
          machine.succeed(user_shell(f"for i in $(seq 101); do busctl --user call -- {BUS} {PATH} {BUS} Notify susssasa{{sv}}i 'Ely Test' 0 \"\" \"批量 $i\" \"\" 0 0 -1 > /dev/null; done"))
          wait_prop("100", "historyCount")
          assert prop("unreadCount") == str(unread_before + 101), prop("unreadCount")

      check("unreadCount counts every notification since the control center last opened, past the history's capacity", unread)

      def keyboard():
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          for i in range(4):
              notify("--app-name", "Ely 分组", f"分组 {i}", "")
          wait_prop("4", "historyCount")
          wait_ipc(lambda output: [(group["app"], group["badge"], group["rows"]) for group in json.loads(output)] == [("Ely 分组", "4", 3)], "test-history", "groups")
          unread_before = prop("unreadCount")
          machine.send_key("tab")
          wait_ipc(lambda name: name == "clearAll", "test-history", "focused")
          machine.send_key("tab")
          wait_ipc(lambda name: name == "close", "test-history", "focused")
          machine.send_key("spc")
          wait_prop("3", "historyCount")
          assert prop("unreadCount") == unread_before, prop("unreadCount")
          wait_ipc(lambda output: [(group["badge"], group["rows"]) for group in json.loads(output)] == [("3", 3)], "test-history", "groups")
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          notify("--app-name", "Ely Test", "键盘清除", "")
          wait_prop("1", "historyCount")
          ipc_void("test-history", "focus", "clearAll")
          machine.send_key("ret")
          wait_prop("0", "historyCount")
          ipc_void("notifications", "toggleDnd")
          wait_prop("false", "dnd")

      check("Four notifications of one app make one group with badge 4 and 3 rows; Tab reaches clear-all and then the first row's close button; Space removes that entry without changing unreadCount and the badge shows 3; Enter on clear-all clears", keyboard)



      with subtest("clearAll empties the history and resets unreadCount"):
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          assert prop("unreadCount") == "0"
          assert latest() is None

      def start_shell():
          dispatch_output = machine.succeed(user_shell(shlex.join(["hyprctl", "-i", "0", "dispatch", 'hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")']))).strip()
          assert dispatch_output == "ok", dispatch_output

      def service_taken():
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          machine.succeed(user_shell(f"DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus setsid -f {DBUS_TEST_TOOL} black-hole --session --name={BUS} >/dev/null 2>&1"))
          machine.wait_until_succeeds(user_shell("busctl --user status " + BUS), timeout=60)
          holder = owner_pid()
          start_shell()
          wait_prop("true", "serviceTaken")
          assert owner_pid() == holder
          wait_ipc(lambda text: text == STRINGS["notifications.error.service_taken"], "test-history", "errorText")
          # SIGKILL while another daemon holds the name: the shell cannot stop its children, and no owner change wakes an orphaned monitor into its closed pipe; the shell comes back by itself.
          killed = machine.succeed(QUICKSHELL).strip()
          machine.succeed(f"kill -KILL {killed}")
          shell = int(wait_for_output(machine, QUICKSHELL, lambda output: len(output.split()) == 1 and output.split() != [killed]).strip())
          wait_prop("true", "serviceTaken")
          monitors = monitors_of_shell()
          machine.log(f"name-owner monitors (pid, ppid): {monitors}, shell {shell}")
          assert [ppid for _, ppid in monitors] == [shell], monitors
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/dbus-test-tool black-hole'"))
          wait_prop("false", "serviceTaken")
          wait_ipc(lambda text: text == "", "test-history", "errorText")
          assert owner_pid() == shell
          notify("--app-name", "Ely Test", "恢复后的标题", "恢复后的正文")
          wait_prop("1", "historyCount")

      check("Another daemon holding the bus name shows the error bar in the history; once it quits, the shell takes the name back and the bar goes; one name-owner monitor runs, the shell's own", service_taken)
      assert_shell_kept(machine, 1)
    '';
  }
else
  null
