pragma ComponentBehavior: Bound

// The sidebar's popout of docs/design.md section 7: a drawer (2.8) from the sidebar's right edge, level with the hovered item; it moves and resizes to the next item and closes once the pointer leaves the sidebar and the popout.
// Its edges follow the wall clock on each frame with motion.mjs, as the sidebar's does.
import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Services.SystemTray
import Quickshell.Wayland
import Quickshell.Widgets
import Ely.Generated
import qs
import qs.state
import "../launcher" as Launcher
import "../control-center" as ControlCenter
import "../ai-panel" as AiPanel
import "motion.mjs" as Motion

PanelWindow {
    id: popout

    required property ShellScreen modelData
    required property BarWindow bar
    // The content shown, a key of `contents`; "" once closed.
    property string current: ""
    property Item anchor: null
    property SystemTrayItem trayItem: null
    // Shown or on its way there; false while it closes.
    property bool open: false
    // Mapped from the first hover on an item until it has closed, so the surface exists before it opens.
    property bool engaged: false
    // The drawn drawer in this surface: its right edge from the sidebar's, its top and its height.
    property real reach: 0
    property real top: 0
    property real span: 0
    readonly property real drawn: Math.max(0, reach)
    readonly property real radius: Theme.radius.frame
    readonly property real inner: Math.min(radius, drawn / 2)
    readonly property real outer: Math.min(radius, drawn / 2, span / 2)
    readonly property real pad: Theme.space.lg
    readonly property real shade: Theme.shadow.frame[0].blur
    readonly property color dark: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity)
    readonly property color mid: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity * 0.35)
    readonly property var contents: ({
            ai: aiContent,
            window: windowContent,
            tray: trayContent,
            network: networkContent,
            volume: volumeContent,
            battery: batteryContent,
            dnd: dndContent,
            session: sessionContent
        })
    readonly property Item content: contents[current] ?? null
    readonly property var texts: ({
            ai: Strings.text("bar.ai.tooltip"),
            window: bar.title.full,
            tray: trayText.text,
            network: bar.status.networkTooltip,
            volume: bar.status.volumeTooltip,
            battery: bar.status.batteryTooltip,
            dnd: Strings.text("bar.dnd.tooltip"),
            session: Strings.text("bar.session.tooltip")
        })
    // Whole pixels, as the motion writes reach and span.
    readonly property real targetReach: content === null ? 0 : Math.round(content.implicitWidth + 2 * pad)
    readonly property real targetSpan: content === null ? 0 : Math.round(content.implicitHeight + 2 * pad)
    // The item the popout belongs to is still on the sidebar: a hidden or removed item takes its popout away.
    readonly property bool anchorShown: anchor !== null && anchor.visible
    // When the pointer reached an item with the popout closed, and how long after that it opened.
    property double pointedAt: 0
    property double wait: 0
    property bool keyed: false

    // Test reader: what the popout shows and where, in screen-local logical pixels.
    function snapshot(): var {
        const origin = preview.mapToItem(null, 0, 0);
        const toggle = dndToggle.mapToItem(null, 0, 0);
        return {
            engaged: engaged,
            shown: open,
            focus: trayMenu.activeFocus,
            keyed: keyed,
            menu: trayMenu.snapshot(),
            wait: wait,
            item: current,
            text: texts[current] ?? "",
            rect: {
                x: bar.barWidth,
                y: top,
                width: reach,
                height: span
            },
            preview: {
                x: origin.x,
                y: origin.y,
                width: preview.width,
                height: preview.height,
                live: capture.hasContent
            },
            toggle: {
                x: toggle.x,
                y: toggle.y,
                width: dndToggle.width,
                height: dndToggle.height
            }
        };
    }

    // Level with the anchor, kept clear of the frame's corners by its own concave corners (docs/design.md section 7).
    function targetTop(): real {
        const centre = anchor.mapToItem(null, 0, anchor.height / 2).y;
        const low = Theme.size.frame.thickness + 2 * radius;
        return Math.max(low, Math.min(height - low - targetSpan, centre - targetSpan / 2));
    }

    function run(paths: var): void {
        motion.paths = paths;
        motion.startedAt = 0;
        motion.restart();
    }

    function show(key: string): void {
        if (reach <= 0) {
            wait = Date.now() - pointedAt;
            console.info(`bar: popout opening on ${key} ${wait} ms after the pointer reached it`);
        } else
            console.info(`bar: popout moving to ${key}`);
        prepare(key);
        open = true;
        place();
    }

    // Lays out key's contents in the closed drawer, so the first frame of the opening only moves the edge.
    function prepare(key: string): void {
        current = key;
        anchor = bar.pointedItem;
        trayItem = bar.pointedTray;
        Qt.callLater(retarget);
    }

    // Moves the drawer to the current content's size beside the anchor; it only extends when it opens.
    function place(): void {
        const opening = reach <= 0;
        const to = {
            reach: targetReach,
            top: targetTop(),
            span: targetSpan
        };
        if (opening) {
            top = to.top;
            span = to.span;
            run({
                reach: {
                    from: reach,
                    to: to.reach,
                    curve: Theme.motion.curve.popout,
                    ms: Theme.motion.duration.popout
                }
            });
            return;
        }
        const paths = {};
        for (const name of ["reach", "top", "span"])
            paths[name] = {
                from: popout[name],
                to: to[name],
                curve: Theme.motion.curve.emphasized,
                ms: Theme.motion.duration.base
            };
        run(paths);
    }

    function close(): void {
        console.info(`bar: popout closing from ${current}`);
        open = false;
        keyed = false;
        trayMenu.reset();
        run({
            reach: {
                from: reach,
                to: 0,
                curve: Theme.motion.curve.drawerOut,
                ms: Theme.motion.duration.drawerOut,
                rebound: {
                    nudge: Theme.motion.distance.nudge,
                    ms: Theme.motion.duration.fast,
                    curve: Theme.motion.curve.decelerate
                }
            }
        });
    }

    // Follows the item under the pointer: the popout waits motion.duration.tooltipDelay before it first opens, moves at once while shown, and closes over an item without one.
    function follow(): void {
        const key = bar.pointed;
        if (key === "none") {
            delay.stop();
            if (open)
                close();
            else if (!motion.running)
                engaged = false;
        } else if (key !== "") {
            if (open)
                show(key);
            else {
                engaged = true;
                pointedAt = Date.now();
                wait = 0;
                if (!motion.running)
                    prepare(key);
                delay.restart();
            }
        } else if (!open) {
            delay.stop();
            if (!motion.running)
                engaged = false;
        }
    }

    function leaveCheck(): void {
        console.info(`bar: popout pointer ${bar.hovered ? "on the sidebar" : hover.hovered ? "on the popout" : "outside"}, engaged ${engaged}`);
        if (bar.hovered || hover.hovered)
            leave.stop();
        else
        // An open child menu of the tray menu closes after menuCloseDelay first; its closing calls this again.
        if (engaged && trayMenu.opened < 0)
            leave.restart();
    }

    // Content that changes size while shown takes the popout along, once the running motion ends; a closed drawer takes its place at once.
    function retarget(): void {
        if (!open && reach <= 0 && current !== "") {
            top = targetTop();
            span = targetSpan;
        }
        if (!open || motion.running || (targetReach === reach && targetSpan === span))
            return;
        console.info(`bar: popout resizing to ${current}`);
        place();
    }

    onAnchorShownChanged: {
        if (open && !anchorShown) {
            console.info(`bar: the item under the ${current} popout left the sidebar, closing`);
            close();
        }
    }
    onEngagedChanged: {
        if (!engaged)
            current = "";
    }
    // The keys belong to the tray menu that was clicked, not to other contents or another program's menu.
    onCurrentChanged: keyed = false
    onTrayItemChanged: keyed = false
    onKeyedChanged: console.info(`bar: the popout ${keyed ? "takes" : "gives back"} the keys`)
    onTargetReachChanged: Qt.callLater(retarget)
    onTargetSpanChanged: Qt.callLater(retarget)

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar-popout"
    // A click on the tray menu takes the keys until the popout closes (docs/design.md 2.10); OnDemand while hovering made the pointer flap between the sidebar and this surface (TASKS.md T27b).
    WlrLayershell.keyboardFocus: keyed ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    visible: engaged
    color: "transparent"
    mask: Region {
        id: input

        item: body
    }
    // Wider while the tray menu's child menus and their shadow.floating reach past the widest drawer, up to the screen.
    implicitWidth: Math.min(modelData.width, Math.max(Theme.size.bar.width + Theme.size.bar.popoutPreview + 2 * pad + radius + shade, trayMenu.far + Theme.shadow.floating[1].y + Theme.shadow.floating[1].blur))

    anchors {
        top: true
        bottom: true
        left: true
    }

    Connections {
        target: popout.bar

        function onPointedChanged(): void {
            popout.follow();
        }

        function onHoveredChanged(): void {
            popout.leaveCheck();
        }

        function onShownChanged(): void {
            if (!popout.bar.shown && popout.open)
                popout.close();
        }

        // A right click on a tray icon opens its menu without tooltipDelay.
        function onAsked(): void {
            if (popout.open || popout.bar.pointed !== "tray")
                return;
            delay.stop();
            popout.engaged = true;
            popout.show("tray");
        }
    }

    Timer {
        id: delay

        interval: Theme.motion.duration.tooltipDelay
        onTriggered: if (popout.bar.pointed !== "" && popout.bar.pointed !== "none")
            popout.show(popout.bar.pointed)
    }

    // Leaving the sidebar for the popout crosses from one surface to the other; motion.duration.fast covers the gap between the two pointer events.
    Timer {
        id: leave

        interval: Theme.motion.duration.fast
        onTriggered: {
            delay.stop();
            if (popout.open)
                popout.close();
            else if (!motion.running)
                popout.engaged = false;
        }
    }

    FrameAnimation {
        id: motion

        property var paths: ({})
        // When the first frame of the motion was drawn: the motion starts there, so a slow first frame skips none of it.
        property double startedAt

        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            let done = true;
            for (const [name, path] of Object.entries(paths)) {
                const at = Motion.edgeAt(path, Date.now() - startedAt);
                popout[name] = Math.round(at.edge);
                done = done && at.done;
            }
            if (!done)
                return;
            stop();
            if (popout.open)
                popout.retarget();
            else {
                popout.engaged = popout.bar.pointed !== "" && popout.bar.pointed !== "none";
                if (popout.engaged)
                    popout.prepare(popout.bar.pointed);
                else
                    popout.current = "";
            }
        }
    }

    // Everything is drawn from the sidebar's right edge.
    Item {
        x: Theme.size.bar.width
        width: parent.width - x
        height: parent.height

        // Where the surface takes input: the drawer while it is shown.
        Item {
            id: body

            y: popout.top
            width: popout.open ? popout.drawn : 0
            height: popout.span
        }

        // shadow.frame around the drawer as gradients, as the frame draws it (Frame.qml), clipped away rather than hidden while closed so it is built before the first frame.
        Item {
            visible: popout.engaged
            width: popout.drawn > 0 ? parent.width : 0
            height: parent.height
            clip: true

            Rectangle {
                x: popout.drawn
                y: popout.top + popout.outer
                width: popout.shade
                height: popout.span - 2 * popout.outer
                gradient: Gradient {
                    orientation: Gradient.Horizontal

                    GradientStop {
                        position: 0
                        color: popout.dark
                    }

                    GradientStop {
                        position: 0.4
                        color: popout.mid
                    }

                    GradientStop {
                        position: 1
                        color: "transparent"
                    }
                }
            }

            Repeater {
                model: [-1, 1]

                Rectangle {
                    id: side

                    required property int modelData

                    x: popout.inner
                    y: modelData < 0 ? popout.top - popout.shade : popout.top + popout.span
                    width: popout.drawn - popout.inner - popout.outer
                    height: popout.shade
                    gradient: Gradient {
                        GradientStop {
                            position: 0
                            color: side.modelData < 0 ? "transparent" : popout.dark
                        }

                        GradientStop {
                            position: side.modelData < 0 ? 0.6 : 0.4
                            color: popout.mid
                        }

                        GradientStop {
                            position: 1
                            color: side.modelData < 0 ? popout.dark : "transparent"
                        }
                    }
                }
            }

            Repeater {
                model: [-1, 1]

                Shape {
                    id: corner

                    required property int modelData
                    readonly property real cx: popout.drawn - popout.outer
                    readonly property real cy: modelData < 0 ? popout.top + popout.outer : popout.top + popout.span - popout.outer

                    x: cx
                    y: modelData < 0 ? cy - popout.outer - popout.shade : cy
                    width: popout.outer + popout.shade
                    height: popout.outer + popout.shade
                    preferredRendererType: Shape.CurveRenderer

                    ShapePath {
                        strokeWidth: -1
                        fillGradient: RadialGradient {
                            centerX: 0
                            centerY: corner.cy - corner.y
                            centerRadius: popout.outer + popout.shade
                            focalX: 0
                            focalY: centerY
                            focalRadius: popout.outer

                            GradientStop {
                                position: 0
                                color: popout.dark
                            }

                            GradientStop {
                                position: 0.4
                                color: popout.mid
                            }

                            GradientStop {
                                position: 1
                                color: "transparent"
                            }
                        }

                        PathRectangle {
                            width: corner.width
                            height: corner.height
                        }
                    }
                }
            }

            Repeater {
                model: [-1, 1]

                Shape {
                    id: fillet

                    required property int modelData
                    readonly property real cy: modelData < 0 ? popout.top - popout.inner : popout.top + popout.span + popout.inner

                    y: modelData < 0 ? cy : popout.top + popout.span
                    width: popout.inner
                    height: popout.inner
                    preferredRendererType: Shape.CurveRenderer

                    ShapePath {
                        strokeWidth: -1
                        fillGradient: RadialGradient {
                            centerX: popout.inner
                            centerY: fillet.cy - fillet.y
                            centerRadius: popout.inner
                            focalX: centerX
                            focalY: centerY
                            focalRadius: Math.max(0, popout.inner - popout.shade)

                            GradientStop {
                                position: 0
                                color: "transparent"
                            }

                            GradientStop {
                                position: 0.6
                                color: popout.mid
                            }

                            GradientStop {
                                position: 1
                                color: popout.dark
                            }
                        }

                        PathRectangle {
                            width: popout.inner
                            height: popout.inner
                        }
                    }
                }
            }
        }

        // The drawer: from the sidebar's edge, concave corners where it meets it and rounded outer corners.
        Shape {
            visible: popout.engaged
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                fillColor: Theme.color.bg
                strokeWidth: -1
                startX: 0
                startY: popout.top - popout.inner

                PathArc {
                    x: popout.inner
                    y: popout.top
                    radiusX: popout.inner
                    radiusY: popout.inner
                    direction: PathArc.Counterclockwise
                }

                PathLine {
                    x: popout.drawn - popout.outer
                    y: popout.top
                }

                PathArc {
                    x: popout.drawn
                    y: popout.top + popout.outer
                    radiusX: popout.outer
                    radiusY: popout.outer
                }

                PathLine {
                    x: popout.drawn
                    y: popout.top + popout.span - popout.outer
                }

                PathArc {
                    x: popout.drawn - popout.outer
                    y: popout.top + popout.span
                    radiusX: popout.outer
                    radiusY: popout.outer
                }

                PathLine {
                    x: popout.inner
                    y: popout.top + popout.span
                }

                PathArc {
                    x: 0
                    y: popout.top + popout.span + popout.inner
                    radiusX: popout.inner
                    radiusY: popout.inner
                    direction: PathArc.Counterclockwise
                }

                PathLine {
                    x: 0
                    y: popout.top - popout.inner
                }
            }
        }

        // The contents at their final size, shown as the drawer reveals them; they cross-fade when the popout moves to another item.
        Item {
            y: popout.top
            width: popout.drawn
            height: popout.span
            clip: true

            Content {
                id: aiContent

                shown: popout.current === "ai"

                Line {
                    text: popout.texts.ai
                }

                Row {
                    spacing: Theme.space.sm

                    Launcher.ModeBadge {
                        id: badge

                        mode: AiState.mode
                    }

                    Repeater {
                        model: [AiState.provider, AiState.model].filter(text => text !== "")

                        Line {
                            required property string modelData

                            height: badge.height
                            verticalAlignment: Text.AlignVCenter
                            text: modelData
                            color: Theme.color.fgMuted
                            font.pixelSize: Theme.font.size.sm
                        }
                    }
                }
            }

            Content {
                id: windowContent

                shown: popout.current === "window"

                Row {
                    id: windowHeader

                    spacing: Theme.space.sm

                    AppIcon {
                        appId: popout.bar.title.appId
                        implicitSize: Theme.size.icon.xl
                    }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter

                        Line {
                            width: Math.min(implicitWidth, Theme.size.bar.popoutPreview - Theme.size.icon.xl - Theme.space.sm)
                            text: popout.bar.title.full
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                            font.pixelSize: Theme.font.size.lg
                        }

                        Line {
                            text: popout.bar.title.appId
                            color: Theme.color.fgSubtle
                            font.pixelSize: Theme.font.size.sm
                        }
                    }
                }

                ClippingRectangle {
                    id: preview

                    readonly property size source: capture.hasContent ? capture.sourceSize : Qt.size(popout.modelData.width, popout.modelData.height)
                    // The height left between the frame's corners, so a tall window narrows its preview instead.
                    readonly property real room: popout.height - 2 * (Theme.size.frame.thickness + 2 * popout.radius + popout.pad) - windowHeader.height - windowContent.spacing

                    width: Math.min(Theme.size.bar.popoutPreview, room * source.width / source.height)
                    height: width * source.height / source.width
                    radius: Theme.radius.xxl
                    color: Theme.color.surface

                    ScreencopyView {
                        id: capture

                        anchors.fill: parent
                        captureSource: popout.bar.title.toplevel
                        live: popout.current === "window"
                    }

                    TapHandler {
                        acceptedButtons: Qt.LeftButton
                        onTapped: {
                            const window = popout.bar.title.toplevel;
                            if (window === null) {
                                console.warn("bar: the previewed window has no toplevel handle, nothing to focus");
                                return;
                            }
                            console.info(`bar: focusing ${window.appId} from its preview`);
                            window.activate();
                            popout.close();
                        }
                    }
                }
            }

            Content {
                id: trayContent

                shown: popout.current === "tray"

                Line {
                    id: trayText

                    visible: !trayView.visible
                    text: popout.trayItem === null ? "" : popout.trayItem.tooltipTitle || popout.trayItem.title || popout.trayItem.id
                }

                // The first level, like the child menus, is no larger than its room: as wide as a preview and as tall as the space between the frame's corners; past that it scrolls and elides.
                Flickable {
                    id: trayView

                    visible: popout.trayItem?.hasMenu ?? false
                    width: Math.min(trayMenu.implicitWidth, Theme.size.bar.popoutPreview)
                    height: Math.min(trayMenu.implicitHeight, popout.height - 2 * (Theme.size.frame.thickness + 2 * popout.radius + popout.pad))
                    contentWidth: width
                    contentHeight: trayMenu.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    TrayMenu {
                        id: trayMenu

                        width: trayView.width
                        focus: true
                        handle: popout.trayItem?.menu ?? null
                        sheet: surface
                        mask: input
                        tracker: hover
                        outline: body
                        screen: Qt.size(popout.modelData.width, popout.modelData.height)
                        view: trayView
                        onChosen: popout.close()
                        onTapped: popout.keyed = true
                        onOpenedChanged: popout.leaveCheck()
                        Keys.onPressed: event => event.accepted = trayMenu.press(event.key)
                    }
                }
            }

            Content {
                id: networkContent

                shown: popout.current === "network"

                Line {
                    text: popout.texts.network
                }
            }

            Content {
                id: volumeContent

                shown: popout.current === "volume"

                Line {
                    text: popout.texts.volume
                }

                ControlCenter.SliderRow {
                    width: Theme.size.bar.popoutPreview
                    glyph: popout.bar.status.volumeGlyph
                    label: Strings.text("control.volume.label")
                    available: popout.bar.status.audioReady
                    value: popout.bar.status.volumePercent
                    muted: popout.bar.status.muted
                    onMoved: percent => popout.bar.status.sink.audio.volume = percent / 100
                }
            }

            Content {
                id: batteryContent

                shown: popout.current === "battery"

                Line {
                    text: popout.texts.battery
                }
            }

            Content {
                id: dndContent

                shown: popout.current === "dnd"

                Row {
                    spacing: Theme.space.lg

                    Line {
                        anchors.verticalCenter: parent.verticalCenter
                        text: popout.texts.dnd
                    }

                    AiPanel.Toggle {
                        id: dndToggle

                        anchors.verticalCenter: parent.verticalCenter
                        checked: NotificationState.dnd
                        onToggled: NotificationState.setDnd(!NotificationState.dnd)

                        TapHandler {
                            acceptedButtons: Qt.LeftButton
                            onTapped: dndToggle.toggled()
                        }
                    }
                }
            }

            Content {
                id: sessionContent

                shown: popout.current === "session"

                Line {
                    text: popout.texts.session
                }
            }
        }
    }

    // The whole surface: the pointer anywhere on its input region, and the tray menu's child menus above the drawer.
    Item {
        id: surface

        anchors.fill: parent

        HoverHandler {
            id: hover

            onHoveredChanged: popout.leaveCheck()
        }
    }

    component Content: Column {
        property bool shown

        x: Theme.space.lg
        y: Theme.space.lg
        spacing: Theme.space.sm
        opacity: shown ? 1 : 0
        visible: opacity > 0

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
            }
        }
    }

    component Line: Text {
        textFormat: Text.PlainText
        color: Theme.color.fg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.md
    }
}
