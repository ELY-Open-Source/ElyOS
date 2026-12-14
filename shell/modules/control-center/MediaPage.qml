// The media tab's contents (docs/design.md section 10): the large cover on the left; title, artist, the seek slider with the position, the buttons and the player's name on the right; without a player one line.
import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import Ely.Generated
import qs
import "../bar/pointer.mjs" as Pointer

Item {
    id: root

    required property Media media
    required property point pointer
    // Counts the moves of the layout under a still pointer (view.shifts), so the hit test runs again on them.
    required property int shifts
    // The page around it scrolls, which shows previous and next (2.10).
    required property bool scrolling
    readonly property bool pointed: Pointer.under(root, pointer, shifts)
    readonly property Item seek: seekRow
    readonly property Item buttons: mediaButtons

    implicitHeight: media.player === null ? empty.implicitHeight : Math.max(art.height, details.implicitHeight)

    RowLayout {
        id: empty

        width: root.width
        visible: root.media.player === null
        spacing: Theme.space.sm

        Text {
            text: "music_note"
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.md
        }

        Text {
            Layout.fillWidth: true
            text: Strings.text("control.media.empty")
            elide: Text.ElideRight
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
        }
    }

    ClippingRectangle {
        id: art

        visible: root.media.player !== null
        width: Theme.size.controlCenter.mediaArtLarge
        height: width
        radius: Theme.radius.xxl
        color: Theme.color.sunken

        Text {
            anchors.centerIn: parent
            visible: cover.status !== Image.Ready
            text: "music_note"
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.xl
        }

        Image {
            id: cover

            anchors.fill: parent
            source: root.media.cover
            fillMode: Image.PreserveAspectCrop
            sourceSize.width: width
            sourceSize.height: height
            onStatusChanged: {
                if (status === Image.Error)
                    console.error(`control-center: cover of ${root.media.player.identity} not loaded`);
            }
        }
    }

    ColumnLayout {
        id: details

        x: art.width + Theme.space.lg
        width: root.width - x
        anchors.verticalCenter: art.verticalCenter
        visible: root.media.player !== null
        spacing: Theme.space.xs

        Text {
            Layout.fillWidth: true
            // From the player.
            text: root.media.title
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.title
            font.weight: Theme.font.weight.medium
        }

        Text {
            Layout.fillWidth: true
            text: root.media.artist
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.color.fgMuted
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.lg
        }

        SliderRow {
            id: seekRow

            Layout.fillWidth: true
            Layout.topMargin: Theme.space.md
            objectName: "seek"
            glyph: ""
            label: Strings.text("control.media.seek")
            available: root.media.timed && root.media.player.canSeek
            value: root.media.progress
            valueOverride: root.media.position
            valueTexts: [root.media.position]
            stopped: root.media.lost
            onMoved: percent => root.media.seek(percent)
        }

        Binding {
            target: root.media
            property: "held"
            value: seekRow.pressed
        }

        MediaButtons {
            id: mediaButtons

            Layout.alignment: Qt.AlignHCenter
            media: root.media
            pointer: root.pointer
            shifts: root.shifts
            glyphSize: Theme.size.icon.xl
            name: "page"
            area: root
            active: root.pointed || root.scrolling || seekRow.pressed
        }

        Text {
            Layout.fillWidth: true
            Layout.topMargin: Theme.space.xs
            horizontalAlignment: Text.AlignHCenter
            text: root.media.player?.identity ?? ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.sm
        }
    }
}
