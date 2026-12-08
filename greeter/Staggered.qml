// One item of the greeter's column that enters in the handoff's second half (docs/design.md section 4, 动效): after motion.duration.slow plus order × motion.duration.stagger it fades in and rises motion.distance.slide.
import QtQuick
import Ely.Generated

Column {
    id: item

    required property int order
    required property bool entered
    property real lift: Theme.motion.distance.slide

    opacity: 0
    transform: Translate {
        y: item.lift
    }

    SequentialAnimation {
        running: item.entered

        PauseAnimation {
            duration: Theme.motion.duration.slow + item.order * Theme.motion.duration.stagger
        }

        ParallelAnimation {
            NumberAnimation {
                target: item
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: item
                property: "lift"
                to: 0
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }
    }
}
