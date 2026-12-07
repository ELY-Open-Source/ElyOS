// A quick tile of docs/design.md section 10: icon, label and state line; clicking it, Space or Enter toggles it. Unavailable tiles keep their place, dimmed and not clickable.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs.modules.notifications

Rectangle {
    id: root

    required property string glyph
    required property string label
    required property string detail
    required property bool on
    required property bool available
    // Shown on hover; "" for none.
    property string tooltip: ""
    readonly property bool hovered: hover.hovered
    readonly property bool tooltipShowing: tip.showing

    signal toggled

    implicitHeight: Theme.size.controlCenter.tileHeight
    radius: Theme.radius.lg
    color: on ? Theme.color.focus : Theme.color.overlay
    opacity: available ? 1 : Theme.opacity.disabled
    activeFocusOnTab: available
    Accessible.role: Accessible.CheckBox
    Accessible.name: label
    Accessible.checked: on
    Keys.onSpacePressed: toggled()
    Keys.onReturnPressed: toggled()
    Keys.onEnterPressed: toggled()

    Behavior on color {
        ColorAnimation {
            duration: Theme.motion.duration.fast
        }
    }

    FocusRing {
        shown: root.activeFocus
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.space.md
        anchors.rightMargin: Theme.space.md
        spacing: Theme.space.sm

        Text {
            text: root.glyph
            color: root.on ? Theme.color.onAccent : Theme.color.fg
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.lg
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            Text {
                Layout.fillWidth: true
                text: root.label
                elide: Text.ElideRight
                color: root.on ? Theme.color.onAccent : Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
                font.weight: Theme.font.weight.medium
            }

            Text {
                Layout.fillWidth: true
                // The state line can carry a network name.
                text: root.detail
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: root.on ? Theme.color.onAccent : Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
            }
        }
    }

    HoverHandler {
        id: hover
    }

    MouseArea {
        anchors.fill: parent
        enabled: root.available
        onClicked: root.toggled()
    }

    Tooltip {
        id: tip

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.bottom
        anchors.topMargin: Theme.space.xs
        z: 1
        text: root.tooltip
        hovered: root.tooltip !== "" && root.hovered
    }
}
