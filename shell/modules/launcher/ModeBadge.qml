// The local/cloud badge of docs/design.md section 2.4 for AiState.mode: colour, icon and text together.
import QtQuick
import Ely.Generated
import qs

Rectangle {
    id: badge

    required property string mode
    readonly property bool known: mode === "local" || mode === "cloud"
    readonly property color foreground: mode === "local" ? Theme.color.ai.local : mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

    implicitHeight: Theme.size.control.badgeHeight
    implicitWidth: content.implicitWidth + 2 * Theme.space.sm
    radius: Theme.radius.full
    color: mode === "local" ? Theme.color.ai.localSubtle : mode === "cloud" ? Theme.color.ai.cloudSubtle : Theme.color.sunken

    Row {
        id: content

        anchors.centerIn: parent
        spacing: Theme.space.xs

        Text {

            textFormat: Text.PlainText
            visible: badge.known
            anchors.verticalCenter: parent.verticalCenter
            text: badge.mode === "local" ? "memory" : "cloud"
            color: badge.foreground
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.sm
        }

        Text {

            textFormat: Text.PlainText
            anchors.verticalCenter: parent.verticalCenter
            text: Strings.text({
                local: "common.ai.mode.local",
                cloud: "common.ai.mode.cloud",
                none: "common.ai.mode.none"
            }[badge.known ? badge.mode : "none"])
            color: badge.foreground
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.sm
            font.weight: Theme.font.weight.medium
        }
    }
}
