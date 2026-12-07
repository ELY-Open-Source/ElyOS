// A clickable glyph with a tooltip and the keyboard focus ring of docs/design.md section 2.5.
import QtQuick
import Ely.Generated

Rectangle {
    id: button

    property string icon
    property string tip
    property bool tipAbove: false
    property bool tipAlignRight: false
    property color iconColor: Theme.color.fg
    property color restColor: "transparent"
    property color hoverColor: Theme.color.hover
    property bool active: true

    signal clicked

    implicitWidth: Theme.size.control.height
    implicitHeight: Theme.size.control.height
    radius: Theme.radius.md
    color: !active ? restColor : area.pressed ? Theme.color.active : area.containsMouse ? hoverColor : restColor
    opacity: active ? 1 : Theme.opacity.disabled
    activeFocusOnTab: active
    Keys.onReturnPressed: if (active)
        clicked()
    Keys.onSpacePressed: if (active)
        clicked()

    Behavior on color {
        ColorAnimation {
            duration: Theme.motion.duration.fast
        }
    }

    Icon {
        anchors.centerIn: parent
        name: button.icon
        size: Theme.size.icon.md
        color: button.iconColor
    }

    MouseArea {
        id: area

        anchors.fill: parent
        hoverEnabled: true
        onClicked: if (button.active)
            button.clicked()
    }

    FocusRing {
        shown: button.activeFocus
        cornerRadius: button.radius
    }

    Tip {
        text: button.tip
        hovered: area.containsMouse
        above: button.tipAbove
        alignRight: button.tipAlignRight
    }
}
