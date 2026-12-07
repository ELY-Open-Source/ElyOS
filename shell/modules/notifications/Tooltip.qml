// The tooltip of docs/design.md section 2.5 for this module's buttons: shown after motion.duration.tooltipDelay of hovering, faded in and out in motion.duration.fast.
import QtQuick
import Ely.Generated

Rectangle {
    id: root

    required property string text
    required property bool hovered
    // The hover has lasted motion.duration.tooltipDelay.
    property bool due: false
    readonly property bool showing: due && hovered

    implicitWidth: label.implicitWidth + 2 * Theme.space.sm
    implicitHeight: label.implicitHeight + 2 * Theme.space.xs
    radius: Theme.radius.md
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
        text: root.text
        color: Theme.color.tooltipFg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }
}
