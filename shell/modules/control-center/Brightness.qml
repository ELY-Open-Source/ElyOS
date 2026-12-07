// The backlight for the control center's brightness row (docs/design.md section 10): the first device in /sys/class/backlight, shown from its files; none, or an unreadable maximum, shows the row as unavailable.
// Writes are percents run through set-brightness.sh, which finds the backlight and its maximum itself when it runs: sysfs does not report a backlight replaced under the same name, so nothing read here goes into a write.
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io
import "brightness.mjs" as Writes

Item {
    id: root

    // The first backlight in byte order, as set-brightness.sh picks it; "" for none.
    property string device: ""
    readonly property real maximum: device === "" ? 0 : parseInt(maximumFile.text())
    readonly property bool available: maximum > 0
    readonly property real percent: available ? parseInt(currentFile.text()) / maximum * 100 : 0
    // A drag sets faster than logind answers: one call runs and the latest percent waits (brightness.mjs).
    property var writes: Writes.idle

    // Reads the maximum and level again: the brightness keys and a backlight replaced under the same name change them without sysfs telling anyone.
    function reload(): void {
        if (device === "")
            return;
        maximumFile.reload();
        currentFile.reload();
    }

    function list(): void {
        let first = "";
        for (let index = 0; index < devices.count; index++) {
            const name = devices.get(index, "fileName");
            if (first === "" || name < first)
                first = name;
        }
        device = first;
        console.info(`control-center: backlight devices: ${first === "" ? "none" : first}`);
        // The same name may now be another device, so its files are read again.
        reload();
    }

    function set(percent: real): void {
        if (!available)
            throw new Error("control-center: no backlight to set");
        const asked = Writes.request(writes, Math.round(percent));
        writes = asked.queue;
        if (asked.start !== null)
            setter.send(asked.start);
    }

    // The running call ended; a call that did not start drops what waits. Either way the row reads the backlight again.
    function settle(started: bool): void {
        const settled = Writes.settle(writes, started);
        writes = settled.queue;
        if (settled.start !== null)
            setter.send(settled.start);
        reload();
    }

    FolderListModel {
        id: devices

        folder: "file:///sys/class/backlight"
        showFiles: false
        showDotAndDotDot: false
        sortField: FolderListModel.Unsorted
        onStatusChanged: root.list()
        onCountChanged: root.list()
        onDataChanged: root.list()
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

        property int percent: 0
        property bool launched: false

        function send(next: int): void {
            percent = next;
            launched = false;
            command = [Quickshell.shellPath("modules/control-center/set-brightness.sh"), String(next)];
            running = true;
        }

        stderr: StdioCollector {
            id: setterErr
        }
        onStarted: launched = true
        // Quickshell reports a command that could not start only through running.
        onRunningChanged: {
            if (!running && !launched) {
                console.error(`control-center: set-brightness.sh did not start, brightness not set to ${percent}%`);
                root.settle(false);
            }
        }
        onExited: exitCode => {
            if (exitCode !== 0)
                console.error(`control-center: set-brightness.sh ${percent} exited with ${exitCode}: ${setterErr.text.trim()}`);
            root.settle(true);
        }
    }
}
