// The keyboard focus ring of docs/design.md section 2.5: border.width.focus of color.focus, space.xxs outside its parent; mouse clicks never give focus, so it only follows the keyboard.
import QtQuick
import Ely.Generated

Rectangle {
    required property bool shown

    anchors.fill: parent
    anchors.margins: -Theme.space.xxs
    radius: Theme.radius.md + Theme.space.xxs
    color: Qt.rgba(Theme.color.focus.r, Theme.color.focus.g, Theme.color.focus.b, 0)
    border.width: Theme.border.width.focus
    border.color: Theme.color.focus
    visible: shown
}
