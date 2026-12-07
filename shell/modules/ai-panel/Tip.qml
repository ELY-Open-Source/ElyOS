// The tooltip of docs/design.md section 2.5, shown while its parent control is hovered for motion.duration.tooltipDelay; it stays within the panel's content width.
import QtQuick
import Ely.Generated

Rectangle {
    id: tip

    property string text
    property bool hovered: false
    property bool above: false
    // Aligns the tip's right edge with its control's, for controls at the panel's right edge.
    property bool alignRight: false

    x: alignRight ? parent.width - width : (parent.width - width) / 2
    y: above ? -height - Theme.space.xs : parent.height + Theme.space.xs
    z: 10
    width: Math.min(label.implicitWidth, Theme.size.aiPanel.width - 4 * Theme.space.lg) + 2 * Theme.space.sm
    height: label.height + 2 * Theme.space.xs
    radius: Theme.radius.md
    color: Theme.color.tooltipBg
    opacity: shown.running || !hovered ? 0 : 1
    visible: opacity > 0

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
        }
    }

    Timer {
        id: shown

        interval: Theme.motion.duration.tooltipDelay
        running: tip.hovered
    }

    Label {
        id: label

        x: Theme.space.sm
        y: Theme.space.xs
        width: tip.width - 2 * Theme.space.sm
        text: tip.text
        color: Theme.color.tooltipFg
        font.pixelSize: Theme.font.size.sm
        wrapMode: Text.Wrap
    }
}
