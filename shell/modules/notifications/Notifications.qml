pragma ComponentBehavior: Bound

// The notification drawer at the top right corner of the focused screen, under the bar, and the notifications IPC target (docs/design.md sections 2.1, 2.8 and 9).
import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import "../bar/motion.mjs" as Motion

Scope {
    id: root

    readonly property real corner: Theme.radius.frame
    // The focused monitor's screen, null until Hyprland reports one.
    readonly property ShellScreen shownOn: focusedScreen()
    readonly property real shade: Theme.shadow.frame[0].blur
    readonly property color dark: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity)
    // The drawer's body covers the right frame.
    readonly property real bodyWidth: Theme.size.notification.width + 2 * Theme.space.md + Theme.size.frame.thickness
    // Every card ends with space.sm, so the drawer adds space.md above and space.md - space.sm below; the padding closes with the last card.
    readonly property real drawn: column.height + (2 * Theme.space.md - Theme.space.sm) * Math.min(1, column.height / (2 * Theme.space.md))
    // Some card is not leaving, so the drawer's neck opens.
    property bool open: false
    // The inverse corners' stretch, 0 closed to 1 open, on the drawer's spring (motion.mjs neckAt).
    property real neck: 0
    readonly property var corners: Motion.neckAt({
        reach: drawn,
        span: bodyWidth,
        neck: neck
    }, corner)

    function checkOpen(): void {
        let staying = false;
        for (let i = 0; i < NotificationStore.popups.count; i++)
            staying = staying || !NotificationStore.popups.get(i).leaving;
        if (staying === root.open)
            return;
        root.open = staying;
        neckMotion.go();
    }

    function focusedScreen(): ShellScreen {
        const name = Hyprland.focusedMonitor?.name;
        for (const screen of Quickshell.screens) {
            if (screen.name === name)
                return screen;
        }
        return null;
    }

    function geometry(item: Item): var {
        const at = item.mapToItem(popupWindow.contentItem, 0, 0);
        return {
            x: at.x,
            y: at.y,
            w: item.width,
            h: item.height
        };
    }

    Connections {
        target: NotificationStore.popups

        function onCountChanged(): void {
            root.checkOpen();
        }

        function onDataChanged(): void {
            root.checkOpen();
        }
    }

    FrameAnimation {
        id: neckMotion

        property var path: ({})
        property double startedAt: 0
        property double drawnAt: 0

        // From the drawn neck at the running motion's velocity in its last drawn frame.
        function go(): void {
            const velocity = running ? Motion.springAt(path, drawnAt).velocity : 0;
            path = {
                from: root.neck,
                to: root.open ? 1 : 0,
                velocity: velocity,
                spring: {
                    stiffness: Theme.motion.spring.stiffness,
                    dampingRatio: Theme.motion.spring.dampingRatio
                },
                closing: !root.open
            };
            startedAt = 0;
            drawnAt = 0;
            restart();
        }

        // The clock starts at the first drawn frame, so a late first frame skips none of the motion.
        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            drawnAt = Date.now() - startedAt;
            const frame = Motion.springAt(path, drawnAt);
            root.neck = frame.edge;
            if (!frame.done)
                return;
            stop();
            console.info(`notifications: drawer neck ${root.open ? "opened" : "closed"} after ${Date.now() - startedAt} ms`);
        }
    }

    IpcHandler {
        target: "notifications"

        // Test readers: `qs ipc prop get notifications <name>`.
        readonly property bool dnd: NotificationState.dnd
        readonly property int unreadCount: NotificationState.unreadCount
        readonly property int historyCount: NotificationStore.history.count
        readonly property int popupCount: NotificationStore.popups.count
        readonly property bool serviceTaken: NotificationStore.serviceTaken
        readonly property real lastExpiredLifetime: NotificationStore.lastExpiredLifetime
        readonly property real drawn: root.drawn
        readonly property real neck: root.neck

        function toggleDnd(): void {
            NotificationState.setDnd(!NotificationState.dnd);
        }

        function clearAll(): void {
            NotificationStore.clearAll();
        }

        // Test reader: the newest history entry as JSON {app, summary, body}, with app as shown.
        function latest(): string {
            if (NotificationStore.history.count === 0)
                return "null";
            const entry = NotificationStore.history.get(0);
            return JSON.stringify({
                app: NotificationStore.appLabel(entry.appName),
                summary: entry.summary,
                body: entry.body
            });
        }

        // Test reader: the bubbles on screen, top first, as JSON read from their items; geometry is in layer coordinates.
        function bubbles(): string {
            const shown = [];
            for (let i = 0; i < bubbleRepeater.count; i++) {
                const bubble = bubbleRepeater.itemAt(i) as Bubble;
                if (!bubble?.shown)
                    continue;
                const actions = [];
                for (let j = 0; j < bubble.actionButtons.count; j++) {
                    actions.push(Object.assign({
                        text: bubble.actions.get(j).text
                    }, root.geometry(bubble.actionButtons.itemAt(j))));
                }
                shown.push({
                    summary: bubble.summaryText,
                    body: bubble.bodyText,
                    critical: bubble.critical,
                    settled: bubble.settled,
                    leaving: bubble.leaving,
                    hovered: bubble.hovered,
                    expanded: bubble.expanded,
                    lines: bubble.bodyLines,
                    icon: bubble.iconItem.appIcon,
                    iconBase: Object.assign({
                        color: bubble.iconItem.color.toString(),
                        radius: bubble.iconItem.radius,
                        image: bubble.iconItem.imageShown
                    }, root.geometry(bubble.iconItem)),
                    expand: Object.assign({
                        shown: bubble.expandItem.opacity === 1,
                        tooltip: bubble.expandItem.tooltipText
                    }, root.geometry(bubble.expandItem)),
                    offset: bubble.offset,
                    card: Object.assign({
                        radius: bubble.cardItem.radius,
                        color: bubble.cardItem.color.toString()
                    }, root.geometry(bubble.cardItem)),
                    actions: actions
                });
            }
            return JSON.stringify(shown);
        }

        // Test reader: the drawer's body in layer coordinates as JSON, without the inverse corners.
        function drawer(): string {
            return JSON.stringify(root.geometry(body));
        }

        // Test reader: how many actions the store watches for each notification still open on the bus, as JSON.
        function watchedActions(): string {
            return JSON.stringify(Object.values(NotificationStore.watchedActions).map(actions => actions.length));
        }

        // Test reader: the text of the "more" capsule, empty while it is hidden.
        function more(): string {
            return morePill.visible ? moreLabel.text : "";
        }
    }

    PanelWindow {
        id: popupWindow

        screen: root.shownOn
        visible: NotificationStore.popups.count > 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-notifications"
        // Bubbles never take keyboard focus.
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        implicitWidth: root.corner + root.bodyWidth
        // The screen's height, outside the mask but the drawer: a surface resized on every spring frame presents 100–600 ms late in the VM (TASKS.md T28); the drawer starts at the bar's lower edge.
        implicitHeight: root.shownOn ? root.shownOn.height : 0
        mask: Region {
            item: body
        }

        anchors {
            top: true
            right: true
        }

        Item {
            y: Theme.size.bar.height
            width: popupWindow.width
            height: popupWindow.height - y

            // The drawer: the bar's lower edge and the right frame flow into it through inverse corners (2.8).
            Shape {
                anchors.fill: parent
                visible: root.drawn > 0
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                    id: outline

                    readonly property real r: root.corners.inner
                    readonly property real o: root.corners.outer
                    readonly property real left: root.corner
                    readonly property real right: popupWindow.width - Theme.size.frame.thickness

                    fillColor: Theme.color.bg
                    strokeWidth: -1
                    startX: outline.left - outline.r
                    startY: 0

                    PathArc {
                        x: root.corner
                        y: outline.r
                        radiusX: outline.r
                        radiusY: outline.r
                    }

                    PathLine {
                        x: root.corner
                        y: root.drawn - outline.o
                    }

                    PathArc {
                        x: root.corner + outline.o
                        y: root.drawn
                        radiusX: outline.o
                        radiusY: outline.o
                        direction: PathArc.Counterclockwise
                    }

                    PathLine {
                        x: outline.right - outline.r
                        y: root.drawn
                    }

                    PathArc {
                        x: outline.right
                        y: root.drawn + outline.r
                        radiusX: outline.r
                        radiusY: outline.r
                    }

                    PathLine {
                        x: popupWindow.width
                        y: root.drawn + outline.r
                    }

                    PathLine {
                        x: popupWindow.width
                        y: 0
                    }
                }
            }

            // shadow.frame along the drawer's free sides, as the frame draws it.
            Rectangle {
                visible: root.drawn > 2 * root.corner
                x: root.corner - root.shade
                y: root.corner
                width: root.shade
                height: root.drawn - 2 * root.corner
                gradient: Gradient {
                    orientation: Gradient.Horizontal

                    GradientStop {
                        position: 0
                        color: "transparent"
                    }

                    GradientStop {
                        position: 1
                        color: root.dark
                    }
                }
            }

            Rectangle {
                visible: root.drawn > 2 * root.corner
                x: 2 * root.corner
                y: root.drawn
                width: root.bodyWidth - 2 * root.corner - Theme.size.frame.thickness
                height: root.shade
                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: root.dark
                    }

                    GradientStop {
                        position: 1
                        color: "transparent"
                    }
                }
            }

            Item {
                id: body

                x: root.corner
                width: root.bodyWidth
                height: root.drawn
                clip: true

                Column {
                    id: column

                    x: Theme.space.md
                    y: Theme.space.md
                    width: Theme.size.notification.width

                    Repeater {
                        id: bubbleRepeater

                        model: NotificationStore.popups

                        Bubble {}
                    }

                    Item {
                        width: column.width
                        height: morePill.visible ? morePill.height + Theme.space.sm : 0

                        Rectangle {
                            id: morePill

                            x: parent.width - width
                            visible: NotificationStore.popups.count > Theme.size.notification.maxVisible
                            implicitWidth: moreLabel.implicitWidth + 2 * Theme.space.sm
                            implicitHeight: moreLabel.implicitHeight + 2 * Theme.space.xs
                            radius: Theme.radius.full
                            color: Theme.color.surface

                            Text {
                                id: moreLabel

                                anchors.centerIn: parent
                                text: Strings.text("notifications.more").replace("{count}", NotificationStore.popups.count - Theme.size.notification.maxVisible)
                                color: Theme.color.fgMuted
                                font.family: Theme.font.family.sans
                                font.pixelSize: Theme.font.size.sm
                                font.features: {
                                    "tnum": 1
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
