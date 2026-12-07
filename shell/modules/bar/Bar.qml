pragma ComponentBehavior: Bound

// The bar on every screen, and the bar IPC target.
import Quickshell
import Quickshell.Io
import qs.state

Scope {
    id: root

    property bool shown: true

    IpcHandler {
        target: "bar"

        function toggle(): void {
            root.shown = !root.shown;
        }

        // Test reader: a JSON list with one entry per screen, see BarWindow.snapshot.
        function state(): string {
            return JSON.stringify(bars.instances.map(bar => bar.snapshot()));
        }

        // Test reader: PanelState.aiPanelOpen.
        function aiPanelOpen(): bool {
            return PanelState.aiPanelOpen;
        }

        // Test reader: PanelState.controlCenterOpen.
        function controlCenterOpen(): bool {
            return PanelState.controlCenterOpen;
        }
    }

    Variants {
        id: bars

        model: Quickshell.screens

        BarWindow {
            shown: root.shown
        }
    }
}
