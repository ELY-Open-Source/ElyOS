pragma ComponentBehavior: Bound

// The control center (docs/design.md section 10): a drawer at the right under the bar with the Wi-Fi, Bluetooth and DND tiles and the volume and brightness sliders, and the control-center IPC target.
// It provides PanelState.controlCenterOpen and closes when the AI panel opens (section 2.1). Clicking outside it or Esc closes it; while it leaves it takes no input.
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import "../bar/format.mjs" as Format

Scope {
    id: root

    // The drawer is on screen: open, or playing its exit.
    property bool shown: false
    property ShellScreen screen: null
    // The error bar's text; "" hides it.
    property string error: ""
    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property bool muted: audioReady && sink.audio.muted
    readonly property real volume: audioReady ? sink.audio.volume * 100 : 0
    readonly property ObjectModel adapters: Bluetooth.adapters
    // Bluetooth.defaultAdapter is the first adapter; its type is not exposed to QML tooling, so it is read from the list.
    readonly property var adapter: adapters.values[0] ?? null

    function focusedScreen(): ShellScreen {
        const name = Hyprland.focusedMonitor?.name;
        for (const screen of Quickshell.screens) {
            if (screen.name === name)
                return screen;
        }
        return null;
    }

    function setOpen(open: bool): void {
        if (open === PanelState.controlCenterOpen)
            return;
        console.info(`control-center: ${open ? "opening" : "closing"}`);
        PanelState.controlCenterOpen = open;
    }

    function showError(text: string): void {
        root.error = text;
        errorHold.restart();
    }

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen) {
                root.screen = root.focusedScreen();
                root.shown = true;
                brightness.reload();
                exit.stop();
                enter.restart();
                for (const group of [tiles, sliders])
                    group.enter();
            } else {
                enter.stop();
                exit.restart();
            }
        }

        function onAiPanelOpenChanged(): void {
            // The two drawers share the right side: the AI panel opening closes this one (section 2.1).
            if (PanelState.aiPanelOpen)
                root.setOpen(false);
        }
    }

    Wifi {
        id: wifi

        onFailed: detail => root.showError(Format.fill(Strings.text("control.wifi.error"), {
                detail: detail
            }))
    }

    Brightness {
        id: brightness
    }

    PwObjectTracker {
        objects: [root.sink]
    }

    Timer {
        id: errorHold

        interval: Theme.motion.duration.errorHold
        onTriggered: root.error = ""
    }

    IpcHandler {
        target: "control-center"

        function toggle(): void {
            root.setOpen(!PanelState.controlCenterOpen);
        }

        function open(): void {
            root.setOpen(true);
        }

        function close(): void {
            root.setOpen(false);
        }

        // Test reader: what the drawer shows, which control has the keyboard focus, and where the controls are in the layer's logical pixels.
        function state(): string {
            const rect = item => {
                const at = item.mapToItem(window.contentItem, 0, 0);
                return {
                    x: at.x,
                    y: at.y,
                    width: item.width,
                    height: item.height
                };
            };
            const tile = item => ({
                        available: item.available,
                        on: item.on,
                        glyph: item.glyph,
                        label: item.label,
                        detail: item.detail,
                        opacity: item.opacity,
                        tooltip: item.tooltipShowing ? item.tooltip : ""
                    });
            const row = item => ({
                        available: item.available,
                        percent: Math.round(item.shown),
                        muted: item.muted,
                        glyph: item.glyph,
                        iconOpacity: item.icon.opacity,
                        valueText: item.valueText,
                        dragging: item.dragging,
                        // Where the thumb's centre is, in percent of the track.
                        thumb: (item.thumb.x + item.thumb.width / 2 - item.track.x) / item.track.width * 100,
                        // Where the fill ends, in percent of the track.
                        fill: item.fill.width / item.track.width * 100
                    });
            return JSON.stringify({
                open: PanelState.controlCenterOpen,
                shown: root.shown,
                settled: root.shown && !enter.running && !exit.running,
                active: window.visible && drawer.Window.active,
                focused: drawer.Window.activeFocusItem?.objectName ?? "",
                error: root.error,
                wifiSwitching: wifi.switching,
                brightnessWrites: brightness.writes,
                tiles: {
                    wifi: tile(wifiTile),
                    bluetooth: tile(bluetoothTile),
                    dnd: tile(dndTile)
                },
                volume: row(volumeRow),
                brightness: row(brightnessRow),
                rects: {
                    drawer: rect(drawer),
                    wifi: rect(wifiTile),
                    bluetooth: rect(bluetoothTile),
                    dnd: rect(dndTile),
                    volumeIcon: rect(volumeRow.icon),
                    volumeTrack: rect(volumeRow.track),
                    brightnessTrack: rect(brightnessRow.track)
                }
            });
        }
    }

    PanelWindow {
        id: window

        screen: root.screen
        visible: root.shown
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.namespace: "ely-control-center"
        WlrLayershell.keyboardFocus: PanelState.controlCenterOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        // Below the bar, reserving nothing (docs/design.md section 1.7); the whole area takes clicks, so one outside the drawer closes it.
        exclusionMode: ExclusionMode.Normal
        color: "transparent"
        // While the drawer leaves, clicks pass through to what is under it.
        mask: PanelState.controlCenterOpen ? null : noInput

        Region {
            id: noInput
        }

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        MouseArea {
            anchors.fill: parent
            enabled: PanelState.controlCenterOpen
            onClicked: root.setOpen(false)
        }

        FocusScope {
            id: drawer

            // Slid out to the right by this much; 0 when open.
            property real slide: 0

            width: Theme.size.controlCenter.width
            height: Math.min(content.implicitHeight + 2 * Theme.space.lg, window.height - 2 * Theme.space.sm)
            x: window.width - width - Theme.space.sm + slide
            y: Theme.space.sm
            focus: true
            // No input while it leaves.
            enabled: PanelState.controlCenterOpen
            Keys.onEscapePressed: root.setOpen(false)

            ParallelAnimation {
                id: enter

                NumberAnimation {
                    target: drawer
                    property: "slide"
                    from: drawer.width + Theme.space.sm
                    to: 0
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }

                NumberAnimation {
                    target: drawer
                    property: "opacity"
                    from: 0
                    to: 1
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
            }

            ParallelAnimation {
                id: exit

                onFinished: root.shown = false

                NumberAnimation {
                    target: drawer
                    property: "slide"
                    to: drawer.width + Theme.space.sm
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
                }

                NumberAnimation {
                    target: drawer
                    property: "opacity"
                    to: 0
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
                }
            }

            Repeater {
                model: Theme.shadow.floating

                RectangularShadow {
                    required property var modelData

                    anchors.fill: parent
                    radius: Theme.radius.xl
                    blur: modelData.blur
                    offset: Qt.vector2d(modelData.x, modelData.y)
                    color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.radius.xl
                color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
                border.width: Theme.border.width.hairline
                border.color: Theme.color.border
            }

            // Clicks on the drawer's own background stay in it.
            MouseArea {
                anchors.fill: parent
            }

            Flickable {
                anchors.fill: parent
                anchors.margins: Theme.space.lg
                contentHeight: content.implicitHeight
                clip: true
                interactive: contentHeight > height
                boundsBehavior: Flickable.StopAtBounds

                ColumnLayout {
                    id: content

                    width: parent.width
                    spacing: Theme.space.lg

                    Rectangle {
                        id: errorBar

                        Layout.fillWidth: true
                        visible: root.error !== ""
                        implicitHeight: errorLabel.implicitHeight + 2 * Theme.space.sm
                        radius: Theme.radius.md
                        color: Theme.color.dangerSubtle
                        transform: Translate {
                            id: errorShift
                        }

                        onVisibleChanged: {
                            if (visible)
                                errorEnter.restart();
                        }

                        ParallelAnimation {
                            id: errorEnter

                            NumberAnimation {
                                target: errorBar
                                property: "opacity"
                                from: 0
                                to: 1
                                duration: Theme.motion.duration.base
                            }

                            NumberAnimation {
                                target: errorShift
                                property: "y"
                                from: -Theme.motion.distance.nudge
                                to: 0
                                duration: Theme.motion.duration.base
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                            }
                        }

                        Text {
                            id: errorLabel

                            x: Theme.space.md
                            y: Theme.space.sm
                            width: parent.width - 2 * Theme.space.md
                            // Carries NetworkManager's message.
                            text: root.error
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            color: Theme.color.danger
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                            lineHeight: Theme.font.lineHeight.normal
                        }
                    }

                    Group {
                        id: tiles

                        Layout.fillWidth: true
                        order: 0

                        GridLayout {
                            Layout.fillWidth: true
                            columns: 2
                            rowSpacing: Theme.space.sm
                            columnSpacing: Theme.space.sm
                            uniformCellWidths: true

                            Tile {
                                id: wifiTile

                                Layout.fillWidth: true
                                objectName: "wifi"
                                available: wifi.available
                                on: wifi.available && wifi.on
                                glyph: on ? "wifi" : "wifi_off"
                                label: Strings.text("control.wifi.label")
                                detail: !wifi.available ? Strings.text("control.wifi.unavailable") : !wifi.on ? Strings.text("control.wifi.off") : wifi.ssid !== "" ? Format.fill(Strings.text("control.wifi.connected"), {
                                    ssid: wifi.ssid
                                }) : Strings.text("control.wifi.disconnected")
                                onToggled: wifi.toggle()
                            }

                            Tile {
                                id: bluetoothTile

                                Layout.fillWidth: true
                                objectName: "bluetooth"
                                available: root.adapter !== null
                                on: available && root.adapter.enabled
                                glyph: on ? "bluetooth" : "bluetooth_disabled"
                                label: Strings.text("control.bluetooth.label")
                                detail: !available ? Strings.text("control.bluetooth.unavailable") : on ? Strings.text("control.bluetooth.on") : Strings.text("control.bluetooth.off")
                                // Says why the tile is dimmed (docs/design.md section 10).
                                tooltip: available ? "" : detail
                                onToggled: root.adapter.enabled = !root.adapter.enabled
                            }

                            Tile {
                                id: dndTile

                                Layout.fillWidth: true
                                objectName: "dnd"
                                available: true
                                on: NotificationState.dnd
                                glyph: "do_not_disturb_on"
                                label: Strings.text("control.dnd.label")
                                detail: on ? Strings.text("control.dnd.on") : Strings.text("control.dnd.off")
                                onToggled: NotificationState.setDnd(!NotificationState.dnd)
                            }
                        }
                    }

                    Group {
                        id: sliders

                        Layout.fillWidth: true
                        order: 1

                        SliderRow {
                            id: volumeRow

                            Layout.fillWidth: true
                            objectName: "volume"
                            available: root.audioReady
                            value: root.volume
                            muted: root.muted
                            glyph: !available || muted ? "volume_off" : Math.round(shown) === 0 ? "volume_mute" : shown <= 50 ? "volume_down" : "volume_up"
                            label: Strings.text("control.volume.label")
                            valueOverride: !available ? Strings.text("control.volume.unavailable") : muted ? Strings.text("control.volume.muted") : ""
                            valueTexts: [Strings.text("common.percent").replace("{value}", "100"), Strings.text("control.volume.muted"), Strings.text("control.volume.unavailable")]
                            iconClickable: true
                            onMoved: percent => root.sink.audio.volume = percent / 100
                            onIconClicked: root.sink.audio.muted = !root.sink.audio.muted
                        }

                        SliderRow {
                            id: brightnessRow

                            Layout.fillWidth: true
                            objectName: "brightness"
                            available: brightness.available
                            value: brightness.percent
                            glyph: "brightness_medium"
                            label: Strings.text("control.brightness.label")
                            valueOverride: available ? "" : Strings.text("control.brightness.unavailable")
                            valueTexts: [Strings.text("common.percent").replace("{value}", "100"), Strings.text("control.brightness.unavailable")]
                            onMoved: percent => brightness.set(percent)
                        }
                    }
                }
            }
        }
    }
}
