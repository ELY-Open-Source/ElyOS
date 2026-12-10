// One item's contents in the popout, inside its padding; it fades in while shown and out after.
import QtQuick
import Ely.Generated

Column {
    property bool shown

    x: Theme.space.lg
    y: Theme.space.lg
    spacing: Theme.space.sm
    opacity: shown ? 1 : 0
    visible: opacity > 0

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
        }
    }
}
