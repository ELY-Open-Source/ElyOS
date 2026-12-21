pragma ComponentBehavior: Bound

// The volume and brightness drawer at the middle of the focused screen's right frame (docs/design.md section 12): volume changes of the default sink open it, as does osd showBrightness once a backlight is read; it grows on the liquid spring and takes no input.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.components
import qs.state
import qs.modules.bar
import "../bar/format.mjs" as Format
import "../bar/motion.mjs" as Motion
import "backlight.mjs" as Backlight

Scope {
    id: root

    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property bool muted: audioReady && sink.audio.muted
    readonly property int volumePercent: audioReady ? Math.round(sink.audio.volume * 100) : 0
    // The sink and reading last seen: a change of the same sink is a volume change, a new sink is not.
    property var lastAudio: null
    // The last backlight read's percentage, null when it found no backlight or failed.
    property var brightnessPercent: null
    readonly property bool brightnessAvailable: brightnessPercent !== null
    property bool shown: false
    // When the drawer closes: motion.duration.osdHold after the last change.
    property double holdUntil: 0
    // How often the drawer has opened (test reader: a change while shown adds none).
    property int entrances: 0
    // Completed backlight reads, and whether one has found no backlight yet (logged once).
    property int brightnessChecks: 0
    property bool missingLogged: false
    // The read running and the one asked for after it, each with whether it answers osd showBrightness (backlight.mjs).
    property var backlightReads: Backlight.initial()
    readonly property string volumeGlyph: !audioReady || muted ? "volume_off" : volumePercent === 0 ? "volume_mute" : volumePercent <= 50 ? "volume_down" : "volume_up"
    readonly property string volumeLabel: muted ? Strings.text("osd.volume.muted") : Format.fill(Strings.text("osd.volume.label"), {
        percent: volumePercent
    })
    readonly property string brightnessLabel: brightnessAvailable ? Format.fill(Strings.text("osd.brightness.label"), {
        percent: brightnessPercent
    }) : Strings.text("osd.brightness.unavailable")
    // The drawer at full size: its depth from the frame and its length along it.
    readonly property int fullReach: Theme.size.osd.width + 2 * Theme.space.md
    readonly property int span: 2 * Theme.size.osd.height + 3 * Theme.space.md
    readonly property real radius: Theme.radius.frame
    readonly property real shade: Theme.shadow.frame[0].blur
    // The spring overshoots by less than the distance it moves.
    readonly property var bounds: ({
            left: 0,
            right: 0,
            reach: 2 * fullReach
        })
    // The drawn drawer: its depth from the frame and its neck, 0 closed and 1 open.
    property real reach: 0
    property real neck: 0
    readonly property var corners: Motion.neckAt({
        reach: reach,
        span: span,
        neck: neck
    }, radius)

    function show(what: string): void {
        if (PanelState.controlCenterOpen)
            return;
        holdUntil = Date.now() + Theme.motion.duration.osdHold;
        hold.start();
        console.info(`osd: ${what} changed, ${shown ? "holding" : "opening"}`);
        if (what === "volume")
            sound.playEvent("audio-volume-change");
        if (shown)
            return;
        shown = true;
        entrances++;
        run();
        // The control center or a key may have changed the brightness since the last read.
        if (what === "volume")
            readBacklight(Backlight.request(backlightReads, false));
    }

    function hide(): void {
        if (!shown)
            return;
        shown = false;
        hold.stop();
        run();
    }

    // Moves the reach and neck toward shown or hidden on the spring, each from where it is drawn at the running motion's velocity (docs/design.md 1.8).
    function run(): void {
        const velocities = motion.running ? Motion.drawerAt(motion.paths, motion.drawnAt, bounds).velocities : {
            reach: 0,
            neck: 0
        };
        const path = (from, to, velocity) => ({
                    from: from,
                    to: to,
                    velocity: velocity,
                    spring: {
                        stiffness: Theme.motion.spring.stiffness,
                        dampingRatio: Theme.motion.spring.dampingRatio
                    },
                    closing: !shown
                });
        motion.paths = {
            reach: path(reach, shown ? fullReach : 0, velocities.reach),
            neck: path(neck, shown ? 1 : 0, velocities.neck)
        };
        motion.startedAt = 0;
        motion.drawnAt = 0;
        motion.restart();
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
    Component.onCompleted: readBacklight(Backlight.request(backlightReads, false))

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
            root.readBacklight(Backlight.request(root.backlightReads, true));
        }

        // Test reader: what the drawer shows, and where the drawer and its sliders are in the layer's logical pixels.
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
            const slider = item => Object.assign({
                    glyph: item.glyph,
                    fill: item.fill,
                    fillColor: String(item.fillColor),
                    available: item.available,
                    label: item.label
                }, rect(item));
            return JSON.stringify({
                shown: root.shown,
                visible: window.visible,
                settled: root.shown && !motion.running && root.reach === root.fullReach,
                entrances: root.entrances,
                brightnessChecks: root.brightnessChecks,
                brightnessReading: backlight.running,
                // The drawer with the frame it grows from.
                drawer: {
                    x: window.implicitWidth - Theme.size.frame.thickness - root.reach,
                    y: drawer.offset,
                    width: root.reach + Theme.size.frame.thickness,
                    height: root.span
                },
                volume: slider(volume),
                brightness: slider(brightness),
                exclusiveZone: window.exclusiveZone
            });
        }
    }

    Sound {
        id: sound

        player: "osd"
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
                root.brightnessPercent = null;
                root.readBacklight(Backlight.finished(root.backlightReads));
            }
        }
        onExited: (code, status) => {
            root.brightnessChecks++;
            const values = reading.text.trim().split(" ").map(Number);
            const ended = Backlight.finished(root.backlightReads);
            if (code === 3) {
                if (!root.missingLogged)
                    console.info("osd: no backlight device, the brightness OSD stays hidden");
                root.missingLogged = true;
                root.brightnessPercent = null;
            } else if (code !== 0 || values.length !== 2 || !(values[0] >= 0) || !(values[1] > 0)) {
                console.error(`osd: cannot read the backlight: exit ${code} (${status}) ${reading.text.trim()} ${readError.text.trim()}`);
                root.brightnessPercent = null;
            } else {
                root.brightnessPercent = Math.round(values[0] / values[1] * 100);
                if (ended.show)
                    root.show("brightness");
            }
            root.readBacklight(ended);
        }
    }

    Timer {
        id: hold

        // Qt runs a timer of at most 20 ms precisely and a longer one up to 5% off; the hold must end within a frame.
        interval: 4
        repeat: true
        onTriggered: {
            if (Date.now() < root.holdUntil)
                return;
            console.info("osd: hold over, closing");
            root.hide();
        }
    }

    FrameAnimation {
        id: motion

        property var paths: ({})
        property double startedAt: 0
        property double drawnAt: 0

        // The clock starts at the first drawn frame, so a late first frame skips none of the motion.
        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            drawnAt = Date.now() - startedAt;
            const at = Motion.drawerAt(paths, drawnAt, root.bounds);
            root.reach = Math.round(at.edges.reach);
            root.neck = at.edges.neck;
            if (!at.done)
                return;
            stop();
            console.info(`osd: drawer ${root.shown ? "opened" : "closed"} after ${Date.now() - startedAt} ms`);
        }
    }

    PanelWindow {
        id: window

        screen: root.focusedScreen()
        visible: root.shown || motion.running
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-osd"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        // Centred on the whole screen; reserves nothing.
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        implicitWidth: Theme.size.frame.thickness + root.bounds.reach + root.shade
        implicitHeight: root.span + 2 * (root.radius + root.shade)
        // Takes no pointer input: clicks reach what is below.
        mask: Region {}

        anchors {
            right: true
        }

        // Everything from the right frame's inner edge leftwards.
        Item {
            id: area

            width: parent.width - Theme.size.frame.thickness
            height: parent.height

            // The drawer as the bar's popout draws it, along the edge as x and the depth as y, turned onto the right frame.
            Item {
                width: area.height
                height: area.width
                transform: Matrix4x4 {
                    matrix: Qt.matrix4x4(0, -1, 0, area.width, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)
                }

                Drawer {
                    id: drawer

                    offset: root.radius + root.shade
                    span: root.span
                    drawn: root.reach
                    inner: root.corners.inner
                    outer: root.corners.outer
                    engaged: window.visible
                }
            }

            // The sliders at their final place, shown as the drawer reveals them.
            Item {
                x: area.width - root.reach
                y: drawer.offset
                width: root.reach
                height: root.span
                clip: true

                Column {
                    x: root.reach - root.fullReach + Theme.space.md
                    y: Theme.space.md
                    spacing: Theme.space.md

                    OsdSlider {
                        id: volume

                        glyph: root.volumeGlyph
                        fill: Math.min(1, root.volumePercent / 100)
                        fillColor: root.muted ? Theme.color.fgDisabled : Theme.color.focus
                        available: true
                        label: root.volumeLabel
                    }

                    OsdSlider {
                        id: brightness

                        glyph: "brightness_medium"
                        fill: root.brightnessAvailable ? Math.min(1, root.brightnessPercent / 100) : 0
                        fillColor: Theme.color.focus
                        available: root.brightnessAvailable
                        label: root.brightnessLabel
                    }
                }
            }
        }
    }
}
