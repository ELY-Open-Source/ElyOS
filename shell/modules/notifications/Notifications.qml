pragma ComponentBehavior: Bound

// The notification bubbles at the top right of the focused screen, and the notifications IPC target (docs/design.md sections 2.1 and 9).
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state

Scope {
    id: root

    // Room around the bubbles for the deepest layer of shadow.floating.
    readonly property real shadowRoom: {
        let room = 0;
        for (const layer of Theme.shadow.floating)
            room = Math.max(room, layer.blur + Math.abs(layer.y), layer.blur + Math.abs(layer.x));
        return room;
    }

    function focusedScreen(): ShellScreen {
        const name = Hyprland.focusedMonitor?.name;
        for (const screen of Quickshell.screens) {
            if (screen.name === name)
                return screen;
        }
        return null;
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
            const geometry = item => {
                const at = item.mapToItem(popupWindow.contentItem, 0, 0);
                return {
                    x: at.x,
                    y: at.y,
                    w: item.width,
                    h: item.height
                };
            };
            const shown = [];
            for (let i = 0; i < bubbleRepeater.count; i++) {
                const bubble = bubbleRepeater.itemAt(i) as Bubble;
                if (!bubble?.shown)
                    continue;
                const actions = [];
                for (let j = 0; j < bubble.actionButtons.count; j++) {
                    const button = bubble.actionButtons.itemAt(j);
                    actions.push(Object.assign({
                        text: button.text
                    }, geometry(button)));
                }
                shown.push({
                    app: bubble.header.appText,
                    summary: bubble.summaryText,
                    body: bubble.bodyText,
                    critical: bubble.critical,
                    settled: bubble.settled,
                    leaving: bubble.leaving,
                    hovered: bubble.hovered,
                    icon: bubble.header.iconUrl,
                    tooltip: bubble.header.tooltipText ?? "",
                    offset: bubble.offset,
                    card: geometry(bubble),
                    actions: actions
                });
            }
            return JSON.stringify(shown);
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

        screen: root.focusedScreen()
        visible: NotificationStore.popups.count > 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-notifications"
        // Bubbles never take keyboard focus; exclusive zone 0 keeps them below the bar.
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Normal
        color: "transparent"
        implicitWidth: root.shadowRoom + Theme.size.notification.width + Theme.space.sm
        implicitHeight: Theme.space.sm + column.implicitHeight + root.shadowRoom
        mask: Region {
            item: column
        }

        anchors {
            top: true
            right: true
        }

        Column {
            id: column

            x: root.shadowRoom
            y: Theme.space.sm
            width: Theme.size.notification.width
            spacing: Theme.space.sm

            move: Transition {
                NumberAnimation {
                    property: "y"
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                }
            }

            Repeater {
                id: bubbleRepeater

                model: NotificationStore.popups

                Bubble {}
            }

            Rectangle {
                id: morePill

                x: column.width - width
                visible: NotificationStore.popups.count > Theme.size.notification.maxVisible
                implicitWidth: moreLabel.implicitWidth + 2 * Theme.space.sm
                implicitHeight: moreLabel.implicitHeight + 2 * Theme.space.xs
                radius: Theme.radius.full
                color: Qt.rgba(Theme.color.surface.r, Theme.color.surface.g, Theme.color.surface.b, Theme.opacity.layer.panel)
                border.width: Theme.border.width.hairline
                border.color: Theme.color.border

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
