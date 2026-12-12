// An icon button of the control center (docs/design.md sections 2.5 and 10): a glyph on a round hover background with a tooltip under it and a screen reader name; Space or Enter presses it. Disabled, it is dimmed and takes no clicks, keys or focus.
import QtQuick
import Ely.Generated
import qs.modules.notifications
import "../bar/pointer.mjs" as Pointer

Item {
    id: root

    required property string glyph
    required property string label
    // The pointer in the window's coordinates, (-1, -1) when it is not on the window; the bar's popout feeds it, as hover handlers inside it see no pointer.
    required property point pointer
    // Counts the moves of the layout under a still pointer (view.shifts), so the hit test runs again on them.
    required property int shifts
    property real glyphSize: Theme.size.icon.md
    property color glyphColor: Theme.color.fg
    readonly property bool hovered: enabled && Pointer.under(root, pointer, shifts)
    readonly property bool tooltipShowing: tip.showing

    signal clicked

    implicitWidth: glyphSize + 2 * Theme.space.xs
    implicitHeight: implicitWidth
    opacity: enabled ? 1 : Theme.opacity.disabled
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: label
    Keys.onSpacePressed: root.clicked()
    Keys.onReturnPressed: root.clicked()
    Keys.onEnterPressed: root.clicked()

    FocusRing {
        shown: root.activeFocus
        radius: Theme.radius.full
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.full
        color: Theme.color.hover
        opacity: root.hovered ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    Text {
        anchors.centerIn: parent
        text: root.glyph
        color: root.glyphColor
        font.family: Theme.font.family.icon
        font.pixelSize: root.glyphSize
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.clicked()
    }

    Tooltip {
        id: tip

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.bottom
        anchors.topMargin: Theme.space.xs
        z: 1
        text: root.label
        hovered: root.hovered
    }
}
