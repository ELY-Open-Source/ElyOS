// The overview's media column (docs/design.md section 10): the round cover inside the played-share ring, title, artist and the buttons; without a player one line.
import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import Ely.Generated
import qs
import "../bar/pointer.mjs" as Pointer

ColumnLayout {
    id: root

    required property Media media
    required property point pointer
    // Counts the moves of the layout under a still pointer (view.shifts), so the hit test runs again on them.
    required property int shifts
    // The page around it scrolls, which shows previous and next (2.10).
    required property bool scrolling
    readonly property bool pointed: Pointer.under(root, pointer, shifts)
    readonly property Item buttons: mediaButtons

    spacing: Theme.space.sm

    RowLayout {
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

    Ring {
        Layout.alignment: Qt.AlignHCenter
        visible: root.media.player !== null
        diameter: root.width
        value: root.media.timed ? root.media.progress : 0
        thickness: Theme.border.width.focus

        ClippingRectangle {
            anchors.fill: parent
            anchors.margins: Theme.border.width.focus + Theme.space.xs
            radius: Theme.radius.full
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
    }

    Text {
        Layout.fillWidth: true
        visible: root.media.player !== null
        horizontalAlignment: Text.AlignHCenter
        // From the player.
        text: root.media.title
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Theme.color.fg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.md
        font.weight: Theme.font.weight.medium
    }

    Text {
        Layout.fillWidth: true
        visible: root.media.player !== null
        horizontalAlignment: Text.AlignHCenter
        text: root.media.artist
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Theme.color.fgMuted
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }

    MediaButtons {
        id: mediaButtons

        Layout.alignment: Qt.AlignHCenter
        visible: root.media.player !== null
        media: root.media
        pointer: root.pointer
        shifts: root.shifts
        name: "card"
        area: root
        active: root.pointed || root.scrolling
    }
}
