// Placeholder: registers the launcher IPC target and keeps its shown state; the launcher itself comes with its own task.
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property bool shown: false

    IpcHandler {
        target: "launcher"

        // Test reader: `qs ipc prop get launcher shown`.
        readonly property bool shown: root.shown

        function toggle(): void {
            root.shown = !root.shown;
        }

        function open(): void {
            root.shown = true;
        }

        function close(): void {
            root.shown = false;
        }
    }
}
