// One strip of the frame right of BarWindow's surface (docs/design.md section 2.8): the top or bottom edge with its rounded corners, or the right edge between them.
// Each is drawn once with the sidebar shown, which looks the same there at every sidebar width; thin strips keep the compositor's work per frame small.
import QtQuick
import Quickshell
import Quickshell.Wayland
import Ely.Generated

PanelWindow {
    id: window

    required property ShellScreen modelData
    // "top", "right" or "bottom".
    required property string edge
    readonly property real depth: Theme.size.frame.thickness + Theme.radius.frame
    readonly property real start: Theme.size.bar.width + Theme.radius.frame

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
        bottom: window.edge !== "top"
        left: window.edge !== "right"
        right: true
    }

    // The top and bottom strips span the screen but draw from start on, where BarWindow's surface ends; the right strip draws between their corners.
    Item {
        x: window.edge === "right" ? 0 : window.start
        y: window.edge === "right" ? window.depth : 0
        width: window.width - x
        height: window.height - (window.edge === "right" ? 2 * window.depth : 0)
        clip: true

        Frame {
            x: -(window.edge === "right" ? window.modelData.width - window.depth : window.start)
            y: -(window.edge === "bottom" ? window.modelData.height - window.depth : window.edge === "right" ? window.depth : 0)
            width: window.modelData.width
            height: window.modelData.height
            edge: Theme.size.bar.width
        }
    }
}
