// One round icon button of the greeter's power row: diameter size.control.height + space.sm, Enter, Space or a click activates it.
import QtQuick
import Ely.Generated
import "modules/bar"

Rectangle {
    id: button

    required property string glyph
    required property string label

    signal activated

    width: Theme.size.control.height + Theme.space.sm
    height: width
    radius: Theme.radius.full
    color: hover.hovered ? Theme.color.hover : Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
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
