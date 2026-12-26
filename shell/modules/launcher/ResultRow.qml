// One launcher list row (docs/design.md section 8): an app icon with its name, the "ask AI" row, a row of the settings with its glyph and value, or a centred notice.
import QtQuick
import Quickshell
import Ely.Generated
import qs.components

Item {
    id: row

    // "app" or an Entry's kind.
    required property string kind
    required property string title
    property string iconName: ""
    property string glyph: ""
    property string value: ""
    property bool checked: false
    property bool available: true
    property string aiMode: "none"

    // Test reader: whether the title is laid out as plain text, and whether the theme icon is drawn (hiding the first-character fallback).
    readonly property bool titlePlain: titleLabel.textFormat === Text.PlainText
    readonly property bool iconReady: icon.status === Image.Ready
    // Test reader: whether a notice's text is shown whole.
    readonly property bool whole: !notice.truncated && notice.contentWidth <= notice.width && notice.contentHeight <= height

    signal clicked

    height: Theme.size.launcher.rowHeight

    Item {
        width: row.width
        height: row.height

        Text {
            id: notice

            textFormat: Text.PlainText
            visible: row.kind === "notice"
            anchors.centerIn: parent
            width: parent.width - 2 * Theme.space.md
            horizontalAlignment: Text.AlignHCenter
            // Full lines, so that settings.mjs can tell by the characters what fits.
            wrapMode: Text.WrapAnywhere
            maximumLineCount: 3
            elide: Text.ElideRight
            text: row.title
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
        }

        Row {
            visible: row.kind !== "notice"
            opacity: row.available ? 1 : Theme.opacity.disabled
            anchors.fill: parent
            anchors.leftMargin: Theme.space.md
            anchors.rightMargin: Theme.space.md
            spacing: Theme.space.md

            Item {
                width: Theme.size.icon.xl
                height: Theme.size.icon.xl
                anchors.verticalCenter: parent.verticalCenter

                Mark {
                    visible: row.kind === "ask"
                    anchors.fill: parent
                    dotColor: row.aiMode === "local" ? Theme.color.ai.local : row.aiMode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle
                }

                Icon {
                    visible: row.glyph !== ""
                    anchors.centerIn: parent
                    glyph: row.glyph
                    size: Theme.size.icon.lg
                }

                Image {
                    id: icon

                    visible: row.kind === "app" && status === Image.Ready
                    anchors.fill: parent
                    source: row.kind === "app" && row.iconName !== "" ? Quickshell.iconPath(row.iconName, true) : ""
                    sourceSize.width: Theme.size.icon.xl
                    sourceSize.height: Theme.size.icon.xl
                    asynchronous: true
                }

                // No icon in the theme: an overlay square with the app's first character (docs/design.md section 1.9).
                Rectangle {
                    visible: row.kind === "app" && icon.status !== Image.Ready
                    anchors.fill: parent
                    radius: Theme.radius.lg
                    color: Theme.color.overlay

                    Text {

                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: row.title.slice(0, 1)
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.lg
                        font.weight: Theme.font.weight.medium
                    }
                }
            }

            Text {
                id: titleLabel

                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Theme.size.icon.xl - 2 * parent.spacing - end.width
                textFormat: Text.PlainText
                text: row.title
                elide: Text.ElideRight
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
            }

            Row {
                id: end

                anchors.verticalCenter: parent.verticalCenter

                ModeBadge {
                    visible: row.kind === "ask"
                    mode: row.aiMode
                }

                Text {
                    visible: text !== ""
                    width: Math.min(implicitWidth, row.width / 2)
                    textFormat: Text.PlainText
                    text: row.value
                    elide: Text.ElideRight
                    color: Theme.color.fgMuted
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                }

                Icon {
                    visible: row.checked
                    glyph: "check"
                    color: Theme.color.focus
                }
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: row.kind !== "notice"
        onClicked: row.clicked()
    }
}
