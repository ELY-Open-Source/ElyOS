// Placeholder: registers the osd IPC target and keeps its shown state; the OSD itself comes with its own task.
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property bool shown: false

    IpcHandler {
        target: "osd"

        function showBrightness(): void {
            root.shown = true;
        }
    }
}
