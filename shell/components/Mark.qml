// The ElyOS mark of docs/design.md section 1.10: a ring open to the upper right with the AI dot in the gap, drawn at any size; its stroke is at least size.mark.minStroke.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: mark

    required property color dotColor
    property bool pulsing: false
    // The mark's geometry is given on a 96 × 96 canvas; the pulse and bounce peak at 1.3 (docs/design.md section 7).
    readonly property real canvas: 96
    readonly property real peak: 1.3
    readonly property real unit: width / canvas

    // The bar's mode change (section 7).
    function bounce(): void {
        if (!pulse.running)
            bounceAnimation.restart();
    }

    // The AI panel's mode change: the dot grows in from motion.scale.enter (section 11).
    function pop(): void {
        if (!pulse.running)
            popAnimation.restart();
    }

    implicitWidth: Theme.size.mark.bar
    implicitHeight: implicitWidth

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
            strokeWidth: Math.max(6 * mark.unit, Theme.size.mark.minStroke)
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

    Rectangle {
        id: dot

        x: (76.28 - 6) * mark.unit
        y: (19.72 - 6) * mark.unit
        width: 12 * mark.unit
        height: width
        radius: width / 2
        color: mark.dotColor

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
            to: mark.peak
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
            to: mark.peak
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

    NumberAnimation {
        id: popAnimation

        target: dot
        property: "scale"
        from: Theme.motion.scale.enter
        to: 1
        duration: Theme.motion.duration.base
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
    }
}
