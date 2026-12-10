// One strip of the frame below BarWindow's surface (docs/design.md section 2.8): the left or right edge with its rounded corners, or the bottom edge between them.
// Each is drawn once with the bar shown, which looks the same there at every bar height; thin strips keep the compositor's work per frame small.
import QtQuick
import Quickshell
import Quickshell.Wayland
import Ely.Generated

PanelWindow {
    id: window

    required property ShellScreen modelData
    // "left", "right" or "bottom".
    required property string edge
    readonly property real depth: Theme.size.frame.thickness + Theme.radius.frame
    readonly property real start: Theme.size.bar.height + Theme.radius.frame

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar"
    exclusionMode: ExclusionMode.Ignore
    mask: Region {}
    color: "transparent"
    implicitWidth: depth
    implicitHeight: depth

    anchors {
        top: window.edge !== "bottom"
        bottom: true
        left: window.edge !== "right"
        right: window.edge !== "left"
    }

    // The side strips span the screen but draw from start on, where BarWindow's surface ends; the bottom strip draws between their corners.
    Item {
        x: window.edge === "bottom" ? window.depth : 0
        y: window.edge === "bottom" ? 0 : window.start
        width: window.width - (window.edge === "bottom" ? 2 * window.depth : 0)
        height: window.height - y
        clip: true

        Frame {
            x: -(window.edge === "right" ? window.modelData.width - window.depth : window.edge === "bottom" ? window.depth : 0)
            y: -(window.edge === "bottom" ? window.modelData.height - window.depth : window.start)
            width: window.modelData.width
            height: window.modelData.height
            edge: Theme.size.bar.height
        }
    }
}
