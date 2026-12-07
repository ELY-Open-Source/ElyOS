// Placeholder: registers the control-center IPC target and provides PanelState.controlCenterOpen; the panel itself comes with its own task.
import Quickshell
import Quickshell.Io
import qs.state

Scope {
    IpcHandler {
        target: "control-center"

        function toggle(): void {
            PanelState.controlCenterOpen = !PanelState.controlCenterOpen;
        }

        function open(): void {
            PanelState.controlCenterOpen = true;
        }

        function close(): void {
            PanelState.controlCenterOpen = false;
        }
    }
}
