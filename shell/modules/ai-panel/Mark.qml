// The ElyOS mark of docs/design.md section 1.10: a ring open towards the top right with the AI dot in the gap, drawn at any size.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: mark

    property color dotColor: Theme.color.ai.local
    // The 96-unit canvas of section 1.10, scaled to the item's width.
    readonly property real unit: width / 96

    implicitWidth: Theme.size.mark.bar
    implicitHeight: implicitWidth
    height: width

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: Theme.color.fg
            strokeWidth: 6 * mark.unit
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathAngleArc {
                centerX: 48 * mark.unit
                centerY: 48 * mark.unit
                radiusX: 40 * mark.unit
                radiusY: 40 * mark.unit
                startAngle: 340
                sweepAngle: 310
            }
        }
    }

    // docs/design.md section 11: on a mode change the dot pops on motion.curve.emphasized while its colour crosses over.
    onDotColorChanged: pop.restart()

    Rectangle {
        id: dot

        x: 76.28 * mark.unit - width / 2
        y: 19.72 * mark.unit - height / 2
        width: 12 * mark.unit
        height: width
        radius: width / 2
        color: mark.dotColor

        Behavior on color {
            ColorAnimation {
                duration: Theme.motion.duration.base
            }
        }

        NumberAnimation on scale {
            id: pop

            running: false
            from: Theme.motion.scale.enter
            to: 1
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
        }
    }
}
