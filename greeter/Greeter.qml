pragma ComponentBehavior: Bound

// The login screen (docs/design.md sections 2.6 and 4) on the first screen, as the layer ely-greeter; /etc/ely/greeter.json (modules/nixos/ely-desktop/greeter.nix) lists the users, the session command and the attempt timeout.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import "modules/background"
import "modules/ai-panel"
import "modules/bar"

Scope {
    id: root

    // text() reads the file on first use (blockLoading), so the config is there for every component at creation.
    readonly property var config: JSON.parse(configFile.text())
    readonly property var users: config.users
    readonly property string lastUser: lastUserFile.loaded ? lastUserFile.text().trim() : ""
    property int index: Math.max(0, users.findIndex(user => user.name === lastUser))
    readonly property var account: users.length > 0 ? users[Math.min(index, users.length - 1)] : null

    function switchUser(by: int): void {
        if (flow.ui !== "submit" || users.length < 2)
            return;
        index = (index + by + users.length) % users.length;
        console.info(`greeter: ${by < 0 ? "previous" : "next"} user`);
    }

    IpcHandler {
        target: "greeter"

        // Test reader: the login flow, the UI states so far and what the screen shows.
        function state(): string {
            return JSON.stringify({
                ui: flow.ui,
                reason: flow.state.reason,
                trail: flow.trail,
                users: root.users.map(user => user.name),
                user: root.account?.name ?? null,
                card: surface.card?.snapshot() ?? null,
                unreachable: surface.unreachableText,
                noUsers: surface.noUsersText,
                power: surface.power.snapshot(),
                faded: surface.content.opacity === 0,
                settled: surface.settled,
                handoff: surface.handoff,
                pid: Quickshell.processId
            });
        }
    }

    FileView {
        id: configFile

        path: "/etc/ely/greeter.json"
        blockLoading: true
        printErrors: true
        onLoadFailed: error => console.error(`greeter: cannot read ${path}: ${FileViewError.toString(error)}`)
    }

    // The user who logged in last; missing until the first login on this machine.
    FileView {
        id: lastUserFile

        path: root.config.lastUserFile
        blockLoading: true
        blockWrites: true
        onLoadFailed: error => {
            if (error !== FileViewError.FileNotFound)
                console.error(`greeter: cannot read ${path}: ${FileViewError.toString(error)}`);
        }
        onSaveFailed: error => console.error(`greeter: cannot write ${path}: ${FileViewError.toString(error)}`)
    }

    // There while the boot splash waits on the greeter (modules/nixos/ely-desktop/boot.nix): writing to it once the first frame is on screen lets Plymouth quit.
    FileView {
        id: drawnFile

        path: "/run/ely-boot/greeter-drawn"
        blockLoading: true
        blockWrites: true
        atomicWrites: false
        onLoadFailed: error => {
            if (error !== FileViewError.FileNotFound)
                console.error(`greeter: cannot read ${path}: ${FileViewError.toString(error)}`);
        }
        onSaveFailed: error => console.error(`greeter: cannot write ${path}: ${FileViewError.toString(error)}`)
    }

    Login {
        id: flow

        user: root.account?.name ?? ""
        session: root.config.session
        timeoutSeconds: root.config.timeoutSeconds
        onRemember: lastUserFile.setText(`${user}\n`)
    }

    PanelWindow {
        id: surface

        readonly property alias content: content
        readonly property alias power: power
        readonly property Card card: cardLoader.item as Card
        readonly property string unreachableText: flow.ui === "unreachable" ? Strings.text("greeter.error.greetd_unavailable") : ""
        readonly property string noUsersText: root.users.length === 0 ? Strings.text("greeter.error.no_users") : ""
        // False until the first frame is up; the handoff of section 2.6 starts from there.
        property bool entered: false
        // Test reader: what the first frame draws over color.wallpaper.base, recorded before the handoff starts.
        property list<string> handoff
        readonly property bool settled: entered && !mark.moving && powerItem.opacity === 1 && powerItem.lift === 0
        readonly property list<real> standard: [...Theme.motion.curve.standard, 1, 1]
        readonly property list<real> decelerate: [...Theme.motion.curve.decelerate, 1, 1]

        screen: Quickshell.screens[0]
        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-greeter"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        color: Theme.color.wallpaper.base
        Component.onCompleted: {
            handoff = [["wallpaper", wallpaper], ["halo", halo], ["mark", mark], ["clock", clockItem], ["date", dateItem], ["card", cardItem], ["previous", previousItem], ["next", nextItem], ["power", powerItem]].filter(([, item]) => item.visible && item.opacity > 0).map(([name]) => name);
            entered = true;
        }

        // The whole screen fades to color.wallpaper.base before greetd starts the session, and back when the session does not start.
        Item {
            id: content

            anchors.fill: parent

            Connections {
                target: flow

                function onFadeOut(): void {
                    fadeIn.stop();
                    fadeOut.restart();
                }

                function onFadeIn(): void {
                    fadeOut.stop();
                    fadeIn.restart();
                }
            }

            NumberAnimation {
                id: fadeOut

                target: content
                property: "opacity"
                to: 0
                duration: Theme.motion.duration.handoff
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
                onFinished: flow.dispatch({
                    type: "fadedOut"
                })
            }

            NumberAnimation {
                id: fadeIn

                target: content
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: surface.decelerate
                onFinished: flow.dispatch({
                    type: "fadedIn"
                })
            }

            // The handoff frame has nothing over color.wallpaper.base but the halo and the mark; the wallpaper comes in with the handoff.
            Wallpaper {
                id: wallpaper

                anchors.fill: parent
                opacity: surface.entered ? 1 : 0

                Behavior on opacity {
                    NumberAnimation {
                        duration: Theme.motion.duration.handoff
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: surface.standard
                    }
                }
            }

            Glow {
                id: halo

                glowColor: Theme.color.wallpaper.glowLocal
                glowOpacity: 1
                centerX: content.width / 2
                centerY: content.height / 2
                radiusX: Theme.size.boot.halo / 2
                radiusY: Theme.size.boot.halo / 2
                opacity: surface.entered ? 0 : Theme.opacity.boot.haloMin

                Behavior on opacity {
                    NumberAnimation {
                        duration: Theme.motion.duration.handoff
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: surface.standard
                    }
                }
            }

            // Mark, clock, date and card, centred an eighth of the screen above its middle.
            Column {
                id: column

                anchors.horizontalCenter: parent.horizontalCenter
                y: parent.height * 3 / 8 - height / 2
                spacing: 0

                Item {
                    id: markSlot

                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Theme.size.mark.greeter
                    height: Theme.size.mark.greeter + Theme.space.xl
                }

                Staggered {
                    id: clockItem

                    order: 0
                    entered: surface.entered
                    anchors.horizontalCenter: parent.horizontalCenter

                    Text {
                        text: Strings.formatDate(clock.date, "common.format.time")
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.hero
                        font.weight: Theme.font.weight.light
                        font.features: {
                            "tnum": 1
                        }
                    }
                }

                Item {
                    width: 1
                    height: Theme.space.xs
                }

                Staggered {
                    id: dateItem

                    order: 1
                    entered: surface.entered
                    anchors.horizontalCenter: parent.horizontalCenter

                    Text {
                        text: Strings.formatDate(clock.date, "common.format.date_long")
                        color: Theme.color.fgMuted
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.lg
                    }
                }

                Item {
                    width: 1
                    height: Theme.space.xxxl
                }

                Staggered {
                    id: cardItem

                    order: 2
                    entered: surface.entered
                    anchors.horizontalCenter: parent.horizontalCenter

                    Loader {
                        id: cardLoader

                        active: root.account !== null && flow.ui !== "unreachable"

                        sourceComponent: Card {
                            login: flow
                            account: root.account
                            onSwitchUser: by => root.switchUser(by)
                        }
                    }

                    // greetd cannot be reached: the card gives way to this bar.
                    Rectangle {
                        visible: flow.ui === "unreachable"
                        width: Theme.size.auth.fieldWidth + 2 * Theme.space.xl
                        height: unreachableRow.implicitHeight + 2 * Theme.space.md
                        radius: Theme.radius.md
                        color: Theme.color.dangerSubtle

                        Row {
                            id: unreachableRow

                            x: Theme.space.md
                            y: Theme.space.md
                            width: parent.width - 2 * Theme.space.md
                            spacing: Theme.space.sm

                            Icon {
                                id: errorIcon

                                glyph: "error"
                                color: Theme.color.danger
                            }

                            Text {
                                width: parent.width - errorIcon.width - parent.spacing
                                text: surface.unreachableText
                                wrapMode: Text.Wrap
                                color: Theme.color.danger
                                font.family: Theme.font.family.sans
                                font.pixelSize: Theme.font.size.sm
                            }
                        }
                    }

                    Text {
                        visible: root.users.length === 0 && flow.ui !== "unreachable"
                        text: surface.noUsersText
                        color: Theme.color.danger
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                    }
                }
            }

            Staggered {
                id: previousItem

                order: 2
                entered: surface.entered
                visible: root.users.length > 1 && cardLoader.item !== null
                anchors.right: column.left
                anchors.rightMargin: Theme.space.lg
                y: column.y + column.height - (surface.card?.height ?? 0) / 2 - height / 2

                Chevron {
                    glyph: "chevron_left"
                    label: Strings.text("greeter.user.previous")
                    onActivated: root.switchUser(-1)
                }
            }

            Staggered {
                id: nextItem

                order: 2
                entered: surface.entered
                visible: root.users.length > 1 && cardLoader.item !== null
                anchors.left: column.right
                anchors.leftMargin: Theme.space.lg
                y: column.y + column.height - (surface.card?.height ?? 0) / 2 - height / 2

                Chevron {
                    glyph: "chevron_right"
                    label: Strings.text("greeter.user.next")
                    onActivated: root.switchUser(1)
                }
            }

            // The mark starts as the handoff frame's ring and dot at size.mark.boot in the middle of the screen, then moves into the column at size.mark.greeter.
            Mark {
                id: mark

                readonly property bool moving: x !== column.x + markSlot.x || y !== column.y + markSlot.y || width !== Theme.size.mark.greeter

                width: surface.entered ? Theme.size.mark.greeter : Theme.size.mark.boot
                x: surface.entered ? column.x + markSlot.x : (content.width - width) / 2
                y: surface.entered ? column.y + markSlot.y : (content.height - height) / 2

                Behavior on width {
                    NumberAnimation {
                        duration: Theme.motion.duration.handoff
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: surface.standard
                    }
                }

                Behavior on x {
                    NumberAnimation {
                        duration: Theme.motion.duration.handoff
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: surface.standard
                    }
                }

                Behavior on y {
                    NumberAnimation {
                        duration: Theme.motion.duration.handoff
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: surface.standard
                    }
                }
            }

            Staggered {
                id: powerItem

                order: 3
                entered: surface.entered
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Theme.space.xl

                Power {
                    id: power
                }
            }
        }

        Connections {
            id: firstFrame

            enabled: drawnFile.loaded
            target: content.Window.window

            function onFrameSwapped(): void {
                firstFrame.enabled = false;
                console.info("greeter: first frame swapped");
                drawnFile.setText("drawn\n");
            }
        }

        SystemClock {
            id: clock

            precision: SystemClock.Minutes
        }
    }
}
