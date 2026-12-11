// An icon button of this module: a glyph on a round hover background, with a tooltip and screen reader name; shown fades it in and out (docs/design.md 2.10).
import QtQuick
import Ely.Generated

Item {
    id: root

    required property string glyph
    required property string label
    property bool shown: true
    // Takes keyboard focus (history); bubbles never take it.
    property bool focusable: false
    property color glyphColor: Theme.color.fgSubtle
    property real glyphSize: Theme.size.icon.sm
    property real glyphRotation: 0
    readonly property string tooltipText: tooltip.showing ? tooltip.text : ""

    signal clicked

    implicitWidth: Theme.size.icon.md
    implicitHeight: Theme.size.icon.md
    opacity: shown || activeFocus ? 1 : 0
    activeFocusOnTab: focusable
    Accessible.role: Accessible.Button
    Accessible.name: label
    Keys.onSpacePressed: root.clicked()
    Keys.onReturnPressed: root.clicked()
    Keys.onEnterPressed: root.clicked()

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    FocusRing {
        shown: root.activeFocus
        radius: Theme.radius.full
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.full
        color: Theme.color.hover
        opacity: area.containsMouse ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    Text {
        anchors.centerIn: parent
        text: root.glyph
        rotation: root.glyphRotation
        color: root.glyphColor
        font.family: Theme.font.family.icon
        font.pixelSize: root.glyphSize

        Behavior on rotation {
            NumberAnimation {
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }
    }

    MouseArea {
        id: area

        anchors.fill: parent
        hoverEnabled: true
        onClicked: root.clicked()
    }

    Tooltip {
        id: tooltip

        x: -width - Theme.space.xs
        anchors.verticalCenter: parent.verticalCenter
        z: 1
        text: root.label
        hovered: area.containsMouse
    }
}
