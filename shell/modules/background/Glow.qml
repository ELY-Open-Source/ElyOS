// One glow: an ellipse filled with a radial gradient from glowColor at glowOpacity to transparent.
import QtQuick
import QtQuick.Shapes

Item {
    id: glow

    required property color glowColor
    required property real glowOpacity
    required property real centerX
    required property real centerY
    required property real radiusX
    required property real radiusY

    x: centerX - radiusX
    y: centerY - radiusY
    width: radiusX * 2
    height: radiusY * 2

    // A circle of radiusX, squashed vertically into the ellipse.
    Shape {
        width: glow.radiusX * 2
        height: glow.radiusX * 2
        transform: Scale {
            yScale: glow.radiusY / glow.radiusX
        }

        ShapePath {
            strokeWidth: -1
            fillGradient: RadialGradient {
                centerX: glow.radiusX
                centerY: glow.radiusX
                centerRadius: glow.radiusX
                focalX: glow.radiusX
                focalY: glow.radiusX

                GradientStop {
                    position: 0
                    color: Qt.rgba(glow.glowColor.r, glow.glowColor.g, glow.glowColor.b, glow.glowOpacity)
                }

                GradientStop {
                    position: 1
                    color: Qt.rgba(glow.glowColor.r, glow.glowColor.g, glow.glowColor.b, 0)
                }
            }

            PathAngleArc {
                centerX: glow.radiusX
                centerY: glow.radiusX
                radiusX: glow.radiusX
                radiusY: glow.radiusX
                startAngle: 0
                sweepAngle: 360
            }
        }
    }
}
