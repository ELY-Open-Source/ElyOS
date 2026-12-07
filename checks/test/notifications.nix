# Boots ely.desktop and drives the notification daemon: bubbles, timeout, closing by mouse, DND, the "more" capsule, unknown apps, clearAll, and another daemon holding the bus name.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit self;
    user = "alice";
  };
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "notifications";
    nodes.machine = {
      imports = [ desktop.node ];
    };
    testScript = ''

      import json
      from typing import Any, cast

      ${desktop.pythonHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      QS = "${lib.getExe' pkgs.quickshell "qs"}"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      DBUS_TEST_TOOL = "${lib.getExe' pkgs.dbus "dbus-test-tool"}"
      IMAGE = "${pkgs.nixos-icons}/share/icons/hicolor/64x64/apps/nix-snowflake.png"
      BUS = "org.freedesktop.Notifications"
      # QEMU's absolute pointer axes run from 0 to INPUT_EVENT_ABS_MAX.
      ABS_MAX = 0x7FFF
      TIMEOUT_MS = TOKENS["motion"]["duration"]["notificationTimeout"]
      MAX_VISIBLE = TOKENS["size"]["notification"]["maxVisible"]
      SPACE = TOKENS["space"]

      def one_line(output):
          assert output.endswith("\n") and output.count("\n") == 1, repr(output)
          return output[:-1]

      # Quickshell 0.3.2 `qs ipc` exits 0 even for a missing target or function and reports it on stderr, so stderr is part of the checked output.
      def ipc_command(target, *args):
          return user_shell(" ".join([QS, "ipc", "call", target, *args]) + " 2>&1")

      def ipc_void(target, *args):
          output = machine.succeed(ipc_command(target, *args))
          assert output == "", repr(output)

      def ipc(target, *args):
          return one_line(machine.succeed(ipc_command(target, *args)))

      def wait_ipc(predicate, target, *args):
          return one_line(wait_for_output(machine, ipc_command(target, *args), lambda output: predicate(one_line(output))))

      def prop_command(name):
          return user_shell(f"{QS} ipc prop get notifications {name} 2>&1")

      def prop(name):
          return one_line(machine.succeed(prop_command(name)))

      def wait_prop(expected, name, timeout=60):
          wait_for_output(machine, prop_command(name), lambda output: one_line(output) == expected, timeout)

      def wait_bubbles(predicate):
          return json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "notifications", "bubbles"))

      def latest():
          return json.loads(ipc("notifications", "latest"))

      def notification_layers(data):
          return [layer for monitor in data.values() for level in monitor["levels"].values() for layer in level if layer["namespace"] == "ely-notifications"]

      def layers_now():
          return notification_layers(json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers"))))

      def wait_layers(predicate, timeout=60):
          output = wait_for_output(machine, user_shell("hyprctl -i 0 -j layers"), lambda output: predicate(notification_layers(json.loads(output))), timeout)
          return notification_layers(json.loads(output))

      def notify(*args):
          return machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--print-id", *args]))).strip()

      def busctl(*args):
          return machine.succeed(user_shell(shlex.join(["busctl", "--user", *args])))

      def owner_pid():
          return json.loads(busctl("--json=short", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s", BUS))["data"][0]

      def screen_size():
          monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1 and (monitors[0]["x"], monitors[0]["y"]) == (0, 0), monitors
          return monitors[0]["width"] / monitors[0]["scale"], monitors[0]["height"] / monitors[0]["scale"]

      def qmp_events(arguments):
          qmp = machine.qmp_client
          assert qmp is not None
          qmp.send("input-send-event", cast(Any, arguments))

      def pointer_to(x, y):
          width, height = screen_size()
          qmp_events({"events": [
              {"type": "abs", "data": {"axis": "x", "value": round(x * ABS_MAX / width)}},
              {"type": "abs", "data": {"axis": "y", "value": round(y * ABS_MAX / height)}},
          ]})

      def click():
          for down in [True, False]:
              qmp_events({"events": [{"type": "btn", "data": {"down": down, "button": "left"}}]})

      def bubble_texts(bubble):
          return {key: bubble[key] for key in ["app", "summary", "body"]}

      start_all()
      wait_for_shell(machine)

      with subtest("This shell owns org.freedesktop.Notifications"):
          machine.wait_until_succeeds(user_shell("busctl --user status " + BUS), timeout=60)
          assert owner_pid() == int(machine.succeed(QUICKSHELL).strip())
          wait_prop("false", "serviceTaken")

      with subtest("notify-send shows a bubble whose app, title and body are what was sent"):
          sent = {"app": "Ely Test", "summary": "第一条标题", "body": "第一条正文"}
          # A long explicit timeout, so a slow host cannot make the bubble expire before it is read.
          first = notify("--expire-time", "600000", "--app-name", sent["app"], sent["summary"], sent["body"])
          wait_layers(lambda found: len(found) == 1)
          assert latest() == sent, latest()
          shown = wait_bubbles(lambda found: len(found) == 1)
          assert bubble_texts(shown[0]) == sent and shown[0]["critical"] is False, shown
          busctl("call", BUS, "/org/freedesktop/Notifications", BUS, "CloseNotification", "u", first)
          wait_layers(lambda found: found == [])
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

      with subtest("A real mouse click on the close button of a critical bubble (which never times out) closes it; it stays in the history"):
          urgent = {"app": "Ely Test", "summary": "紧急标题", "body": "紧急正文"}
          notify("--urgency", "critical", "--app-name", urgent["app"], urgent["summary"], urgent["body"])
          shown = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          assert bubble_texts(shown[0]) == urgent and shown[0]["critical"] is True, shown
          [layer] = wait_layers(lambda found: len(found) == 1)
          machine.log(f"notifications layer: {layer}")
          # The layer is the bubble column plus space.sm to its right and above it; the close button is size.icon.md square inside the card's space.md padding, top right.
          card_right = layer["x"] + layer["w"] - SPACE["sm"]
          card_top = layer["y"] + SPACE["sm"]
          button = TOKENS["size"]["icon"]["md"]
          x = card_right - SPACE["md"] - button / 2
          y = card_top + SPACE["md"] + button / 2
          pointer_to(x, y)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"])
          click()
          wait_layers(lambda found: found == [])
          assert prop("historyCount") == "4"
          assert latest() == urgent, latest()
          width, height = screen_size()
          pointer_to(SPACE["sm"], height - SPACE["sm"])

      with subtest("More bubbles than size.notification.maxVisible show a capsule with the hidden count; closing them on the bus removes the layer"):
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
          ipc_void("background", "toggle")
          machine.screenshot("notifications")
          ipc_void("background", "toggle")
          for notification_id in ids:
              busctl("call", BUS, "/org/freedesktop/Notifications", BUS, "CloseNotification", "u", notification_id)
          wait_layers(lambda found: found == [])
          assert prop("popupCount") == "0"
          assert ipc("notifications", "more") == ""

      with subtest("A notification without an app name shows notifications.app.unknown"):
          unknown = STRINGS["notifications.app.unknown"]
          # Critical (urgency hint 2), so it stays until closed here.
          reply = busctl("call", "--", BUS, "/org/freedesktop/Notifications", BUS, "Notify", "susssasa{sv}i", "", "0", "", "无名标题", "无名正文", "0", "1", "urgency", "y", "2", "-1")
          shown = wait_bubbles(lambda found: len(found) == 1)
          assert bubble_texts(shown[0]) == {"app": unknown, "summary": "无名标题", "body": "无名正文"}, shown
          assert latest() == {"app": unknown, "summary": "无名标题", "body": "无名正文"}, latest()
          busctl("call", BUS, "/org/freedesktop/Notifications", BUS, "CloseNotification", "u", reply.split()[1])
          wait_layers(lambda found: found == [])

      with subtest("clearAll empties the history and resets unreadCount"):
          count = prop("historyCount")
          assert count == "10", count
          assert prop("unreadCount") == count
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          assert prop("unreadCount") == "0"
          assert latest() is None

      with subtest("Another daemon holding the bus name sets serviceTaken; once it quits, the shell takes the name back"):
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          machine.succeed(user_shell(f"DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus setsid -f {DBUS_TEST_TOOL} black-hole --session --name={BUS} >/dev/null 2>&1"))
          machine.wait_until_succeeds(user_shell("busctl --user status " + BUS), timeout=60)
          holder = owner_pid()
          dispatch_output = machine.succeed(user_shell(shlex.join(["hyprctl", "-i", "0", "dispatch", 'hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")']))).strip()
          assert dispatch_output == "ok", dispatch_output
          wait_prop("true", "serviceTaken")
          assert owner_pid() == holder
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/dbus-test-tool black-hole'"))
          wait_prop("false", "serviceTaken")
          assert owner_pid() == int(machine.succeed(QUICKSHELL).strip())
          notify("--app-name", "Ely Test", "恢复后的标题", "恢复后的正文")
          wait_prop("1", "historyCount")
    '';
  }
else
  null
