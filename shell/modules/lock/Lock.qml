// Placeholder: registers the lock IPC target and keeps its locked state; the lock screen itself comes with its own task.
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property bool locked: false

    IpcHandler {
        target: "lock"

        function lock(): void {
            root.locked = true;
        }
    }
}
