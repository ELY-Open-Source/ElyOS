// The generated wallpaper of docs/design.md section 6; positions and orbits are the fractions of the screen given there.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: wallpaper

    property bool paused: false
    property real phase
    readonly property list<real> standardCurve: [...Theme.motion.curve.standard, 1, 1]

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

    // A wallpaper paused from the start, as the lock's, shows its glows at once: fading them would blur the lock's screen again every frame.
    Component.onCompleted: {
        if (!paused)
            glowsIn.start();
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.color.wallpaper.base
    }

    Item {
        id: glows

        anchors.fill: parent

        NumberAnimation on opacity {
            id: glowsIn

            running: false
            from: 0
            to: 1
            duration: Theme.motion.duration.handoff
            easing.type: Easing.BezierSpline
            easing.bezierCurve: wallpaper.standardCurve
        }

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
