pragma ComponentBehavior: Bound

// The top bar's popout (docs/design.md section 7): a drawer (2.8) from the bar under the hovered or clicked item, moving on the spring of 1.8's liquid motion.
import QtQuick
import Quickshell
import Quickshell.Hyprland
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
    // Opened by a click: hover elsewhere does not replace it and leaving does not close it.
    property bool pinned: false
    // Another screen's popout is pinned: this one stays closed, one surface at a time, and catches clicks to dismiss that one (docs/design.md 2.8).
    required property bool pinnedElsewhere
    readonly property bool catching: pinned || pinnedElsewhere
    // The drawn drawer in this surface: its bottom edge from the bar's, its left and right edges, whole pixels; and its neck, 0 closed and 1 open.
    property real reach: 0
    property real left: 0
    property real right: 0
    property real neck: 0
    readonly property real span: right - left
    readonly property real radius: Theme.radius.frame
    readonly property var corners: Motion.neckAt({
        reach: reach,
        span: span,
        neck: neck
    }, radius)
    readonly property real pad: Theme.space.lg
    readonly property var spring: ({
            stiffness: Theme.motion.spring.stiffness,
            dampingRatio: Theme.motion.spring.dampingRatio
        })
    // Where the drawer may be, in whole pixels (the springs' domain): its sides between the frame's corners, its bottom edge down to the bottom frame's corners.
    readonly property var bounds: ({
            left: Math.round(Theme.size.frame.thickness + 2 * radius),
            right: Math.round(modelData.width - Theme.size.frame.thickness - 2 * radius),
            reach: Math.round(modelData.height - Theme.size.bar.height - Theme.size.frame.thickness - 2 * radius)
        })
    // The most a content may take: the drawer's bounds less its padding.
    readonly property real roomWidth: bounds.right - bounds.left - 2 * pad
    // A line of text: as wide as a preview, and no wider than the room; past that it elides.
    readonly property real textRoom: Math.min(Theme.size.bar.popoutPreview, roomWidth)
    readonly property real roomHeight: bounds.reach - 2 * pad
    // How far down the surface reaches for the drawer: the furthest its bottom edge went or may go since the popout engaged, with the shadow. It only grows while engaged, so a motion never resizes the surface; a smaller surface than the screen keeps each frame cheap to draw.
    property real depth: 0
    readonly property var contents: ({
            ai: aiContent,
            chat: chatContent,
            control: controlContent,
            window: windowContent,
            tray: trayContent,
            network: networkContent,
            volume: volumeContent,
            battery: batteryContent,
            dnd: dndContent,
            session: sessionContent,
            weather: weatherContent,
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
    // The ai-panel's or the control center's view is shown here, open; that panel closes with it (docs/design.md sections 10 and 11).
    readonly property bool chatting: open && current === "chat"
    readonly property bool controlling: open && current === "control"
    readonly property var views: ({
            chat: PanelState.aiView,
            control: PanelState.controlView
        })
    // How long a motion waits for the surface to present a frame at its size before it gives up with an error.
    readonly property int surfaceWait: 1000
    // At the current content's size, no motion running: a view shown here has settled.
    readonly property bool resting: !motion.running && reach === targetReach && span === targetSpan

    // A click on this screen outside the pinned popout, which is here or on another screen; Bar.qml closes it.
    signal clickedOutside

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
            pinned: pinned,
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

    // Centred under the anchor, kept clear of the frame's corners by its own concave corners (docs/design.md section 7); a whole pixel.
    function targetLeft(): real {
        return Math.round(Layout.centred(anchor.mapToItem(null, anchor.width / 2, 0).x, targetSpan, bounds.left, bounds.right));
    }

    // Moves the edges named in `to` there on the spring, every edge from its drawn place at the running motion's velocity in its last drawn frame (docs/design.md 1.8, retargeting); `kind` names the motion in the frame log.
    function run(kind: string, to: var): void {
        const drawn = {
            reach: reach,
            left: left,
            right: right,
            neck: neck
        };
        let running = null;
        if (motion.running) {
            const drawnAt = motion.frames.length > 0 ? motion.frames[motion.frames.length - 1][0] : 0;
            running = {
                paths: motion.paths,
                velocities: Motion.drawerAt(motion.paths, drawnAt, bounds).velocities
            };
            motion.log("interrupted");
        }
        const paths = Motion.retarget(drawn, running, to, spring, kind === "close");
        console.info(`bar: popout ${kind} motion starts from ${JSON.stringify(drawn)}, velocities ${JSON.stringify(running === null ? {} : running.velocities)}`);
        grow(paths.reach);
        motion.kind = kind;
        motion.paths = paths;
        motion.frames = [];
        motion.startedAt = 0;
        motion.requestedAt = Date.now();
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

    // Whether a point of this surface is on the drawer or on a card of the tray menu, each of which adds its input region.
    function onDrawer(x: real, y: real): bool {
        const items = [body];
        for (let i = 0; i < input.regions.length; i++)
            items.push(input.regions[i].item);
        return items.some(item => {
            if (item === null || !item.visible)
                return false;
            const at = item.mapToItem(null, 0, 0);
            return x >= at.x && x < at.x + item.width && y >= at.y && y < at.y + item.height;
        });
    }

    // Lays out key's contents in the closed drawer, so the first frame of the opening only moves the edge.
    function prepare(key: string): void {
        current = key;
        anchor = bar.pointedItem;
        trayItem = bar.pointedTray;
        Qt.callLater(retarget);
    }

    // Moves the drawer to the current content's size beside the anchor; from closed it only extends, its neck widening with it.
    function place(): void {
        const at = targetLeft();
        if (reach <= 0) {
            left = at;
            right = at + targetSpan;
            run("open", {
                reach: targetReach,
                neck: 1
            });
        } else
            run("move", {
                reach: targetReach,
                left: at,
                right: at + targetSpan,
                neck: 1
            });
    }

    // Deepens the surface to the furthest the bottom edge on `path` goes, up to its bound, and the shadow.
    function grow(path: var): void {
        const want = Math.ceil(Theme.size.bar.height + Math.min(bounds.reach, Motion.springPeak(path) + 1) + drawing.shade);
        if (!engaged || want <= depth)
            return;
        console.info(`bar: popout surface deepens to ${want} px for ${current}`);
        depth = want;
    }

    // From rest to the current content's size, so the surface is deep enough before the popout opens.
    function growFor(): void {
        grow({
            from: 0,
            to: targetReach,
            spring: spring
        });
    }

    // A click on an item opens its popout at once and pins it; a click on the pinned item closes it (docs/design.md 2.8).
    function pin(): void {
        const key = bar.pointed;
        if (key === "" || key === "none")
            return;
        delay.stop();
        leave.stop();
        if (pinned && open && anchor === bar.pointedItem) {
            close();
            return;
        }
        console.info(`bar: popout pinned on ${key}`);
        engaged = true;
        pinned = true;
        if (!open || anchor !== bar.pointedItem || current !== key)
            show(key);
    }

    // The ai-panel ("chat") or the control center ("control") opened on this screen: the drawer grows from what it shows, the entry's popout when hovered, into that panel's view under the AI entry or the status capsule, pinned (docs/design.md sections 10 and 11).
    function showView(key: string): void {
        delay.stop();
        leave.stop();
        console.info(reach <= 0 ? `bar: popout opening on ${key}` : `bar: popout growing from ${current} into ${key}`);
        engaged = true;
        pinned = true;
        anchor = key === "chat" ? bar.aiEntry : bar.status;
        trayItem = null;
        current = key;
        views[key].parent = contents[key].holder;
        open = true;
        // Once the view has its size here; the size change queues the same retarget, so one motion starts, or a running one is retargeted at once.
        Qt.callLater(motion.running ? place : retarget);
    }

    // A folded tray icon's menu in place of the more item's list, pinned like a right click on a tray icon (docs/design.md 2.8).
    function showMenu(item: SystemTrayItem): void {
        console.info(`bar: popout showing the menu of folded tray item ${item.id}, pinned`);
        pinned = true;
        trayItem = item;
        current = "tray";
        Qt.callLater(retarget);
    }

    function close(): void {
        console.info(`bar: popout closing from ${current}`);
        open = false;
        pinned = false;
        keyed = false;
        trayMenu.reset();
        run("close", {
            reach: 0,
            neck: 0
        });
    }

    // Follows the item under the pointer: the popout waits motion.duration.tooltipDelay before it first opens, moves at once while shown, and closes over an item without one; a pinned popout stays.
    function follow(): void {
        const key = bar.pointed;
        if (pinned || pinnedElsewhere)
            return;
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
        if (bar.hovered || hover.hovered || pinned)
            leave.stop();
        else
        // An open child menu of the tray menu closes after menuCloseDelay first; its closing calls this again.
        if (engaged && trayMenu.opened < 0)
            leave.restart();
    }

    // Content that changes size while shown, or a screen that changes the drawer's bounds, takes the popout along, once the running motion ends; a closed drawer takes its place at once.
    function retarget(): void {
        if (!open && reach <= 0 && current !== "") {
            left = targetLeft();
            right = left + targetSpan;
        }
        if (!open || motion.running || (targetReach === reach && targetSpan === span && targetLeft() === left))
            return;
        console.info(`bar: popout resizing to ${current}`);
        place();
    }

    onChattingChanged: {
        if (chatting || !PanelState.aiPanelOpen)
            return;
        console.info(`bar: popout left the ai-panel for ${current === "" || !open ? "closed" : current}, closing the ai-panel`);
        aiClose.run();
    }
    onControllingChanged: {
        if (controlling || !PanelState.controlCenterOpen)
            return;
        console.info(`bar: popout left the control center for ${current === "" || !open ? "closed" : current}, closing the control center`);
        controlClose.run();
    }
    onPinnedElsewhereChanged: {
        if (!pinnedElsewhere)
            return;
        console.info("bar: a popout on another screen is pinned, closing this one");
        delay.stop();
        if (open)
            close();
        else if (!motion.running)
            engaged = false;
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
            growFor();
    }
    // The keys belong to the tray menu that was clicked, not to other contents or another program's menu.
    onCurrentChanged: keyed = false
    onTrayItemChanged: keyed = false
    onKeyedChanged: console.info(`bar: the popout ${keyed ? "takes" : "gives back"} the keys`)
    onTargetReachChanged: {
        growFor();
        Qt.callLater(retarget);
    }
    onTargetSpanChanged: Qt.callLater(retarget)
    onBoundsChanged: Qt.callLater(retarget)

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar-popout"
    // A click on the tray menu takes the keys until the popout closes (docs/design.md 2.10); OnDemand while hovering made the pointer flap between the bar and this surface (TASKS.md T27b).
    WlrLayershell.keyboardFocus: keyed || pinned ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    visible: engaged || catching
    onVisibleChanged: {
        if (!visible)
            motion.presentedHeight = 0;
    }
    color: "transparent"
    // The drawer, or while a popout is pinned everything below the bar, so a click outside the drawer reaches this surface (docs/design.md 2.8).
    mask: Region {
        id: input

        item: popout.catching ? stage : body
    }
    // Down to the drawer's depth, or further where the tray menu's child menus and their shadow.floating reach, up to the screen; the whole screen while a popout is pinned.
    implicitHeight: catching ? modelData.height : Math.min(modelData.height, Math.max(depth, trayMenu.lowest + Theme.shadow.floating[1].y + Theme.shadow.floating[1].blur))

    anchors {
        top: true
        left: true
        right: true
    }

    Connections {
        target: PanelState

        function onAiPanelOpenChanged(): void {
            if (PanelState.aiPanelOpen && Hyprland.focusedMonitor?.name === popout.modelData.name)
                popout.showView("chat");
            else if (!PanelState.aiPanelOpen && popout.chatting)
                popout.close();
        }

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen && Hyprland.focusedMonitor?.name === popout.modelData.name)
                popout.showView("control");
            else if (!PanelState.controlCenterOpen && popout.controlling)
                popout.close();
        }
    }

    IpcCall {
        id: aiClose

        target: "ai-panel"
        method: "close"
    }

    IpcCall {
        id: controlClose

        target: "control-center"
        method: "close"
    }

    Connections {
        target: stage.Window.window

        function onFrameSwapped(): void {
            motion.presentedHeight = popout.height;
        }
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

        function onAsked(): void {
            popout.pin();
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

        property string kind
        property var paths: ({})
        // Each drawn frame as [ms since the first, reach, left, right]: rule 6's timing for the liquid motion (docs/design.md 1.8).
        property var frames: []
        // When the first frame of the motion was drawn: the motion starts there, so a slow first frame skips none of it.
        property double startedAt
        property double requestedAt
        // The surface's height in the last frame it presented, 0 while hidden: a surface shown or given a new size (full screen on a pinned open, deeper as it grows) is slow to present its first frame (50–90 ms in the VM, TASKS.md T29), so the clock starts once that frame is out.
        property real presentedHeight

        function log(how: string): void {
            console.info(`bar: popout ${kind} motion ${how} at left ${popout.left}, right ${popout.right}, reach ${popout.reach}; frames ${JSON.stringify(frames)}`);
        }

        onTriggered: {
            const now = Date.now();
            if (startedAt === 0) {
                if (popout.height !== popout.implicitHeight || presentedHeight !== popout.height) {
                    if (now - requestedAt > popout.surfaceWait) {
                        console.error(`bar: popout ${kind} motion gives up after ${now - requestedAt} ms: the surface is at ${popout.height} of ${popout.implicitHeight} px, its last frame at ${presentedHeight} px`);
                        stop();
                        return;
                    }
                    console.info(`bar: popout ${kind} motion waits for a frame at ${popout.implicitHeight} px; the surface is at ${popout.height} px, its last frame at ${presentedHeight} px`);
                    return;
                }
                console.info(`bar: popout ${kind} motion starts ${now - requestedAt} ms after it was asked for, once the surface was drawn at ${popout.height} px`);
                startedAt = now;
            }
            const at = Motion.drawerAt(paths, now - startedAt, popout.bounds);
            for (const [name, edge] of Object.entries(at.edges))
                popout[name] = name === "neck" ? edge : Math.round(edge);
            frames.push([now - startedAt, popout.reach, popout.left, popout.right]);
            if (!at.done)
                return;
            log("ended");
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

    // Everything is drawn from the bar's bottom edge. Esc reaches it once the tray menu has no child menu left to close.
    FocusScope {
        id: stage

        y: Theme.size.bar.height
        width: parent.width
        height: parent.height - y
        focus: true
        Keys.onEscapePressed: {
            console.info(`bar: Esc closes the ${popout.current} popout`);
            popout.close();
        }

        // Below the drawer: a click on no part of the popout dismisses the pinned one.
        MouseArea {
            anchors.fill: parent
            enabled: popout.catching
            onClicked: mouse => {
                const at = mapToItem(null, mouse.x, mouse.y);
                if (popout.onDrawer(at.x, at.y))
                    return;
                console.info(`bar: a click on ${popout.modelData.name} outside the pinned popout, closing it`);
                popout.clickedOutside();
            }
        }

        // Where the surface takes input: the drawer while it is shown.
        Item {
            id: body

            x: popout.left
            width: popout.span
            height: popout.open ? popout.reach : 0
        }

        Drawer {
            id: drawing

            offset: popout.left
            span: popout.span
            drawn: popout.reach
            inner: popout.corners.inner
            outer: popout.corners.outer
            engaged: popout.engaged
        }

        // The contents at their final size, shown as the drawer reveals them; they cross-fade when the popout moves to another item.
        Item {
            x: popout.left
            width: popout.span
            height: popout.reach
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

            ViewSlot {
                id: chatContent

                shown: popout.current === "chat"
                view: popout.views.chat
                maxHeight: popout.roomHeight
                pointer: hover.hovered ? hover.point.position : Qt.point(-1, -1)
                settled: popout.chatting && popout.resting
            }

            ViewSlot {
                id: controlContent

                shown: popout.current === "control"
                view: popout.views.control
                maxHeight: popout.roomHeight
                pointer: hover.hovered ? hover.point.position : Qt.point(-1, -1)
                settled: popout.controlling && popout.resting

                // Only the control center lays out by the room's width (docs/design.md section 10).
                Binding {
                    target: popout.views.control
                    property: "maxWidth"
                    value: popout.roomWidth
                    when: controlContent.holds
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
                        // The ai-panel's view, shown here before, may hold the stage's focus (TASKS.md T34).
                        onTapped: {
                            popout.keyed = true;
                            trayMenu.forceActiveFocus();
                        }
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

            WeatherPopout {
                id: weatherContent

                shown: popout.current === "weather"
                room: popout.textRoom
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
