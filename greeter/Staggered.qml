// One item of the greeter card's column (docs/design.md section 4, 动效): once the card has opened it fades in over motion.duration.base, order × motion.duration.stagger after the first.
import QtQuick
import Ely.Generated

Column {
    id: item

    required property int order
    required property bool shown

    opacity: 0

    SequentialAnimation {
        running: item.shown

        PauseAnimation {
            duration: item.order * Theme.motion.duration.stagger
        }

        NumberAnimation {
            target: item
            property: "opacity"
            to: 1
            duration: Theme.motion.duration.base
        }
    }
}
