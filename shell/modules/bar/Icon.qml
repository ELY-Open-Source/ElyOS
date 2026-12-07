// A Material Symbols glyph that cross-fades when it changes.
import QtQuick
import Ely.Generated

Item {
    id: icon

    required property string glyph
    property color color: Theme.color.fg
    property string last: ""

    implicitWidth: Theme.size.icon.md
    implicitHeight: Theme.size.icon.md

    onGlyphChanged: {
        old.text = last;
        last = glyph;
        crossfade.restart();
    }
    Component.onCompleted: last = glyph

    Text {
        id: old

        anchors.centerIn: parent
        opacity: 0
        color: icon.color
        font.family: Theme.font.family.icon
        font.pixelSize: Theme.size.icon.md
    }

    Text {
        id: front

        anchors.centerIn: parent
        text: icon.glyph
        color: icon.color
        font.family: Theme.font.family.icon
        font.pixelSize: Theme.size.icon.md
    }

    ParallelAnimation {
        id: crossfade

        NumberAnimation {
            target: old
            property: "opacity"
            from: 1
            to: 0
            duration: Theme.motion.duration.fast
        }

        NumberAnimation {
            target: front
            property: "opacity"
            from: 0
            to: 1
            duration: Theme.motion.duration.fast
        }
    }
}
