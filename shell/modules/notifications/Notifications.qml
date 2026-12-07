// Placeholder: registers the notifications IPC target and provides NotificationState.dnd; the notification history comes with its own task.
import Quickshell
import Quickshell.Io
import qs.state

Scope {
    IpcHandler {
        target: "notifications"

        function toggleDnd(): void {
            NotificationState.dnd = !NotificationState.dnd;
        }

        function clearAll(): void {
        }
    }
}
