pragma ComponentBehavior: Bound

// Holds the session lock, with a surface on every screen, from start until PAM accepts a password; then releases it and quits.
// /etc/ely/lock.json (modules/nixos/ely-desktop/lock.nix) names the PAM service and the attempt timeout; ELY_LOCK_UNREAD is the shell's unread count when it started the lock.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated

Scope {
    id: root

    // text() reads the file on first use (blockLoading), so the config is there for every component at creation.
    readonly property var config: configFile.text() !== "" ? JSON.parse(configFile.text()) : null
    readonly property int unread: Number(Quickshell.env("ELY_LOCK_UNREAD") ?? "0")
    // True once this process released the lock itself after PAM accepted a password.
    property bool releasing: false
    property list<LockSurface> surfaces: []
    // The screen that gets the card: Hyprland.focusedMonitor once Hyprland reports a focus change to this process, until then the one focused at start.
    property string startScreen: ""
    readonly property string focusedScreen: Hyprland.focusedMonitor?.name ?? startScreen

    Component.onCompleted: {
        if (config === null) {
            console.error("lock: /etc/ely/lock.json is missing, not locking");
            Qt.exit(1);
            return;
        }
        console.info(`lock: locking the session; PAM service ${config.pamService}, attempts abandoned after ${config.authTimeoutSeconds} s, ${unread} unread`);
        session.locked = true;
    }

    IpcHandler {
        target: "lock"

        // Test reader: the lock's state as this process sees it, and what the focused screen's card shows.
        function state(): string {
            const surface = root.surfaces.find(item => item.focused) ?? null;
            return JSON.stringify({
                locked: session.locked,
                secure: session.secure,
                phase: pam.phase,
                failure: pam.failure,
                surfaces: root.surfaces.length,
                // Which screen each surface is on as Hyprland names it, and the one that gets the card.
                screens: root.surfaces.map(item => item.monitorName),
                focusedScreen: root.focusedScreen,
                unread: root.unread,
                card: surface === null ? null : surface.authCard.snapshot()
            });
        }
    }

    FileView {
        id: configFile

        path: "/etc/ely/lock.json"
        blockLoading: true
        printErrors: true
    }

    Auth {
        id: pam

        pamService: root.config?.pamService ?? ""
        timeoutSeconds: root.config?.authTimeoutSeconds ?? 0
        reapCommand: root.config?.reapCommand ?? ""
        onAccepted: release.restart()
    }

    // The surfaces fade out over motion.duration.handoff, then the lock is released.
    Timer {
        id: release

        interval: Theme.motion.duration.handoff
        onTriggered: {
            console.info("lock: unlocking the session");
            root.releasing = true;
            session.locked = false;
        }
    }

    WlSessionLock {
        id: session

        onSecureChanged: {
            console.info(`lock: compositor lock ${secure ? "confirmed" : "released"}`);
            if (secure)
                return;
            if (root.releasing) {
                unlocked.running = true;
                return;
            }
            console.error("lock: the compositor ended the session lock");
            Qt.exit(1);
        }
        onLockedChanged: {
            if (!locked && !root.releasing) {
                console.error("lock: the compositor refused the session lock");
                Qt.exit(1);
            }
        }

        LockSurface {
            auth: pam
            unread: root.unread
            focusedScreen: root.focusedScreen
            Component.onCompleted: root.surfaces.push(this)
            Component.onDestruction: root.surfaces = root.surfaces.filter(item => item !== this)
        }
    }

    Process {
        running: true
        command: ["hyprctl", "-j", "monitors"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.startScreen = JSON.parse(text).find(monitor => monitor.focused)?.name ?? "";
                console.info(`lock: the card goes on ${root.startScreen}`);
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl monitors exited with ${code} (${status})`);
        }
    }

    // Quits only once Hyprland reports the session unlocked: a lock client that exits before its unlock reaches the compositor leaves the session locked for good.
    Process {
        id: unlocked

        property string answer: ""

        command: ["hyprctl", "locked"]
        stdout: StdioCollector {
            onStreamFinished: {
                unlocked.answer = text.trim();
                if (unlocked.answer === "false") {
                    console.info("lock: the session is unlocked, exiting");
                    Qt.quit();
                }
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl locked exited with ${code} (${status})`);
            if (answer !== "false") {
                console.warn(`lock: hyprctl locked answered "${answer}" after the unlock, asking again`);
                running = true;
            }
        }
    }
}
