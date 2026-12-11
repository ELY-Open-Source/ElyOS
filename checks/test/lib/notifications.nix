# Shared by notifications.nix and notifications-race.nix: the shell root with the history mounted for the test, and the Python helpers that drive the daemon, the bubbles and the history.
{ pkgs, lib }:
let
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
                const names = ["clearAll", "close", "expand"];
                for (const name of names) {
                    if (window.named(window.history, name, []).some(item => item.activeFocus))
                        return name;
                }
                return "";
            }

            // The groups shown, top first, as JSON: app as shown, the badge text, the number of rows, the card's offset and opacity, and the entries' titles.
            function groups(): string {
                const found = window.named(window.history, "group", []);
                found.sort((a, b) => a.mapToItem(window.contentItem, 0, 0).y - b.mapToItem(window.contentItem, 0, 0).y);
                return JSON.stringify(found.map(group => ({
                    app: group.appText,
                    badge: group.badgeText,
                    rows: group.visibleRows,
                    offset: group.offset,
                    opacity: group.cardOpacity,
                    summaries: group.entries.map(entry => entry.summary)
                })));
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
    cp -r ${../../../shell} $out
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
{
  inherit testShell;
  pythonHelpers = ''
    import json
    import re
    from typing import Any, cast

    TOKENS = json.load(open("${../../../design/tokens.json}"))
    STRINGS = json.load(open("${../../../shell/strings/zh_CN.json}"))
    QS = "${lib.getExe' pkgs.quickshell "qs"}"
    NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
    DBUS_TEST_TOOL = "${lib.getExe' pkgs.dbus "dbus-test-tool"}"
    IMAGE = "${pkgs.nixos-icons}/share/icons/hicolor/64x64/apps/nix-snowflake.png"
    BUS = "org.freedesktop.Notifications"
    PATH = "/org/freedesktop/Notifications"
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

    screen: list[float] = []

    # Read once: the test never changes the monitor, and a pointer move then costs no command in the guest.
    def screen_size():
        if not screen:
            monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
            assert len(monitors) == 1 and (monitors[0]["x"], monitors[0]["y"]) == (0, 0), monitors
            screen.extend([monitors[0]["width"] / monitors[0]["scale"], monitors[0]["height"] / monitors[0]["scale"]])
        return screen[0], screen[1]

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
        return {key: bubble[key] for key in ["summary", "body"]}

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

    # The bubble shows one button, "act"; a "default" action is not a button.
    def click_resident_action(summary, actions=(("act", "执行"),)):
        notification_id = bus_notify(summary, actions=actions, hints=[("resident", "b", "true")], timeout=0)
        [bubble] = wait_bubbles(lambda found: len(found) == 1 and found[0]["settled"] and len(found[0]["actions"]) == 1)
        found = layer("ely-notifications")
        button = bubble["actions"][0]
        pointer_to(found["x"] + button["x"] + button["w"] / 2, found["y"] + button["y"] + button["h"] / 2)
        wait_bubbles(lambda found: len(found) == 1 and found[0]["hovered"])
        click()
        park_pointer()
        return notification_id

    # Records every ActionInvoked on the session bus in /tmp/actions.
    def watch_actions():
        machine.succeed(user_shell("setsid -f dbus-monitor --session \"type='signal',interface='org.freedesktop.Notifications',member='ActionInvoked'\" > /tmp/actions 2>&1"))
        machine.wait_until_succeeds("test -s /tmp/actions", timeout=30)

    def stop_watching_actions():
        machine.succeed("pkill -f '^[^ ]*dbus-monitor .*ActionInvoked'")

    # The ActionInvoked signals in /tmp/actions as (notification id, action) pairs, in order.
    def invoked(output):
        lines = output.splitlines()
        return [(lines[i + 1].split()[1], lines[i + 2].split('"')[1]) for i, line in enumerate(lines) if "member=ActionInvoked" in line]

    def qs_log():
        return machine.succeed(user_shell(f"{QS} log --no-color 2>&1"))

    # The bubble height motions that ended, in order, as (title, kind, from, frames); frames are [ms, height] pairs.
    def bubble_motions():
        found = []
        for line in qs_log().splitlines():
            match = re.search(r'notifications: bubble (".*") (open|close|resize) motion from (-?[0-9.]+) ended at -?[0-9]+; frames (\[.*\])$', line)
            if match:
                found.append((json.loads(match.group(1)), match.group(2), float(match.group(3)), json.loads(match.group(4))))
        return found

    # A height motion on the spring from `start` to `end`: it leaves from start, draws at least two heights strictly between them and rests at end.
    def assert_sprung(motion, start, end):
        _, _, origin, frames = motion
        heights = [height for _, height in frames]
        between = [height for height in heights if min(start, end) < height < max(start, end)]
        assert origin == start and heights[-1] == end and len(between) >= 2, (start, end, motion)
  '';
}
