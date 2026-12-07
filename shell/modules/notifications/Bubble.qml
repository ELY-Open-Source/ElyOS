pragma ComponentBehavior: Bound

// One bubble of NotificationStore.popups: slides in when it is among the first size.notification.maxVisible, times out, closes by button, middle click, drag or action (docs/design.md section 9).
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell.Widgets
import Ely.Generated

Item {
    id: root

    required property int index
    required property int popup
    required property int key
    required property string appName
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
    // The enter animation has finished and the bubble is not leaving.
    readonly property bool settled: entered && !enter.running && !leaving
    readonly property alias header: header
    readonly property real offset: content.x
    readonly property alias actionButtons: actionRepeater
    readonly property alias summaryText: summaryLabel.text
    readonly property alias bodyText: bodyLabel.text
    property bool entered: false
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
    height: card.height
    visible: shown || leaving

    onShownChanged: {
        if (shown && !entered) {
            entered = true;
            enter.start();
        }
    }
    onClosingChanged: {
        if (closing)
            leave("none");
    }
    Component.onCompleted: {
        if (shown) {
            entered = true;
            enter.start();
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

    ParallelAnimation {
        id: enter

        NumberAnimation {
            target: content
            property: "x"
            from: Theme.motion.distance.slide
            to: 0
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
        }

        NumberAnimation {
            target: content
            property: "opacity"
            from: 0
            to: 1
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
        }
    }

    ParallelAnimation {
        id: exit

        property string reason: "none"

        onFinished: NotificationStore.removePopup(root.popup, reason)

        NumberAnimation {
            target: content
            property: "x"
            to: content.x + Theme.motion.distance.slide
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
        }

        NumberAnimation {
            target: content
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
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

    Item {
        id: content

        width: parent.width
        height: parent.height
        opacity: 0
        // Once the bubble leaves, it takes no input: no hover pause, click, drag, close or action.
        enabled: !root.leaving && !root.closing

        HoverHandler {
            id: hover
        }

        Repeater {
            model: Theme.shadow.floating

            RectangularShadow {
                required property var modelData

                anchors.fill: card
                radius: Theme.radius.xl
                blur: modelData.blur
                offset: Qt.vector2d(modelData.x, modelData.y)
                color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
            }
        }

        Rectangle {
            id: card

            width: parent.width
            height: layout.implicitHeight + 2 * Theme.space.md
            radius: Theme.radius.xl
            color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
            border.width: root.critical ? Theme.border.width.focus : Theme.border.width.hairline
            border.color: root.critical ? Theme.color.danger : Theme.color.border
        }

        // Click, middle click and drag on the whole card; the header's close button and the action buttons sit above it.
        // The card moves with the drag, so positions are taken in the bubble's own coordinates, which stay put.
        MouseArea {
            id: gesture

            property real pressX: 0
            property bool dragging: false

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
                content.opacity = Math.max(0, 1 - distance / Theme.motion.distance.dismiss);
            }
            onReleased: mouse => {
                if (mouse.button !== Qt.LeftButton)
                    return;
                if (!dragging) {
                    if (root.hasDefault)
                        NotificationStore.invoke(root.popup, "default");
                    root.leave(root.hasDefault ? "none" : "dismiss");
                } else if (content.x > Theme.motion.distance.dismiss) {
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

        ColumnLayout {
            id: layout

            x: Theme.space.md
            y: Theme.space.md
            width: card.width - 2 * Theme.space.md
            spacing: Theme.space.sm

            CardHeader {
                id: header

                Layout.fillWidth: true
                appName: root.appName
                appIcon: root.appIcon
                time: root.time
                closeOpacity: root.hovered ? 1 : 0
                onCloseClicked: root.leave("dismiss")

                Behavior on closeOpacity {
                    NumberAnimation {
                        duration: Theme.motion.duration.fast
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.space.md

                ClippingRectangle {
                    Layout.alignment: Qt.AlignTop
                    visible: root.image !== ""
                    implicitWidth: Theme.size.notification.image
                    implicitHeight: Theme.size.notification.image
                    radius: Theme.radius.lg
                    color: Theme.color.overlay

                    Image {
                        anchors.fill: parent
                        source: root.image
                        fillMode: Image.PreserveAspectCrop
                        sourceSize.width: Theme.size.notification.image
                        sourceSize.height: Theme.size.notification.image
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Theme.space.xxs

                    Text {
                        id: summaryLabel

                        Layout.fillWidth: true
                        visible: text !== ""
                        text: root.summary
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                        font.weight: Theme.font.weight.medium
                        lineHeight: Theme.font.lineHeight.tight
                    }

                    Text {
                        id: bodyLabel

                        // The body is at most 3 lines (docs/design.md section 9).
                        readonly property int lines: 3

                        Layout.fillWidth: true
                        visible: text !== ""
                        text: root.body
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        maximumLineCount: lines
                        elide: Text.ElideRight
                        color: Theme.color.fgMuted
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                        lineHeight: Theme.font.lineHeight.normal
                    }
                }
            }

            Flow {
                Layout.fillWidth: true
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
                        radius: Theme.radius.md
                        color: actionArea.containsMouse ? Theme.color.hover : Theme.color.overlay
                        border.width: Theme.border.width.hairline
                        border.color: Theme.color.border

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
