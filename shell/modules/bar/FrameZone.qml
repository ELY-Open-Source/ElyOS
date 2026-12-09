// A surface that only reserves one edge of the screen for the frame (docs/design.md section 2.8); it draws nothing and takes no input.
import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: zone

    required property ShellScreen modelData
    // "left", "top", "right" or "bottom".
    required property string edge
    required property real size

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar"
    exclusionMode: ExclusionMode.Normal
    exclusiveZone: size
    implicitWidth: 1
    implicitHeight: 1
    color: "transparent"
    mask: Region {}

    anchors {
        left: zone.edge !== "right"
        right: zone.edge !== "left"
        top: zone.edge !== "bottom"
        bottom: zone.edge !== "top"
    }
}
