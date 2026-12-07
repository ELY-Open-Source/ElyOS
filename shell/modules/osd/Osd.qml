pragma ComponentBehavior: Bound

// The volume and brightness capsule at the bottom of the focused screen (docs/design.md section 12): volume changes of the default sink show it, as does osd showBrightness while a backlight exists.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import "../bar/format.mjs" as Format
import "backlight.mjs" as Backlight

Scope {
    id: root

    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property bool muted: audioReady && sink.audio.muted
    readonly property int volumePercent: audioReady ? Math.round(sink.audio.volume * 100) : 0
    // The sink and reading last seen: a change of the same sink is a volume change, a new sink is not.
    property var lastAudio: null
    property int brightnessPercent: 0
    // "volume" or "brightness": what the capsule shows.
    property string kind: "volume"
    property bool shown: false
    // How often the capsule has entered (test reader: a change while shown adds none).
    property int entrances: 0
    // Completed backlight reads, and whether one has found no backlight yet (logged once).
    property int brightnessChecks: 0
    property bool missingLogged: false
    // The read running and whether another is asked for after it (backlight.mjs).
    property var backlightReads: Backlight.initial()
    // Room around the capsule for the deepest layer of shadow.floating.
    readonly property real shadowRoom: {
        let room = 0;
        for (const layer of Theme.shadow.floating)
            room = Math.max(room, layer.blur + Math.abs(layer.y), layer.blur + Math.abs(layer.x));
        return room;
    }
    readonly property string glyph: kind === "brightness" ? "brightness_medium" : !audioReady || muted ? "volume_off" : volumePercent === 0 ? "volume_mute" : volumePercent <= 50 ? "volume_down" : "volume_up"
    readonly property int percent: kind === "brightness" ? brightnessPercent : volumePercent
    readonly property bool dimmed: kind === "volume" && muted
    readonly property string valueText: dimmed ? Strings.text("osd.volume.muted") : String(percent)
    readonly property string label: Format.fill(Strings.text(kind === "brightness" ? "osd.brightness.label" : "osd.volume.label"), {
        percent: percent
    })

    function show(what: string): void {
        if (PanelState.controlCenterOpen)
            return;
        kind = what;
        hold.restart();
        if (shown)
            return;
        shown = true;
        entrances++;
        leave.stop();
        enter.start();
    }

    function hide(): void {
        if (!shown)
            return;
        shown = false;
        hold.stop();
        enter.stop();
        leave.start();
    }

    function readBacklight(result: var): void {
        backlightReads = result.state;
        if (!result.start)
            return;
        backlight.began = false;
        backlight.running = true;
    }

    function focusedScreen(): ShellScreen {
        const name = Hyprland.focusedMonitor?.name;
        for (const screen of Quickshell.screens) {
            if (screen.name === name)
                return screen;
        }
        return null;
    }

    // Called on the sink's own change signals, and once it is ready, which only records it.
    function audioChanged(): void {
        if (!audioReady)
            return;
        const audio = {
            sink: sink.id,
            reading: `${sink.audio.muted} ${Math.round(sink.audio.volume * 100)}`
        };
        const last = lastAudio;
        lastAudio = audio;
        if (last !== null && last.sink === audio.sink && last.reading !== audio.reading)
            show("volume");
    }

    onAudioReadyChanged: audioChanged()

    Connections {
        target: root.audioReady ? root.sink.audio : null

        function onVolumesChanged(): void {
            root.audioChanged();
        }

        function onMutedChanged(): void {
            root.audioChanged();
        }
    }

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen)
                root.hide();
        }
    }

    IpcHandler {
        target: "osd"

        // A request during a read is read once that read ends.
        function showBrightness(): void {
            root.readBacklight(Backlight.request(root.backlightReads));
        }

        // Test reader: what the capsule shows, and where it sits in the layer.
        function state(): string {
            return JSON.stringify({
                shown: root.shown,
                visible: window.visible,
                settled: root.shown && !enter.running && capsule.opacity === 1,
                kind: root.kind,
                glyph: root.glyph,
                value: root.valueText,
                label: root.label,
                fill: Math.min(1, root.percent / 100),
                fillColor: String(fill.color),
                entrances: root.entrances,
                brightnessChecks: root.brightnessChecks,
                brightnessReading: backlight.running,
                capsule: {
                    x: capsule.x,
                    y: capsule.y,
                    width: capsule.width,
                    height: capsule.height
                },
                exclusiveZone: window.exclusiveZone
            });
        }
    }

    PwObjectTracker {
        objects: [root.sink]
    }

    // The first backlight's brightness and maximum from sysfs, or exit 3 when there is none.
    Process {
        id: backlight

        // Quickshell reports a process that cannot be started only by running turning false without started.
        property bool began: false

        command: ["/bin/sh", "-c", "for device in /sys/class/backlight/*; do [ -e \"$device\" ] || exit 3; read -r value < \"$device/brightness\" && read -r max < \"$device/max_brightness\" || exit 1; echo \"$value $max\"; exit 0; done; exit 3"]
        stdout: StdioCollector {
            id: reading
        }
        stderr: StdioCollector {
            id: readError
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began) {
                console.error("osd: cannot start sh to read the backlight");
                root.brightnessChecks++;
                root.readBacklight(Backlight.finished(root.backlightReads));
            }
        }
        onExited: (code, status) => {
            root.brightnessChecks++;
            const values = reading.text.trim().split(" ").map(Number);
            if (code === 3) {
                if (!root.missingLogged)
                    console.info("osd: no backlight device, the brightness OSD stays hidden");
                root.missingLogged = true;
            } else if (code !== 0 || values.length !== 2 || !(values[1] > 0)) {
                console.error(`osd: cannot read the backlight: exit ${code} (${status}) ${readError.text.trim()}`);
            } else {
                root.brightnessPercent = Math.round(values[0] / values[1] * 100);
                root.show("brightness");
            }
            root.readBacklight(Backlight.finished(root.backlightReads));
        }
    }

    Timer {
        id: hold

        interval: Theme.motion.duration.osdHold
        onTriggered: root.hide()
    }

    PanelWindow {
        id: window

        screen: root.focusedScreen()
        visible: root.shown || leave.running
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-osd"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        color: "transparent"
        implicitWidth: Theme.size.osd.width + 2 * root.shadowRoom
        // Reaches the bottom of the screen: the capsule's offset from it holds the shadow and the slide in and out.
        implicitHeight: root.shadowRoom + Theme.size.osd.height + Theme.size.osd.bottomOffset
        // Takes no pointer input: clicks reach what is below.
        mask: Region {}

        anchors {
            bottom: true
        }

        Item {
            id: capsule

            x: root.shadowRoom
            y: root.shadowRoom + Theme.motion.distance.slide
            width: Theme.size.osd.width
            height: Theme.size.osd.height
            opacity: 0
            Accessible.role: Accessible.Indicator
            Accessible.name: root.label

            Repeater {
                model: Theme.shadow.floating

                RectangularShadow {
                    required property var modelData

                    anchors.fill: parent
                    radius: height / 2
                    blur: modelData.blur
                    offset: Qt.vector2d(modelData.x, modelData.y)
                    color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: Math.min(Theme.radius.full, height / 2)
                color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
                border.width: Theme.border.width.hairline
                border.color: Theme.color.border
            }

            Row {
                id: row

                x: Theme.space.lg
                width: parent.width - 2 * Theme.space.lg
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.space.md

                Item {
                    id: icon

                    property string last: ""

                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.size.icon.lg
                    height: Theme.size.icon.lg

                    Connections {
                        target: root

                        function onGlyphChanged(): void {
                            oldGlyph.text = icon.last;
                            icon.last = root.glyph;
                            crossfade.restart();
                        }
                    }
                    Component.onCompleted: last = root.glyph

                    Text {
                        id: oldGlyph

                        anchors.centerIn: parent
                        opacity: 0
                        color: Theme.color.fg
                        font.family: Theme.font.family.icon
                        font.pixelSize: Theme.size.icon.lg
                    }

                    Text {
                        id: newGlyph

                        anchors.centerIn: parent
                        text: root.glyph
                        color: Theme.color.fg
                        font.family: Theme.font.family.icon
                        font.pixelSize: Theme.size.icon.lg
                    }

                    ParallelAnimation {
                        id: crossfade

                        NumberAnimation {
                            target: oldGlyph
                            property: "opacity"
                            from: 1
                            to: 0
                            duration: Theme.motion.duration.fast
                        }

                        NumberAnimation {
                            target: newGlyph
                            property: "opacity"
                            from: 0
                            to: 1
                            duration: Theme.motion.duration.fast
                        }
                    }
                }

                Rectangle {
                    id: track

                    anchors.verticalCenter: parent.verticalCenter
                    width: row.width - icon.width - valueLabel.width - 2 * row.spacing
                    height: Theme.size.control.sliderTrack * 2
                    radius: height / 2
                    color: Theme.color.sunken

                    // Past 100% the fill stays full.
                    Rectangle {
                        id: fill

                        width: track.width * Math.min(1, root.percent / 100)
                        height: parent.height
                        radius: parent.radius
                        color: root.dimmed ? Theme.color.fgDisabled : Theme.color.fg

                        Behavior on width {
                            NumberAnimation {
                                duration: Theme.motion.duration.fast
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }
                        }
                    }
                }

                Text {
                    id: valueLabel

                    anchors.verticalCenter: parent.verticalCenter
                    text: root.valueText
                    textFormat: Text.PlainText
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                    font.weight: Theme.font.weight.medium
                    font.features: {
                        "tnum": 1
                    }
                }
            }
        }

        ParallelAnimation {
            id: enter

            NumberAnimation {
                target: capsule
                property: "y"
                to: root.shadowRoom
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: capsule
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }

        ParallelAnimation {
            id: leave

            NumberAnimation {
                target: capsule
                property: "y"
                to: root.shadowRoom + Theme.motion.distance.slide
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }

            NumberAnimation {
                target: capsule
                property: "opacity"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }
        }
    }
}
