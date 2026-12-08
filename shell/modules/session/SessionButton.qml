// One square button of the session menu (docs/design.md section 13): icon over label, hover background, the loading indicator while its action runs, and its staggered entrance each time the menu opens.
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Ely.Generated

Item {
    id: button

    // The menu, whose opened signal starts the entrance.
    required property var menu
    required property string glyph
    required property string label
    // The power-off button: its icon turns color.danger while hovered or focused.
    required property bool danger
    required property bool focused
    required property bool waiting
    // Place in the row, which delays the entrance by motion.duration.stagger per button.
    required property int order
    readonly property bool hovered: mouse.containsMouse
    readonly property color iconColor: danger && (hovered || focused) ? Theme.color.danger : Theme.color.fg
    property bool entered: false

    signal clicked

    width: Theme.size.session.button
    height: Theme.size.session.button
    opacity: 0
    scale: Theme.motion.scale.enter
    Accessible.role: Accessible.Button
    Accessible.name: label

    Connections {
        target: button.menu

        function onOpened(): void {
            button.entered = false;
            enter.restart();
        }
    }

    SequentialAnimation {
        id: enter

        onFinished: button.entered = true

        PropertyAction {
            target: button
            property: "opacity"
            value: 0
        }

        PauseAnimation {
            duration: button.order * Theme.motion.duration.stagger
        }

        ParallelAnimation {
            NumberAnimation {
                target: button
                property: "scale"
                from: Theme.motion.scale.enter
                to: 1
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: button
                property: "opacity"
                from: 0
                to: 1
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }
    }

    Repeater {
        model: Theme.shadow.raised

        RectangularShadow {
            required property var modelData

            anchors.fill: parent
            radius: Theme.radius.xxl
            blur: modelData.blur
            offset: Qt.vector2d(modelData.x, modelData.y)
            color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.xxl
        color: button.hovered ? Theme.color.hover : Theme.color.surface

        Behavior on color {
            ColorAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    Column {
        anchors.centerIn: parent
        spacing: Theme.space.sm

        Item {
            anchors.horizontalCenter: parent.horizontalCenter
            width: Theme.size.icon.xl
            height: Theme.size.icon.xl

            Text {
                anchors.centerIn: parent
                visible: !button.waiting
                text: button.glyph
                color: button.iconColor
                font.family: Theme.font.family.icon
                font.pixelSize: Theme.size.icon.xl

                Behavior on color {
                    ColorAnimation {
                        duration: Theme.motion.duration.fast
                    }
                }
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
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: button.label
            textFormat: Text.PlainText
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
        }
    }

    // Clicks never move the keyboard focus, so they leave the focus ring where it is.
    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        onClicked: button.clicked()
    }
}
