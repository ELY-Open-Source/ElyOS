pragma ComponentBehavior: Bound

// The greeter's input card (docs/design.md section 4): avatar, user name, the password field with its submit button, the hint line and the caps lock line.
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell.Io
import Ely.Generated
import qs
import "modules/bar"
import "modules/bar/format.mjs" as Format
import "login.mjs" as Flow

Item {
    id: card

    required property Login login
    required property var account
    property real shake: 0
    property bool capsLock: false
    readonly property string ui: login.ui
    readonly property bool editable: ui === "submit" || ui === "respond"
    readonly property bool busy: ui === "verifying" || ui === "fading" || ui === "launching"
    readonly property string hint: busy ? Strings.text("greeter.verifying") : (ui === "submit" || ui === "returning") && login.state.hint !== "" ? Format.fill(Strings.text(login.state.hint), {
        detail: login.state.detail
    }) : ""

    signal switchUser(int by)

    // Test reader: what the card shows.
    function snapshot(): var {
        return {
            user: account.name,
            focused: field.activeFocus,
            readOnly: field.readOnly,
            length: field.length,
            maximumLength: field.maximumLength,
            hint: hintText.visible ? hint : "",
            capsLock: capsHint.visible
        };
    }

    function focusField(): void {
        field.forceActiveFocus();
    }

    function checkCapsLock(): void {
        if (devices.running)
            return;
        devices.began = false;
        devices.running = true;
    }

    width: Theme.size.auth.fieldWidth + 2 * Theme.space.xl
    height: body.implicitHeight + 2 * Theme.space.xl
    transform: Translate {
        x: card.shake
    }

    Component.onCompleted: {
        field.forceActiveFocus();
        checkCapsLock();
    }

    Connections {
        target: card.login

        function onClearField(): void {
            field.clear();
            field.forceActiveFocus();
        }

        function onShake(): void {
            shakeAnimation.restart();
        }
    }

    // 0 → +nudge → −nudge → 0, twice, over motion.duration.slow.
    SequentialAnimation {
        id: shakeAnimation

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
        anchors.fill: parent
        radius: Theme.radius.xxl
        color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
    }

    Column {
        id: body

        x: Theme.space.xl
        y: Theme.space.xl
        width: Theme.size.auth.fieldWidth
        spacing: Theme.space.sm

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: Theme.size.auth.avatar
            height: Theme.size.auth.avatar
            radius: Theme.radius.full
            color: Theme.color.overlay
            clip: true

            Text {
                anchors.centerIn: parent
                visible: face.status !== Image.Ready
                text: card.account.name.charAt(0).toUpperCase()
                textFormat: Text.PlainText
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.xl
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
                source: `file://${card.account.home}/.face`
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
            anchors.horizontalCenter: parent.horizontalCenter
            text: card.account.name
            textFormat: Text.PlainText
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.lg
            font.weight: Theme.font.weight.medium
        }

        Item {
            width: 1
            height: Theme.space.xs
        }

        Rectangle {
            width: parent.width
            height: Theme.size.auth.fieldHeight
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
                // Any text this long still fits one greetd request (greeter/login.mjs).
                maximumLength: Flow.MAX_ANSWER_LENGTH
                readOnly: !card.editable
                opacity: readOnly ? Theme.opacity.disabled : 1
                color: Theme.color.fg
                selectionColor: Theme.color.focus
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
                clip: true
                Accessible.name: Strings.text("greeter.password.placeholder")
                Keys.onPressed: event => {
                    card.checkCapsLock();
                    if (event.key === Qt.Key_Escape) {
                        clear();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                        card.switchUser(event.key === Qt.Key_Left ? -1 : 1);
                        event.accepted = true;
                    }
                }
                onAccepted: card.login.submit(text)

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: field.length === 0
                    text: Strings.text("greeter.password.placeholder")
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
                color: card.editable ? Theme.color.accent : "transparent"
                Accessible.role: Accessible.Button
                Accessible.name: Strings.text("greeter.submit")

                Icon {
                    anchors.centerIn: parent
                    visible: card.editable
                    glyph: "arrow_forward"
                    color: Theme.color.onAccent
                }

                // The loading indicator of docs/design.md section 2.5.
                Shape {
                    anchors.centerIn: parent
                    width: Theme.size.icon.md
                    height: Theme.size.icon.md
                    visible: !card.editable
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
                        running: !card.editable
                    }
                }

                TapHandler {
                    onTapped: card.login.submit(field.text)
                }
            }
        }

        Text {
            id: hintText

            width: parent.width
            visible: opacity > 0
            text: card.hint
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
            color: card.busy ? Theme.color.fgSubtle : Theme.color.danger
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
            visible: card.capsLock
            spacing: Theme.space.xs

            Icon {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "keyboard_capslock"
                color: Theme.color.warning
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: Strings.text("greeter.caps_lock")
                color: Theme.color.warning
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
            }
        }
    }

    // Hyprland reports each keyboard's caps lock; the main keyboard is the one typed on.
    Process {
        id: devices

        property bool began: false

        command: ["hyprctl", "-j", "devices"]
        stdout: StdioCollector {
            onStreamFinished: {
                const main = JSON.parse(text).keyboards.find(keyboard => keyboard.main);
                card.capsLock = main?.capsLock ?? false;
            }
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                console.error("greeter: cannot start hyprctl devices");
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`greeter: hyprctl devices exited with ${code} (${status})`);
        }
    }
}
