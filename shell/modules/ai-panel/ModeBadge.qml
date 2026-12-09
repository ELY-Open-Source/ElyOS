// The local/cloud capsule of docs/design.md section 2.4: colour, icon and text together; text defaults to the mode's name.
import QtQuick
import Ely.Generated
import qs

Rectangle {
    id: badge

    property string mode: "none"
    property string text: Strings.text({
        local: "common.ai.mode.local",
        cloud: "common.ai.mode.cloud",
        none: "common.ai.mode.none"
    }[mode])
    readonly property color foreground: mode === "local" ? Theme.color.ai.local : mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

    implicitWidth: row.implicitWidth + 2 * Theme.space.sm
    implicitHeight: Theme.size.icon.md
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
            visible: badge.mode !== "none"
            name: badge.mode === "cloud" ? "cloud" : "memory"
            size: Theme.size.icon.sm
            color: badge.foreground
            anchors.verticalCenter: parent.verticalCenter
        }

        Label {
            text: badge.text
            color: badge.foreground
            font.pixelSize: Theme.font.size.sm
            font.weight: Theme.font.weight.medium
            anchors.verticalCenter: parent.verticalCenter
        }
    }
}
