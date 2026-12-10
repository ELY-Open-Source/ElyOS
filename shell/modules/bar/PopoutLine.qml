// A line of text in the popout: no wider than its room; past that it elides.
import QtQuick
import Ely.Generated

Text {
    required property real room

    width: Math.min(implicitWidth, room)
    elide: Text.ElideRight
    textFormat: Text.PlainText
    color: Theme.color.fg
    font.family: Theme.font.family.sans
    font.pixelSize: Theme.font.size.md
}
