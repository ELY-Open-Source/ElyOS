pragma ComponentBehavior: Bound

// The login screen (docs/design.md sections 2.6 and 4) on the first screen, as the layer ely-greeter; /etc/ely/greeter.json (modules/nixos/ely-desktop/greeter.nix) lists the users, the session command and the attempt timeout.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import "modules/background"
import "modules/bar/motion.mjs" as Motion
import qs.components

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
                card: surface.cardState(),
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
        readonly property alias power: corner
        readonly property string unreachableText: flow.ui === "unreachable" ? Strings.text("greeter.error.greetd_unavailable") : ""
        readonly property string noUsersText: root.users.length === 0 ? Strings.text("greeter.error.no_users") : ""
        // False until the first frame is up; the handoff of section 2.6 starts from there.
        property bool entered: false
        // Test reader: what the first frame draws over color.wallpaper.base, recorded before the handoff starts.
        property list<string> handoff
        // 0 at the square, 1 at the card; cardExpand passes 1 on its overshoot.
        property real spread: 0
        property bool expanded: false
        readonly property int seed: Theme.size.lock.seed
        readonly property int cardWidth: Theme.size.auth.fieldWidth + 2 * Theme.space.xl
        readonly property int cardHeight: Math.ceil(card.implicitHeight) + 2 * Theme.space.xl
        readonly property bool settled: expanded && card.settled
        readonly property list<real> standard: [...Theme.motion.curve.standard, 1, 1]

        // Test reader: the card's column, its rectangle on the screen, what it shows from the top down and the path it opened on.
        function cardState(): var {
            const places = card.snapshot().places;
            const drawn = frame.mapToItem(null, 0, 0, frame.width, frame.height);
            const order = [["mark", mark.drawnTop], ...Object.entries(places)].filter(([, y]) => y !== null).sort((a, b) => a[1] - b[1]).map(([name]) => name);
            return Object.assign(card.snapshot(), {
                rect: {
                    x: drawn.x,
                    y: drawn.y,
                    width: drawn.width,
                    height: drawn.height
                },
                order: order,
                expand: motion.path === null ? null : {
                    ms: motion.path.ms,
                    curve: motion.path.curve
                }
            });
        }

        // The square turns upright under the mark, then opens into the card; the halo, the backdrop and the square start with the third frame.
        function open(): void {
            entered = true;
            console.info("greeter: the card opens");
            entrance.start();
        }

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
        Component.onCompleted: handoff = [["wallpaper", backdrop.opacity > 0], ["halo", halo.opacity > 0], ["mark", mark.visible], ["square", frame.opacity > 0], ["power", corner.shown || corner.failure !== null]].filter(([, drawn]) => drawn).map(([name]) => name)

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
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                onFinished: flow.dispatch({
                    type: "fadedIn"
                })
            }

            // Paused, so its glows, blurred and dimmed, are one texture the handoff fades in.
            Wallpaper {
                id: wallpaper

                anchors.fill: parent
                paused: true
                visible: false
                layer.enabled: true
            }

            Item {
                id: backdrop

                anchors.fill: parent
                layer.enabled: true
                opacity: 0

                NumberAnimation on opacity {
                    running: surface.entered
                    to: 1
                    duration: Theme.motion.duration.handoff
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: surface.standard
                }

                MultiEffect {
                    anchors.fill: parent
                    source: wallpaper
                    autoPaddingEnabled: false
                    blurEnabled: true
                    blurMax: Theme.blur.lock
                    blur: 1
                }

                Rectangle {
                    anchors.fill: parent
                    color: Theme.color.scrim
                    opacity: Theme.opacity.layer.lockScrim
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

            Item {
                id: frame

                x: (content.width - width) / 2
                y: (content.height - height) / 2
                width: surface.seed + surface.spread * (surface.cardWidth - surface.seed)
                height: surface.seed + surface.spread * (surface.cardHeight - surface.seed)
                rotation: 45
                // Not in the first frame; there from the start, so the field has the keyboard while the handoff runs.
                opacity: surface.entered ? 1 : 0

                // shadow.modal under the card.
                Repeater {
                    model: Theme.shadow.modal

                    RectangularShadow {
                        required property var modelData

                        anchors.fill: parent
                        offset.x: modelData.x
                        offset.y: modelData.y
                        blur: modelData.blur
                        radius: background.radius
                        color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
                    }
                }

                Rectangle {
                    id: background

                    anchors.fill: parent
                    radius: Theme.radius.frame + Math.min(1, surface.spread) * (Theme.radius.lock - Theme.radius.frame)
                    color: Theme.color.bg
                }

                Item {
                    anchors.fill: parent
                    clip: true

                    Card {
                        id: card

                        anchors.centerIn: parent
                        login: flow
                        account: root.account
                        canSwitch: root.users.length > 1
                        anyPassword: root.config.anyPassword
                        pointerIn: cardHover.hovered
                        avatarShown: restHeight + Theme.size.lock.avatarHeight + Theme.space.lg + 2 * Theme.space.xl <= content.height - 2 * Theme.space.lg
                        onSwitchUser: by => root.switchUser(by)
                    }
                }

                HoverHandler {
                    id: cardHover
                }
            }

            // The handoff frame's ring and dot at size.mark.boot in the middle of the screen, carried with the card to its top at size.mark.greeter.
            Mark {
                id: mark

                readonly property real reach: Math.max(0, Math.min(1, surface.spread))
                readonly property real size: Theme.size.mark.boot + reach * (Theme.size.mark.greeter - Theme.size.mark.boot)
                readonly property real drawnTop: (1 - reach) * (content.height - size) / 2 + reach * (frame.y + Theme.space.xl)

                dotColor: Theme.color.ai.local
                // Scaled, not resized, so its curve is built once and not again every frame.
                width: Theme.size.mark.boot
                height: width
                scale: size / Theme.size.mark.boot
                x: (content.width - width) / 2
                y: drawnTop + (size - width) / 2
            }

            // The lower right corner, where pointing shows the power buttons.
            Item {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                width: corner.width + 2 * Theme.space.xl
                height: corner.height + 2 * Theme.space.xl

                HoverHandler {
                    id: powerHover
                }

                Power {
                    id: corner

                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: Theme.space.xl
                    pointerIn: powerHover.hovered
                }
            }
        }

        SequentialAnimation {
            id: entrance

            NumberAnimation {
                target: frame
                property: "rotation"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            // The turn's last value is set in this tick, after the frame callback, so it closes the log.
            ScriptAction {
                script: console.info(`greeter: card square ended; frames ${JSON.stringify([...square.frames, square.now()])}`)
            }

            ScriptAction {
                script: motion.begin({
                    from: 0,
                    to: 1,
                    curve: [...Theme.motion.curve.cardExpand],
                    ms: Theme.motion.duration.cardExpand
                })
            }
        }

        // The square during the entrance, logged once it opens: each frame as [ms since the entrance started, rotation, width, height].
        FrameAnimation {
            id: square

            property var frames: []
            property double startedAt

            function now(): var {
                return [Date.now() - startedAt, Math.round(frame.rotation), Math.round(frame.width), Math.round(frame.height)];
            }

            running: entrance.running
            onRunningChanged: {
                if (!running)
                    return;
                frames = [];
                startedAt = Date.now();
            }
            onTriggered: frames.push(now())
        }

        // The card's size on its token, drawn and logged frame by frame: each frame as [ms since the first, the card's right edge, its bottom edge], rule 6's timing (docs/design.md 1.8) on the right edge.
        FrameAnimation {
            id: motion

            property var path: null
            property var frames: []
            property double startedAt

            function begin(path: var): void {
                motion.path = path;
                frames = [];
                startedAt = 0;
                restart();
            }

            onTriggered: {
                const now = Date.now();
                if (startedAt === 0)
                    startedAt = now;
                const at = Motion.edgeAt(path, now - startedAt);
                surface.spread = at.edge;
                frames.push([now - startedAt, Math.round(frame.x + frame.width), Math.round(frame.y + frame.height)]);
                if (!at.done)
                    return;
                stop();
                console.info(`greeter: card expand ended; frames ${JSON.stringify(frames)}`);
                surface.expanded = true;
                card.shown = true;
            }
        }

        // After the handoff frame, one still frame draws the blur at the scene graph's least visible opacity, so its first draw does not stall the motion; the entrance starts after it.
        Connections {
            id: opening

            target: content.Window.window

            function onFrameSwapped(): void {
                if (backdrop.opacity === 0) {
                    backdrop.opacity = 0.002;
                    return;
                }
                opening.enabled = false;
                surface.open();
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
    }
}
