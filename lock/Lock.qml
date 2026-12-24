pragma ComponentBehavior: Bound

// Holds the session lock, with a surface on every screen, from start until PAM accepts a password; then releases it and quits.
// /etc/ely/lock.json (modules/nixos/ely-desktop/lock.nix) names the PAM service and the attempt timeout; the shell keeps its unread count in $XDG_RUNTIME_DIR/ely-lock-<instance>.unread.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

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

    // Releases the lock once PAM has accepted a password and every surface left has faded; a removed screen's surface no longer counts.
    function release(): void {
        if (releasing || pam.phase !== "unlocking" || !surfaces.every(item => item.faded))
            return;
        console.info("lock: unlocking the session");
        releasing = true;
        session.locked = false;
    }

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
                card: surface === null ? null : surface.snapshot()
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
        anyPassword: root.config?.anyPassword ?? false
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
            secure: session.secure
            onFadedChanged: root.release()
            Component.onCompleted: root.surfaces.push(this)
            Component.onDestruction: {
                console.info(`lock: the surface on ${monitorName} is gone`);
                root.surfaces = root.surfaces.filter(item => item !== this);
                root.release();
            }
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
                console.info("lock: the session is unlocked, exiting");
                // ely-lock (modules/nixos/ely-desktop/lock.nix) takes only this status as an unlock.
                Qt.exit(root.config.unlockedExitCode);
            } else if (answer !== "true") {
                giveUp(`hyprctl locked answered "${answer}"`);
            } else {
                ask();
            }
        }
    }
}
