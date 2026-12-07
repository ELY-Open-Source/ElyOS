// Placeholder: registers the session IPC target and keeps its shown state; the session menu itself comes with its own task.
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property bool shown: false

    IpcHandler {
        target: "session"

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
