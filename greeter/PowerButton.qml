// One square icon button of the greeter's power row (docs/design.md section 4): side size.control.height + space.sm, radius.xxl on color.bg; Enter, Space or a click activates it.
import QtQuick
import Ely.Generated
import qs.components

Rectangle {
    id: button

    required property string glyph
    required property string label

    signal activated

    width: Theme.size.control.height + Theme.space.sm
    height: width
    radius: Theme.radius.xxl
    color: Theme.color.bg
    border.width: activeFocus ? Theme.border.width.focus : 0
    border.color: Theme.color.focus
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: label
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            activated();
            event.accepted = true;
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: parent.radius
        visible: hover.hovered
        color: Theme.color.hover
    }

    Icon {
        anchors.centerIn: parent
        glyph: button.glyph
        color: Theme.color.fg
    }

    HoverHandler {
        id: hover
    }

    TapHandler {
        onTapped: button.activated()
    }
}
