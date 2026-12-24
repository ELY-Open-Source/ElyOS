// The shell's side of the lock screen (docs/design.md section 5): lock lock over IPC (SUPER+L) and the idle timeout start it, and an unlock with no input since the idle timeout starts it again (relock.mjs).
// The lock screen is a process of its own (lock/, a user unit ely-lock-<instance>-<id>.service started by `ely-lock`), so a shell crash, restart or reload never touches the lock; a shell that starts while one runs waits for it as if it had started it (adopt-lock.sh).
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
    readonly property var idleSeconds: config?.idleSeconds ?? null
    readonly property IdleMonitor idleMonitor: monitors.instances[0] as IdleMonitor
    readonly property bool idle: idleMonitor?.isIdle ?? false
    property var locks: Relock.stopped

    onUnreadChanged: unreadFile.setText(String(unread))
    onIdleChanged: {
        if (!hinter.running) {
            hinter.idle = idle;
            hinter.running = true;
        }
        if (!idle) {
            console.info("lock: input resumed");
            return;
        }
        console.info("lock: idle timeout reached");
        lock();
    }
    Component.onCompleted: {
        unreadFile.setText(String(unread));
        // A new shell's monitor is not idle, or off, so a hint an earlier shell left is reset (TASKS.md D68 (4)).
        hinter.running = true;
        if (config !== null)
            adopter.running = true;
    }

    function lock(): void {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, the session is not locked");
            return;
        }
        if (adopter.checking) {
            console.info("lock: looking for a lock screen from before this shell first");
            adopter.pending = true;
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
        const settled = Relock.end(locks, started, code, idle);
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
                running: starter.running || adopter.adopted,
                // enabled reads back whether the compositor's idle notification exists.
                idle: {
                    enabled: root.idleMonitor?.enabled ?? false,
                    timeout: root.idleMonitor?.timeout ?? 0,
                    isIdle: root.idle
                }
            });
        }
    }

    Connections {
        target: SettingsState

        function onApplied(): void {
            configFile.reload();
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

    // A lock screen of this Hyprland instance that runs from before this shell, which a restart or reload of the shell left behind; a lock asked for before the search ends waits for it (pending).
    Process {
        id: adopter

        property bool began: false
        property bool checking: true
        property bool pending: false
        property bool adopted: false

        function checked(): void {
            checking = false;
            if (!pending)
                return;
            pending = false;
            if (adopted)
                console.info("lock: the lock screen from before this shell covers the lock asked for meanwhile");
            else
                root.lock();
        }

        command: ["sh", Quickshell.shellPath("modules/lock/adopt-lock.sh"), String(root.config?.unlockedExitCode)]
        stdout: SplitParser {
            onRead: unit => {
                console.info(`lock: ${unit} runs from before this shell, waiting for it to end`);
                root.locks = Relock.request(root.locks).state;
                adopter.adopted = true;
                adopter.checked();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim() !== "")
                    console.warn(`lock: adopt-lock.sh: ${text.trim()}`);
            }
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began) {
                console.error("lock: cannot start adopt-lock.sh, a lock screen from before this shell is not waited for");
                checked();
            }
        }
        onExited: (code, status) => {
            if (!adopted) {
                if (code !== 3)
                    console.error(`lock: adopt-lock.sh exited with ${code} (${status})`);
                checked();
                return;
            }
            adopted = false;
            if (code === 0)
                console.info("lock: the lock screen ended with an unlock");
            else
                console.warn(`lock: the lock screen from before this shell ended without an unlock (${code}, ${status}), not locking again`);
            root.ended(true, code);
        }
    }

    // logind's idle hint of this session follows the idle monitor; elyd trains L4 only while every session is idle (TASKS.md D68 (4)).
    Process {
        id: hinter

        property bool idle: false
        property bool began: false

        command: ["busctl", "--system", "call", "org.freedesktop.login1", "/org/freedesktop/login1/session/auto", "org.freedesktop.login1.Session", "SetIdleHint", "b", String(idle)]
        stderr: StdioCollector {
            onStreamFinished: {
                if (text !== "")
                    console.error(`idle: SetIdleHint: ${text.trim()}`);
            }
        }
        onStarted: {
            began = true;
            console.info(`idle: setting logind's idle hint to ${idle}`);
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`idle: busctl exited with ${code} (${status})`);
        }
        onRunningChanged: {
            if (running)
                return;
            if (!began)
                console.error("idle: cannot start busctl");
            began = false;
            if (idle === root.idle)
                return;
            idle = root.idle;
            running = true;
        }
    }

    // A monitor for each timeout, none without one: in Quickshell 0.3.2 a monitor whose timeout or enabled changes after creation stops reporting idle or reports it at once (checks/test/lock.nix, checks/test/settings.nix).
    Variants {
        id: monitors

        model: root.idleSeconds === null ? [] : [root.idleSeconds]

        IdleMonitor {
            required property int modelData

            timeout: modelData
        }
    }
}
