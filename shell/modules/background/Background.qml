pragma ComponentBehavior: Bound

// The wallpaper layer on every screen, and the background IPC target.
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs

Scope {
    id: root

    // Manual pause from `background toggle`; a screen whose active workspace has a fullscreen window pauses on its own as well, and every screen while a lock screen runs.
    property bool paused: false
    required property bool locked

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

        // Test reader: the names of the screens whose drift is paused, comma separated.
        function pausedScreens(): string {
            return screens.instances.filter(window => !window.drifting).map(window => window.screen.name).join(",");
        }

        // Test reader: a Theme value by dotted path, e.g. radius.xl.
        function token(path: string): string {
            return String(path.split(".").reduce((group, name) => group[name], Theme));
        }
    }

    Variants {
        id: screens

        model: Quickshell.screens

        PanelWindow {
            id: window

            required property ShellScreen modelData
            readonly property bool drifting: !root.paused && !root.locked && !(Hyprland.monitorFor(modelData)?.activeWorkspace?.hasFullscreen ?? false)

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
                paused: !window.drifting
            }
        }
    }
}
