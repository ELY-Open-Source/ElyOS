// The backlight for the control center's brightness row (docs/design.md section 10): the first device in /sys/class/backlight, set through logind so no root is needed; none means the row shows as unavailable.
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell.Io

Item {
    id: root

    readonly property string device: devices.status === FolderListModel.Ready && devices.count > 0 ? devices.get(0, "fileName") : ""
    readonly property int maximum: device === "" ? 0 : parseInt(maximumFile.text())
    readonly property bool available: maximum > 0
    readonly property real percent: available ? parseInt(currentFile.text()) / maximum * 100 : 0

    // Reads the level again: the brightness keys change it without sysfs telling anyone.
    function reload(): void {
        if (device !== "")
            currentFile.reload();
    }

    // A drag sets faster than logind answers: only the latest level waits for the running call.
    function set(percent: real): void {
        if (!available)
            throw new Error("control-center: no backlight to set");
        setter.wanted = Math.round(percent / 100 * maximum);
        if (!setter.running)
            setter.send();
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

        property int wanted: -1
        property int sent: -1

        function send(): void {
            sent = wanted;
            command = ["busctl", "call", "--", "org.freedesktop.login1", "/org/freedesktop/login1/session/auto", "org.freedesktop.login1.Session", "SetBrightness", "ssu", "backlight", root.device, String(sent)];
            running = true;
        }

        stderr: StdioCollector {
            id: setterErr
        }
        onExited: exitCode => {
            if (exitCode !== 0)
                console.error(`control-center: setting the brightness of ${root.device} failed with ${exitCode}: ${setterErr.text.trim()}`);
            if (wanted !== sent)
                send();
            else
                root.reload();
        }
    }
}
