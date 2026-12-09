// A capsule button on the sidebar: its content stacked top to bottom on the rest colour, hover and open-panel backgrounds, and a left-click signal.
import QtQuick
import Ely.Generated

Item {
    id: button

    property bool active: false
    property color rest: "transparent"
    readonly property bool hovered: hover.hovered
    default property alias content: column.data
    property alias spacing: column.spacing

    signal clicked

    implicitWidth: Theme.size.bar.width - 2 * Theme.size.frame.thickness
    implicitHeight: column.implicitHeight + 2 * Theme.space.sm

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.full
        color: button.active ? Theme.color.active : button.hovered ? Theme.color.hover : button.rest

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
}
