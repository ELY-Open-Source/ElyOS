// A ring of docs/design.md section 10: a color.active track and a color.focus arc from the top, clockwise, for value percent; a change moves the arc in motion.duration.slow. Children sit in its centre.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: root

    required property real diameter
    // Percent; null shows an empty ring, dimmed.
    required property var value
    property real thickness: Theme.border.width.focus * 2
    property real shown: value ?? 0
    default property alias content: centre.data

    implicitWidth: diameter
    implicitHeight: diameter
    opacity: value === null ? Theme.opacity.disabled : 1
    onValueChanged: shown = value ?? 0

    Behavior on shown {
        NumberAnimation {
            duration: Theme.motion.duration.slow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            fillColor: "transparent"
            strokeColor: Theme.color.active
            strokeWidth: root.thickness

            PathAngleArc {
                centerX: root.width / 2
                centerY: root.height / 2
                radiusX: (root.width - root.thickness) / 2
                radiusY: (root.height - root.thickness) / 2
                startAngle: 0
                sweepAngle: 360
            }
        }

        ShapePath {
            fillColor: "transparent"
            strokeColor: Theme.color.focus
            strokeWidth: root.thickness
            capStyle: ShapePath.RoundCap

            PathAngleArc {
                centerX: root.width / 2
                centerY: root.height / 2
                radiusX: (root.width - root.thickness) / 2
                radiusY: (root.height - root.thickness) / 2
                startAngle: -90
                sweepAngle: Math.max(0, Math.min(100, root.shown)) * 3.6
            }
        }
    }

    Item {
        id: centre

        anchors.fill: parent
    }
}
