// One group of the drawer: on opening it fades in from motion.distance.nudge below, order × motion.duration.stagger after the drawer starts (docs/design.md section 10).
import QtQuick
import QtQuick.Layouts
import Ely.Generated

ColumnLayout {
    id: root

    required property int order

    function enter(): void {
        rise.restart();
    }

    spacing: Theme.space.sm
    transform: Translate {
        id: shift
    }

    SequentialAnimation {
        id: rise

        PropertyAction {
            target: root
            property: "opacity"
            value: 0
        }

        PropertyAction {
            target: shift
            property: "y"
            value: Theme.motion.distance.nudge
        }

        PauseAnimation {
            duration: root.order * Theme.motion.duration.stagger
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: shift
                property: "y"
                to: 0
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }
    }
}
