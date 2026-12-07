// The keyboard focus ring: border.width.focus in color.focus, outset by space.xxs; keyboard focus only, so a click never shows it.
import QtQuick
import Ely.Generated

Rectangle {
    property bool shown: false
    property real cornerRadius: Theme.radius.md

    anchors.fill: parent
    anchors.margins: -Theme.space.xxs
    radius: cornerRadius + Theme.space.xxs
    color: "transparent"
    border.width: Theme.border.width.focus
    border.color: Theme.color.focus
    visible: shown
}
