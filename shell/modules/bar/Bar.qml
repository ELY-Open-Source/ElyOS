// Placeholder: registers the bar IPC target and keeps its shown state; the bar itself comes with its own task.
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property bool shown: true

    IpcHandler {
        target: "bar"

        function toggle(): void {
            root.shown = !root.shown;
        }
    }
}
