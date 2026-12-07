pragma ComponentBehavior: Bound

// The lock screen's password card (docs/design.md sections 2.5 and 5): avatar and user name in a row, the password field with its submit button, and the hint line.
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Ely.Generated
import qs
import "modules/bar"
import "modules/bar/format.mjs" as Format

Item {
    id: card

    required property Auth auth
    property bool entered: false
    // False once there has been no input for motion.duration.lockIdleFade; the card fades out and the clock stays.
    property bool awake: true
    property real shake: 0
    readonly property string user: Quickshell.env("USER") ?? ""
    readonly property bool unavailable: auth.messageKey === "lock.error.pam_unavailable"
    readonly property string hint: auth.phase === "verifying" ? Strings.text("lock.verifying") : auth.messageKey !== "" && !unavailable ? Strings.text(auth.messageKey) : ""

    // Test reader: what the card shows.
    function snapshot(): var {
        return {
            visible: visible,
            awake: awake,
            settled: opacity === 1 && fader.opacity === 1,
            focused: field.activeFocus,
            // Whether the compositor has given this surface the keyboard.
            windowActive: Window.active,
            readOnly: field.readOnly,
            length: field.length,
            hint: hint,
            capsLock: capsHint.visible,
            error: unavailable ? errorText.text : null
        };
    }

    function wake(): void {
        awake = true;
        idle.restart();
    }

    width: Theme.size.auth.fieldWidth + 2 * Theme.space.lg
    height: body.implicitHeight + 2 * Theme.space.lg
    opacity: entered ? 1 : 0
    transform: Translate {
        x: card.shake
    }
    // While PAM is unavailable the error bar stands in for the field; the next typed character brings the field back with it.
    // Other keys (the Enter that submitted the failed attempt among them) leave the error up.
    Keys.onPressed: event => {
        if (!card.unavailable || !/^[^\x00-\x1f\x7f]+$/.test(event.text))
            return;
        card.auth.dismiss();
        field.forceActiveFocus();
        field.insert(field.cursorPosition, event.text);
        event.accepted = true;
    }

    Behavior on opacity {
        NumberAnimation {
            duration: Theme.motion.duration.slow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
        }
    }

    Component.onCompleted: {
        field.forceActiveFocus();
        idle.restart();
        auth.checkCapsLock();
    }

    Connections {
        target: card.auth

        function onRejected(): void {
            field.clear();
            if (card.unavailable)
                card.forceActiveFocus();
            else
                field.forceActiveFocus();
            shake.restart();
        }
    }

    Timer {
        id: idle

        interval: Theme.motion.duration.lockIdleFade
        onTriggered: card.awake = false
    }

    // 0 → +nudge → −nudge → 0, twice, over motion.duration.slow.
    SequentialAnimation {
        id: shake

        loops: 2

        NumberAnimation {
            target: card
            property: "shake"
            to: Theme.motion.distance.nudge
            duration: Theme.motion.duration.slow / 6
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }

        NumberAnimation {
            target: card
            property: "shake"
            to: -Theme.motion.distance.nudge
            duration: Theme.motion.duration.slow / 6
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }

        NumberAnimation {
            target: card
            property: "shake"
            to: 0
            duration: Theme.motion.duration.slow / 6
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
        }
    }

    Item {
        id: fader

        anchors.fill: parent
        opacity: card.awake ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.base
            }
        }

        // shadow.modal: two layers under the card.
        Repeater {
            model: Theme.shadow.modal

            RectangularShadow {
                required property var modelData

                anchors.fill: parent
                offset.x: modelData.x
                offset.y: modelData.y
                blur: modelData.blur
                radius: Theme.radius.xxl
                color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
            }
        }

        Rectangle {
            id: background

            anchors.fill: parent
            radius: Theme.radius.xxl
            color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
        }

        Column {
            id: body

            x: Theme.space.lg
            y: Theme.space.lg
            width: Theme.size.auth.fieldWidth
            spacing: Theme.space.md

            Row {
                spacing: Theme.space.sm

                Rectangle {
                    readonly property real diameter: Theme.size.auth.avatar * 3 / 4

                    width: diameter
                    height: diameter
                    radius: Theme.radius.full
                    color: Theme.color.overlay
                    clip: true

                    Text {
                        anchors.centerIn: parent
                        visible: face.status !== Image.Ready
                        text: card.user.charAt(0).toUpperCase()
                        textFormat: Text.PlainText
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.lg
                    }

                    Rectangle {
                        id: mask

                        anchors.fill: parent
                        radius: Theme.radius.full
                        visible: false
                        layer.enabled: true
                    }

                    Image {
                        id: face

                        anchors.fill: parent
                        source: `file://${Quickshell.env("HOME")}/.face`
                        fillMode: Image.PreserveAspectCrop
                        visible: false
                    }

                    MultiEffect {
                        anchors.fill: parent
                        visible: face.status === Image.Ready
                        source: face
                        maskEnabled: true
                        maskSource: mask
                    }
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: card.user
                    textFormat: Text.PlainText
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.lg
                    font.weight: Theme.font.weight.medium
                }
            }

            Rectangle {
                width: parent.width
                height: Theme.size.auth.fieldHeight
                visible: !card.unavailable
                radius: Theme.radius.md
                color: Theme.color.sunken
                border.width: field.activeFocus ? Theme.border.width.focus : Theme.border.width.hairline
                border.color: field.activeFocus ? Theme.color.focus : Theme.color.borderStrong

                TextInput {
                    id: field

                    anchors.left: parent.left
                    anchors.right: submit.left
                    anchors.leftMargin: Theme.space.md
                    anchors.rightMargin: Theme.space.sm
                    anchors.verticalCenter: parent.verticalCenter
                    echoMode: TextInput.Password
                    readOnly: card.auth.phase !== "ready"
                    opacity: readOnly ? Theme.opacity.disabled : 1
                    color: Theme.color.fg
                    selectionColor: Theme.color.focus
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                    clip: true
                    Accessible.name: Strings.text("lock.password.placeholder")
                    Keys.onPressed: event => {
                        card.wake();
                        card.auth.checkCapsLock();
                        if (event.key === Qt.Key_Escape) {
                            clear();
                            event.accepted = true;
                        }
                    }
                    onAccepted: card.auth.submit(text)

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: field.length === 0
                        text: Strings.text("lock.password.placeholder")
                        color: Theme.color.fgSubtle
                        font: field.font
                    }
                }

                Rectangle {
                    id: submit

                    readonly property real diameter: Theme.size.auth.fieldHeight - 2 * Theme.space.xs

                    anchors.right: parent.right
                    anchors.rightMargin: Theme.space.xs
                    anchors.verticalCenter: parent.verticalCenter
                    width: diameter
                    height: diameter
                    radius: Theme.radius.full
                    color: card.auth.phase === "ready" ? Theme.color.accent : "transparent"
                    Accessible.role: Accessible.Button
                    Accessible.name: Strings.text("lock.unlock")

                    Icon {
                        anchors.centerIn: parent
                        visible: card.auth.phase === "ready"
                        glyph: "arrow_forward"
                        color: Theme.color.bg
                    }

                    // The loading indicator of docs/design.md section 2.5.
                    Shape {
                        anchors.centerIn: parent
                        width: Theme.size.icon.md
                        height: Theme.size.icon.md
                        visible: card.auth.phase !== "ready"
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
                            running: card.auth.phase !== "ready"
                        }
                    }

                    TapHandler {
                        onTapped: card.auth.submit(field.text)
                    }
                }
            }

            // PAM could not be used: the field gives way to an error bar until the next key.
            Rectangle {
                width: parent.width
                height: errorText.implicitHeight + 2 * Theme.space.sm
                visible: card.unavailable
                radius: Theme.radius.md
                color: Theme.color.dangerSubtle

                Text {
                    id: errorText

                    anchors.fill: parent
                    anchors.margins: Theme.space.sm
                    text: Format.fill(Strings.text("lock.error.pam_unavailable"), {
                        detail: card.auth.detail
                    })
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.color.danger
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }
            }

            Text {
                width: parent.width
                visible: opacity > 0
                text: card.hint
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
                color: card.auth.phase === "verifying" ? Theme.color.fgSubtle : Theme.color.danger
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
                opacity: card.hint !== "" ? 1 : 0

                Behavior on opacity {
                    NumberAnimation {
                        duration: Theme.motion.duration.base
                    }
                }
            }

            Row {
                id: capsHint

                anchors.horizontalCenter: parent.horizontalCenter
                visible: card.auth.capsLock
                spacing: Theme.space.xs

                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "keyboard_capslock"
                    color: Theme.color.warning
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Strings.text("lock.caps_lock")
                    color: Theme.color.warning
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }
            }
        }
    }
}
