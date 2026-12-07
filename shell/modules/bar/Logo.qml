// The ElyOS mark (docs/design.md section 1.10) at size.mark.bar: a ring open to the upper right with the AI dot in the gap.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: logo

    required property color dotColor
    property bool pulsing: false
    // The mark's geometry is given on a 96 × 96 canvas; the pulse and bounce peak at 1.3 (docs/design.md section 7).
    readonly property real canvas: 96
    readonly property real peak: 1.3
    readonly property real unit: width / canvas

    function bounce(): void {
        if (!pulse.running)
            bounceAnimation.restart();
    }

    implicitWidth: Theme.size.mark.bar
    implicitHeight: Theme.size.mark.bar

    onPulsingChanged: {
        if (pulsing) {
            bounceAnimation.stop();
            pulse.restart();
        } else {
            pulse.stop();
            settle.restart();
        }
    }

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: Theme.color.fg
            // Not thinner than 2 px at size.mark.bar.
            strokeWidth: Math.max(6 * logo.unit, 2)
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathAngleArc {
                centerX: 48 * logo.unit
                centerY: 48 * logo.unit
                radiusX: 40 * logo.unit
                radiusY: 40 * logo.unit
                startAngle: 340
                sweepAngle: 310
            }
        }
    }

    Rectangle {
        id: dot

        x: (76.28 - 6) * logo.unit
        y: (19.72 - 6) * logo.unit
        width: 12 * logo.unit
        height: width
        radius: width / 2
        color: logo.dotColor

        Behavior on color {
            ColorAnimation {
                duration: Theme.motion.duration.base
            }
        }
    }

    SequentialAnimation {
        id: pulse

        loops: Animation.Infinite

        NumberAnimation {
            target: dot
            property: "scale"
            to: logo.peak
            duration: Theme.motion.duration.bootLoop / 2
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }

        NumberAnimation {
            target: dot
            property: "scale"
            to: 1
            duration: Theme.motion.duration.bootLoop / 2
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    NumberAnimation {
        id: settle

        target: dot
        property: "scale"
        to: 1
        duration: Theme.motion.duration.base
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
    }

    SequentialAnimation {
        id: bounceAnimation

        NumberAnimation {
            target: dot
            property: "scale"
            to: logo.peak
            duration: Theme.motion.duration.base / 2
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
        }

        NumberAnimation {
            target: dot
            property: "scale"
            to: 1
            duration: Theme.motion.duration.base / 2
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
        }
    }
}
