# Boots ely.desktop with long motion.duration.base and stagger, so the test can act while a bubble leaves or a clear-all fades: replacing a notification whose bubble is leaving, clicking such a bubble, and a notification arriving or the history unloading during a clear-all.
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
  notifications = import ./lib/notifications.nix { inherit pkgs lib; };
  tokens = lib.importJSON ../../design/tokens.json;
  # Clear-all fades entries one stagger apart; a long stagger keeps the clearing open while the test acts in it.
  stagger = 20000;
  # A bubble's exit lasts motion.duration.base; a long one keeps a bubble leaving while the test replaces its notification and clicks it.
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
          motion.duration = { inherit stagger base; };
        }
      );
    };
    testScript = ''

      ${desktop.pythonHelpers}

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
          wait_for_output(machine, "cat /tmp/actions", lambda output: output.count(f"uint32 {notification_id}") == 1)
          assert bus_notify("离开时已更新", replaces=notification_id, actions=[("act", "执行")], hints=[("resident", "b", "true")], timeout=0) == notification_id
          # The bubble that was leaving finishes its exit; the replacement stays in a bubble of its own.
          wait_prop("1", "popupCount", timeout=BASE // 1000 + 60)
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("离开时已更新", False)] and found[0]["settled"])
          assert prop("popupCount") == "1"
          assert latest()["summary"] == "离开时已更新", latest()
          close_notification(notification_id)
          wait_layers(lambda found: found == [], timeout=BASE // 1000 + 60)

      check("A resident notification replaced while its bubble is leaving after an action keeps the new bubble; the old exit removes only the old one", resident_replaced_while_leaving)
      def clear_race():
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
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

      def stale_action():
          errors = [line for line in qs_log().splitlines() if "ERROR" in line or "Error" in line]
          notification_id = click_resident_action("旧动作", actions=[("default", "打开"), ("act", "执行")])
          found = layer("ely-notifications")
          wait_bubbles(lambda found: [(bubble["summary"], bubble["leaving"]) for bubble in found] == [("旧动作", True)])
          wait_for_output(machine, "cat /tmp/actions", lambda output: [action for key, action in invoked(output) if key == notification_id] == ["act"])
          # Under DND the replacement gets no bubble, so nothing slides in under the old one while it is clicked.
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "dnd")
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
          pointer_to(found["x"] + old["card"]["x"] + SPACE["xxl"], found["y"] + old["card"]["y"] + old["card"]["h"] - SPACE["md"] / 2)
          click()
          after_body = json.loads(ipc("notifications", "bubbles"))
          assert [(bubble["summary"], bubble["leaving"]) for bubble in after_body] == [("旧动作", True)], after_body
          park_pointer()
          wait_prop("0", "popupCount", timeout=BASE // 1000 + 60)
          ipc_void("notifications", "toggleDnd")
          wait_prop("false", "dnd")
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
          actions = wait_for_output(machine, "cat /tmp/actions", lambda output: 'string "more"' in output)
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
