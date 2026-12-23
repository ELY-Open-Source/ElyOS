# Boots ely.desktop with long motion.duration.base and stagger, so the test can act while a bubble leaves, a clear-all fades or history entries wait for removal: replacing a notification whose bubble is leaving, clicking such a bubble, a notification arriving or the history unloading during a clear-all, and one arriving while its group slides out or a row of it collapses.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # Clear-all fades entries one stagger apart; a long stagger keeps the clearing open while the test acts in it.
  stagger = 20000;
  # A card fades over motion.duration.drawerOut before the spring closes its height; a history fade, a group's slide-out and an entry's removal take motion.duration.base. Long ones keep a card leaving and entries queued while the test acts.
  base = 20000;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "notifications-race";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.etc."ely/shell".source = lib.mkForce notifications.testShell;
      ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate tokens {
          motion.duration = {
            inherit stagger base;
            drawerOut = base;
          };
        }
      );
    };
    testScript = ''

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}

      ${notifications.pythonHelpers}

      STAGGER = ${toString stagger}
      BASE = ${toString base}

      start_all()
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-test-history'", timeout=120)
      park_pointer()

      watch_actions()

      def resident_replaced_while_leaving():
          notification_id = click_resident_action("常驻离开中")
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("常驻离开中", True)])
          wait_for_output(machine, "cat /tmp/actions", lambda output: output.count(f"uint32 {notification_id}") == 1, whole=True)
          assert bus_notify("离开时已更新", replaces=notification_id, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0) == notification_id
          # The bubble that was leaving finishes its exit; the replacement stays in a bubble of its own.
          wait_notif("1", "popupCount", timeout=BASE // 1000 + 60)
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("离开时已更新", False)] and found[0]["settled"])
          assert prop("popupCount") == "1"
          assert latest()["summary"] == "离开时已更新", latest()
          close_notification(notification_id)
          wait_layers(lambda found: found == [], timeout=BASE // 1000 + 60)

      check("A resident notification replaced while its bubble is leaving after an action keeps the new bubble; the old exit removes only the old one", resident_replaced_while_leaving)
      def clear_race():
          ipc_void("notifications", "toggleDnd")
          wait_notif("true", "dnd")
          ipc_void("notifications", "clearAll")
          wait_notif("0", "historyCount")
          notify("--app-name", "Ely Test", "清除前一", "")
          notify("--app-name", "Ely Test", "清除前二", "")
          wait_notif("2", "historyCount")
          found = layer("ely-test-history")
          button = json.loads(ipc("test-history", "geometry", "clearAll", "0"))
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          click()
          park_pointer()
          wait_history_prop("true", "clearing")
          assert prop("unreadCount") == "0", prop("unreadCount")
          notify("--app-name", "Ely Test", "清除时到达", "")
          wait_notif("3", "historyCount")
          # Both entries are one group, which fades out over motion.duration.base, so the clearing is still on.
          assert history_prop("clearing") == "true"
          wait_history_prop("false", "clearing", timeout=STAGGER // 1000 + 60)
          assert prop("historyCount") == "1", prop("historyCount")
          assert latest()["summary"] == "清除时到达", latest()
          assert prop("unreadCount") == "1", prop("unreadCount")
          ipc_void("notifications", "toggleDnd")
          wait_notif("false", "dnd")

      check("Clicking clear-all clears the entries shown at that moment; one arriving during the fade-out stays", clear_race)
      def clear_unmounted():
          ipc_void("notifications", "toggleDnd")
          wait_notif("true", "dnd")
          ipc_void("notifications", "clearAll")
          wait_notif("0", "historyCount")
          notify("--app-name", "Ely Test", "卸载前一", "")
          notify("--app-name", "Ely Test", "卸载前二", "")
          wait_notif("2", "historyCount")
          ipc_void("test-history", "focus", "clearAll")
          machine.send_key("ret")
          wait_history_prop("true", "clearing")
          ipc_void("test-history", "unmount")
          wait_history_prop("false", "mounted")
          assert history_prop("clearing") == "true"
          wait_notif("0", "historyCount", timeout=(STAGGER + BASE) // 1000 + 60)
          assert prop("unreadCount") == "0", prop("unreadCount")
          assert history_prop("clearing") == "false"
          ipc_void("test-history", "mount")
          wait_history_prop("true", "mounted")
          ipc_void("notifications", "toggleDnd")
          wait_notif("false", "dnd")

      check("A clear-all finishes when the history is unloaded during its fade-out", clear_unmounted)

      def history_of(app, *summaries):
          for summary in summaries:
              notify("--app-name", app, summary, "")
          wait_ipc(lambda output: [group["summaries"] for group in json.loads(output)] == [list(reversed(summaries))], "test-history", "groups")

      # The only group is in place and opaque, with these entries, newest first, and a badge counting them.
      def in_place(app, summaries):
          return lambda output: [(group["app"], group["badge"], group["offset"], group["opacity"], group["summaries"]) for group in json.loads(output)] == [(app, str(len(summaries)), 0, 1, summaries)]

      def back_in_place_logged(app):
          lines = [line for line in qs_log().splitlines() if f"notifications: group {json.dumps(app, ensure_ascii=False)} back in place" in line]
          machine.log(f"windows hit: {lines}")
          assert len(lines) == 1 and "1 staying, 2 queued for removal" in lines[0], lines

      def group_dragged_away_then_arrival():
          ipc_void("notifications", "toggleDnd")
          wait_notif("true", "dnd")
          ipc_void("notifications", "clearAll")
          wait_notif("0", "historyCount")
          history_of("Ely 拖走", "拖走前一", "拖走前二")
          found = layer("ely-test-history")
          box = json.loads(ipc("test-history", "geometry", "group", "0"))
          y = found["y"] + box["y"] + SPACE["md"] + SPACE["sm"]
          x = found["x"] + box["x"] + box["w"] * 0.2
          pointer_to(x, y)
          press(True)
          for step in range(1, 9):
              pointer_to(x + box["w"] * 0.05 * step, y)
          press(False)
          park_pointer()
          # Released past the threshold: both entries are queued and the card slides out over motion.duration.base.
          wait_ipc(lambda output: json.loads(output)[0]["offset"] > box["w"] * 0.4 and json.loads(output)[0]["rows"] == 2, "test-history", "groups")
          notify("--app-name", "Ely 拖走", "拖走后到达", "")
          wait_notif("3", "historyCount")
          # The card slides back over motion.duration.base while the dragged entries wait out theirs.
          wait_notif("1", "historyCount", timeout=BASE // 1000 + 60)
          wait_for_output(machine, ipc_command("test-history", "groups"), lambda output: in_place("Ely 拖走", ["拖走后到达"])(one_line(output)), BASE // 1000 + 60)
          back_in_place_logged("Ely 拖走")
          ipc_void("notifications", "toggleDnd")
          wait_notif("false", "dnd")

      check("A notification arriving while its app's group slides out after a drag stays, and the card comes back in place and opaque; the dragged entries are removed", group_dragged_away_then_arrival)

      def row_removed_then_arrival():
          ipc_void("notifications", "toggleDnd")
          wait_notif("true", "dnd")
          ipc_void("notifications", "clearAll")
          wait_notif("0", "historyCount")
          history_of("Ely 逐条", "逐条一", "逐条二")
          ipc_void("test-history", "focus", "close")
          machine.send_key("spc")
          # The row of 逐条二 collapses over motion.duration.base; the entry stays in the store until then.
          wait_ipc(lambda output: json.loads(output)[0]["badge"] == "1", "test-history", "groups")
          assert prop("historyCount") == "2", prop("historyCount")
          notify("--app-name", "Ely 逐条", "逐条后到达", "")
          wait_notif("3", "historyCount")
          wait_notif("2", "historyCount", timeout=BASE // 1000 + 60)
          wait_for_output(machine, ipc_command("test-history", "groups"), lambda output: in_place("Ely 逐条", ["逐条后到达", "逐条一"])(one_line(output)), BASE // 1000 + 60)
          ipc_void("notifications", "toggleDnd")
          wait_notif("false", "dnd")

      check("A notification arriving while a removed row of its app collapses does not cancel the removal; the group stays in place with the new and the remaining entry", row_removed_then_arrival)

      def stale_action():
          errors = [line for line in qs_log().splitlines() if "ERROR" in line or "Error" in line]
          notification_id = click_resident_action("旧动作", actions=[("default", "打开"), ("act", "执行")])
          found = layer("ely-notifications")
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("旧动作", True)])
          wait_for_output(machine, "cat /tmp/actions", lambda output: [action for key, action in invoked(output) if key == notification_id] == ["act"], whole=True)
          # Under DND the replacement gets no bubble, so nothing slides in under the old one while it is clicked.
          ipc_void("notifications", "toggleDnd")
          wait_notif("true", "dnd")
          new_actions = [("default", "打开新的"), ("act", "新执行"), ("more", "更多")]
          assert bus_notify("新动作", replaces=notification_id, actions=new_actions, hints=[("resident", "b", "true")], timeout=0) == notification_id
          wait_ipc(lambda output: json.loads(output)["summary"] == "新动作", "notifications", "latest")
          # The old bubble still shows its button "act" and has a default action, both of which the new action set also has.
          [old] = wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("旧动作", True)])
          button = old["actions"][0]
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          click()
          before_body = json.loads(ipc("notifications", "bubbles"))
          assert [(bubble["summary"], bubble["leaving"]) for bubble in before_body] == [("旧动作", True)], before_body
          pointer_to(found["x"] + old["card"]["x"] + SPACE["xl"], found["y"] + old["card"]["y"] + old["card"]["h"] - SPACE["md"] / 2)
          click()
          after_body = json.loads(ipc("notifications", "bubbles"))
          assert [(bubble["summary"], bubble["leaving"]) for bubble in after_body] == [("旧动作", True)], after_body
          park_pointer()
          wait_notif("0", "popupCount", timeout=BASE // 1000 + 60)
          ipc_void("notifications", "toggleDnd")
          wait_notif("false", "dnd")
          # Quickshell signals only changed fields, so this replacement changes the summary to show the bubble again.
          assert bus_notify("新动作再显示", replaces=notification_id, actions=new_actions, hints=[("resident", "b", "true")], timeout=0) == notification_id
          [new] = wait_bubbles(lambda found: len(found) == 1 and found[0]["summary"] == "新动作再显示" and found[0]["settled"])
          assert [action["text"] for action in new["actions"]] == ["新执行", "更多"], new
          found = layer("ely-notifications")
          button = new["actions"][1]
          pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
          wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"])
          click()
          park_pointer()
          # Signals arrive in order, so once "more" is recorded any action sent by the old bubble would be too.
          actions = wait_for_output(machine, "cat /tmp/actions", lambda output: 'string "more"' in output, whole=True)
          assert [action for key, action in invoked(actions) if key == notification_id] == ["act", "more"], actions
          assert [line for line in qs_log().splitlines() if "ERROR" in line or "Error" in line] == errors
          close_notification(notification_id)
          wait_layers(lambda found: found == [], timeout=BASE // 1000 + 60)

      check("A bubble that is leaving takes no input: clicking the action and the body of the old bubble after a replacement sends nothing, the new bubble's action works", stale_action)
      assert_shell_kept(machine)
    '';
  }
else
  null
