// The sidebar's tool tip (docs/design.md section 2.5): appears right of the sidebar, level with target, after hovering for motion.duration.tooltipDelay.
// It has its own surface, a full-height column from the screen's left edge, since the sidebar's surface ends radius.frame past the sidebar.
import QtQuick
import Quickshell
import Quickshell.Wayland
import Ely.Generated

PanelWindow {
    id: tip

    required property Item target
    property string text: ""
    property bool hovered: false
    property bool open: false

    onHoveredChanged: {
        if (hovered) {
            delay.restart();
        } else {
            delay.stop();
            open = false;
        }
    }

    screen: (target.QsWindow.window as PanelWindow)?.screen ?? null
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar-tooltip"
    exclusionMode: ExclusionMode.Ignore
    mask: Region {}
    color: "transparent"
    implicitWidth: body.x + body.width
    visible: body.opacity > 0

    anchors {
        top: true
        bottom: true
        left: true
    }

    Timer {
        id: delay

        interval: Theme.motion.duration.tooltipDelay
        onTriggered: {
            // Kept on the target's full-height window: this surface may not exist yet, and its height is then a default.
            const y = tip.target.mapToItem(null, 0, (tip.target.height - body.height) / 2).y;
            body.y = Math.max(0, Math.min((tip.target.QsWindow.window as PanelWindow).height - body.height, y));
            tip.open = tip.text !== "";
        }
    }

    Rectangle {
        id: body

        x: Theme.size.bar.width + Theme.space.xs
        width: label.implicitWidth + 2 * Theme.space.sm
        height: label.implicitHeight + 2 * Theme.space.xs
        radius: Theme.radius.md
        color: Theme.color.tooltipBg
        opacity: tip.open ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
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
}
