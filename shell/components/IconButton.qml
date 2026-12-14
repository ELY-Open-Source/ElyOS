// A glyph button with a hover background, a tooltip, a screen reader name and the keyboard focus ring (docs/design.md 2.5); shown fades it in and out (2.10).
import QtQuick
import Ely.Generated

Item {
    id: root

    required property string glyph
    required property string label
    property bool shown: true
    property bool active: true
    property bool dimDisabled: true
    property bool focusable: true
    property bool hovered: area.containsMouse
    property color glyphColor: Theme.color.fg
    property real glyphSize: Theme.size.icon.md
    property real glyphRotation: 0
    property color restColor: "transparent"
    property color hoverColor: Theme.color.hover
    property real cornerRadius: Theme.radius.md
    // Where the tooltip goes: "below" or "above" right-aligned, "center" below, or "left".
    property string tipSide: "below"
    readonly property bool usable: active && enabled
    readonly property string tooltipText: tooltip.showing ? tooltip.text : ""

    signal clicked

    function press(): void {
        if (usable)
            clicked();
    }

    implicitWidth: Theme.size.control.height
    implicitHeight: Theme.size.control.height
    opacity: shown || activeFocus ? 1 : 0
    activeFocusOnTab: focusable && usable
    Accessible.role: Accessible.Button
    Accessible.name: label
    Keys.onSpacePressed: press()
    Keys.onReturnPressed: press()
    Keys.onEnterPressed: press()

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.fast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    Item {
        anchors.fill: parent
        opacity: root.usable || !root.dimDisabled ? 1 : Theme.opacity.disabled

        Rectangle {
            anchors.fill: parent
            radius: root.cornerRadius
            color: !root.usable ? root.restColor : area.pressed ? Theme.color.active : root.hovered ? root.hoverColor : root.restColor

            Behavior on color {
                ColorAnimation {
                    duration: Theme.motion.duration.fast
                }
            }
        }

        Icon {
            anchors.centerIn: parent
            glyph: root.glyph
            size: root.glyphSize
            color: root.glyphColor
            rotation: root.glyphRotation

            Behavior on rotation {
                NumberAnimation {
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
            }
        }
    }

    MouseArea {
        id: area

        anchors.fill: parent
        hoverEnabled: true
        onClicked: root.press()
    }

    FocusRing {
        shown: root.activeFocus
        cornerRadius: root.cornerRadius
    }

    Tooltip {
        id: tooltip

        x: root.tipSide === "left" ? -width - Theme.space.xs : root.tipSide === "center" ? (root.width - width) / 2 : root.width - width
        y: root.tipSide === "left" ? (root.height - height) / 2 : root.tipSide === "above" ? -height - Theme.space.xs : root.height + Theme.space.xs
        z: 10
        text: root.label
        hovered: root.enabled && root.hovered
    }
}
