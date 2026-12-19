pragma ComponentBehavior: Bound

// The confirmation popup of docs/design.md section 11 and TASKS.md D63 (4): elyd's requests to confirm a Skill's permissions, one at a time, a view the bar's popout shows under the AI entry.
import QtQuick
import Quickshell
import Ely.Generated
import qs
import qs.components
import qs.state
import "../bar/format.mjs" as Format
import "../bar/pointer.mjs" as Pointer
import "confirm.mjs" as Confirm

Scope {
    id: root

    required property Bridge bridge
    // The requests waiting and the last failed answer (confirm.mjs).
    property var confirm: Confirm.initial()
    readonly property var asked: Confirm.current(confirm)
    // The time, in ms, the countdown last looked at.
    property real now: Date.now()
    readonly property int left: asked === null ? 0 : Math.max(0, Math.ceil((asked.deadline - now) / 1000))
    // Whether the focused button is allow; deny has the focus first.
    property bool allowFocused: false
    // When the request shown appeared, and the request a pointer press began on, "" for one that answers nothing.
    property real shownAt: 0
    property string pressed: ""
    readonly property string error: confirm.error === null ? "" : Format.fill(Strings.text("confirm.error.answer_failed"), {
        detail: confirm.error.error
    })
    readonly property var lines: asked === null ? [] : asked.permissions.map(permission => {
        const entry = Confirm.entry(permission);
        if (entry === null) {
            console.error(`ai-panel: elyd asks for a permission of no known kind: ${permission}`);
            return permission;
        }
        return Format.fill(Strings.text(entry.key), entry.values);
    })

    onConfirmChanged: {
        const shown = Confirm.shown(confirm);
        if (PanelState.confirmOpen !== shown)
            console.info(`ai-panel: confirmation ${shown ? "opening" : "closing"}`);
        PanelState.confirmOpen = shown;
    }
    onAskedChanged: {
        now = Date.now();
        shownAt = now;
        allowFocused = false;
        if (asked === null)
            return;
        console.info(`ai-panel: shows ${asked.request}, the ${asked.kind} of ${asked.skill}`);
        Qt.callLater(view.forceActiveFocus);
    }

    // Answers request, the one shown when the user started to; nothing goes to elyd once another shows or it is past its deadline.
    function answer(request: string, allow: bool): void {
        const result = Confirm.answer(confirm, request, Date.now());
        confirm = result.state;
        if (!result.send) {
            console.info(`ai-panel: ${allow ? "allow" : "deny"} for ${request === "" ? "no request" : request} not sent: it is no longer shown or ran out of time`);
            return;
        }
        console.info(`ai-panel: ${allow ? "allows" : "denies"} ${request}`);
        bridge.answer(request, allow);
    }

    // A press within the double-click interval after a request appeared was aimed at the one before it, so it answers nothing.
    function press(): void {
        const settled = asked !== null && Date.now() - shownAt >= Qt.styleHints.mouseDoubleClickInterval;
        pressed = settled ? asked.request : "";
        if (settled)
            console.info(`ai-panel: a press begins on ${pressed}`);
        else if (asked !== null)
            console.info(`ai-panel: a press right after ${asked.request} appeared answers nothing`);
    }

    // Test reader: what the popup shows, with rectangles in the popout surface's logical pixels.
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
        return JSON.stringify({
            shown: PanelState.confirmOpen,
            visible: view.visible && view.Window.window !== null && view.Window.window.visible,
            settled: PanelState.confirmOpen && view.settled,
            takesKeys: view.enabled,
            request: root.asked === null ? "" : root.asked.request,
            queued: root.confirm.queue.length,
            title: title.visible ? title.text : "",
            body: body.visible ? body.text : "",
            permissions: permissionRepeater.count === 0 ? [] : root.lines,
            none: none.visible ? none.text : "",
            countdown: countdown.visible ? countdown.text : "",
            focused: root.allowFocused ? "allow" : "deny",
            error: errorCard.visible ? errorLabel.text : "",
            deny: denyButton.visible ? rect(denyButton) : null,
            allow: allowButton.visible ? rect(allowButton) : null
        });
    }

    Connections {
        target: root.bridge

        function onConfirmRequested(request: string, skill: string, kind: string, permissions: var, seconds: int): void {
            console.info(`ai-panel: elyd asks to confirm ${request}, the ${kind} of ${skill}, within ${seconds} s`);
            root.confirm = Confirm.ask(root.confirm, {
                request,
                skill,
                kind,
                permissions,
                deadline: Date.now() + seconds * 1000
            });
        }

        function onAnswerRefused(request: string, error: string): void {
            console.error(`ai-panel: elyd took no answer for ${request}: ${error}`);
            root.confirm = Confirm.refused(root.confirm, request, error);
            errorHold.error = root.confirm.error;
            errorHold.restart();
        }

        function onLost(): void {
            if (root.asked !== null)
                console.warn("ai-panel: elyd left, its confirmations end as refused");
            root.confirm = Confirm.lost(root.confirm);
        }
    }

    // Esc, a click outside, another face or the bar hiding: the request shown is denied, a failure shown ends, and the next request opens it again.
    Connections {
        target: PanelState

        function onConfirmCloseRequested(): void {
            console.info("ai-panel: the popout left the confirmation");
            PanelState.confirmOpen = false;
            if (root.asked !== null)
                root.answer(root.asked.request, false);
            root.confirm = Confirm.expire(root.confirm, root.confirm.error);
        }
    }

    // The countdown, and the requests elyd has refused by now leave unanswered: it ends them itself, later than it asked.
    Timer {
        interval: 250
        repeat: true
        running: root.asked !== null
        onTriggered: {
            root.now = Date.now();
            const left = Confirm.due(root.confirm, root.now);
            if (left === root.confirm)
                return;
            console.info(`ai-panel: ${root.confirm.queue.length - left.queue.length} confirmation(s) ran out of time`);
            root.confirm = left;
        }
    }

    Timer {
        id: errorHold

        // The failure shown, which only its own timeout clears.
        property var error: null

        interval: Theme.motion.duration.errorHold
        onTriggered: {
            console.info("ai-panel: confirmation error hold over");
            root.confirm = Confirm.expire(root.confirm, error);
        }
    }

    component Choice: Rectangle {
        id: choice

        required property string label
        required property bool primary
        required property bool focused
        required property point pointer
        required property int shifts
        readonly property bool hovered: Pointer.under(choice, pointer, shifts)

        signal down
        signal clicked

        implicitWidth: choiceLabel.implicitWidth + 2 * Theme.space.lg
        implicitHeight: Theme.size.control.height
        radius: Theme.radius.full
        color: primary ? Theme.color.focus : hovered ? Theme.color.hover : Theme.color.surface

        Text {
            id: choiceLabel

            anchors.centerIn: parent
            text: choice.label
            color: choice.primary ? Theme.color.onAccent : Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
            font.weight: Theme.font.weight.medium
        }

        FocusRing {
            shown: choice.focused
            cornerRadius: choice.radius
        }

        // Clicks never move the keyboard focus.
        MouseArea {
            anchors.fill: parent
            onPressed: choice.down()
            onClicked: choice.clicked()
        }
    }

    FocusScope {
        id: view

        // The most the popout gives it, the pointer in the popout's coordinates and whether the popout rests at its size; the popout sets them.
        property real maxWidth: 0
        property real maxHeight: 0
        property point pointer: Qt.point(-1, -1)
        property bool settled: false
        readonly property real room: Math.min(Theme.size.bar.popoutPreview, maxWidth)
        // A new request or the error card moves the buttons under a still pointer; each change counts in shifts, which reruns the hit tests (Pointer.under).
        readonly property list<real> layout: [settled ? 1 : 0, column.height, permissionFlick.contentY]
        property int shifts: 0

        implicitWidth: room
        implicitHeight: Math.min(maxHeight, column.height)
        width: implicitWidth
        height: implicitHeight
        focus: true
        // A closed popup takes no keys while the popout shows another face.
        enabled: PanelState.confirmOpen
        Component.onCompleted: PanelState.confirmView = view
        onLayoutChanged: shifts += 1
        Keys.onPressed: event => {
            event.accepted = true;
            // A key held down would answer the requests after the one it was pressed on.
            if (event.isAutoRepeat)
                return;
            if (event.key === Qt.Key_Escape)
                PanelState.confirmCloseRequested();
            else if ([Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Left, Qt.Key_Right].includes(event.key))
                root.allowFocused = !root.allowFocused;
            else if ([Qt.Key_Return, Qt.Key_Enter, Qt.Key_Space].includes(event.key) && root.asked !== null)
                root.answer(root.asked.request, root.allowFocused);
            else
                event.accepted = false;
        }

        Column {
            id: column

            width: view.room
            spacing: Theme.space.md

            // A failed answer, above the next request if any, until motion.duration.errorHold has passed.
            Rectangle {
                id: errorCard

                visible: root.error !== ""
                width: view.room
                height: errorLabel.implicitHeight + 2 * Theme.space.md
                radius: Theme.radius.xxl
                color: Theme.color.dangerSubtle

                Text {
                    id: errorLabel

                    x: Theme.space.md
                    y: Theme.space.md
                    width: parent.width - 2 * Theme.space.md
                    // Carries elyd's error name.
                    text: root.error
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.color.danger
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                    lineHeight: Theme.font.lineHeight.normal
                }
            }

            Text {
                id: title

                visible: root.asked !== null
                width: view.room
                text: root.asked === null ? "" : Format.fill(Strings.text(root.asked.kind === "first-run" ? "confirm.first_run.title" : "confirm.beyond.title"), {
                    skill: root.asked.skill
                })
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.lg
                font.weight: Theme.font.weight.semibold
            }

            Text {
                id: body

                visible: root.asked !== null
                width: view.room
                text: Strings.text(root.asked !== null && root.asked.kind === "first-run" ? "confirm.first_run.body" : "confirm.beyond.body")
                wrapMode: Text.Wrap
                color: Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
                lineHeight: Theme.font.lineHeight.normal
            }

            // The permissions scroll when the popout is too short for all of them; the buttons stay.
            Flickable {
                id: permissionFlick

                visible: root.asked !== null && root.lines.length > 0
                width: view.room
                height: Math.min(permissionColumn.height, Math.max(Theme.size.control.height, view.maxHeight - title.height - body.height - Theme.size.control.height - 3 * column.spacing - (errorCard.visible ? errorCard.height + column.spacing : 0)))
                contentWidth: width
                contentHeight: permissionColumn.height
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                Column {
                    id: permissionColumn

                    width: view.room
                    spacing: Theme.space.xs

                    Repeater {
                        id: permissionRepeater

                        model: root.lines

                        Text {
                            required property string modelData

                            width: view.room
                            // Carries the Skill's paths, programs and categories.
                            text: modelData
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAnywhere
                            color: Theme.color.fg
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                            lineHeight: Theme.font.lineHeight.normal
                        }
                    }
                }
            }

            Text {
                id: none

                visible: root.asked !== null && root.asked.kind === "first-run" && root.lines.length === 0
                width: view.room
                text: Strings.text("confirm.first_run.none")
                wrapMode: Text.Wrap
                color: Theme.color.fgSubtle
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
            }

            Item {
                visible: root.asked !== null
                width: view.room
                height: Theme.size.control.height

                Text {
                    id: countdown

                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.asked !== null
                    text: Format.fill(Strings.text("confirm.countdown"), {
                        seconds: root.left
                    })
                    color: Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.xs
                }

                Row {
                    anchors.right: parent.right
                    spacing: Theme.space.sm

                    Choice {
                        id: denyButton

                        label: Strings.text("confirm.deny")
                        primary: false
                        focused: view.activeFocus && !root.allowFocused
                        pointer: view.pointer
                        shifts: view.shifts
                        onDown: root.press()
                        onClicked: root.answer(root.pressed, false)
                    }

                    Choice {
                        id: allowButton

                        label: Strings.text("confirm.allow")
                        primary: true
                        focused: view.activeFocus && root.allowFocused
                        pointer: view.pointer
                        shifts: view.shifts
                        onDown: root.press()
                        onClicked: root.answer(root.pressed, true)
                    }
                }
            }
        }
    }
}
