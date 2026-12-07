# Boots ely.desktop and drives the notification daemon: bubbles, timeout, closing by mouse, drag and tooltip, DND, the "more" capsule, icons, actions and replacement, unknown apps, unreadCount, the history component (mounted by a test-only shell root) with keyboard and clear-all, and another daemon holding the bus name.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # Clear-all fades entries one stagger apart; a long stagger keeps the clearing open while the test sends a notification into it.
  stagger = 20000;
  # A bubble's exit lasts motion.duration.base; a long one keeps a bubble leaving while the test replaces its notification.
  base = 10000;
  # NotificationHistory in a keyboard-focused window, with readers for the test; it must live inside the shell root to import qs.modules.notifications.
  historyWindow = pkgs.writeText "HistoryWindow.qml" ''
    pragma ComponentBehavior: Bound

    import QtQuick
    import Quickshell
    import Quickshell.Io
    import Quickshell.Wayland
    import Ely.Generated
    import qs.modules.notifications

    PanelWindow {
        id: window

        readonly property Item history: loader.item

        function named(item: Item, name: string, found: list<Item>): list<Item> {
            if (item.objectName === name && item.visible)
                found.push(item);
            for (const child of item.children)
                window.named(child, name, found);
            return found;
        }

        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.namespace: "ely-test-history"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        exclusionMode: ExclusionMode.Ignore
        color: Theme.color.surface
        implicitWidth: Theme.size.controlCenter.width
        implicitHeight: loader.implicitHeight + 2 * Theme.space.lg

        anchors {
            top: true
            left: true
        }

        // The control center unloads the history when it closes; unmount and mount do the same here.
        Loader {
            id: loader

            x: Theme.space.lg
            y: Theme.space.lg
            width: window.width - 2 * Theme.space.lg

            sourceComponent: NotificationHistory {
                maxListHeight: Theme.size.controlCenter.width
            }
        }

        IpcHandler {
            target: "test-history"

            readonly property bool clearing: NotificationStore.clearing
            readonly property bool mounted: loader.status === Loader.Ready

            function unmount(): void {
                loader.active = false;
            }

            function mount(): void {
                loader.active = true;
            }

            function errorText(): string {
                return window.named(window.history, "errorText", []).map(item => item.text).join("");
            }

            function focused(): string {
                const names = ["clearAll", "close"];
                for (const name of names) {
                    if (window.named(window.history, name, []).some(item => item.activeFocus))
                        return name;
                }
                return "";
            }

            function focus(name: string): void {
                window.named(window.history, name, [])[0].forceActiveFocus(Qt.TabFocusReason);
            }

            function geometry(name: string, index: int): string {
                const item = window.named(window.history, name, [])[index];
                const at = item.mapToItem(window.contentItem, 0, 0);
                return JSON.stringify({ x: at.x, y: at.y, w: item.width, h: item.height });
            }
        }
    }
  '';
  # The delivered shell plus the history window; Quickshell only imports from inside the config root.
  testShell = pkgs.runCommand "ely-shell-notifications-test" { } ''
    cp -r ${../../shell} $out
    chmod -R u+w $out
    mkdir $out/testmount
    cp ${historyWindow} $out/testmount/HistoryWindow.qml
    substituteInPlace $out/shell.qml \
      --replace-fail 'import "modules/lock"' 'import "modules/lock"
    import "testmount"' \
      --replace-fail '    Lock {}' '    Lock {}
        HistoryWindow {}'
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "notifications";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.etc."ely/shell".source = lib.mkForce testShell;
      ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate tokens {
          motion.duration = { inherit stagger base; };
        }
      );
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
      PATH = "/org/freedesktop/Notifications"
      STAGGER = ${toString stagger}
      BASE = ${toString base}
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

      def press(down):
          qmp_events({"events": [{"type": "btn", "data": {"down": down, "button": "left"}}]})

      def bubble_texts(bubble):
          return {key: bubble[key] for key in ["app", "summary", "body"]}

      def layer(namespace):
          data = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          [found] = [layer for monitor in data.values() for level in monitor["levels"].values() for layer in level if layer["namespace"] == namespace]
          return found

      def park_pointer():
          width, height = screen_size()
          pointer_to(width / 2, height - SPACE["sm"])

      def bus_notify(summary, body="", app="Ely Test", icon="", replaces=0, actions=(), hints=(), timeout=-1):
          args = ["call", "--", BUS, PATH, BUS, "Notify", "susssasa{sv}i", app, str(replaces), icon, summary, body, str(2 * len(actions))]
          for identifier, text in actions:
              args += [identifier, text]
          args.append(str(len(hints)))
          for hint in hints:
              args += list(hint)
          args.append(str(timeout))
          kind, value = busctl(*args).split()
          assert kind == "u", kind
          return value

      def close_notification(notification_id):
          busctl("call", BUS, PATH, BUS, "CloseNotification", "u", notification_id)

      def history_prop(name):
          return one_line(machine.succeed(user_shell(f"{QS} ipc prop get test-history {name} 2>&1")))

      def wait_history_prop(expected, name, timeout=60):
          wait_for_output(machine, user_shell(f"{QS} ipc prop get test-history {name} 2>&1"), lambda output: one_line(output) == expected, timeout)

      def monitors_of_shell():
          found = []
          for line in machine.succeed("ps -eo pid=,ppid=,args=").splitlines():
              pid, ppid, args = line.split(maxsplit=2)
              if os.path.basename(args.split()[0]) == "dbus-monitor" and "NameOwnerChanged" in args:
                  found.append((int(pid), int(ppid)))
          return found

      def check(name, body):
          with subtest(name):
              body()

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
          shown = wait_bubbles(lambda found: len(found) == 1)
          assert bubble_texts(shown[0]) == sent and shown[0]["critical"] is False, shown
          close_notification(first)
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

      def close_by_mouse():
          urgent = {"app": "Ely Test", "summary": "紧急标题", "body": "紧急正文"}
          notify("--urgency", "critical", "--app-name", urgent["app"], urgent["summary"], urgent["body"])
          shown = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"])
          assert bubble_texts(shown[0]) == urgent and shown[0]["critical"] is True, shown
          [found] = wait_layers(lambda found: len(found) == 1)
          machine.log(f"notifications layer: {found}")
          # The layer is the bubble column plus space.sm to its right and above it; the close button is size.icon.md square inside the card's space.md padding, top right.
          card_right = found["x"] + found["w"] - SPACE["sm"]
          card_top = found["y"] + SPACE["sm"]
          button = TOKENS["size"]["icon"]["md"]
          pointer_to(card_right - SPACE["md"] - button / 2, card_top + SPACE["md"] + button / 2)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"])
          # The tooltip appears after motion.duration.tooltipDelay of hovering.
          wait_bubbles(lambda found: len(found) == 1 and found[0]["tooltip"] == STRINGS["notifications.close"])
          click()
          wait_layers(lambda found: found == [])
          assert prop("historyCount") == "4"
          assert latest() == urgent, latest()
          park_pointer()

      check("A real mouse click on the close button of a critical bubble (which never times out) closes it after its tooltip shows; it stays in the history", close_by_mouse)

      def drag(summary, steps, step):
          notification_id = bus_notify(summary, "拖动", timeout=0)
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"] and found[0]["summary"] == summary)
          found = layer("ely-notifications")
          # Inside the card's bottom padding, clear of the close button and the text.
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
          # Six steps of 20 px: 120 px, past motion.distance.dismiss.
          drag("拖动关闭", 6, 20)
          wait_prop("0", "popupCount")
          wait_layers(lambda found: found == [])
          assert prop("historyCount") == str(count + 1)
          assert latest()["summary"] == "拖动关闭", latest()
          # Three steps of 10 px: 30 px, short of the threshold, so it springs back.
          notification_id = drag("拖回原位", 3, 10)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["offset"] == 0 and found[0]["settled"])
          close_notification(notification_id)
          wait_layers(lambda found: found == [])

      check("Dragging a bubble in several steps follows the pointer; past motion.distance.dismiss it closes, short of it it springs back", drag_to_dismiss)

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
              close_notification(notification_id)
          wait_layers(lambda found: found == [])
          assert prop("popupCount") == "0"
          assert ipc("notifications", "more") == ""

      with subtest("A notification without an app name shows notifications.app.unknown"):
          unknown = STRINGS["notifications.app.unknown"]
          # Critical (urgency hint 2), so it stays until closed here.
          notification_id = bus_notify("无名标题", "无名正文", app="", hints=[("urgency", "y", "2")])
          shown = wait_bubbles(lambda found: len(found) == 1)
          assert bubble_texts(shown[0]) == {"app": unknown, "summary": "无名标题", "body": "无名正文"}, shown
          assert latest() == {"app": unknown, "summary": "无名标题", "body": "无名正文"}, latest()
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

      def click_resident_action(summary):
          notification_id = bus_notify(summary, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0)
          [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"] and len(found[0]["actions"]) == 1)
          found = layer("ely-notifications")
          button = bubble["actions"][0]
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"])
          click()
          park_pointer()
          return notification_id

      def resident():
          machine.succeed(user_shell("setsid -f dbus-monitor --session \"type='signal',interface='org.freedesktop.Notifications',member='ActionInvoked'\" > /tmp/actions 2>&1"))
          machine.wait_until_succeeds("test -s /tmp/actions", timeout=30)
          notification_id = click_resident_action("常驻通知")
          wait_prop("0", "popupCount", timeout=BASE // 1000 + 60)
          wait_for_output(machine, "cat /tmp/actions", lambda output: f"uint32 {notification_id}" in output and 'string "act"' in output)
          assert latest()["summary"] == "常驻通知", latest()
          count = prop("historyCount")
          assert bus_notify("常驻已更新", replaces=notification_id, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0) == notification_id
          wait_ipc(lambda output: json.loads(output)["summary"] == "常驻已更新", "notifications", "latest")
          assert prop("historyCount") == count
          wait_bubbles(lambda found: len(found) == 1 and found[0]["summary"] == "常驻已更新")
          close_notification(notification_id)
          wait_layers(lambda found: found == [], timeout=BASE // 1000 + 60)

      check("An action on a resident notification closes the bubble but keeps it on the bus; a later replacement updates its history entry and shows it again", resident)

      def resident_replaced_while_leaving():
          notification_id = click_resident_action("常驻离开中")
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("常驻离开中", True)])
          wait_for_output(machine, "cat /tmp/actions", lambda output: output.count(f"uint32 {notification_id}") == 1)
          assert bus_notify("离开时已更新", replaces=notification_id, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0) == notification_id
          # The bubble that was leaving finishes its exit; the replacement stays in a bubble of its own.
          wait_prop("1", "popupCount", timeout=BASE // 1000 + 60)
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("离开时已更新", False)] and found[0]["settled"])
          assert prop("popupCount") == "1"
          assert latest()["summary"] == "离开时已更新", latest()
          close_notification(notification_id)
          wait_layers(lambda found: found == [], timeout=BASE // 1000 + 60)
          machine.succeed("pkill -f '^[^ ]*dbus-monitor .*ActionInvoked'")

      check("A resident notification replaced while its bubble is leaving after an action keeps the new bubble; the old exit removes only the old one", resident_replaced_while_leaving)

      def unread():
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
          unread_before = int(prop("unreadCount"))
          machine.succeed(user_shell(f"for i in $(seq 101); do busctl --user call -- {BUS} {PATH} {BUS} Notify susssasa{{sv}}i 'Ely Test' 0 \"\" \"批量 $i\" \"\" 0 0 -1 > /dev/null; done"))
          wait_prop("100", "historyCount")
          assert prop("unreadCount") == str(unread_before + 101), prop("unreadCount")

      check("unreadCount counts every notification since the control center last opened, past the history's capacity", unread)

      def keyboard():
          unread_before = prop("unreadCount")
          count = int(prop("historyCount"))
          machine.send_key("tab")
          wait_ipc(lambda name: name == "clearAll", "test-history", "focused")
          machine.send_key("tab")
          wait_ipc(lambda name: name == "close", "test-history", "focused")
          machine.send_key("spc")
          wait_prop(str(count - 1), "historyCount")
          assert prop("unreadCount") == unread_before, prop("unreadCount")
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          notify("--app-name", "Ely Test", "键盘清除", "")
          wait_prop("1", "historyCount")
          ipc_void("test-history", "focus", "clearAll")
          machine.send_key("ret")
          wait_prop("0", "historyCount")

      check("Tab reaches clear-all and the entries' close buttons; Space on a close button removes the entry without changing unreadCount; Enter on clear-all clears", keyboard)

      def clear_race():
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          notify("--app-name", "Ely Test", "清除前一", "")
          notify("--app-name", "Ely Test", "清除前二", "")
          wait_prop("2", "historyCount")
          found = layer("ely-test-history")
          button = json.loads(ipc("test-history", "geometry", "clearAll", "0"))
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          click()
          park_pointer()
          wait_history_prop("true", "clearing")
          assert prop("unreadCount") == "0", prop("unreadCount")
          notify("--app-name", "Ely Test", "清除时到达", "")
          wait_prop("3", "historyCount")
          # The second entry fades out one motion.duration.stagger after the first, so the clearing is still on.
          assert history_prop("clearing") == "true"
          wait_history_prop("false", "clearing", timeout=STAGGER // 1000 + 60)
          assert prop("historyCount") == "1", prop("historyCount")
          assert latest()["summary"] == "清除时到达", latest()
          assert prop("unreadCount") == "1", prop("unreadCount")
          ipc_void("notifications", "toggleDnd")
          wait_prop("false", "dnd")

      check("Clicking clear-all clears the entries shown at that moment; one arriving during the fade-out stays", clear_race)

      def clear_unmounted():
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
          ipc_void("notifications", "clearAll")
          wait_prop("0", "historyCount")
          notify("--app-name", "Ely Test", "卸载前一", "")
          notify("--app-name", "Ely Test", "卸载前二", "")
          wait_prop("2", "historyCount")
          ipc_void("test-history", "focus", "clearAll")
          machine.send_key("ret")
          wait_history_prop("true", "clearing")
          ipc_void("test-history", "unmount")
          wait_history_prop("false", "mounted")
          assert history_prop("clearing") == "true"
          wait_prop("0", "historyCount", timeout=(STAGGER + BASE) // 1000 + 60)
          assert prop("unreadCount") == "0", prop("unreadCount")
          assert history_prop("clearing") == "false"
          ipc_void("test-history", "mount")
          wait_history_prop("true", "mounted")
          ipc_void("notifications", "toggleDnd")
          wait_prop("false", "dnd")

      check("A clear-all finishes when the history is unloaded during its fade-out", clear_unmounted)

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
          # SIGKILL while another daemon holds the name: the shell cannot stop its children, and no owner change wakes an orphaned monitor into its closed pipe.
          machine.succeed(user_shell("pkill -KILL -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          wait_for_output(machine, "true", lambda _: monitors_of_shell() == [])
          start_shell()
          wait_prop("true", "serviceTaken")
          shell = int(machine.succeed(QUICKSHELL).strip())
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
    '';
  }
else
  null
