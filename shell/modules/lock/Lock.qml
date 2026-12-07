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

    function lock(): void {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, the session is not locked");
            return;
        }
        if (session.locked)
            return;
        console.info("lock: locking the session");
        pam.reset();
        session.locked = true;
    }

    IpcHandler {
        target: "lock"

        function lock(): void {
            root.lock();
        }

        // Test reader: the lock's state as the shell sees it, and what the focused screen's card shows.
        function state(): string {
            const surface = root.surfaces.find(item => item.focused) ?? null;
            return JSON.stringify({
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
        onLoaded: console.info(`lock: PAM service ${root.config.pamService}, idle lock after ${root.config.idleSeconds ?? "never"} s`)
    }

    Auth {
        id: pam

        pamService: root.config?.pamService ?? ""
        onAccepted: release.restart()
    }

    // The surfaces fade out over motion.duration.handoff, then the lock is released.
    Timer {
        id: release

        interval: Theme.motion.duration.handoff
        onTriggered: {
            console.info("lock: unlocking the session");
            session.locked = false;
            pam.reset();
        }
    }

    WlSessionLock {
        id: session

        onSecureChanged: console.info(`lock: compositor lock ${secure ? "confirmed" : "released"}`)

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
    Process {
        running: true
        command: ["hyprctl", "locked"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "true") {
                    console.warn("lock: the session is still locked from a previous shell, locking again");
                    root.lock();
                }
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl locked exited with ${code} (${status})`);
        }
    }
}
