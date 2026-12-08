// A user switch button beside the input card (docs/design.md section 4): chevron_left or chevron_right, shown when more than one user can log in.
import QtQuick
import Ely.Generated
import "modules/bar"

Item {
    id: chevron

    required property string glyph
    required property string label

    signal activated

    width: Theme.size.control.height
    height: Theme.size.control.height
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
        radius: Theme.radius.full
        color: hover.hovered ? Theme.color.hover : "transparent"
        border.width: chevron.activeFocus ? Theme.border.width.focus : 0
        border.color: Theme.color.focus
    }

    Icon {
        anchors.centerIn: parent
        glyph: chevron.glyph
        color: Theme.color.fgMuted
    }

    HoverHandler {
        id: hover
    }

    TapHandler {
        onTapped: chevron.activated()
    }
}
