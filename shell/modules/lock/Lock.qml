// The shell's side of the lock screen (docs/design.md section 5): lock lock over IPC (SUPER+L) and the idle timeout start it, and an unlock with no input since the idle timeout starts it again (relock.mjs).
// The lock screen is a process of its own (lock/, a user unit ely-lock-<instance>-<id>.service started by `ely-lock`), so a shell crash, restart or reload never touches the lock.
// The unread count goes to $XDG_RUNTIME_DIR/ely-lock-<instance>.unread, which the lock follows while it runs.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.state
import "relock.mjs" as Relock

Scope {
    id: root

    // text() reads the file on first use (blockLoading), so the config is there for every component at creation.
    readonly property var config: configFile.text() !== "" ? JSON.parse(configFile.text()) : null
    // Tells shell instances apart across reloads (test reader).
    readonly property string instance: Math.random().toString(36).slice(2)
    readonly property int unread: NotificationState.unreadCount
    property var locks: Relock.stopped

    onUnreadChanged: unreadFile.setText(String(unread))
    Component.onCompleted: unreadFile.setText(String(unread))

    function lock(): void {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, the session is not locked");
            return;
        }
        const asked = Relock.request(locks);
        locks = asked.state;
        if (!asked.start) {
            console.info("lock: the lock screen is already starting or running");
            return;
        }
        console.info("lock: starting the lock screen");
        starter.began = false;
        starter.running = true;
    }

    // ely-lock ended with the lock screen it started, or could not start.
    function ended(started: bool, code: int): void {
        const settled = Relock.end(locks, started, code, idleMonitor.isIdle);
        locks = settled.state;
        if (!settled.start)
            return;
        console.info("lock: still idle after the unlock, starting the lock screen again");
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

        // Test reader: this shell instance, whether the ely-lock it started runs (its lock screen starting or running), and the idle monitor; the lock itself answers lock state over its own IPC.
        function state(): string {
            return JSON.stringify({
                instance: root.instance,
                running: starter.running,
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

    // ely-lock runs until its unit ends and exits 0 only when its lock screen confirmed the unlock; a lock screen already running for this Hyprland instance makes it fail at once, which is logged.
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
            if (!running && !began) {
                console.error("lock: cannot start ely-lock, the session is not locked");
                root.ended(false, -1);
            }
        }
        onExited: (code, status) => {
            if (code === 0)
                console.info("lock: the lock screen ended with an unlock");
            else
                console.warn(`lock: ely-lock exited with ${code} (${status}), not locking again`);
            root.ended(true, code);
        }
    }

    IdleMonitor {
        id: idleMonitor

        // Set once and never toggled: in Quickshell 0.3.2 a monitor whose timeout or enabled changes after creation stops reporting idle (checks/test/lock.nix).
        enabled: (root.config?.idleSeconds ?? null) !== null
        Component.onCompleted: timeout = root.config?.idleSeconds ?? 0
        onIsIdleChanged: {
            if (!isIdle) {
                console.info("lock: input resumed");
                return;
            }
            console.info("lock: idle timeout reached");
            root.lock();
        }
    }
}
