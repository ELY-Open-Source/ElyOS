// The local/cloud capsule of docs/design.md section 2.4: colour, icon and text together; text defaults to the mode's name.
import QtQuick
import Ely.Generated
import qs

Rectangle {
    id: badge

    required property string mode
    readonly property bool known: mode === "local" || mode === "cloud"
    property string text: Strings.text({
        local: "common.ai.mode.local",
        cloud: "common.ai.mode.cloud",
        none: "common.ai.mode.none"
    }[known ? mode : "none"])
    readonly property color foreground: mode === "local" ? Theme.color.ai.local : mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

    implicitWidth: row.implicitWidth + 2 * Theme.space.sm
    implicitHeight: Theme.size.control.badgeHeight
    radius: Theme.radius.full
    color: mode === "local" ? Theme.color.ai.localSubtle : mode === "cloud" ? Theme.color.ai.cloudSubtle : Theme.color.sunken

    Behavior on color {
        ColorAnimation {
            duration: Theme.motion.duration.base
        }
    }

    Row {
        id: row

        anchors.centerIn: parent
        spacing: Theme.space.xs

        Icon {
            visible: badge.known
            anchors.verticalCenter: parent.verticalCenter
            glyph: badge.mode === "cloud" ? "cloud" : "memory"
            size: Theme.size.icon.sm
            color: badge.foreground
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: badge.text
            textFormat: Text.PlainText
            color: badge.foreground
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.sm
            font.weight: Theme.font.weight.medium
        }
    }
}
