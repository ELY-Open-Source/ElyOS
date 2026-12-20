pragma ComponentBehavior: Bound

// One screen's lock surface (docs/design.md section 5): the wallpaper blurred and dimmed; on the focused screen a square that turns upright and opens into the three-column card, which closes back into it on the unlock before everything fades.
import QtQuick
import QtQuick.Effects
import Quickshell.Hyprland
import Quickshell.Wayland
import Ely.Generated
import qs
import "modules/background"
import "modules/bar/format.mjs" as Format
import "modules/bar/motion.mjs" as Motion
import qs.components

WlSessionLockSurface {
    id: surface

    required property Auth auth
    // The shell's unread notification count.
    required property int unread
    // The name of the screen Hyprland has focused.
    required property string focusedScreen
    // The compositor has confirmed the lock, which it does once every lock surface is on the screen.
    required property bool secure
    // A new process gets Hyprland's monitor list after its surfaces exist; going through the list makes this follow it.
    readonly property string screenMonitor: Hyprland.monitors.values.find(monitor => monitor === Hyprland.monitorFor(screen))?.name ?? ""
    // The first monitor found stays: Qt moves a removed screen's surface onto another screen before the surface goes.
    property string monitorName: ""
    readonly property bool focused: focusedScreen !== "" && monitorName === focusedScreen
    readonly property bool leaving: auth.phase === "unlocking"
    // False until the lock is confirmed, so the blur, the dimming and the square play their entrance on the screen.
    property bool entered: false
    // The card's entrance has started on this surface.
    property bool opening: false
    // True once the surface has faded after the unlock; the lock is released when every surface is.
    property bool faded: false
    // 0 at the square, 1 at the card; cardExpand passes 1 on its overshoot.
    property real spread: 0
    readonly property int seed: Theme.size.lock.seed
    readonly property int cardWidth: Math.round(width * Theme.size.lock.cardWidthRatio)
    // Taller on a short screen when the middle column needs it, never past the screen's margins.
    readonly property int cardHeight: Math.min(height - 2 * Theme.space.lg, Math.max(Math.round(height * Theme.size.lock.cardHeightRatio), Math.ceil(middle.restHeight) + 2 * Theme.space.lg))
    // Narrower on a narrow screen, so the middle column keeps the capsule's width.
    readonly property int side: Math.max(0, Math.min(Math.round(cardWidth * Theme.size.lock.sideRatio), Math.floor((cardWidth - 2 * Theme.space.lg - 2 * Theme.space.md - Theme.size.auth.fieldWidth) / 2)))
    // The side cards show only where their empty states fit; otherwise the middle column has the card.
    readonly property bool sidesShown: side >= 2 * Theme.space.md + Math.max(Theme.size.icon.xl, mediaEmpty.width, noticesEmpty.width)

    // The visible texts under item, icons left out.
    function texts(item: Item): list<string> {
        let found = [];
        for (const child of item.children) {
            if (!child.visible)
                continue;
            if (child instanceof Text && child.font.family !== Theme.font.family.icon && child.text !== "")
                found.push(String(child.text));
            found = found.concat(texts(child));
        }
        return found;
    }

    // How many items under item take focus or clicks.
    function controls(item: Item): int {
        let count = 0;
        for (const child of item.children)
            count += (child.activeFocusOnTab || child instanceof MouseArea || child instanceof TextInput ? 1 : 0) + controls(child);
        return count;
    }

    // Test reader: what the card shows.
    function snapshot(): var {
        return Object.assign(middle.snapshot(), {
            visible: frame.visible,
            rect: {
                x: frame.x,
                y: frame.y,
                width: frame.width,
                height: frame.height
            },
            color: String(background.color),
            opacity: scene.opacity * columns.opacity * Math.min(media.opacity, middle.opacity, notices.opacity),
            settled: motion.kind === "expand" && !motion.running && spread === 1 && !columnsIn.running && Math.min(media.opacity, middle.opacity, notices.opacity) === 1,
            sides: sidesShown,
            mediaRect: middle.place(media),
            noticesRect: middle.place(notices),
            media: {
                texts: media.visible ? texts(media) : [],
                controls: media.visible ? controls(media) : 0
            },
            notices: {
                texts: notices.visible ? texts(notices) : [],
                controls: notices.visible ? controls(notices) : 0
            }
        });
    }

    function enter(): void {
        if (!secure || entered)
            return;
        entered = true;
        open();
    }

    function open(): void {
        if (!entered || !focused || opening || leaving)
            return;
        opening = true;
        console.info(`lock: the card opens on ${monitorName}`);
        middle.focusField();
        entrance.start();
    }

    // The card closes back into the square, then the surface fades; a surface without the card fades at once.
    function close(): void {
        entrance.stop();
        columnsIn.stop();
        if (!frame.visible || spread === 0) {
            fade.start();
            return;
        }
        columnsOut.start();
        motion.begin("shrink", {
            from: spread,
            to: 0,
            curve: [...Theme.motion.curve.drawerOut],
            ms: Theme.motion.duration.drawerOut
        });
    }

    color: Theme.color.wallpaper.base
    onScreenMonitorChanged: {
        if (monitorName === "")
            monitorName = screenMonitor;
    }
    onFocusedChanged: open()
    onSecureChanged: enter()
    onLeavingChanged: {
        if (leaving)
            close();
    }
    Component.onCompleted: {
        monitorName = screenMonitor;
        enter();
    }

    // Drawn itself while the blurred backdrop fades in at lock and while the scene fades out on unlock.
    Wallpaper {
        id: wallpaper

        anchors.fill: parent
        paused: true
        visible: backdrop.opacity < 1 || scene.opacity < 1
        layer.enabled: true
    }

    Item {
        id: scene

        anchors.fill: parent

        // Static blurred and dimmed wallpaper in one cached texture, faded in over wallpaper so blur runs once.
        Item {
            id: backdrop

            anchors.fill: parent
            layer.enabled: true
            opacity: surface.entered ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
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

        Item {
            id: frame

            x: (surface.width - width) / 2
            y: (surface.height - height) / 2
            width: surface.seed + surface.spread * (surface.cardWidth - surface.seed)
            height: surface.seed + surface.spread * (surface.cardHeight - surface.seed)
            rotation: 45
            visible: surface.focused && surface.opening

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

            // Opaque interior writes depth first so the scene graph skips blending the blurred wallpaper and shadows behind the card.
            Rectangle {
                x: 1
                y: Math.ceil(background.radius)
                width: Math.max(0, parent.width - 2)
                height: Math.max(0, parent.height - 2 * y)
                color: Theme.color.bg
                antialiasing: false
                visible: scene.opacity === 1 && frame.rotation === 0
            }

            Rectangle {
                x: Math.ceil(background.radius)
                y: 1
                width: Math.max(0, parent.width - 2 * x)
                height: Math.max(0, parent.height - 2)
                color: Theme.color.bg
                antialiasing: false
                visible: scene.opacity === 1 && frame.rotation === 0
            }

            Icon {
                id: seedIcon

                anchors.centerIn: parent
                glyph: "lock"
                size: Theme.size.icon.xl
            }

            // The columns stay inside the card as it closes back into the square.
            Item {
                anchors.fill: parent
                clip: true

                Item {
                    id: columns

                    anchors.centerIn: parent
                    width: surface.cardWidth
                    height: surface.cardHeight

                    // The media column in its empty state only: no nested card box (D17(3)), no player reading or control.
                    Item {
                        id: media

                        x: Theme.space.lg
                        y: Theme.space.lg
                        width: surface.side
                        height: parent.height - 2 * Theme.space.lg
                        visible: surface.sidesShown
                        opacity: 0

                        Column {
                            anchors.centerIn: parent
                            spacing: Theme.space.sm

                            Icon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                glyph: "music_note"
                                size: Theme.size.icon.xl
                                color: Theme.color.fgSubtle
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: Strings.text("control.media.empty")
                                color: Theme.color.fgSubtle
                                font.family: Theme.font.family.sans
                                font.pixelSize: Theme.font.size.sm
                            }
                        }
                    }

                    AuthCard {
                        id: middle

                        x: surface.sidesShown ? media.x + media.width + Theme.space.md : Theme.space.lg
                        y: Theme.space.lg
                        width: (surface.sidesShown ? notices.x - Theme.space.md : parent.width - Theme.space.lg) - x
                        height: media.height
                        auth: surface.auth
                        opacity: 0
                    }

                    // The unread count only, never what the notifications say; no nested card box (D17(3)).
                    Item {
                        id: notices

                        x: parent.width - Theme.space.lg - width
                        y: Theme.space.lg
                        width: surface.side
                        height: media.height
                        visible: surface.sidesShown
                        opacity: 0

                        Column {
                            anchors.centerIn: parent
                            spacing: Theme.space.sm
                            Accessible.role: Accessible.StaticText
                            Accessible.name: surface.unread > 0 ? Format.fill(Strings.text("lock.notifications.count"), {
                                count: surface.unread
                            }) : Strings.text("notifications.empty")

                            Icon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                glyph: surface.unread > 0 ? "notifications" : "notifications_off"
                                size: Theme.size.icon.xl
                                color: surface.unread > 0 ? Theme.color.fg : Theme.color.fgSubtle
                            }

                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: surface.unread > 0 ? surface.unread : Strings.text("notifications.empty")
                                color: surface.unread > 0 ? Theme.color.fg : Theme.color.fgSubtle
                                font.family: Theme.font.family.sans
                                font.pixelSize: surface.unread > 0 ? Theme.font.size.headline : Theme.font.size.sm
                            }
                        }
                    }
                }
            }
        }
    }

    TextMetrics {
        id: mediaEmpty

        text: Strings.text("control.media.empty")
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }

    TextMetrics {
        id: noticesEmpty

        text: Strings.text("notifications.empty")
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
    }

    // The square turns upright and its lock icon fades, then the card opens.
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

        NumberAnimation {
            target: seedIcon
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.fast
        }

        ScriptAction {
            script: console.info(`lock: card square ended; frames ${JSON.stringify(square.frames)}`)
        }

        ScriptAction {
            script: motion.begin("expand", {
                from: 0,
                to: 1,
                curve: [...Theme.motion.curve.cardExpand],
                ms: Theme.motion.duration.cardExpand
            })
        }
    }

    // The columns fade in motion.duration.stagger apart once the card is open.
    ParallelAnimation {
        id: columnsIn

        SequentialAnimation {
            NumberAnimation {
                target: media
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
            }
        }

        SequentialAnimation {
            PauseAnimation {
                duration: Theme.motion.duration.stagger
            }

            NumberAnimation {
                target: middle
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
            }
        }

        SequentialAnimation {
            PauseAnimation {
                duration: 2 * Theme.motion.duration.stagger
            }

            NumberAnimation {
                target: notices
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
            }
        }
    }

    NumberAnimation {
        id: columnsOut

        target: columns
        property: "opacity"
        to: 0
        duration: Theme.motion.duration.fast
    }

    NumberAnimation {
        id: fade

        target: scene
        property: "opacity"
        to: 0
        duration: Theme.motion.duration.fast
        onFinished: {
            console.info(`lock: the surface on ${surface.monitorName} faded`);
            surface.faded = true;
        }
    }

    // The square during the entrance, logged once it opens: each frame as [ms since the entrance started, rotation, width, height].
    FrameAnimation {
        id: square

        property var frames: []
        property double startedAt

        running: entrance.running
        onRunningChanged: {
            if (!running)
                return;
            frames = [];
            startedAt = Date.now();
        }
        onTriggered: frames.push([Date.now() - startedAt, Math.round(frame.rotation), Math.round(frame.width), Math.round(frame.height)])
    }

    // The card's size on its token, drawn and logged frame by frame: each frame as [ms since the first, the card's right edge, its bottom edge], rule 6's timing (docs/design.md 1.8) on the right edge.
    FrameAnimation {
        id: motion

        property string kind
        property var path
        property var frames: []
        property double startedAt

        function begin(kind: string, path: var): void {
            motion.kind = kind;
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
            console.info(`lock: card ${kind} ended; frames ${JSON.stringify(frames)}`);
            if (kind === "expand")
                columnsIn.start();
            else
                fade.start();
        }
    }
}
