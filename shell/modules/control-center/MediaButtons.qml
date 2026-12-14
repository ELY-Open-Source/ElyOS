// Previous, play or pause, and next for the shown player (docs/design.md section 10); what the player cannot do is dimmed, and previous and next show only on intent in their area (2.10).
import QtQuick
import Ely.Generated
import qs
import qs.components
import "../ai-panel" as AiPanel
import "../bar/pointer.mjs" as Pointer

Row {
    id: root

    required property Media media
    required property point pointer
    // view.shifts, for the hit tests of its buttons.
    required property int shifts
    property real glyphSize: Theme.size.icon.lg
    // The objectName prefix of the buttons, for the test reader and focus checks.
    required property string name
    // The media area whose pointer, scroll or keyboard focus shows previous and next.
    required property Item area
    required property bool active
    readonly property IconButton previousButton: previous
    readonly property IconButton playButton: play
    readonly property Item nextButton: next

    spacing: Theme.space.sm

    AiPanel.Reveal {
        area: root.area
        active: root.active

        IconButton {
            id: previous

            objectName: `${root.name}Previous`
            implicitWidth: glyphSize + 2 * Theme.space.xs
            implicitHeight: implicitWidth
            cornerRadius: Theme.radius.full
            tipSide: "center"
            hovered: Pointer.under(previous, root.pointer, root.shifts)
            glyphSize: root.glyphSize
            glyph: "skip_previous"
            label: Strings.text("control.media.previous")
            enabled: root.media.player !== null && root.media.player.canGoPrevious
            onClicked: root.media.player.previous()
        }
    }

    IconButton {
        id: play

        objectName: `${root.name}Play`
        implicitWidth: glyphSize + 2 * Theme.space.xs
        implicitHeight: implicitWidth
        cornerRadius: Theme.radius.full
        tipSide: "center"
        hovered: Pointer.under(play, root.pointer, root.shifts)
        glyphSize: root.glyphSize
        glyph: root.media.player !== null && root.media.player.isPlaying ? "pause" : "play_arrow"
        label: Strings.text(root.media.player !== null && root.media.player.isPlaying ? "control.media.pause" : "control.media.play")
        enabled: root.media.player !== null && root.media.player.canTogglePlaying
        onClicked: root.media.player.togglePlaying()
    }

    AiPanel.Reveal {
        area: root.area
        active: root.active

        IconButton {
            id: next

            objectName: `${root.name}Next`
            implicitWidth: glyphSize + 2 * Theme.space.xs
            implicitHeight: implicitWidth
            cornerRadius: Theme.radius.full
            tipSide: "center"
            hovered: Pointer.under(next, root.pointer, root.shifts)
            glyphSize: root.glyphSize
            glyph: "skip_next"
            label: Strings.text("control.media.next")
            enabled: root.media.player !== null && root.media.player.canGoNext
            onClicked: root.media.player.next()
        }
    }
}
