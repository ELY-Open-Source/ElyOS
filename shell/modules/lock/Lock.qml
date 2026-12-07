// The shell's side of the lock screen (docs/design.md section 5): lock lock over IPC (SUPER+L) and the idle timeout start it.
// The lock screen is a process of its own (lock/, the user unit ely-lock-<instance>.service started by `ely-lock`), so a shell crash, restart or reload never touches the lock.
// The unread count goes to $XDG_RUNTIME_DIR/ely-lock-<instance>.unread, which the lock follows while it runs.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.state

Scope {
    id: root

    // text() reads the file on first use (blockLoading), so the config is there for every component at creation.
    readonly property var config: configFile.text() !== "" ? JSON.parse(configFile.text()) : null
    // Tells shell instances apart across reloads (test reader).
    readonly property string instance: Math.random().toString(36).slice(2)
    readonly property int unread: NotificationState.unreadCount

    onUnreadChanged: unreadFile.setText(String(unread))
    Component.onCompleted: unreadFile.setText(String(unread))

    function lock(): void {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, the session is not locked");
            return;
        }
        if (starter.running) {
            console.info("lock: the lock screen is already being started");
            return;
        }
        console.info("lock: starting the lock screen");
        starter.began = false;
        starter.running = true;
    }

    IpcHandler {
        target: "lock"

        function lock(): void {
            root.lock();
        }

        // Test hook: reload the shell's config as an edit to it would, after this call has returned.
        function reloadShell(): void {
            Qt.callLater(() => Quickshell.reload(false));
        }

        // Test reader: this shell instance, whether it is starting the lock screen, and the idle monitor; the lock itself answers lock state over its own IPC.
        function state(): string {
            return JSON.stringify({
                instance: root.instance,
                starting: starter.running,
                // enabled reads back whether the compositor's idle notification exists.
                idle: {
                    enabled: idleMonitor.enabled,
                    timeout: idleMonitor.timeout,
                    isIdle: idleMonitor.isIdle
                }
            });
        }
    }

    FileView {
        id: configFile

        path: "/etc/ely/lock.json"
        blockLoading: true
        printErrors: true
    }

    FileView {
        id: unreadFile

        path: `${Quickshell.env("XDG_RUNTIME_DIR")}/ely-lock-${Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")}.unread`
        preload: false
        printErrors: true
        onSaveFailed: error => console.error(`lock: cannot write ${path}: ${FileViewError.toString(error)}`)
    }

    // ely-lock asks systemd for this Hyprland instance's unit, which exists at most once: while the lock screen runs, starting it again fails and is logged.
    Process {
        id: starter

        // Quickshell reports a process that cannot be started only by running turning false without started.
        property bool began: false

        command: ["ely-lock"]

        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim() !== "")
                    console.warn(`lock: ely-lock: ${text.trim()}`);
            }
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                console.error("lock: cannot start ely-lock, the session is not locked");
        }
        onExited: (code, status) => {
            if (code === 0)
                console.info("lock: the lock screen is running");
            else
                console.warn(`lock: ely-lock exited with ${code} (${status})`);
        }
    }

    IdleMonitor {
        id: idleMonitor

        // Set once and never toggled: in Quickshell 0.3.2 a monitor whose timeout or enabled changes after creation stops reporting idle (checks/test/lock.nix).
        enabled: (root.config?.idleSeconds ?? null) !== null
        Component.onCompleted: timeout = root.config?.idleSeconds ?? 0
        onIsIdleChanged: {
            if (isIdle) {
                console.info("lock: idle timeout reached");
                root.lock();
            }
        }
    }
}
