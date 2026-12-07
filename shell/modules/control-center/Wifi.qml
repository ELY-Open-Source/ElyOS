// Wi-Fi for the control center's tile (docs/design.md section 10): its state comes from NetworkManager through Quickshell.Networking; switching runs nmcli, whose exit and message say whether it worked.
import Quickshell
import Quickshell.Io
import Quickshell.Networking

Scope {
    id: root

    readonly property ObjectModel all: Networking.devices
    readonly property var devices: all.values.filter(device => device.type === DeviceType.Wifi)
    readonly property bool available: devices.length > 0
    readonly property bool on: Networking.wifiEnabled
    readonly property var network: {
        for (const device of devices) {
            const connected = device.networks.values.find(network => network.connected);
            if (connected)
                return connected;
        }
        return null;
    }
    readonly property string ssid: network?.name ?? ""
    // nmcli is running; clicks meanwhile are ignored, and the tile keeps showing NetworkManager's state.
    readonly property bool switching: switcher.running

    // The switch did not happen; detail is NetworkManager's message, "" when nmcli did not start.
    signal failed(string detail)

    function toggle(): void {
        if (!available)
            throw new Error("control-center: no Wi-Fi device to switch");
        if (switching) {
            console.info("control-center: Wi-Fi is already switching, click ignored");
            return;
        }
        switcher.on = !root.on;
        switcher.launched = false;
        console.info(`control-center: switching Wi-Fi ${switcher.on ? "on" : "off"}`);
        switcher.running = true;
    }

    Process {
        id: switcher

        property bool on: false
        property bool launched: false

        // nmcli waits at most 10 s for NetworkManager, so a hung daemon still ends the switch.
        command: ["nmcli", "--wait", "10", "radio", "wifi", on ? "on" : "off"]
        stdout: StdioCollector {
            id: out
        }
        stderr: StdioCollector {
            id: err
        }
        onStarted: launched = true
        onRunningChanged: {
            if (!running && !launched) {
                console.error("control-center: nmcli did not start, Wi-Fi not switched");
                root.failed("");
            }
        }
        onExited: exitCode => {
            if (exitCode === 0) {
                console.info(`control-center: Wi-Fi switched ${on ? "on" : "off"}`);
                return;
            }
            const detail = (err.text.trim() || out.text.trim());
            console.error(`control-center: nmcli radio wifi ${on ? "on" : "off"} exited with ${exitCode}: ${detail}`);
            root.failed(detail);
        }
    }
}
