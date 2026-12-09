pragma ComponentBehavior: Bound

// The status capsule and control-center entry of docs/design.md section 7: network, DND (only when on), volume and battery (only with a battery) icons; each icon's text is for its popout.
import QtQuick
import Quickshell
import Quickshell.Networking
import Quickshell.Services.Pipewire
import Quickshell.Services.UPower
import Ely.Generated
import qs
import qs.state
import "format.mjs" as Format
import "wheel.mjs" as Wheel

BarButton {
    id: status

    readonly property Item volumeItem: volumeIcon
    readonly property Item networkItem: networkIcon
    readonly property Item dndItem: dndIcon
    readonly property ObjectModel devices: Networking.devices
    // Wired wins over Wi-Fi when both are connected.
    readonly property var wired: devices.values.find(device => device.type === DeviceType.Wired && device.connected) ?? null
    readonly property var wifi: devices.values.find(device => device.type === DeviceType.Wifi && device.connected) ?? null
    readonly property var wifiNetwork: wifi?.networks.values.find(network => network.connected) ?? null
    readonly property string networkKind: wired !== null ? "wired" : wifi !== null ? "wifi" : "none"
    readonly property int wifiStrength: Math.round((wifiNetwork?.signalStrength ?? 0) * 100)
    readonly property string networkGlyph: networkKind === "wired" ? "lan" : networkKind === "wifi" ? ["signal_wifi_0_bar", "network_wifi_1_bar", "network_wifi_2_bar", "network_wifi_3_bar", "signal_wifi_4_bar"][Math.round(wifiStrength / 25)] : "wifi_off"
    readonly property string networkTooltip: networkKind === "wired" ? Strings.text("bar.network.ethernet.tooltip") : networkKind === "wifi" ? Format.fill(Strings.text("bar.network.wifi.tooltip"), {
        ssid: wifiNetwork?.name ?? "",
        strength: wifiStrength
    }) : Strings.text("bar.network.disconnected.tooltip")

    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property bool muted: audioReady && sink.audio.muted
    readonly property int volumePercent: audioReady ? Math.round(sink.audio.volume * 100) : 0
    readonly property string volumeGlyph: !audioReady || muted ? "volume_off" : volumePercent === 0 ? "volume_mute" : volumePercent <= 50 ? "volume_down" : "volume_up"
    readonly property string volumeTooltip: muted ? Strings.text("bar.volume.muted.tooltip") : Format.fill(Strings.text("bar.volume.tooltip"), {
        percent: volumePercent
    })

    readonly property UPowerDevice battery: UPower.displayDevice
    readonly property bool hasBattery: battery.ready && battery.isLaptopBattery && battery.isPresent
    readonly property bool charging: battery.state === UPowerDeviceState.Charging
    readonly property int batteryPercent: Math.round(battery.percentage * 100)
    // Seven steps: battery_0_bar … battery_6_bar, then battery_full.
    readonly property string batteryGlyph: charging ? "battery_charging_full" : batteryPercent >= 100 ? "battery_full" : `battery_${Math.floor(battery.percentage * 7)}_bar`
    readonly property string batteryTooltip: Format.fill(Strings.text(charging ? "bar.battery.charging.tooltip" : "bar.battery.tooltip"), {
        percent: batteryPercent
    })

    // Test reader: what the status area shows.
    function snapshot(): var {
        return {
            network: {
                kind: networkKind,
                glyph: networkIcon.glyph,
                tooltip: networkTooltip
            },
            dnd: dndIcon.visible,
            volume: {
                ready: audioReady,
                percent: volumePercent,
                muted: muted,
                glyph: volumeIcon.glyph,
                tooltip: volumeTooltip
            },
            battery: {
                visible: batteryIcon.visible,
                glyph: batteryIcon.glyph
            }
        };
    }

    function stepVolume(direction: int): void {
        if (!audioReady) {
            console.warn("bar: no default audio sink, volume scroll ignored");
            return;
        }
        // ±5% per wheel step, like the volume keys (docs/design.md section 2.2).
        sink.audio.volume = Math.max(0, Math.min(1, (volumePercent + direction * 5) / 100));
    }

    // The pointer entered (on) or left the icon of key: "network", "dnd", "volume" or "battery".
    signal pointed(string key, Item icon, bool on)

    active: PanelState.controlCenterOpen
    rest: Theme.color.surface
    spacing: Theme.space.sm

    PwObjectTracker {
        objects: [status.sink]
    }

    Icon {
        id: networkIcon

        glyph: status.networkGlyph
        color: status.networkKind === "none" ? Theme.color.fgSubtle : Theme.color.fg

        HoverHandler {
            onHoveredChanged: status.pointed("network", networkIcon, hovered)
        }
    }

    Icon {
        id: dndIcon

        visible: NotificationState.dnd
        glyph: "notifications_off"

        HoverHandler {
            onHoveredChanged: status.pointed("dnd", dndIcon, hovered)
        }
    }

    Icon {
        id: volumeIcon

        glyph: status.volumeGlyph
        opacity: status.audioReady ? 1 : Theme.opacity.disabled

        HoverHandler {
            onHoveredChanged: status.pointed("volume", volumeIcon, hovered)
        }

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                const step = Wheel.wheelStep(event.angleDelta.y, event.pixelDelta.y);
                if (step !== 0)
                    status.stepVolume(step);
            }
        }
    }

    Icon {
        id: batteryIcon

        visible: status.hasBattery
        glyph: status.batteryGlyph
        // At or below 10% and not charging (docs/design.md section 7).
        color: !status.charging && status.batteryPercent <= 10 ? Theme.color.danger : Theme.color.fg

        HoverHandler {
            onHoveredChanged: status.pointed("battery", batteryIcon, hovered)
        }
    }
}
