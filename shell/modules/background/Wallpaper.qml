// The generated wallpaper of docs/design.md section 6; positions and orbits are the fractions of the screen given there.
import QtQuick
import QtQuick.Shapes
import Ely.Generated
import "../bar/motion.mjs" as Motion

Item {
    id: wallpaper

    property bool paused: false

    // The first appearance has ended, or was skipped for a wallpaper paused from the start.
    signal appeared
    property real phase

    function withAlpha(base: color, alpha: real): color {
        return Qt.rgba(base.r, base.g, base.b, alpha);
    }

    NumberAnimation on phase {
        from: 0
        to: 2 * Math.PI
        duration: Theme.motion.duration.wallpaperDrift
        loops: Animation.Infinite
        paused: wallpaper.paused
    }

    // Drawn at 0.001, the least opacity the scene graph draws and under one 8-bit level, until the shell's loading lets the first swapped frame through, so its first draw does not stall the appearance; a wallpaper paused from the start, as the lock's, shows its glows at once: fading them would blur the lock's screen again every frame.
    Component.onCompleted: {
        if (paused) {
            appeared();
            return;
        }
        opacity = 0.001;
        scale = 1.02;
        firstFrame.enabled = true;
    }

    Connections {
        id: firstFrame

        enabled: false
        target: wallpaper.Window.window

        function onFrameSwapped(): void {
            firstFrame.enabled = false;
            glows.opacity = 0;
            wallpaper.opacity = 1;
            console.info("background: first frame swapped, the wallpaper appears");
            appear.restart();
        }
    }

    // The first appearance on the wall clock from its first frame (docs/design.md 1.8), logged once it ends: each frame as [ms since the first, the glows' opacity, the layer's scale].
    FrameAnimation {
        id: appear

        property var frames: []
        property double startedAt

        onTriggered: {
            const now = Date.now();
            if (startedAt === 0)
                startedAt = now;
            const at = Motion.edgeAt({
                from: 0,
                to: 1,
                curve: Theme.motion.curve.standard,
                ms: Theme.motion.duration.wallpaperFade
            }, now - startedAt);
            glows.opacity = at.edge;
            wallpaper.scale = 1.02 - 0.02 * at.edge;
            frames.push([now - startedAt, Number(glows.opacity.toFixed(4)), Number(wallpaper.scale.toFixed(5))]);
            if (!at.done)
                return;
            stop();
            console.info(`background: the wallpaper's first appearance ended; frames ${JSON.stringify(frames)}`);
            wallpaper.appeared();
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.color.wallpaper.base
    }

    Item {
        id: glows

        anchors.fill: parent

        Glow {
            glowColor: Theme.color.wallpaper.glowLocal
            glowOpacity: Theme.opacity.wallpaper.glowLocal
            centerX: wallpaper.width * (0.2 + 0.06 * Math.sin(wallpaper.phase))
            centerY: wallpaper.height * (0.15 + 0.04 * (Math.cos(wallpaper.phase) - 1))
            radiusX: wallpaper.width * 0.55
            radiusY: wallpaper.height * 0.45
        }

        Glow {
            glowColor: Theme.color.wallpaper.glowCloud
            glowOpacity: Theme.opacity.wallpaper.glowCloud
            centerX: wallpaper.width * (0.75 - 0.8 * 0.06 * Math.sin(wallpaper.phase))
            centerY: wallpaper.height * (0.6 - 0.8 * 0.04 * (Math.cos(wallpaper.phase) - 1))
            radiusX: wallpaper.width * 0.45
            radiusY: wallpaper.height * 0.5
        }
    }

    Shape {
        anchors.fill: parent

        ShapePath {
            strokeColor: wallpaper.withAlpha(Theme.color.wallpaper.ring, Theme.opacity.wallpaper.ring)
            strokeWidth: Theme.border.width.hairline
            fillColor: wallpaper.withAlpha(Theme.color.wallpaper.ring, 0)

            // A 6 degree gap facing into the screen at 225 degrees.
            PathAngleArc {
                centerX: wallpaper.width
                centerY: wallpaper.height
                radiusX: wallpaper.height * 0.6
                radiusY: wallpaper.height * 0.6
                startAngle: 225 + 3
                sweepAngle: 360 - 6
                moveToStart: true
            }
        }
    }

    ShaderEffect {
        readonly property vector2d size: Qt.vector2d(width, height)
        readonly property real amplitude: Theme.opacity.wallpaper.grain

        anchors.fill: parent
        fragmentShader: Shaders.grain
        visible: status !== ShaderEffect.Error
        onStatusChanged: {
            if (status === ShaderEffect.Error)
                console.error(`background: grain shader failed to load: ${log}`);
        }
    }
}
