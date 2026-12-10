pragma ComponentBehavior: Bound

// The top bar's popout of docs/design.md section 7: a drawer (2.8) from the bar's bottom edge, centred under the hovered item; it moves and resizes to the next item and closes once the pointer leaves the bar and the popout.
// Its edges follow the wall clock on each frame with motion.mjs, as the bar's does.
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
import "layout.mjs" as Layout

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
    // The drawn drawer in this surface: its bottom edge from the bar's, its left and right edges.
    property real reach: 0
    property real left: 0
    property real right: 0
    readonly property real span: right - left
    readonly property real drawn: Math.max(0, reach)
    readonly property real radius: Theme.radius.frame
    readonly property real inner: Math.min(radius, drawn / 2)
    readonly property real outer: Math.min(radius, drawn / 2, span / 2)
    readonly property real pad: Theme.space.lg
    // Where the drawer may be: its sides between the frame's corners, its bottom edge down to the bottom frame's corners.
    readonly property var bounds: ({
            left: Theme.size.frame.thickness + 2 * radius,
            right: modelData.width - Theme.size.frame.thickness - 2 * radius,
            reach: modelData.height - Theme.size.bar.height - Theme.size.frame.thickness - 2 * radius
        })
    // The most a content may take: the drawer's bounds less its padding.
    readonly property real roomWidth: bounds.right - bounds.left - 2 * pad
    // A line of text: as wide as a preview, and no wider than the room; past that it elides.
    readonly property real textRoom: Math.min(Theme.size.bar.popoutPreview, roomWidth)
    readonly property real roomHeight: bounds.reach - 2 * pad
    // How far the drawer may pass its target: a bezier curve stays inside its control points' hull.
    readonly property real overshoot: Math.max(1, Theme.motion.curve.popout[1], Theme.motion.curve.popout[3], Theme.motion.curve.emphasized[1], Theme.motion.curve.emphasized[3])
    // How far down the surface reaches for the drawer: the largest target since the popout engaged, with the overshoot and the shadow. It only grows while engaged, so a motion never resizes the surface; a smaller surface than the screen keeps each frame cheap to draw.
    property real depth: 0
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
            session: sessionContent,
            more: moreContent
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
    // Whole pixels, as the motion writes the edges.
    readonly property real targetReach: content === null ? 0 : Math.round(content.implicitHeight + 2 * pad)
    readonly property real targetSpan: content === null ? 0 : Math.round(content.implicitWidth + 2 * pad)
    // The item the popout belongs to is still on the bar: a hidden or removed item takes its popout away.
    readonly property bool anchorShown: anchor !== null && anchor.visible
    // When the pointer reached an item with the popout closed, and how long after that it opened.
    property double pointedAt: 0
    property double wait: 0
    property bool keyed: false
    readonly property list<SystemTrayItem> folded: bar.trayArea.items.slice(bar.trayArea.shown)

    // Test reader: the shown lines of text under `node`, with where they are on the screen and whether they elide.
    function linesIn(node: Item): var {
        const found = [];
        for (let i = 0; i < node.children.length; i++) {
            const child = node.children[i];
            if (!child.visible)
                continue;
            if (child instanceof PopoutLine) {
                const origin = child.mapToItem(null, 0, 0);
                found.push({
                    text: child.text,
                    x: origin.x,
                    width: child.width,
                    implicitWidth: child.implicitWidth,
                    truncated: child.truncated
                });
            }
            found.push(...linesIn(child));
        }
        return found;
    }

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
            lines: content === null ? [] : linesIn(content),
            more: folded.map((item, index) => {
                const icon = moreIcons.itemAt(index);
                const origin = icon === null ? Qt.point(0, 0) : icon.mapToItem(null, 0, 0);
                return {
                    id: item.id,
                    x: origin.x,
                    y: origin.y,
                    width: icon?.width ?? 0,
                    height: icon?.height ?? 0
                };
            }),
            rect: {
                x: left,
                y: Theme.size.bar.height,
                width: span,
                height: reach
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

    // Centred under the anchor, kept clear of the frame's corners by its own concave corners (docs/design.md section 7).
    function targetLeft(): real {
        return Layout.centred(anchor.mapToItem(null, anchor.width / 2, 0).x, targetSpan, bounds.left, bounds.right);
    }

    function run(paths: var): void {
        motion.paths = paths;
        motion.reached = {
            left: left,
            right: right,
            reach: reach
        };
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
        const at = targetLeft();
        const to = {
            reach: targetReach,
            left: at,
            right: at + targetSpan
        };
        if (opening) {
            left = to.left;
            right = to.right;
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
        for (const name of ["reach", "left", "right"])
            paths[name] = {
                from: popout[name],
                to: to[name],
                curve: Theme.motion.curve.emphasized,
                ms: Theme.motion.duration.base
            };
        run(paths);
    }

    function grow(): void {
        const want = Math.ceil(Theme.size.bar.height + targetReach * overshoot + shade);
        if (!engaged || want <= depth)
            return;
        console.info(`bar: popout surface deepens to ${want} px for ${current}`);
        depth = want;
    }

    // A folded tray icon's menu in place of the more item's list.
    function showMenu(item: SystemTrayItem): void {
        console.info(`bar: popout showing the menu of folded tray item ${item.id}`);
        trayItem = item;
        current = "tray";
        Qt.callLater(retarget);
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
        console.info(`bar: popout pointer ${bar.hovered ? "on the bar" : hover.hovered ? "on the popout" : "outside"}, engaged ${engaged}`);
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
            left = targetLeft();
            right = left + targetSpan;
        }
        if (!open || motion.running || (targetReach === reach && targetSpan === span))
            return;
        console.info(`bar: popout resizing to ${current}`);
        place();
    }

    onAnchorShownChanged: {
        if (open && !anchorShown) {
            console.info(`bar: the item under the ${current} popout left the bar, closing`);
            close();
        }
    }
    onEngagedChanged: {
        if (!engaged) {
            current = "";
            depth = 0;
        } else
            grow();
    }
    // The keys belong to the tray menu that was clicked, not to other contents or another program's menu.
    onCurrentChanged: keyed = false
    onTrayItemChanged: keyed = false
    onKeyedChanged: console.info(`bar: the popout ${keyed ? "takes" : "gives back"} the keys`)
    onTargetReachChanged: {
        grow();
        Qt.callLater(retarget);
    }
    onTargetSpanChanged: Qt.callLater(retarget)

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar-popout"
    // A click on the tray menu takes the keys until the popout closes (docs/design.md 2.10); OnDemand while hovering made the pointer flap between the bar and this surface (TASKS.md T27b).
    WlrLayershell.keyboardFocus: keyed ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    visible: engaged
    color: "transparent"
    mask: Region {
        id: input

        item: body
    }
    // Down to the drawer's depth, or further where the tray menu's child menus and their shadow.floating reach, up to the screen.
    implicitHeight: Math.min(modelData.height, Math.max(depth, trayMenu.lowest + Theme.shadow.floating[1].y + Theme.shadow.floating[1].blur))

    anchors {
        top: true
        left: true
        right: true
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

    // Leaving the bar for the popout crosses from one surface to the other; motion.duration.fast covers the gap between the two pointer events.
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
        // The furthest the edges went in this motion: the left one left, the others out.
        property var reached: ({})
        // When the first frame of the motion was drawn: the motion starts there, so a slow first frame skips none of it.
        property double startedAt

        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            const at = Motion.drawerAt(paths, Date.now() - startedAt, popout.bounds);
            for (const [name, edge] of Object.entries(at.edges))
                popout[name] = Math.round(edge);
            reached = {
                left: Math.min(reached.left, popout.left),
                right: Math.max(reached.right, popout.right),
                reach: Math.max(reached.reach, popout.reach)
            };
            if (!at.done)
                return;
            console.info(`bar: popout motion ended at left ${popout.left}, right ${popout.right}, reach ${popout.reach}; the edges reached left ${reached.left}, right ${reached.right}, reach ${reached.reach}`);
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

    // Everything is drawn from the bar's bottom edge.
    Item {
        y: Theme.size.bar.height
        width: parent.width
        height: parent.height - y

        // Where the surface takes input: the drawer while it is shown.
        Item {
            id: body

            x: popout.left
            width: popout.span
            height: popout.open ? popout.drawn : 0
        }

        // The drawer and its shadow, laid out as from a left edge (x the depth, y along the bar) and mirrored across the diagonal, which swaps x and y.
        Item {
            width: parent.height
            height: parent.width
            transform: Matrix4x4 {
                matrix: Qt.matrix4x4(0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)
            }

            // shadow.frame around the drawer as gradients, as the frame draws it (Frame.qml), clipped away rather than hidden while closed so it is built before the first frame.
            Item {
                visible: popout.engaged
                width: popout.drawn > 0 ? parent.width : 0
                height: parent.height
                clip: true

                Rectangle {
                    x: popout.drawn
                    y: popout.left + popout.outer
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
                        y: modelData < 0 ? popout.left - popout.shade : popout.left + popout.span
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
                        readonly property real cy: modelData < 0 ? popout.left + popout.outer : popout.left + popout.span - popout.outer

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
                        readonly property real cy: modelData < 0 ? popout.left - popout.inner : popout.left + popout.span + popout.inner

                        y: modelData < 0 ? cy : popout.left + popout.span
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

            // The drawer: from the bar's edge, concave corners where it meets it and rounded outer corners.
            Shape {
                visible: popout.engaged
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                    fillColor: Theme.color.bg
                    strokeWidth: -1
                    startX: 0
                    startY: popout.left - popout.inner

                    PathArc {
                        x: popout.inner
                        y: popout.left
                        radiusX: popout.inner
                        radiusY: popout.inner
                        direction: PathArc.Counterclockwise
                    }

                    PathLine {
                        x: popout.drawn - popout.outer
                        y: popout.left
                    }

                    PathArc {
                        x: popout.drawn
                        y: popout.left + popout.outer
                        radiusX: popout.outer
                        radiusY: popout.outer
                    }

                    PathLine {
                        x: popout.drawn
                        y: popout.left + popout.span - popout.outer
                    }

                    PathArc {
                        x: popout.drawn - popout.outer
                        y: popout.left + popout.span
                        radiusX: popout.outer
                        radiusY: popout.outer
                    }

                    PathLine {
                        x: popout.inner
                        y: popout.left + popout.span
                    }

                    PathArc {
                        x: 0
                        y: popout.left + popout.span + popout.inner
                        radiusX: popout.inner
                        radiusY: popout.inner
                        direction: PathArc.Counterclockwise
                    }

                    PathLine {
                        x: 0
                        y: popout.left - popout.inner
                    }
                }
            }
        }

        // The contents at their final size, shown as the drawer reveals them; they cross-fade when the popout moves to another item.
        Item {
            x: popout.left
            width: popout.span
            height: popout.drawn
            clip: true

            PopoutContent {
                id: aiContent

                shown: popout.current === "ai"

                PopoutLine {
                    room: popout.textRoom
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

                        PopoutLine {
                            required property string modelData

                            room: (popout.textRoom - badge.width) / 2 - Theme.space.sm
                            height: badge.height
                            verticalAlignment: Text.AlignVCenter
                            text: modelData
                            color: Theme.color.fgMuted
                            font.pixelSize: Theme.font.size.sm
                        }
                    }
                }
            }

            PopoutContent {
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

                        PopoutLine {
                            room: popout.textRoom - Theme.size.icon.xl - Theme.space.sm
                            text: popout.bar.title.full
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                            font.pixelSize: Theme.font.size.lg
                        }

                        PopoutLine {
                            room: popout.textRoom - Theme.size.icon.xl - Theme.space.sm
                            text: popout.bar.title.appId
                            color: Theme.color.fgSubtle
                            font.pixelSize: Theme.font.size.sm
                        }
                    }
                }

                ClippingRectangle {
                    id: preview

                    readonly property size source: capture.hasContent ? capture.sourceSize : Qt.size(popout.modelData.width, popout.modelData.height)
                    // The height left under the header, so a tall window narrows its preview instead.
                    readonly property real room: popout.roomHeight - windowHeader.height - windowContent.spacing

                    width: Math.min(Theme.size.bar.popoutPreview, popout.roomWidth, room * source.width / source.height)
                    height: width * source.height / source.width
                    radius: Theme.radius.xxl
                    color: Theme.color.surface

                    ScreencopyView {
                        id: capture

                        property bool restarting: false

                        anchors.fill: parent
                        // Only while it shows: a capture of a closing window makes Hyprland drop the frame, and the frame's destroy then ends the shell's Wayland connection.
                        captureSource: live && !restarting ? popout.bar.title.toplevel : null
                        live: popout.open && popout.current === "window"

                        onCaptureSourceChanged: console.info(`bar: preview ${captureSource === null ? "captures nothing" : "captures the focused window"}`)
                        onHasContentChanged: console.info(`bar: preview ${hasContent ? "has a frame" : "has no frame"}`)
                    }

                    // Hyprland fails a frame whose window resizes during the copy, and Quickshell then ends the recording without a signal; a live preview without a frame captures again.
                    Timer {
                        interval: 500
                        repeat: true
                        running: capture.live && capture.captureSource !== null && !capture.hasContent
                        onTriggered: {
                            console.warn(`bar: preview has no frame after ${interval} ms, capturing again`);
                            capture.restarting = true;
                            capture.restarting = false;
                        }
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

            PopoutContent {
                id: trayContent

                shown: popout.current === "tray"

                PopoutLine {
                    id: trayText

                    room: popout.textRoom
                    visible: !trayView.visible
                    text: popout.trayItem === null ? "" : popout.trayItem.tooltipTitle || popout.trayItem.title || popout.trayItem.id
                }

                // The first level, like the child menus, is no larger than its room: as wide as a preview and as the space between the frame's corners, and down to the bottom frame's corners; past that it scrolls and elides.
                Flickable {
                    id: trayView

                    visible: popout.trayItem?.hasMenu ?? false
                    width: Math.min(trayMenu.implicitWidth, Theme.size.bar.popoutPreview, popout.roomWidth)
                    height: Math.min(trayMenu.implicitHeight, popout.roomHeight)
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

            PopoutContent {
                id: networkContent

                shown: popout.current === "network"

                PopoutLine {
                    room: popout.textRoom
                    text: popout.texts.network
                }
            }

            PopoutContent {
                id: volumeContent

                shown: popout.current === "volume"

                PopoutLine {
                    room: popout.textRoom
                    text: popout.texts.volume
                }

                ControlCenter.SliderRow {
                    width: Math.min(Theme.size.bar.popoutPreview, popout.roomWidth)
                    glyph: popout.bar.status.volumeGlyph
                    label: Strings.text("control.volume.label")
                    available: popout.bar.status.audioReady
                    value: popout.bar.status.volumePercent
                    muted: popout.bar.status.muted
                    onMoved: percent => popout.bar.status.sink.audio.volume = percent / 100
                }
            }

            PopoutContent {
                id: batteryContent

                shown: popout.current === "battery"

                PopoutLine {
                    room: popout.textRoom
                    text: popout.texts.battery
                }
            }

            PopoutContent {
                id: dndContent

                shown: popout.current === "dnd"

                Row {
                    spacing: Theme.space.lg

                    PopoutLine {
                        anchors.verticalCenter: parent.verticalCenter
                        room: popout.textRoom - dndToggle.width - Theme.space.lg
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

            PopoutContent {
                id: sessionContent

                shown: popout.current === "session"

                PopoutLine {
                    room: popout.textRoom
                    text: popout.texts.session
                }
            }

            // The tray icons the bar has no room for, top to bottom, scrolled past the room's height; a right click shows that program's menu here.
            PopoutContent {
                id: moreContent

                shown: popout.current === "more"

                Flickable {
                    width: moreColumn.width
                    height: Math.min(moreColumn.height, popout.roomHeight)
                    contentHeight: moreColumn.height
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: moreColumn

                        spacing: Theme.space.sm

                        Repeater {
                            id: moreIcons

                            model: popout.folded

                            TrayIcon {
                                onAsked: popout.showMenu(modelData)
                            }
                        }
                    }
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
}
