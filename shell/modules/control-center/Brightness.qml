// The backlight for the control center's brightness row (docs/design.md section 10): the first device in /sys/class/backlight, set through logind so no root is needed.
// The backlight is in use only once its max_brightness is read; until then, and with no device, the row shows as unavailable.
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell.Io
import "brightness.mjs" as Writes

Item {
    id: root

    // Rises with every change of the device list; FolderListModel reports a same-name replacement as dataChanged.
    property int generation: 0
    // The first device of this generation, whose maximum is being read; "" for none.
    property string candidate: ""
    // { generation, device, maximum } once the candidate's maximum is read, else null (brightness.mjs).
    property var backlight: null
    readonly property bool available: backlight !== null
    readonly property real percent: available ? parseInt(currentFile.text()) / backlight.maximum * 100 : 0
    // A drag sets faster than logind answers: one call runs and the latest write waits (brightness.mjs).
    property var writes: Writes.idle

    // Reads the level again: the brightness keys change it without sysfs telling anyone.
    function reload(): void {
        if (available)
            currentFile.reload();
    }

    // The device list changed: a new generation, with no backlight until the first device's maximum is read again.
    function rescan(): void {
        generation++;
        backlight = null;
        candidate = devices.status === FolderListModel.Ready && devices.count > 0 ? devices.get(0, "fileName") : "";
        console.info(`control-center: backlight generation ${generation}: ${candidate === "" ? "no device" : candidate}`);
        // Clearing the path drops a read in flight, so the next one starts after the change.
        maximumFile.path = "";
        maximumFile.path = candidate === "" ? "" : `/sys/class/backlight/${candidate}/max_brightness`;
    }

    function set(percent: real): void {
        const asked = Writes.request(writes, backlight, percent);
        writes = asked.queue;
        if (asked.start !== null)
            setter.send(asked.start);
    }

    // The running call ended; a call that did not start drops what waits, and the row shows the level the backlight has.
    function settle(started: bool): void {
        const settled = Writes.settle(writes, backlight, started);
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
        onStatusChanged: root.rescan()
        onCountChanged: root.rescan()
        onDataChanged: root.rescan()
    }

    FileView {
        id: maximumFile

        onLoaded: {
            // Only the read of this generation's candidate counts.
            if (root.candidate === "" || maximumFile.__path !== `/sys/class/backlight/${root.candidate}/max_brightness`)
                return;
            const maximum = parseInt(maximumFile.text());
            if (!(maximum > 0)) {
                console.error(`control-center: ${maximumFile.__path} holds no positive maximum: ${maximumFile.text().trim()}`);
                return;
            }
            root.backlight = {
                generation: root.generation,
                device: root.candidate,
                maximum: maximum
            };
        }
        onLoadFailed: error => console.error(`control-center: reading ${maximumFile.__path} failed: ${FileViewError.toString(error)}`)
    }

    FileView {
        id: currentFile

        path: root.backlight === null ? "" : `/sys/class/backlight/${root.backlight.device}/brightness`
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
