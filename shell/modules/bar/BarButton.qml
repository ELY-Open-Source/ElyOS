// A capsule button on the bar: hover and open-panel backgrounds, a left-click signal and a tool tip.
import QtQuick
import Ely.Generated

Item {
    id: button

    property bool active: false
    property string tooltip: ""
    readonly property bool hovered: hover.hovered
    default property alias content: row.data

    signal clicked

    implicitWidth: row.implicitWidth + 2 * Theme.space.sm
    implicitHeight: Theme.size.bar.height - 2 * Theme.space.xs

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.full
        color: button.active ? Theme.color.active : Theme.color.hover
        opacity: button.active || button.hovered ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
            }
        }

        Behavior on color {
            ColorAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    Row {
        id: row

        anchors.centerIn: parent
        spacing: Theme.space.xs
    }

    HoverHandler {
        id: hover
    }

    TapHandler {
        acceptedButtons: Qt.LeftButton
        onTapped: button.clicked()
    }

    Tooltip {
        target: button
        text: button.tooltip
        hovered: button.hovered
    }
}
