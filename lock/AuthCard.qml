pragma ComponentBehavior: Bound

// The lock card's middle column (docs/design.md section 5): the clock, the date, the hexagonal avatar, the password capsule and the hint line.
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Ely.Generated
import qs
import "modules/bar/format.mjs" as Format
import qs.components

Item {
    id: card

    required property Auth auth
    readonly property string user: Quickshell.env("USER") ?? ""
    readonly property bool unavailable: auth.messageKey === "lock.error.pam_unavailable"
    readonly property bool verifying: auth.phase === "verifying"
    readonly property string hint: auth.messageKey !== "" && !unavailable ? Strings.text(auth.messageKey) : ""
    readonly property real dot: 2 * Theme.size.control.statusDot
    // The column without the avatar: the clock, the date, the capsule or the error bar, and two message lines under it.
    readonly property real restHeight: clockRow.implicitHeight + dateText.implicitHeight + (unavailable ? errorBar.height : Theme.size.auth.fieldHeight) + 2 * (Theme.space.sm + messageMetrics.height) + 2 * Theme.space.md

    // Test reader: what the column shows.
    function snapshot(): var {
        return {
            focused: field.activeFocus,
            placeholder: placeholder.visible ? placeholder.text : "",
            // Whether the compositor has given this surface the keyboard.
            windowActive: Window.active,
            readOnly: field.readOnly,
            length: field.length,
            hint: hint,
            capsLock: capsHint.visible,
            error: unavailable ? errorText.text : null,
            capsule: Math.round(capsule.width),
            avatar: avatar.visible,
            // Where the capsule and the hint line are on the screen.
            capsuleRect: place(capsule),
            hintRect: place(hintText),
            errorRect: unavailable ? place(errorBar) : null,
            errorElided: errorText.truncated,
            dotsRect: place(dots),
            fieldRect: place(field),
            hour: hourText.text,
            minute: minuteText.text
        };
    }

    // Test reader: item's rectangle in the surface's coordinates.
    function place(item: Item): var {
        const rect = item.mapToItem(null, 0, 0, item.width, item.height);
        return {
            x: rect.x,
            y: rect.y,
            width: rect.width,
            height: rect.height
        };
    }

    function focusField(): void {
        field.forceActiveFocus();
        auth.checkCapsLock();
    }

    // While PAM is unavailable the error bar stands in for the capsule until a typed character, which goes into the capsule; other keys leave it up.
    Keys.onPressed: event => {
        if (!card.unavailable || !/^[^\x00-\x1f\x7f]+$/.test(event.text))
            return;
        card.auth.dismiss();
        field.forceActiveFocus();
        field.insert(field.cursorPosition, event.text);
        event.accepted = true;
    }

    Connections {
        target: card.auth

        function onRejected(): void {
            field.clear();
            if (card.unavailable)
                card.forceActiveFocus();
            else
                field.forceActiveFocus();
        }
    }

    SystemClock {
        id: systemClock

        precision: SystemClock.Minutes
    }

    FontMetrics {
        id: hourMetrics

        font: hourText.font
    }

    FontMetrics {
        id: minuteMetrics

        font: minuteText.font
    }

    FontMetrics {
        id: messageMetrics

        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }

    Column {
        anchors.centerIn: parent
        spacing: Theme.space.md

        Row {
            id: clockRow

            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.space.sm

            Text {
                id: hourText

                text: Strings.formatDate(systemClock.date, "common.format.hour")
                color: Theme.color.focus
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.lockHour
                font.weight: Theme.font.weight.medium
                font.features: {
                    "tnum": 1
                }
            }

            // Its digits' tops level with the hour's.
            Text {
                id: minuteText

                y: hourMetrics.ascent + hourMetrics.tightBoundingRect("0").y - minuteMetrics.ascent - minuteMetrics.tightBoundingRect("0").y
                text: Strings.formatDate(systemClock.date, "common.format.minute")
                color: Theme.color.focus
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.hero
                font.weight: Theme.font.weight.medium
                font.features: {
                    "tnum": 1
                }
            }
        }

        Text {
            id: dateText

            anchors.horizontalCenter: parent.horizontalCenter
            text: Strings.formatDate(systemClock.date, "common.format.date_long")
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.lg
            font.weight: Theme.font.weight.medium
        }

        // Points left and right; left out on a screen too short for it.
        Item {
            id: avatar

            anchors.horizontalCenter: parent.horizontalCenter
            width: Theme.size.lock.avatarWidth
            height: Theme.size.lock.avatarHeight
            visible: card.height >= card.restHeight + Theme.space.md + height

            Shape {
                id: hexagon

                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                layer.enabled: true

                ShapePath {
                    strokeColor: "transparent"
                    fillColor: Theme.color.surface

                    PathPolyline {
                        path: [Qt.point(0, hexagon.height / 2), Qt.point(hexagon.width / 4, 0), Qt.point(hexagon.width * 3 / 4, 0), Qt.point(hexagon.width, hexagon.height / 2), Qt.point(hexagon.width * 3 / 4, hexagon.height), Qt.point(hexagon.width / 4, hexagon.height), Qt.point(0, hexagon.height / 2)]
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: face.status !== Image.Ready
                text: card.user.charAt(0).toUpperCase()
                textFormat: Text.PlainText
                color: Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.xxl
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
                maskSource: hexagon
            }
        }

        Column {
            anchors.horizontalCenter: parent.horizontalCenter
            width: Theme.size.auth.fieldWidth
            spacing: Theme.space.sm

            Rectangle {
                id: capsule

                // The morphing shape and lock.verifying, with the capsule's own padding.
                readonly property real verifyingWidth: 2 * Theme.space.md + Theme.size.icon.md + Theme.space.sm + verifyingText.implicitWidth

                anchors.horizontalCenter: parent.horizontalCenter
                width: card.verifying ? verifyingWidth : Theme.size.auth.fieldWidth
                height: Theme.size.auth.fieldHeight
                visible: !card.unavailable
                radius: Theme.radius.full
                color: Theme.color.sunken
                clip: true

                Behavior on width {
                    NumberAnimation {
                        duration: Theme.motion.duration.base
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                    }
                }

                Item {
                    anchors.fill: parent
                    opacity: card.verifying ? 0 : 1

                    Behavior on opacity {
                        NumberAnimation {
                            duration: Theme.motion.duration.base
                        }
                    }

                    Icon {
                        id: lockIcon

                        anchors.left: parent.left
                        anchors.leftMargin: Theme.space.md
                        anchors.verticalCenter: parent.verticalCenter
                        glyph: "lock"
                        size: Theme.size.icon.sm
                        color: Theme.color.fgSubtle
                    }

                    TextInput {
                        id: field

                        anchors.left: lockIcon.right
                        anchors.right: submit.left
                        anchors.leftMargin: Theme.space.sm
                        anchors.rightMargin: Theme.space.sm
                        anchors.verticalCenter: parent.verticalCenter
                        echoMode: TextInput.Password
                        readOnly: card.auth.phase !== "ready"
                        // The dots below stand for the characters.
                        opacity: 0
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                        Accessible.name: placeholder.text
                        Keys.onPressed: event => {
                            card.auth.checkCapsLock();
                            if (event.key === Qt.Key_Escape) {
                                clear();
                                event.accepted = true;
                            }
                        }
                        onAccepted: card.auth.submit(text)
                    }

                    Text {
                        id: placeholder

                        anchors.left: field.left
                        anchors.verticalCenter: parent.verticalCenter
                        visible: field.length === 0
                        text: Strings.text(card.auth.anyPassword ? "lock.password.any_text" : "lock.password.placeholder")
                        color: Theme.color.fgSubtle
                        font: field.font
                    }

                    Item {
                        anchors.fill: field
                        clip: true

                        // Past the field's width the newest dots stay in view.
                        Row {
                            id: dots

                            x: Math.min(0, parent.width - width)
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.space.xs

                            Repeater {
                                model: field.length

                                Rectangle {
                                    width: card.dot
                                    height: card.dot
                                    radius: Theme.radius.full
                                    color: Theme.color.fg

                                    NumberAnimation on scale {
                                        from: 0
                                        to: 1
                                        duration: Theme.motion.duration.fast
                                    }

                                    NumberAnimation on opacity {
                                        from: 0
                                        to: 1
                                        duration: Theme.motion.duration.fast
                                    }
                                }
                            }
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
                        color: field.length > 0 ? Theme.color.focus : Theme.color.surface
                        Accessible.role: Accessible.Button
                        Accessible.name: Strings.text("lock.unlock")

                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motion.duration.fast
                            }
                        }

                        Icon {
                            anchors.centerIn: parent
                            glyph: "arrow_forward"
                            color: field.length > 0 ? Theme.color.onAccent : Theme.color.fgMuted
                        }

                        TapHandler {
                            onTapped: card.auth.submit(field.text)
                        }
                    }
                }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.space.md
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.sm
                    opacity: card.verifying ? 1 : 0

                    Behavior on opacity {
                        NumberAnimation {
                            duration: Theme.motion.duration.base
                        }
                    }

                    // The loading indicator of docs/design.md 1.8 rule 5: a rounded pentagon, hexagon and circle in turn.
                    Shape {
                        id: morph

                        // 0 the pentagon, 1 the hexagon, 2 the circle, 3 the pentagon again.
                        property real phase: 0

                        anchors.verticalCenter: parent.verticalCenter
                        width: Theme.size.icon.md
                        height: Theme.size.icon.md
                        preferredRendererType: Shape.CurveRenderer

                        // A regular n-gon's radius at angle a, its corners at 1; n 0 is the circle; a fifth of the circle rounds the corners.
                        function radius(n: int, a: real): real {
                            if (n === 0)
                                return 1;
                            const side = 2 * Math.PI / n;
                            return 0.8 * Math.cos(Math.PI / n) / Math.cos(a % side - side / 2) + 0.2;
                        }

                        ShapePath {
                            strokeColor: "transparent"
                            fillColor: Theme.color.focus

                            PathPolyline {
                                path: {
                                    const shapes = [5, 6, 0, 5];
                                    const step = Math.min(Math.floor(morph.phase), 2);
                                    const mix = morph.phase - step;
                                    const half = morph.width / 2;
                                    const points = [];
                                    for (let i = 0; i <= 48; i++) {
                                        const a = 2 * Math.PI * i / 48;
                                        const r = half * ((1 - mix) * morph.radius(shapes[step], a) + mix * morph.radius(shapes[step + 1], a));
                                        points.push(Qt.point(half + r * Math.sin(a), half - r * Math.cos(a)));
                                    }
                                    return points;
                                }
                            }
                        }

                        SequentialAnimation on phase {
                            running: card.verifying
                            loops: Animation.Infinite

                            NumberAnimation {
                                from: 0
                                to: 1
                                duration: Theme.motion.duration.slow
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }

                            NumberAnimation {
                                from: 1
                                to: 2
                                duration: Theme.motion.duration.slow
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }

                            NumberAnimation {
                                from: 2
                                to: 3
                                duration: Theme.motion.duration.slow
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }
                        }
                    }

                    Text {
                        id: verifyingText

                        anchors.verticalCenter: parent.verticalCenter
                        text: Strings.text("lock.verifying")
                        color: Theme.color.fgMuted
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                    }
                }
            }

            // PAM could not be used: the capsule gives way to an error bar until the next key.
            Rectangle {
                id: errorBar

                anchors.horizontalCenter: parent.horizontalCenter
                width: Theme.size.auth.fieldWidth
                height: Math.max(Theme.size.auth.fieldHeight, errorText.implicitHeight + 2 * Theme.space.sm)
                visible: card.unavailable
                radius: Theme.radius.full
                color: Theme.color.dangerSubtle

                Text {
                    id: errorText

                    anchors.fill: parent
                    anchors.leftMargin: Theme.space.lg
                    anchors.rightMargin: Theme.space.lg
                    verticalAlignment: Text.AlignVCenter
                    horizontalAlignment: Text.AlignHCenter
                    text: Format.fill(Strings.text("lock.error.pam_unavailable"), {
                        detail: card.auth.detail
                    })
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    // Two lines fit the card on the smallest screen, 640 x 400; PAM's text stays out of the logs, so the rest is cut.
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    color: Theme.color.danger
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }
            }

            Text {
                id: hintText

                width: Theme.size.auth.fieldWidth
                visible: opacity > 0
                text: card.hint
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
                color: Theme.color.danger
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
