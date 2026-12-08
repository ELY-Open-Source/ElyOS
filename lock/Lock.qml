pragma ComponentBehavior: Bound

// Holds the session lock, with a surface on every screen, from start until PAM accepts a password; then releases it and quits.
// /etc/ely/lock.json (modules/nixos/ely-desktop/lock.nix) names the PAM service and the attempt timeout; the shell keeps its unread count in $XDG_RUNTIME_DIR/ely-lock-<instance>.unread.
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
    readonly property int unread: Number.parseInt(unreadFile.text()) || 0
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
        id: unreadFile

        path: `${Quickshell.env("XDG_RUNTIME_DIR")}/ely-lock-${Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")}.unread`
        blockLoading: true
        watchChanges: true
        printErrors: true
        onFileChanged: reload()
        onLoadFailed: error => console.error(`lock: cannot read the unread count from ${path}: ${FileViewError.toString(error)}`)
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
                unlocked.ask();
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
        property bool began: false

        running: true
        command: ["hyprctl", "-j", "monitors"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.startScreen = JSON.parse(text).find(monitor => monitor.focused)?.name ?? "";
                console.info(`lock: the card goes on ${root.startScreen}`);
            }
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                console.error("lock: cannot start hyprctl monitors");
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl monitors exited with ${code} (${status})`);
        }
    }

    // ely-lock (modules/nixos/ely-desktop/lock.nix) takes this file, written once Hyprland reports the unlock, as the only sign of one.
    FileView {
        id: confirmedFile

        path: Quickshell.env("ELY_LOCK_CONFIRMED") ?? ""
        preload: false
        printErrors: true
        onSaved: Qt.quit()
        onSaveFailed: error => unlocked.giveUp(`cannot write ${path}: ${FileViewError.toString(error)}`)
    }

    // Quits only once Hyprland reports the session unlocked: a lock client that exits before its unlock reaches the compositor leaves the session locked for good.
    // "true" (not yet confirmed) is asked again; a failed query or any other answer exits with an error.
    Process {
        id: unlocked

        property string answer: ""
        property bool began: false

        function ask(): void {
            began = false;
            running = true;
        }

        function giveUp(why: string): void {
            console.error(`lock: cannot confirm the unlock: ${why}`);
            Qt.exit(1);
        }

        command: ["hyprctl", "locked"]
        stdout: StdioCollector {
            onStreamFinished: unlocked.answer = text.trim()
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                giveUp("cannot start hyprctl locked");
        }
        onExited: (code, status) => {
            if (code !== 0) {
                giveUp(`hyprctl locked exited with ${code} (${status})`);
            } else if (answer === "false") {
                if (confirmedFile.path === "") {
                    giveUp("ELY_LOCK_CONFIRMED is not set");
                    return;
                }
                console.info("lock: the session is unlocked, exiting");
                confirmedFile.setText("unlocked\n");
            } else if (answer !== "true") {
                giveUp(`hyprctl locked answered "${answer}"`);
            } else {
                ask();
            }
        }
    }
}
