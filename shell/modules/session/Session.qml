pragma ComponentBehavior: Bound

// The session menu on the focused screen (docs/design.md section 13): lock, log out, reboot and power off, by click, arrows and Enter, or L/O/R/P.
// Lock goes through the shell's own lock lock and succeeds once Hyprland reports the session locked within lockConfirmSeconds; logging out ends this logind session, reboot and power off ask systemd, which asks logind.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import "../bar/format.mjs" as Format
import "menu.mjs" as Menu

Scope {
    id: root

    readonly property var actions: [
        {
            name: "lock",
            glyph: "lock",
            key: "session.lock",
            shortcut: Qt.Key_L,
            command: ["/proc/self/exe", "ipc", "call", "lock", "lock"],
            confirm: true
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
    // Open or not, the action in flight and the last failure (menu.mjs).
    property var menu: Menu.initial()
    readonly property bool shown: menu.open
    // The button with keyboard focus.
    property int current: 0
    // The action in flight, -1 for none: every button waits for it.
    readonly property int busy: menu.busy
    // session.error.action_failed as filled for the last failure, "" while the hint shows.
    readonly property string error: menu.error === null ? "" : Format.fill(Strings.text("session.error.action_failed"), {
        action: Strings.text(actions[menu.error.action].key),
        detail: menu.error.detail
    })
    // The wait for Hyprland to report the session locked after lock lock: its deadline, the time one query gets, and the pause between checks.
    readonly property int lockConfirmSeconds: 15
    readonly property int lockQuerySeconds: 2
    // QProcess::CrashExit, the status Process.exited gives a process a signal ended.
    readonly property int crashExit: 1
    readonly property real lockConfirmIntervalSeconds: 0.2
    readonly property var keyCodes: ({
            escape: Qt.Key_Escape,
            left: Qt.Key_Left,
            right: Qt.Key_Right,
            tab: Qt.Key_Tab,
            backtab: Qt.Key_Backtab,
            enter: Qt.Key_Enter,
            returnKey: Qt.Key_Return,
            space: Qt.Key_Space
        })
    readonly property var modifierFlags: ({
            shift: Qt.ShiftModifier,
            control: Qt.ControlModifier,
            alt: Qt.AltModifier,
            meta: Qt.MetaModifier,
            keypad: Qt.KeypadModifier
        })

    signal opened

    function open(): void {
        if (shown)
            return;
        menu = Menu.open(menu);
        current = 0;
        leave.stop();
        stage.opacity = 1;
        opened();
        keys.forceActiveFocus();
    }

    function close(): void {
        if (!shown)
            return;
        menu = Menu.close(menu);
        leave.start();
    }

    function run(index: int): void {
        const result = Menu.run(menu, index);
        if (!result.start)
            return;
        menu = result.state;
        console.info(`session: ${actions[index].name}`);
        current = index;
        errorHold.stop();
        runner.action = index;
        runner.began = false;
        runner.command = actions[index].command;
        runner.running = true;
    }

    // Takes a step of action's state (menu.mjs) and does what it asks for; why says what happened, for the log.
    function apply(action: int, result: var, why: string): void {
        menu = result.state;
        const name = actions[action].name;
        if (result.effect === "fail") {
            console.error(`session: ${name} failed: ${why}`);
            errorHold.error = menu.error;
            errorHold.restart();
        } else if (result.effect === "confirm") {
            lockCheck.confirm(action);
        } else if (result.effect === "close") {
            console.info(`session: ${name} done: ${why}`);
            close();
        } else {
            console.info(`session: ${why}, waiting for the session to end`);
        }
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
                // Whether the layer takes pointer input: only while open, not while it fades out.
                pointerInput: window.mask === null,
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

        // The action whose command this is.
        property int action: -1
        // Quickshell reports a process that cannot be started only by running turning false without started.
        property bool began: false

        stderr: StdioCollector {
            id: runnerErrors
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                root.apply(action, Menu.exited(root.menu, action, {
                    began: false,
                    code: 0,
                    errors: ""
                }, root.actions[action].confirm === true), `cannot start ${command[0]}`);
        }
        // qs ipc exits 0 also when the call failed, and says so on stderr.
        onExited: (code, status) => {
            const errors = runnerErrors.text.trim();
            root.apply(action, Menu.exited(root.menu, action, {
                began: true,
                code: code,
                errors: errors
            }, root.actions[action].confirm === true), `${command.join(" ")} exited with ${code} (${status})${errors !== "" ? `: ${errors}` : ""}`);
        }
    }

    // Confirms lock lock once: confirm-lock.sh checks every lockConfirmIntervalSeconds with each query under SIGKILL after lockQuerySeconds, and SIGKILL ends it at the deadline.
    Process {
        id: lockCheck

        property int action: -1
        // Quickshell reports a process that cannot be started only by running turning false without started.
        property bool began: false

        function confirm(of: int): void {
            action = of;
            began = false;
            running = true;
        }

        command: ["timeout", "--signal=KILL", String(root.lockConfirmSeconds), Quickshell.shellPath("modules/session/confirm-lock.sh"), `/proc/${Quickshell.processId}/exe`, String(root.lockConfirmIntervalSeconds), String(root.lockQuerySeconds)]
        stderr: StdioCollector {
            id: lockCheckErrors
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                root.apply(action, Menu.confirmed(root.menu, action, {
                    began: false,
                    code: 0,
                    crashed: false,
                    errors: ""
                }), `cannot start ${command[0]} to confirm the lock`);
        }
        onExited: (code, status) => {
            const outcome = {
                began: true,
                code: code,
                crashed: status === root.crashExit,
                errors: lockCheckErrors.text.trim()
            };
            const why = Menu.atDeadline(outcome) ? `${command.join(" ")} reached its deadline of ${root.lockConfirmSeconds} s` : `${command.join(" ")} exited with ${code} (${status})${outcome.errors !== "" ? `: ${outcome.errors}` : ""}`;
            root.apply(action, Menu.confirmed(root.menu, action, outcome), code === 0 && !outcome.crashed ? "Hyprland reports the session locked" : why);
        }
    }

    Timer {
        id: errorHold

        // The failure shown, which only its own timeout clears.
        property var error: null

        interval: Theme.motion.duration.errorHold
        onTriggered: root.menu = Menu.expire(root.menu, error)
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
        // Clicks reach what is below from the moment it closes.
        mask: root.shown ? null : noInput
        color: "transparent"

        Region {
            id: noInput
        }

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
                    const command = Menu.keyCommand(event.key, event.modifiers, root.keyCodes, root.modifierFlags, root.actions.map(action => action.shortcut));
                    event.accepted = command !== null;
                    if (command === null)
                        return;
                    if (command.type === "close")
                        root.close();
                    else if (root.busy !== -1)
                        return;
                    else if (command.type === "move")
                        root.current = (root.current + command.by + root.actions.length) % root.actions.length;
                    else if (command.type === "activate")
                        root.run(root.current);
                    else
                        root.run(command.action);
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
