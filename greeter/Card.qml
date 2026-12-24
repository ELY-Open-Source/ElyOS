pragma ComponentBehavior: Bound

// The greeter card's column (docs/design.md section 4): a slot for the mark, the clock, the date, the hexagonal avatar with the user switch, the user name, and the password capsule with its hint lines, or in their place greetd's error bar or the no-users line.
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Ely.Generated
import qs
import "modules/bar/format.mjs" as Format
import "login.mjs" as Flow
import qs.components

Item {
    id: card

    required property Login login
    required property var account
    // The user the avatar and the name show: the switch moves account at once and this one when the old user has slid out.
    property var shownAccount: account
    required property bool canSwitch
    // Any text logs in: the user has an empty password (ely.desktop.anyPassword).
    required property bool anyPassword
    // The pointer is over the card.
    required property bool pointerIn
    // Room for the avatar on this screen.
    required property bool avatarShown
    // The entrance has reached the column: its items fade in motion.duration.stagger apart.
    property bool shown: false
    property bool capsLock: false
    // The user switch's slide: the avatar and the name move by shift and fade by fade.
    property real shift: 0
    property real fade: 1
    property int switchBy: 0
    readonly property string ui: login.ui
    readonly property bool unreachable: ui === "unreachable"
    readonly property bool editable: ui === "submit" || ui === "respond"
    readonly property bool busy: ui === "verifying" || ui === "fading" || ui === "launching"
    readonly property string hint: (ui === "submit" || ui === "returning") && login.state.hint !== "" ? Format.fill(Strings.text(login.state.hint), {
        detail: login.state.detail
    }) : ""
    readonly property real dot: 2 * Theme.size.control.statusDot
    // The user switch waits for the entrance like the rest of the card, then shows on intent (D17).
    readonly property bool chevronsShown: previous.visible && (pointerIn || field.activeFocus || previous.activeFocus || next.activeFocus || switching.running)
    // The capsule, or what stands in its place, and two message lines under it.
    readonly property real slotHeight: Theme.size.auth.fieldHeight + 2 * (Theme.space.sm + messageMetrics.height)
    // The column without the avatar.
    readonly property real restHeight: Theme.size.mark.greeter + clockRow.implicitHeight + dateText.implicitHeight + (account !== null ? nameText.implicitHeight + Theme.space.lg : 0) + slotHeight + 3 * Theme.space.lg
    readonly property bool settled: [clockItem, dateItem, avatarItem, nameItem, slotItem].every(item => item.opacity === 1)

    signal switchUser(int by)

    onSettledChanged: console.info(`greeter: the card ${settled ? "settled" : "left its settled state"}`)
    onChevronsShownChanged: console.info(`greeter: the user switch ${chevronsShown ? "shows" : "hides"}`)

    // Test reader: what the column shows.
    function snapshot(): var {
        const place = item => {
            const rect = item.mapToItem(null, 0, 0, item.width, item.height);
            return {
                x: rect.x,
                y: rect.y,
                width: rect.width,
                height: rect.height
            };
        };
        return {
            user: account?.name ?? null,
            focused: field.activeFocus,
            placeholder: placeholder.visible ? placeholder.text : "",
            readOnly: field.readOnly,
            length: field.length,
            maximumLength: field.maximumLength,
            hint: hintText.visible ? hint : "",
            capsLock: capsHint.visible,
            capsule: Math.round(capsule.width),
            capsuleRect: capsule.visible ? place(capsule) : null,
            avatar: avatarItem.visible,
            chevrons: previous.visible ? previous.opacity : 0,
            chevronsY: previous.visible ? place(previous).y + previous.height / 2 : null,
            nameY: nameItem.visible ? place(nameItem).y + nameItem.height / 2 : null,
            places: {
                clock: place(clockItem).y,
                date: place(dateItem).y,
                avatar: avatarItem.visible ? place(avatarItem).y : null,
                user: nameItem.visible ? place(nameItem).y : null,
                capsule: capsule.visible ? place(capsule).y : null
            }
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

    // The user changes at once, so a password typed during the slide goes to the new one; the old avatar and name slide out away from the side asked for, the new ones slide in from that side.
    function requestSwitch(by: int): void {
        if (!canSwitch || ui !== "submit" || switching.running)
            return;
        switchBy = by;
        shownAccount = account;
        switchUser(by);
        switching.start();
    }

    width: Theme.size.auth.fieldWidth
    implicitHeight: column.implicitHeight
    onEditableChanged: {
        if (editable)
            field.forceActiveFocus();
    }
    // The error bar replaces the field, whose text belonged to the attempt that was cut off.
    onUnreachableChanged: {
        if (unreachable)
            field.clear();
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
    }

    SequentialAnimation {
        id: switching

        ParallelAnimation {
            NumberAnimation {
                target: card
                property: "shift"
                to: -card.switchBy * Theme.motion.distance.slide
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }

            NumberAnimation {
                target: card
                property: "fade"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }
        }

        ScriptAction {
            script: {
                card.shownAccount = Qt.binding(() => card.account);
                console.info("greeter: the old user slid out");
                card.shift = card.switchBy * Theme.motion.distance.slide;
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: card
                property: "shift"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: card
                property: "fade"
                to: 1
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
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
        id: column

        width: parent.width
        spacing: Theme.space.lg

        // The mark is the greeter's own, moved here by the entrance.
        Item {
            width: 1
            height: Theme.size.mark.greeter
        }

        Staggered {
            id: clockItem

            order: 0
            shown: card.shown
            anchors.horizontalCenter: parent.horizontalCenter

            Row {
                id: clockRow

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
        }

        Staggered {
            id: dateItem

            order: 1
            shown: card.shown
            anchors.horizontalCenter: parent.horizontalCenter

            Text {
                id: dateText

                text: Strings.formatDate(systemClock.date, "common.format.date_long")
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.lg
                font.weight: Theme.font.weight.medium
            }
        }

        // Points left and right.
        Staggered {
            id: avatarItem

            order: 2
            shown: card.shown
            visible: card.account !== null && card.avatarShown
            anchors.horizontalCenter: parent.horizontalCenter

            Item {
                width: Theme.size.lock.avatarWidth
                height: Theme.size.lock.avatarHeight
                opacity: card.fade
                transform: Translate {
                    x: card.shift
                }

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
                    text: (card.shownAccount?.name ?? "").charAt(0).toUpperCase()
                    textFormat: Text.PlainText
                    color: Theme.color.fgMuted
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.xl
                }

                Image {
                    id: face

                    anchors.fill: parent
                    source: card.shownAccount !== null ? `file://${card.shownAccount.home}/.face` : ""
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
        }

        Staggered {
            id: nameItem

            order: 3
            shown: card.shown
            visible: card.account !== null
            anchors.horizontalCenter: parent.horizontalCenter

            Text {
                id: nameText

                opacity: card.fade
                text: card.shownAccount?.name ?? ""
                textFormat: Text.PlainText
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.lg
                font.weight: Theme.font.weight.medium
                transform: Translate {
                    x: card.shift
                }
            }
        }

        Staggered {
            id: slotItem

            order: 4
            shown: card.shown
            width: parent.width

            Item {
                width: parent.width
                height: card.slotHeight

                Rectangle {
                    id: capsule

                    // The morphing shape and greeter.verifying, with the capsule's own padding.
                    readonly property real verifyingWidth: 2 * Theme.space.md + Theme.size.icon.md + Theme.space.sm + verifyingText.implicitWidth

                    anchors.horizontalCenter: parent.horizontalCenter
                    width: card.busy ? verifyingWidth : Theme.size.auth.fieldWidth
                    height: Theme.size.auth.fieldHeight
                    visible: card.account !== null && !card.unreachable
                    // Hidden while greetd is unreachable, the field lost the keyboard; editable may change before this, so it takes it back here too.
                    onVisibleChanged: {
                        if (visible && card.editable)
                            field.forceActiveFocus();
                    }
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
                        opacity: card.busy ? 0 : 1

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

                            onActiveFocusChanged: console.info(`greeter: the password field ${activeFocus ? "has" : "lost"} the keyboard`)
                            anchors.left: lockIcon.right
                            anchors.right: submit.left
                            anchors.leftMargin: Theme.space.sm
                            anchors.rightMargin: Theme.space.sm
                            anchors.verticalCenter: parent.verticalCenter
                            echoMode: TextInput.Password
                            // Any text this long still fits one greetd request (greeter/login.mjs).
                            maximumLength: Flow.MAX_ANSWER_LENGTH
                            readOnly: !card.editable
                            // The dots below stand for the characters.
                            opacity: 0
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.md
                            Accessible.name: placeholder.text
                            Keys.onPressed: event => {
                                card.checkCapsLock();
                                if (event.key === Qt.Key_Escape) {
                                    clear();
                                    event.accepted = true;
                                } else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && length === 0) {
                                    card.requestSwitch(event.key === Qt.Key_Left ? -1 : 1);
                                    event.accepted = true;
                                }
                            }
                            onAccepted: card.login.submit(text)
                        }

                        Text {
                            id: placeholder

                            anchors.left: field.left
                            anchors.verticalCenter: parent.verticalCenter
                            visible: field.length === 0
                            text: Strings.text(card.anyPassword ? "greeter.password.any_text" : "greeter.password.placeholder")
                            color: Theme.color.fgSubtle
                            font: field.font
                        }

                        Item {
                            anchors.fill: field
                            clip: true

                            // Right-aligned once the dots outgrow the field, so the newest dots stay in view.
                            Row {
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
                            Accessible.name: Strings.text("greeter.submit")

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
                                onTapped: card.login.submit(field.text)
                            }
                        }
                    }

                    Row {
                        anchors.left: parent.left
                        anchors.leftMargin: Theme.space.md
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.space.sm
                        opacity: card.busy ? 1 : 0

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
                                running: card.busy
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
                            text: Strings.text("greeter.verifying")
                            color: Theme.color.fgMuted
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.md
                        }
                    }
                }

                // greetd cannot be reached: the capsule and its hint lines give way to this bar.
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Theme.size.auth.fieldWidth
                    height: Math.max(Theme.size.auth.fieldHeight, unreachableText.implicitHeight + 2 * Theme.space.sm)
                    visible: card.unreachable
                    radius: Theme.radius.full
                    color: Theme.color.dangerSubtle

                    Row {
                        anchors.centerIn: parent
                        width: parent.width - 2 * Theme.space.lg
                        spacing: Theme.space.sm

                        Icon {
                            id: errorIcon

                            anchors.verticalCenter: parent.verticalCenter
                            glyph: "error"
                            color: Theme.color.danger
                        }

                        Text {
                            id: unreachableText

                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - errorIcon.width - parent.spacing
                            text: Strings.text("greeter.error.greetd_unavailable")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            color: Theme.color.danger
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                        }
                    }
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: card.account === null && !card.unreachable
                    text: Strings.text("greeter.error.no_users")
                    color: Theme.color.danger
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                }

                Column {
                    anchors.top: parent.top
                    anchors.topMargin: Theme.size.auth.fieldHeight + Theme.space.sm
                    width: parent.width
                    visible: capsule.visible
                    spacing: Theme.space.sm

                    Text {
                        id: hintText

                        width: parent.width
                        visible: opacity > 0
                        text: card.hint
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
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
            }
        }
    }

    // After the column in the tree, so Tab goes from the field to the user switch; beside the avatar, or beside the name where the avatar has no room.
    Chevron {
        id: previous

        x: (card.width - Theme.size.lock.avatarWidth) / 2 - Theme.space.lg - width
        y: avatarItem.visible ? avatarItem.y + (avatarItem.height - height) / 2 : nameItem.y + (nameItem.height - height) / 2
        visible: card.settled && card.canSwitch && card.account !== null && !card.unreachable
        opacity: card.chevronsShown ? 1 : 0
        glyph: "chevron_left"
        label: Strings.text("greeter.user.previous")
        onActivated: card.requestSwitch(-1)

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }
    }

    Chevron {
        id: next

        x: (card.width + Theme.size.lock.avatarWidth) / 2 + Theme.space.lg
        y: previous.y
        visible: previous.visible
        opacity: previous.opacity
        glyph: "chevron_right"
        label: Strings.text("greeter.user.next")
        onActivated: card.requestSwitch(1)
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
