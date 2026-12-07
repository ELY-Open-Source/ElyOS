// Placeholder: registers the notifications IPC target and provides NotificationState.dnd; the notification history comes with its own task.
import Quickshell
import Quickshell.Io
import qs.state

Scope {
    IpcHandler {
        target: "notifications"

        // Test reader: `qs ipc prop get notifications dnd`.
        readonly property bool dnd: NotificationState.dnd

        function toggleDnd(): void {
            NotificationState.setDnd(!NotificationState.dnd);
        }

        function clearAll(): void {
        }
    }
}
