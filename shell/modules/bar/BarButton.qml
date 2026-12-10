// A capsule button on the top bar: its content in a row on the rest colour, hover and open-panel backgrounds, and a left-click signal.
import QtQuick
import Ely.Generated

Item {
    id: button

    property bool active: false
    property color rest: "transparent"
    readonly property bool hovered: hover.hovered
    default property alias content: row.data
    property alias spacing: row.spacing

    signal clicked

    implicitWidth: row.implicitWidth + 2 * Theme.space.sm
    implicitHeight: Theme.size.bar.height - 2 * Theme.space.xs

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
}
