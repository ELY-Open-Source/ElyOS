// One vertical slider of the OSD (docs/design.md section 12): the track filled from the bottom, the knob at the fill's top with the icon in it; unavailable, dimmed and empty with a hollow knob.
import QtQuick
import Ely.Generated

Rectangle {
    id: slider

    required property string glyph
    // 0 to 1.
    required property real fill
    required property color fillColor
    required property bool available
    required property string label
    readonly property real knob: Theme.size.osd.width

    width: Theme.size.osd.width
    height: Theme.size.osd.height
    radius: Theme.radius.full
    color: Theme.color.sunken
    opacity: available ? 1 : Theme.opacity.disabled
    Accessible.role: Accessible.Indicator
    Accessible.name: label

    Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: slider.knob + (slider.height - slider.knob) * slider.fill
        radius: Theme.radius.full
        color: slider.available ? slider.fillColor : "transparent"

        Behavior on height {
            NumberAnimation {
                duration: Theme.motion.duration.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }

        Rectangle {
            width: slider.knob
            height: slider.knob
            radius: Theme.radius.full
            color: slider.available ? Theme.color.fg : "transparent"
            border.width: slider.available ? 0 : Theme.border.width.focus
            border.color: Theme.color.fgDisabled

            Text {
                anchors.centerIn: parent
                visible: slider.available
                text: slider.glyph
                color: Theme.color.onAccent
                font.family: Theme.font.family.icon
                font.pixelSize: Theme.size.icon.sm
            }
        }
    }
}
