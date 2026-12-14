// The switch of docs/design.md section 2.5.
import QtQuick
import Ely.Generated
import qs.components

Rectangle {
    id: toggle

    property bool checked: false

    signal toggled

    implicitWidth: Theme.size.control.switchWidth
    implicitHeight: Theme.size.control.switchHeight
    radius: Theme.radius.full
    color: checked ? Theme.color.focus : Theme.color.active
    activeFocusOnTab: true
    Keys.onReturnPressed: toggled()
    Keys.onSpacePressed: toggled()

    Behavior on color {
        ColorAnimation {
            duration: Theme.motion.duration.fast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    Rectangle {
        readonly property real inset: (toggle.height - height) / 2

        width: toggle.height - 2 * Theme.space.xxs
        height: width
        radius: width / 2
        y: inset
        x: toggle.checked ? toggle.width - width - inset : inset
        color: toggle.checked ? Theme.color.fg : Theme.color.fgSubtle

        Behavior on x {
            NumberAnimation {
                duration: Theme.motion.duration.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }
    }

    FocusRing {
        shown: toggle.activeFocus
        cornerRadius: toggle.radius
    }
}
