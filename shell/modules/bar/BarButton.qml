// A capsule button on the sidebar: its content stacked top to bottom, hover and open-panel backgrounds, a left-click signal and a tool tip.
import QtQuick
import Ely.Generated

Item {
    id: button

    property bool active: false
    property string tooltip: ""
    readonly property bool hovered: hover.hovered
    default property alias content: column.data

    signal clicked

    implicitWidth: Theme.size.bar.width - 2 * Theme.size.frame.thickness
    implicitHeight: column.implicitHeight + 2 * Theme.space.sm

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

    Column {
        id: column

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
