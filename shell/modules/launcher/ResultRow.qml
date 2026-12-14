// One launcher list row (docs/design.md section 8): an app with its name over its description, the "ask AI" row, or a centred notice for no match / no apps.
import QtQuick
import Quickshell
import Ely.Generated
import qs.components

Item {
    id: row

    // "app", "ask" or "notice".
    required property string kind
    required property string title
    property string detail: ""
    property string iconName: ""
    property bool available: true
    property string aiMode: "none"

    // Test readers: whether the title and the description are laid out as plain text.
    readonly property bool titlePlain: titleLabel.textFormat === Text.PlainText
    readonly property bool detailPlain: detailLabel.textFormat === Text.PlainText

    signal clicked

    height: Theme.size.launcher.rowHeight

    Item {
        width: row.width
        height: row.height

        Text {

            textFormat: Text.PlainText
            visible: row.kind === "notice"
            anchors.centerIn: parent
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

            Column {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Theme.size.icon.xl - 2 * parent.spacing - badge.width

                Text {
                    id: titleLabel

                    textFormat: Text.PlainText
                    width: parent.width
                    text: row.title
                    elide: Text.ElideRight
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                }

                Text {
                    id: detailLabel

                    textFormat: Text.PlainText
                    visible: row.kind === "app" && row.detail !== ""
                    width: parent.width
                    text: row.detail
                    elide: Text.ElideRight
                    color: Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }
            }

            ModeBadge {
                id: badge

                visible: row.kind === "ask"
                width: visible ? implicitWidth : 0
                anchors.verticalCenter: parent.verticalCenter
                mode: row.aiMode
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: row.kind !== "notice"
        onClicked: row.clicked()
    }
}
