// Placeholder: registers the ai-panel IPC target and provides PanelState.aiPanelOpen; the panel and sending questions come with its own task.
import Quickshell
import Quickshell.Io
import qs.state

Scope {
    IpcHandler {
        target: "ai-panel"

        function toggle(): void {
            PanelState.aiPanelOpen = !PanelState.aiPanelOpen;
        }

        function open(): void {
            PanelState.aiPanelOpen = true;
        }

        function close(): void {
            PanelState.aiPanelOpen = false;
        }

        function ask(text: string): void {
            PanelState.aiPanelOpen = true;
        }
    }
}
