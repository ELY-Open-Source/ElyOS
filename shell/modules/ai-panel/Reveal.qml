// Secondary controls of docs/design.md 2.10: shown while `active` (pointer in the area, or its list scrolling) or the keyboard focus is in their area, faded over motion.duration.fast.
import QtQuick
import Ely.Generated

Row {
    id: reveal

    required property Item area
    required property bool active
    readonly property bool shown: active || holds(Window.activeFocusItem)

    function holds(item: Item): bool {
        for (let at = item; at !== null; at = at.parent)
            if (at === area)
                return true;
        return false;
    }

    spacing: Theme.space.xs
    opacity: shown ? 1 : 0

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }
}
