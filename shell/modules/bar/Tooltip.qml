// The bar's tool tip (docs/design.md section 2.5): appears below target after hovering for motion.duration.tooltipDelay.
// It is drawn in the bar's own surface, in the strip below the bar that BarWindow keeps for it.
import QtQuick
import Ely.Generated

Rectangle {
    id: tip

    required property Item target
    property string text: ""
    property bool hovered: false
    property bool open: false

    function place(): void {
        const below = target.mapToItem(parent, (target.width - width) / 2, target.height + Theme.space.xs);
        x = Math.max(0, Math.min(parent.width - width, below.x));
        y = below.y;
    }

    onHoveredChanged: {
        if (hovered) {
            delay.restart();
        } else {
            delay.stop();
            open = false;
        }
    }

    parent: target.Window.contentItem
    z: 1
    width: label.implicitWidth + 2 * Theme.space.sm
    height: label.implicitHeight + 2 * Theme.space.xs
    radius: Theme.radius.md
    color: Theme.color.tooltipBg
    visible: opacity > 0
    opacity: open ? 1 : 0

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
        }
    }

    Timer {
        id: delay

        interval: Theme.motion.duration.tooltipDelay
        onTriggered: {
            tip.place();
            tip.open = tip.text !== "";
        }
    }

    Text {
        id: label

        anchors.centerIn: parent
        text: tip.text
        textFormat: Text.PlainText
        color: Theme.color.tooltipFg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }
}
