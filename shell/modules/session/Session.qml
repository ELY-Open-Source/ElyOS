pragma ComponentBehavior: Bound

// The session menu (docs/design.md section 13): lock (confirmed by Hyprland within lockConfirmSeconds), log out, power off and reboot, a view the bar's popout shows under the session button, and the session IPC target.
import QtQuick
import Quickshell
import Quickshell.Io
import Ely.Generated
import qs
import qs.state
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
            name: "poweroff",
            glyph: "power_settings_new",
            key: "session.poweroff",
            shortcut: Qt.Key_P,
            command: ["systemctl", "poweroff"]
        },
        {
            name: "reboot",
            glyph: "restart_alt",
            key: "session.reboot",
            shortcut: Qt.Key_R,
            command: ["systemctl", "reboot"]
        }
    ]
    // Open or not, the action in flight and the last failure (menu.mjs).
    property var menu: Menu.initial()
    readonly property bool shown: menu.open
    // The button with keyboard focus.
    property int current: 0
    onCurrentChanged: view.reveal()
    // The action in flight, -1 for none: every button waits for it.
    readonly property int busy: menu.busy
    // session.error.action_failed as filled for the last failure, "" for none.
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
            up: Qt.Key_Up,
            down: Qt.Key_Down,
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

    function open(): void {
        if (shown)
            return;
        console.info("session: opening");
        menu = Menu.open(menu);
        current = 0;
        view.reveal();
        PanelState.sessionOpen = true;
        Qt.callLater(view.forceActiveFocus);
    }

    function close(): void {
        if (!shown)
            return;
        console.info("session: closing");
        menu = Menu.close(menu);
        PanelState.sessionOpen = false;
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

    Connections {
        target: PanelState

        function onSessionToggleRequested(): void {
            ipc.toggle();
        }

        function onSessionCloseRequested(): void {
            ipc.close();
        }
    }

    IpcHandler {
        id: ipc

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

        // Test reader: what the menu shows, with rectangles in the popout surface's logical pixels.
        function state(): string {
            const rect = item => {
                const at = item.mapToItem(null, 0, 0);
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
                    hovered: button.hovered,
                    rect: rect(button)
                });
            }
            return JSON.stringify({
                shown: root.shown,
                visible: view.visible && view.Window.window !== null && view.Window.window.visible,
                settled: root.shown && view.settled,
                windowActive: view.activeFocus && view.Window.active,
                // Enabled with its parents: the popout's slot disables it while another face shows.
                takesKeys: view.enabled,
                focused: root.actions[root.current].name,
                busy: root.busy === -1 ? "" : root.actions[root.busy].name,
                error: root.error,
                errorText: errorCard.visible ? errorLabel.text : "",
                errorRect: errorCard.visible ? rect(errorCard) : null,
                buttons: buttons,
                focus: rect(focusBack)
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
        onTriggered: {
            console.info("session: error hold over");
            root.menu = Menu.expire(root.menu, error);
        }
    }

    FocusScope {
        id: view

        // The most the popout gives it, the pointer in the popout's coordinates (its one HoverHandler, as hover handlers inside the popout see no pointer) and whether the popout rests at its size; the popout sets them.
        property real maxWidth: 0
        property real maxHeight: 0
        property point pointer: Qt.point(-1, -1)
        property bool settled: false
        // The error card moves the buttons under a still pointer; each change counts in shifts, which reruns the hit tests (Pointer.under).
        readonly property list<real> layout: [settled ? 1 : 0, errorCard.visible ? errorCard.width : 0, flick.contentY]
        property int shifts: 0

        implicitWidth: row.width
        implicitHeight: Math.min(maxHeight, Math.max(errorCard.visible ? errorCard.height : 0, buttons.height))
        width: implicitWidth
        height: implicitHeight
        focus: true
        // A closed menu takes no keys while the popout shows another face.
        enabled: root.shown
        Component.onCompleted: PanelState.sessionView = view
        onLayoutChanged: shifts += 1
        onHeightChanged: reveal()
        onEnabledChanged: console.info(`session: view ${enabled ? "takes" : "stops taking"} keys`)

        // Scrolls the focused button into view on a screen too short for the column; the error card stays put.
        function reveal(): void {
            const top = root.current * (Theme.size.session.button + buttonColumn.spacing);
            flick.contentY = Math.max(Math.min(flick.contentY, top), top + Theme.size.session.button - flick.height);
        }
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

        Row {
            id: row

            spacing: Theme.space.lg

            // A failed action, beside the buttons at the view's top until motion.duration.errorHold has passed: as wide as a preview and no wider than the room, its lines stop at the view's height.
            Rectangle {
                id: errorCard

                visible: root.error !== ""
                width: Math.min(Theme.size.bar.popoutPreview, view.maxWidth - row.spacing - Theme.size.session.button)
                height: errorLabel.implicitHeight + 2 * Theme.space.md
                radius: Theme.radius.xxl
                color: Theme.color.dangerSubtle

                Text {
                    id: errorLabel

                    x: Theme.space.md
                    y: Theme.space.md
                    width: parent.width - 2 * Theme.space.md
                    // Carries the command's error output.
                    text: root.error
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    maximumLineCount: Math.max(1, Math.floor((view.maxHeight - 2 * Theme.space.md) / Math.ceil(errorMetrics.height * lineHeight)))
                    elide: Text.ElideRight
                    color: Theme.color.danger
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                    lineHeight: Theme.font.lineHeight.normal

                    FontMetrics {
                        id: errorMetrics

                        font: errorLabel.font
                    }
                }
            }

            Flickable {
                id: flick

                width: buttons.width
                height: view.height
                contentWidth: buttons.width
                contentHeight: buttons.height
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                Item {
                    id: buttons

                    width: Theme.size.session.button
                    height: buttonColumn.height

                    // The focused button's background, sliding from button to button.
                    Rectangle {
                        id: focusBack

                        y: root.current * (Theme.size.session.button + buttonColumn.spacing)
                        width: Theme.size.session.button
                        height: Theme.size.session.button
                        radius: Theme.radius.frame
                        color: Theme.color.focusSubtle

                        Behavior on y {
                            NumberAnimation {
                                duration: Theme.motion.duration.fast
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }
                        }
                    }

                    Column {
                        id: buttonColumn

                        spacing: Theme.space.lg

                        Repeater {
                            id: buttonRepeater

                            model: root.actions

                            SessionButton {
                                required property var modelData
                                required property int index

                                glyph: modelData.glyph
                                label: Strings.text(modelData.key)
                                focused: root.current === index
                                waiting: root.busy === index
                                pointer: view.pointer
                                shifts: view.shifts
                                onClicked: root.run(index)
                            }
                        }
                    }
                }
            }
        }
    }
}
