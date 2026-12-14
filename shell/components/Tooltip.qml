// The tooltip of docs/design.md section 2.5: shown after motion.duration.tooltipDelay of hovering, faded in and out in motion.duration.fast; its user places it, and text wider than maxWidth wraps.
import QtQuick
import Ely.Generated

Rectangle {
    id: root

    required property string text
    required property bool hovered
    property real maxWidth: Number.POSITIVE_INFINITY
    // The hover has lasted motion.duration.tooltipDelay.
    property bool due: false
    readonly property bool showing: due && hovered && text !== ""

    implicitWidth: label.width + 2 * Theme.space.sm
    implicitHeight: label.height + 2 * Theme.space.xs
    radius: Theme.radius.full
    color: Theme.color.tooltipBg
    opacity: showing ? 1 : 0
    visible: opacity > 0

    onHoveredChanged: {
        if (!hovered)
            due = false;
    }

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
        }
    }

    Timer {
        interval: Theme.motion.duration.tooltipDelay
        running: root.hovered && !root.due
        onTriggered: root.due = true
    }

    Text {
        id: label

        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.maxWidth - 2 * Theme.space.sm)
        text: root.text
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        color: Theme.color.tooltipFg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }
}
