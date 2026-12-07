pragma ComponentBehavior: Bound

// The lock screen (docs/design.md section 5): an ext-session-lock surface on every screen, unlocked only by PAM.
// /etc/ely/lock.json (modules/nixos/ely-desktop/lock.nix) names the PAM service and the idle timeout; without it the shell does not lock.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated

Scope {
    id: root

    // text() reads the file on first use (blockLoading), so the config is there for every component at creation.
    readonly property var config: configFile.text() !== "" ? JSON.parse(configFile.text()) : null
    // Tells shell instances apart across reloads (test reader).
    readonly property string instance: Math.random().toString(36).slice(2)
    // True while Hyprland's misc:allow_session_lock_restore is on for this shell to take a dead shell's lock over.
    property bool restoring: false

    function lock(): void {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, the session is not locked");
            return;
        }
        if (session.locked)
            return;
        console.info("lock: locking the session");
        pam.reset();
        persist.locked = true;
    }

    function setRestore(process: Process, on: bool): void {
        process.command = ["hyprctl", "-i", "0", "eval", `hl.config({ misc = { allow_session_lock_restore = ${on} } })`];
        process.running = true;
    }

    function endRestore(why: string): void {
        if (!restoring)
            return;
        restoring = false;
        console.info(`lock: ${why}, closing the lock restore window`);
        setRestore(restoreOff, false);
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

        // Test reader: the lock's state as the shell sees it, and what the focused screen's card shows.
        function state(): string {
            const surface = root.surfaces.find(item => item.focused) ?? null;
            return JSON.stringify({
                instance: root.instance,
                locked: session.locked,
                secure: session.secure,
                phase: pam.phase,
                surfaces: root.surfaces.length,
                // enabled reads back whether the compositor's idle notification exists.
                idle: {
                    enabled: idleMonitor.enabled,
                    timeout: idleMonitor.timeout,
                    isIdle: idleMonitor.isIdle
                },
                card: surface === null ? null : surface.authCard.snapshot()
            });
        }
    }

    property list<LockSurface> surfaces: []

    FileView {
        id: configFile

        path: "/etc/ely/lock.json"
        blockLoading: true
        printErrors: true
        // Fires inside root.config's first evaluation, so it reads the text itself.
        onLoaded: {
            const loaded = JSON.parse(text());
            console.info(`lock: PAM service ${loaded.pamService}, idle lock after ${loaded.idleSeconds ?? "never"} s, attempts abandoned after ${loaded.authTimeoutSeconds} s`);
        }
    }

    Auth {
        id: pam

        pamService: root.config?.pamService ?? ""
        timeoutSeconds: root.config?.authTimeoutSeconds ?? 0
        onAccepted: release.restart()
    }

    // The surfaces fade out over motion.duration.handoff, then the lock is released.
    Timer {
        id: release

        interval: Theme.motion.duration.handoff
        onTriggered: {
            console.info("lock: unlocking the session");
            persist.locked = false;
            pam.reset();
        }
    }

    // Carried over a config reload before the lock below takes the old one over, so a reload never unlocks.
    PersistentProperties {
        id: persist

        reloadableId: "ely-lock-state"

        property bool locked: false
    }

    WlSessionLock {
        id: session

        reloadableId: "ely-lock-session"
        locked: persist.locked
        onSecureChanged: {
            console.info(`lock: compositor lock ${secure ? "confirmed" : "released"}`);
            if (secure)
                root.endRestore("the compositor confirmed the lock");
        }
        onLockedChanged: {
            if (locked)
                return;
            root.endRestore("the lock was not taken");
            if (persist.locked) {
                console.error("lock: the compositor ended the session lock");
                persist.locked = false;
            }
        }

        LockSurface {
            auth: pam
            Component.onCompleted: root.surfaces.push(this)
            Component.onDestruction: root.surfaces = root.surfaces.filter(item => item !== this)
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

    // A shell started while the compositor is still locked (the previous shell died while locked) takes the lock over again.
    // Hyprland refuses a second lock unless misc:allow_session_lock_restore is on, so it is on only from here until the new lock is confirmed or fails.
    Process {
        running: true
        command: ["hyprctl", "-i", "0", "locked"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() !== "true" || session.locked)
                    return;
                if (root.config === null) {
                    root.lock();
                    return;
                }
                console.warn("lock: the session is still locked from a previous shell, opening the lock restore window");
                root.restoring = true;
                root.setRestore(restoreOn, true);
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl locked exited with ${code} (${status})`);
        }
    }

    Process {
        id: restoreOn

        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "ok") {
                    root.lock();
                    return;
                }
                console.error(`lock: enabling misc:allow_session_lock_restore answered: ${text.trim()}`);
                root.endRestore("enabling failed");
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: enabling misc:allow_session_lock_restore exited with ${code} (${status})`);
        }
    }

    Process {
        id: restoreOff

        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "ok")
                    console.info("lock: lock restore window closed");
                else
                    console.error(`lock: disabling misc:allow_session_lock_restore answered: ${text.trim()}`);
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: disabling misc:allow_session_lock_restore exited with ${code} (${status})`);
        }
    }
}
