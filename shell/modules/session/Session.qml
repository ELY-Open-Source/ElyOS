pragma ComponentBehavior: Bound

// The session menu on the focused screen (docs/design.md section 13): lock, log out, reboot and power off, by click, arrows and Enter, or L/O/R/P.
// Lock goes through the shell's own lock lock; logging out ends this logind session, reboot and power off ask systemd, which asks logind.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import "../bar/format.mjs" as Format

Scope {
    id: root

    readonly property var actions: [
        {
            name: "lock",
            glyph: "lock",
            key: "session.lock",
            shortcut: Qt.Key_L,
            command: ["/proc/self/exe", "ipc", "call", "lock", "lock"]
        },
        {
            name: "logout",
            glyph: "logout",
            key: "session.logout",
            shortcut: Qt.Key_O,
            command: ["loginctl", "terminate-session", "--", Quickshell.env("XDG_SESSION_ID") ?? ""]
        },
        {
            name: "reboot",
            glyph: "restart_alt",
            key: "session.reboot",
            shortcut: Qt.Key_R,
            command: ["systemctl", "reboot"]
        },
        {
            name: "poweroff",
            glyph: "power_settings_new",
            key: "session.poweroff",
            shortcut: Qt.Key_P,
            command: ["systemctl", "poweroff"]
        }
    ]
    property bool shown: false
    // The button with keyboard focus.
    property int current: 0
    // The action running, -1 for none: every button waits for it.
    property int busy: -1
    // session.error.action_failed as filled for the last failure, "" while the hint shows.
    property string error: ""

    signal opened

    function open(): void {
        if (shown)
            return;
        shown = true;
        current = 0;
        busy = -1;
        error = "";
        errorHold.stop();
        leave.stop();
        stage.opacity = 1;
        opened();
        keys.forceActiveFocus();
    }

    function close(): void {
        if (!shown)
            return;
        shown = false;
        leave.start();
    }

    function run(index: int): void {
        if (!shown || busy !== -1)
            return;
        const action = actions[index];
        console.info(`session: ${action.name}`);
        current = index;
        busy = index;
        error = "";
        errorHold.stop();
        runner.began = false;
        runner.command = action.command;
        runner.running = true;
    }

    function failed(why: string, detail: string): void {
        const action = actions[busy];
        console.error(`session: ${action.name} failed: ${why}`);
        error = Format.fill(Strings.text("session.error.action_failed"), {
            action: Strings.text(action.key),
            detail: detail
        });
        busy = -1;
        errorHold.restart();
    }

    function focusedScreen(): ShellScreen {
        const name = Hyprland.focusedMonitor?.name;
        for (const screen of Quickshell.screens) {
            if (screen.name === name)
                return screen;
        }
        return null;
    }

    IpcHandler {
        target: "session"

        function toggle(): void {
            if (root.shown)
                root.close();
            else
                root.open();
        }

        function open(): void {
            root.open();
        }

        function close(): void {
            root.close();
        }

        // Test reader: what the menu shows, with rectangles in screen-local logical pixels.
        function state(): string {
            const rect = item => {
                const at = item.mapToItem(window.contentItem, 0, 0);
                return {
                    x: at.x,
                    y: at.y,
                    width: item.width,
                    height: item.height
                };
            };
            const buttons = [];
            for (let i = 0; i < buttonRepeater.count; i++) {
                const button = buttonRepeater.itemAt(i) as SessionButton;
                buttons.push({
                    name: root.actions[i].name,
                    label: button.label,
                    glyph: button.waiting ? "" : button.glyph,
                    waiting: button.waiting,
                    iconColor: String(button.iconColor),
                    hovered: button.hovered,
                    rect: rect(button)
                });
            }
            return JSON.stringify({
                shown: root.shown,
                visible: window.visible,
                settled: root.shown && stage.opacity === 1 && scrim.opacity === Theme.opacity.layer.scrim && buttons.length === 4 && [0, 1, 2, 3].every(i => (buttonRepeater.itemAt(i) as SessionButton).entered),
                windowActive: keys.activeFocus && keys.Window.active,
                focused: root.actions[root.current].name,
                busy: root.busy === -1 ? "" : root.actions[root.busy].name,
                greeting: greeting.text,
                hint: hint.text,
                error: root.error !== "",
                buttons: buttons,
                ring: rect(ring),
                exclusiveZone: window.exclusiveZone
            });
        }
    }

    Process {
        id: runner

        // Quickshell reports a process that cannot be started only by running turning false without started.
        property bool began: false

        stderr: StdioCollector {
            id: runnerErrors
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                root.failed(`cannot start ${command[0]}`, "");
        }
        onExited: (code, status) => {
            const errors = runnerErrors.text.trim();
            // qs ipc exits 0 also when the call failed, and says so on stderr.
            if (code !== 0 || errors !== "") {
                root.failed(`${command.join(" ")} exited with ${code} (${status})${errors !== "" ? `: ${errors}` : ""}`, errors);
                return;
            }
            if (root.actions[root.busy].name === "lock") {
                root.busy = -1;
                root.close();
                return;
            }
            console.info(`session: ${command.join(" ")} done, waiting for the session to end`);
        }
    }

    Timer {
        id: errorHold

        interval: Theme.motion.duration.errorHold
        onTriggered: root.error = ""
    }

    PanelWindow {
        id: window

        screen: root.focusedScreen()
        visible: root.shown || leave.running
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-session"
        WlrLayershell.keyboardFocus: root.shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        // Over the whole screen, the bar included; reserves nothing.
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        Item {
            id: stage

            anchors.fill: parent

            Rectangle {
                id: scrim

                anchors.fill: parent
                color: Theme.color.scrim
                opacity: 0

                Connections {
                    target: root

                    function onOpened(): void {
                        scrimIn.restart();
                    }
                }

                NumberAnimation {
                    id: scrimIn

                    target: scrim
                    property: "opacity"
                    from: 0
                    to: Theme.opacity.layer.scrim
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
            }

            // A click outside the buttons closes the menu.
            MouseArea {
                anchors.fill: parent
                onClicked: root.close()
            }

            Item {
                id: keys

                anchors.fill: parent
                focus: true
                Keys.onPressed: event => {
                    event.accepted = true;
                    if (event.key === Qt.Key_Escape) {
                        root.close();
                    } else if (root.busy !== -1) {
                        return;
                    } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) {
                        root.current = (root.current + root.actions.length - 1) % root.actions.length;
                    } else if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) {
                        root.current = (root.current + 1) % root.actions.length;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                        root.run(root.current);
                    } else {
                        const index = root.actions.findIndex(action => action.shortcut === event.key);
                        if (index === -1)
                            event.accepted = false;
                        else
                            root.run(index);
                    }
                }
            }

            Column {
                anchors.centerIn: parent
                spacing: 0

                Text {
                    id: greeting

                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Format.fill(Strings.text("session.greeting"), {
                        user: Quickshell.env("USER") ?? ""
                    })
                    textFormat: Text.PlainText
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.xl
                    font.weight: Theme.font.weight.medium
                    opacity: 0

                    Connections {
                        target: root

                        function onOpened(): void {
                            greetingIn.restart();
                        }
                    }

                    NumberAnimation {
                        id: greetingIn

                        target: greeting
                        property: "opacity"
                        from: 0
                        to: 1
                        duration: Theme.motion.duration.slow
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                    }
                }

                Item {
                    width: 1
                    height: Theme.space.xxl
                }

                Item {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: buttonRow.width
                    height: buttonRow.height

                    // The keyboard focus ring, sliding from button to button.
                    Rectangle {
                        id: ring

                        x: root.current * (Theme.size.session.button + buttonRow.spacing) - Theme.space.xxs
                        y: -Theme.space.xxs
                        width: Theme.size.session.button + 2 * Theme.space.xxs
                        height: Theme.size.session.button + 2 * Theme.space.xxs
                        radius: Theme.radius.xxl + Theme.space.xxs
                        color: "transparent"
                        border.width: Theme.border.width.focus
                        border.color: Theme.color.focus

                        Behavior on x {
                            NumberAnimation {
                                duration: Theme.motion.duration.fast
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }
                        }
                    }

                    Row {
                        id: buttonRow

                        spacing: Theme.space.lg

                        Repeater {
                            id: buttonRepeater

                            model: root.actions

                            SessionButton {
                                required property var modelData
                                required property int index

                                menu: root
                                glyph: modelData.glyph
                                label: Strings.text(modelData.key)
                                danger: modelData.name === "poweroff"
                                focused: root.current === index
                                waiting: root.busy === index
                                order: index
                                onClicked: root.run(index)
                            }
                        }
                    }
                }

                Item {
                    width: 1
                    height: Theme.space.xl
                }

                Text {
                    id: hint

                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.error !== "" ? root.error : Strings.text("session.hint")
                    textFormat: Text.PlainText
                    color: root.error !== "" ? Theme.color.danger : Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                    opacity: greeting.opacity
                }
            }
        }

        NumberAnimation {
            id: leave

            target: stage
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
        }
    }
}
