// The focused window's app icon over its title turned 90° clockwise, or bar.window.empty when the focused workspace has no focused window (docs/design.md section 7).
import QtQuick
import Quickshell.Hyprland
import Quickshell.Wayland
import Ely.Generated
import qs

Item {
    id: title

    // Hyprland reports no new active window when focus moves to an empty workspace, so the last one only counts while it is on the focused workspace.
    readonly property HyprlandToplevel window: Hyprland.activeToplevel?.workspace === Hyprland.focusedWorkspace ? Hyprland.activeToplevel : null
    readonly property string full: window?.title ?? ""
    readonly property Toplevel toplevel: window?.wayland ?? null
    readonly property string appId: toplevel?.appId ?? ""
    readonly property string target: full === "" ? Strings.text("bar.window.empty") : full
    // What the label shows; it takes target between the fade-out and the fade-in.
    property string shown: ""
    readonly property int lines: label.lineCount
    // Room down to the next item, set by BarWindow; the title never reaches past it.
    property real available: 0
    readonly property real iconSpace: appId === "" ? 0 : Theme.size.icon.md + Theme.space.xs

    implicitWidth: Theme.size.bar.width - 2 * Theme.size.frame.thickness
    implicitHeight: Math.max(0, Math.min(iconSpace + label.implicitWidth, available))

    onTargetChanged: change.restart()
    Component.onCompleted: shown = target

    AppIcon {
        visible: title.appId !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        appId: title.appId
        implicitSize: Theme.size.icon.md
    }

    Item {
        y: title.iconSpace
        width: parent.width
        height: parent.height - y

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
}
