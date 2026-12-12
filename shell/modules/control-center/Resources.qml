// CPU, memory and storage in use, and the battery, for the control center's rings and gauges (docs/design.md section 10): read every motion.duration.resourcePoll while polling; a reading that fails is logged and its value is null.
import QtQuick
import Quickshell.Io
import Quickshell.Services.UPower
import Ely.Generated
import "resources.mjs" as Readings

Item {
    id: root

    property bool polling: false
    // Percent, or null until read or after a failed read; the cpu needs two samples.
    property var cpu: null
    property var memory: null
    property var storage: null
    // How many polls ran, for the test reader.
    property int polls: 0
    property var cpuLast: null
    readonly property UPowerDevice battery: UPower.displayDevice
    readonly property bool hasBattery: battery.ready && battery.isLaptopBattery && battery.isPresent
    readonly property var batteryPercent: hasBattery ? battery.percentage * 100 : null

    // Runs one reading and logs its error; the reading's value is null after an error.
    function read(name: string, reading: var): var {
        try {
            return reading();
        } catch (error) {
            console.error(`control-center: ${name} not read: ${error.message}`);
            return null;
        }
    }

    function poll(): void {
        polls += 1;
        statFile.reload();
        meminfoFile.reload();
        const sample = read("cpu", () => Readings.cpuSample(statFile.text()));
        cpu = sample !== null && cpuLast !== null ? read("cpu", () => Readings.cpuPercent(cpuLast, sample)) : null;
        cpuLast = sample;
        memory = read("memory", () => Readings.memoryPercent(meminfoFile.text()));
        df.running = true;
    }

    onPollingChanged: {
        cpuLast = null;
        cpu = null;
        if (polling)
            poll();
    }

    Timer {
        interval: Theme.motion.duration.resourcePoll
        repeat: true
        running: root.polling
        onTriggered: root.poll()
    }

    FileView {
        id: statFile

        path: "/proc/stat"
        // Read by poll() only, never before the control center opens; text() after reload() reads the file then and there, every time (blockLoading would block the first read only).
        preload: false
        blockAllReads: true
        onLoadFailed: error => console.error(`control-center: /proc/stat not read: ${FileViewError.toString(error)}`)
    }

    FileView {
        id: meminfoFile

        path: "/proc/meminfo"
        preload: false
        blockAllReads: true
        onLoadFailed: error => console.error(`control-center: /proc/meminfo not read: ${FileViewError.toString(error)}`)
    }

    Process {
        id: df

        property bool launched: false

        command: ["df", "-P", "/"]
        stdout: StdioCollector {
            id: dfOut
        }
        stderr: StdioCollector {
            id: dfErr
        }
        onStarted: launched = true
        // Quickshell reports a command that could not start only through running.
        onRunningChanged: {
            if (running)
                return;
            if (!launched) {
                console.error("control-center: df did not start, storage not read");
                root.storage = null;
            }
            launched = false;
        }
        onExited: exitCode => {
            if (exitCode !== 0) {
                console.error(`control-center: df -P / exited with ${exitCode}: ${dfErr.text.trim()}`);
                root.storage = null;
                return;
            }
            root.storage = root.read("storage", () => Readings.storagePercent(dfOut.text));
        }
    }
}
