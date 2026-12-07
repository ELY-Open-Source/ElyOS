// The backlight for the control center's brightness row (docs/design.md section 10): the first device in /sys/class/backlight, set through logind so no root is needed; none means the row shows as unavailable.
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell.Io
import "brightness.mjs" as Writes

Item {
    id: root

    readonly property string device: devices.status === FolderListModel.Ready && devices.count > 0 ? devices.get(0, "fileName") : ""
    readonly property int maximum: device === "" ? 0 : parseInt(maximumFile.text())
    readonly property bool available: maximum > 0
    readonly property real percent: available ? parseInt(currentFile.text()) / maximum * 100 : 0
    // A drag sets faster than logind answers: one call runs, the latest write waits, each bound to its backlight (brightness.mjs).
    property var writes: Writes.idle

    // Reads the level again: the brightness keys change it without sysfs telling anyone.
    function reload(): void {
        if (device !== "")
            currentFile.reload();
    }

    function set(percent: real): void {
        if (!available)
            throw new Error("control-center: no backlight to set");
        const asked = Writes.request(writes, {
            device: device,
            level: Math.round(percent / 100 * maximum)
        });
        writes = asked.queue;
        if (asked.start !== null)
            setter.send(asked.start);
    }

    // The running call ended; a call that did not start drops what waits, and the row shows the level the backlight has.
    function settle(started: bool): void {
        const settled = Writes.settle(writes, device, started);
        writes = settled.queue;
        if (settled.start !== null)
            setter.send(settled.start);
        else
            reload();
    }

    FolderListModel {
        id: devices

        folder: "file:///sys/class/backlight"
        showFiles: false
        showDotAndDotDot: false
        sortField: FolderListModel.Name
    }

    FileView {
        id: maximumFile

        path: root.device === "" ? "" : `/sys/class/backlight/${root.device}/max_brightness`
        blockLoading: true
    }

    FileView {
        id: currentFile

        path: root.device === "" ? "" : `/sys/class/backlight/${root.device}/brightness`
        blockLoading: true
    }

    Process {
        id: setter

        property var current: null
        property bool launched: false

        function send(next: var): void {
            current = next;
            launched = false;
            command = ["busctl", "call", "--", "org.freedesktop.login1", "/org/freedesktop/login1/session/auto", "org.freedesktop.login1.Session", "SetBrightness", "ssu", "backlight", next.device, String(next.level)];
            running = true;
        }

        stderr: StdioCollector {
            id: setterErr
        }
        onStarted: launched = true
        // Quickshell reports a command that could not start only through running.
        onRunningChanged: {
            if (!running && !launched) {
                console.error(`control-center: busctl did not start, brightness of ${current.device} not set to ${current.level}`);
                root.settle(false);
            }
        }
        onExited: exitCode => {
            if (exitCode !== 0)
                console.error(`control-center: setting the brightness of ${current.device} to ${current.level} failed with ${exitCode}: ${setterErr.text.trim()}`);
            root.settle(true);
        }
    }
}
