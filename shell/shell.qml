// Placeholder shell: one background layer per screen; layer namespaces are ely-<module>.
import QtQuick
import Quickshell
import Quickshell.Wayland

Variants {
    model: Quickshell.screens

    PanelWindow {
        required property var modelData

        screen: modelData
        WlrLayershell.layer: WlrLayer.Background
        WlrLayershell.namespace: "ely-background"
        exclusionMode: ExclusionMode.Ignore
        color: "#1e2a3a"

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }
    }
}
