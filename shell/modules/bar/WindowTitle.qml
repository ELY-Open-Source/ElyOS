// The focused window's title turned 90° clockwise, or bar.window.empty when the focused workspace has no focused window.
import QtQuick
import Quickshell.Hyprland
import Ely.Generated
import qs

Item {
    id: title

    // Hyprland reports no new active window when focus moves to an empty workspace, so the last one only counts while it is on the focused workspace.
    readonly property HyprlandToplevel window: Hyprland.activeToplevel?.workspace === Hyprland.focusedWorkspace ? Hyprland.activeToplevel : null
    readonly property string full: window?.title ?? ""
    readonly property string target: full === "" ? Strings.text("bar.window.empty") : full
    // What the label shows; it takes target between the fade-out and the fade-in.
    property string shown: ""
    readonly property int lines: label.lineCount
    // Room down to the clock, set by BarWindow; the title never reaches past it.
    property real available: 0

    implicitWidth: label.implicitHeight
    implicitHeight: Math.max(0, Math.min(label.implicitWidth, available))

    onTargetChanged: change.restart()
    Component.onCompleted: shown = target

    Text {
        id: label

        anchors.centerIn: parent
        width: parent.height
        rotation: 90
        text: title.shown
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: title.shown === title.full ? Theme.color.fgMuted : Theme.color.fgSubtle
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.md
    }

    SequentialAnimation {
        id: change

        NumberAnimation {
            target: label
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.fast
        }

        ScriptAction {
            script: title.shown = title.target
        }

        NumberAnimation {
            target: label
            property: "opacity"
            to: 1
            duration: Theme.motion.duration.fast
        }
    }

    HoverHandler {
        id: hover
    }

    Tooltip {
        target: title
        text: title.full
        hovered: hover.hovered
    }
}
