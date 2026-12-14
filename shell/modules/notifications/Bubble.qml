pragma ComponentBehavior: Bound

// One card of NotificationStore.popups in the drawer: grows in on the spring when it is among the first size.notification.maxVisible, times out, closes by click, middle click, drag or action, and expands its body (docs/design.md 1.8, section 9).
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs
import "../bar/motion.mjs" as Motion
import qs.components

Item {
    id: root

    required property int index
    required property int popup
    required property int key
    required property string appIcon
    required property string summary
    required property string body
    required property string image
    required property bool critical
    required property real time
    required property real timeout
    required property ListModel actions
    required property bool hasDefault
    required property bool closing
    // Set through NotificationStore.leavePopup as the exit begins.
    required property bool leaving

    readonly property bool shown: index < Theme.size.notification.maxVisible
    readonly property bool hovered: hover.hovered
    // The enter motion has finished and the bubble is not leaving.
    readonly property bool settled: entered && !motion.running && !leaving
    readonly property real offset: content.x
    readonly property alias cardItem: card
    readonly property alias iconItem: iconBase
    readonly property alias expandItem: expandButton
    readonly property alias actionButtons: actionRepeater
    readonly property alias summaryText: summaryLabel.text
    readonly property alias bodyText: bodyLabel.text
    readonly property int bodyLines: bodyLabel.lineCount
    property bool expanded: false
    property bool entered: false
    // The height the drawer gives the card and the space.sm under it: moved only by the spring, toward target.
    property real drawn: 0
    property bool open: false
    readonly property int target: open ? Math.round(layout.implicitHeight + 2 * Theme.space.md + Theme.space.sm) : 0
    // Time left before the bubble expires; hovering pauses the countdown.
    property real remaining: timeout
    property real countdownStart: 0

    // reason: "expire", "dismiss", or "none" when the notification is already closed on the bus.
    function leave(reason: string): void {
        if (leaving)
            return;
        NotificationStore.leavePopup(popup);
        if (!shown) {
            NotificationStore.removePopup(popup, reason);
            return;
        }
        exit.reason = reason;
        exit.start();
    }

    width: Theme.size.notification.width
    height: drawn
    visible: shown || leaving

    onShownChanged: {
        if (shown && !entered) {
            entered = true;
            open = true;
        }
    }
    onTargetChanged: motion.go()
    onClosingChanged: {
        if (closing)
            leave("none");
    }
    Component.onCompleted: {
        if (shown) {
            entered = true;
            open = true;
        }
    }

    Timer {
        interval: root.remaining
        running: root.shown && root.timeout > 0 && !root.leaving && !root.hovered && !gesture.dragging
        onRunningChanged: {
            if (running)
                root.countdownStart = Date.now();
            else if (!root.leaving)
                root.remaining = Math.max(0, root.remaining - (Date.now() - root.countdownStart));
        }
        onTriggered: root.leave("expire")
    }

    FrameAnimation {
        id: motion

        property var path: ({})
        property double startedAt: 0
        property string kind
        // Each drawn frame as [ms since the start, drawn height], logged when the motion ends.
        property var frames: []

        // From the drawn height, at the running motion's velocity in its last drawn frame, to the target (docs/design.md 1.8, retargeting).
        function go(): void {
            const velocity = running && frames.length > 0 ? Motion.springAt(path, frames[frames.length - 1][0]).velocity : 0;
            if (running)
                console.info(`notifications: bubble ${JSON.stringify(root.summary)} ${kind} motion retargeted to ${root.target}; frames ${JSON.stringify(frames)}`);
            kind = root.target === 0 ? "close" : root.drawn === 0 || running && kind === "open" ? "open" : "resize";
            frames = [];
            path = {
                from: root.drawn,
                to: root.target,
                velocity: velocity,
                spring: {
                    stiffness: Theme.motion.spring.stiffness,
                    dampingRatio: Theme.motion.spring.dampingRatio
                },
                closing: !root.open
            };
            startedAt = 0;
            restart();
        }

        // The clock starts at the first drawn frame, so a late first frame skips none of the motion.
        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            const now = Date.now() - startedAt;
            const frame = Motion.springAt(path, now);
            root.drawn = Math.max(0, Math.round(frame.edge));
            frames.push([now, root.drawn]);
            if (!frame.done)
                return;
            stop();
            console.info(`notifications: bubble ${JSON.stringify(root.summary)} ${kind} motion from ${path.from} ended at ${root.drawn}; frames ${JSON.stringify(frames)}`);
            if (!root.open)
                NotificationStore.removePopup(root.popup, exit.reason);
        }
    }

    // A dragged card slides on out first; it fades, then the spring closes its height and the drawer shrinks.
    SequentialAnimation {
        id: exit

        property string reason: "none"

        NumberAnimation {
            target: content
            property: "x"
            to: content.x > 0 ? clipper.width : 0
            duration: content.x > 0 ? Theme.motion.duration.base : 0
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
        }

        NumberAnimation {
            target: content
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.drawerOut
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.drawerOut, 1, 1]
        }

        ScriptAction {
            script: root.open = false
        }
    }

    ParallelAnimation {
        id: snapBack

        NumberAnimation {
            target: content
            property: "x"
            to: 0
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }

        NumberAnimation {
            target: content
            property: "opacity"
            to: 1
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    // Clips the card to the height the drawer gives it, and to the screen edge while it slides out.
    Item {
        id: clipper

        width: root.width + Theme.space.md + Theme.size.frame.thickness
        height: root.height
        clip: true

        Item {
            id: content

            width: root.width
            height: card.height
            clip: true
            // Once the bubble leaves, it takes no input: no hover pause, click, drag, expand or action.
            enabled: !root.leaving && !root.closing

            HoverHandler {
                id: hover
            }

            Rectangle {
                id: card

                width: parent.width
                height: Math.max(0, root.drawn - Theme.space.sm)
                radius: Theme.radius.xxl
                color: Theme.color.surface
            }

            // Click, middle click and drag on the card, in the bubble's own coordinates since the card moves; buttons sit above it.
            MouseArea {
                id: gesture

                property real pressX: 0
                property bool dragging: false
                readonly property real threshold: root.width * Theme.motion.distance.dismissRatio

                anchors.fill: card
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                onPressed: mouse => {
                    pressX = mapToItem(root, mouse.x, mouse.y).x;
                    dragging = false;
                }
                onPositionChanged: mouse => {
                    const distance = Math.max(0, mapToItem(root, mouse.x, mouse.y).x - pressX);
                    if (!dragging && distance < Application.styleHints.startDragDistance)
                        return;
                    dragging = true;
                    content.x = distance;
                    content.opacity = Math.max(0, 1 - distance / root.width);
                }
                onReleased: mouse => {
                    if (mouse.button !== Qt.LeftButton)
                        return;
                    if (!dragging) {
                        if (root.hasDefault)
                            NotificationStore.invoke(root.popup, "default");
                        root.leave(root.hasDefault ? "none" : "dismiss");
                    } else if (content.x > threshold) {
                        root.leave("dismiss");
                    } else {
                        snapBack.start();
                    }
                    dragging = false;
                }
                onClicked: mouse => {
                    if (mouse.button === Qt.MiddleButton)
                        root.leave("dismiss");
                }
            }

            RowLayout {
                id: layout

                x: Theme.space.md
                y: Theme.space.md
                width: card.width - 2 * Theme.space.md
                spacing: Theme.space.md

                IconBase {
                    id: iconBase

                    Layout.alignment: Qt.AlignTop
                    appIcon: root.appIcon
                    image: root.image
                    critical: root.critical
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.space.xxs

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.space.xs

                        Text {
                            id: summaryLabel

                            Layout.maximumWidth: implicitWidth
                            Layout.fillWidth: true
                            visible: text !== ""
                            text: root.summary
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.color.fg
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.md
                            font.weight: Theme.font.weight.medium
                        }

                        Text {
                            text: "·"
                            visible: summaryLabel.visible
                            color: Theme.color.fgSubtle
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                        }

                        Text {
                            text: NotificationStore.ago(root.time)
                            textFormat: Text.PlainText
                            color: Theme.color.fgSubtle
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                            font.features: {
                                "tnum": 1
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                        }

                        IconButton {
                            id: expandButton

                            objectName: "expand"
                            glyph: "expand_more"
                            implicitWidth: Theme.size.icon.md
                            implicitHeight: Theme.size.icon.md
                            glyphSize: Theme.size.icon.sm
                            glyphColor: Theme.color.fgSubtle
                            cornerRadius: Theme.radius.full
                            tipSide: "left"
                            focusable: false
                            label: Strings.text(root.expanded ? "notifications.collapse" : "notifications.expand")
                            shown: root.hovered
                            glyphRotation: root.expanded ? 180 : 0
                            onClicked: root.expanded = !root.expanded
                        }
                    }

                    Text {
                        id: bodyLabel

                        Layout.fillWidth: true
                        visible: text !== ""
                        text: root.body
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        // One line, five when expanded (docs/design.md section 9).
                        maximumLineCount: root.expanded ? 5 : 1
                        elide: Text.ElideRight
                        color: Theme.color.fgMuted
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                        lineHeight: Theme.font.lineHeight.normal
                    }

                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.space.xs
                        visible: root.actions.count > 0
                        spacing: Theme.space.sm

                        Repeater {
                            id: actionRepeater

                            model: root.actions

                            Rectangle {
                                id: action

                                required property string identifier
                                required property string text

                                implicitWidth: label.implicitWidth + 2 * Theme.space.md
                                implicitHeight: Theme.size.control.height
                                radius: Theme.radius.full
                                color: actionArea.containsMouse ? Theme.color.hover : Theme.color.overlay

                                Behavior on color {
                                    ColorAnimation {
                                        duration: Theme.motion.duration.fast
                                    }
                                }

                                Text {
                                    id: label

                                    anchors.centerIn: parent
                                    text: action.text
                                    textFormat: Text.PlainText
                                    color: Theme.color.fg
                                    font.family: Theme.font.family.sans
                                    font.pixelSize: Theme.font.size.md
                                    font.weight: Theme.font.weight.medium
                                }

                                MouseArea {
                                    id: actionArea

                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: {
                                        NotificationStore.invoke(root.popup, action.identifier);
                                        root.leave("none");
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
