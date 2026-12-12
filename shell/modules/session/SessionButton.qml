// One square button of the session menu (docs/design.md section 13): its icon on color.surface, or on the sliding focus background while focused, the hover background, and the loading indicator while its action runs.
import QtQuick
import QtQuick.Shapes
import Ely.Generated
import "../bar/pointer.mjs" as Pointer

Item {
    id: button

    required property string glyph
    required property string label
    required property bool focused
    required property bool waiting
    // The pointer in the window's coordinates, (-1, -1) when it is not on the window; the bar's popout feeds it, as hover handlers inside it see no pointer.
    required property point pointer
    // Counts the moves of the layout under a still pointer (view.shifts), so the hit test runs again on them.
    required property int shifts
    readonly property bool hovered: Pointer.under(button, pointer, shifts)

    signal clicked

    width: Theme.size.session.button
    height: Theme.size.session.button
    Accessible.role: Accessible.Button
    Accessible.name: label

    Rectangle {
        anchors.fill: parent
        visible: !button.focused || button.hovered
        radius: Theme.radius.frame
        color: button.hovered ? Theme.color.hover : Theme.color.surface

        Behavior on color {
            ColorAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    Text {
        anchors.centerIn: parent
        visible: !button.waiting
        text: button.glyph
        color: Theme.color.fg
        font.family: Theme.font.family.icon
        font.pixelSize: Theme.size.icon.xl
    }

    // The loading indicator of docs/design.md section 2.5.
    Shape {
        anchors.centerIn: parent
        width: Theme.size.icon.md
        height: Theme.size.icon.md
        visible: button.waiting
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: Theme.color.fgSubtle
            strokeWidth: Theme.border.width.focus
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathAngleArc {
                centerX: Theme.size.icon.md / 2
                centerY: Theme.size.icon.md / 2
                radiusX: (Theme.size.icon.md - Theme.border.width.focus) / 2
                radiusY: radiusX
                startAngle: 0
                sweepAngle: 270
            }
        }

        RotationAnimation on rotation {
            from: 0
            to: 360
            duration: Theme.motion.duration.bootLoop
            loops: Animation.Infinite
            running: button.waiting
        }
    }

    // Clicks never move the keyboard focus.
    MouseArea {
        anchors.fill: parent
        onClicked: button.clicked()
    }
}
