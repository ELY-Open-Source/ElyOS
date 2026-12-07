pragma ComponentBehavior: Bound

// The wallpaper layer on every screen, and the background IPC target.
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs

Scope {
    id: root

    property bool paused: false

    IpcHandler {
        target: "background"

        function toggle(): void {
            root.paused = !root.paused;
        }

        // Test reader: the text of a strings/zh_CN.json key.
        function text(key: string): string {
            return Strings.text(key);
        }

        // Test reader: an ISO 8601 time formatted with a common.format.* key.
        function formatDate(iso: string, formatKey: string): string {
            return Strings.formatDate(new Date(iso), formatKey);
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            required property var modelData

            screen: modelData
            WlrLayershell.layer: WlrLayer.Background
            WlrLayershell.namespace: "ely-background"
            exclusionMode: ExclusionMode.Ignore
            color: Theme.color.wallpaper.base
            // An empty mask passes every click through; keyboard focus stays at the default, None.
            mask: Region {}

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Wallpaper {
                anchors.fill: parent
                paused: root.paused
            }
        }
    }
}
