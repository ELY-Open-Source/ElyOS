pragma ComponentBehavior: Bound

// The notification history for the control center to embed (docs/design.md sections 9 and 10): error bar, count title, entries grouped by app newest first or the empty state, "clear all"; scrolls past maxListHeight.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs
import "../bar/pointer.mjs" as Pointer
import qs.components

Item {
    id: root

    // The tallest the group list grows before it scrolls; the embedder sets it.
    property real maxListHeight: Infinity
    // Each app's entries, newest first, by app name; rebuilt with groups.
    property var entries: ({})
    // The pointer in the window's coordinates, from an embedder whose hover handlers see none (the bar's popout); (-1, -1) otherwise.
    property point pointer: Qt.point(-1, -1)
    // The embedder's count of layout moves under a still pointer (the control center's view.shifts), with the list's own scroll and height added.
    property int embedderShifts: 0
    readonly property list<real> listLayout: [list.contentY, list.contentHeight]
    property int listShifts: 0
    readonly property int shifts: embedderShifts + listShifts
    // The embedder's scroll moves the history, which counts as its list scrolling (2.10).
    property bool scrolling: false
    // Number of groups currently being dragged horizontally (2.10).
    property int draggingGroups: 0
    // The pointer or the keyboard focus is in the history, its list scrolls, or a group is dragged, so "clear all" shows (2.10).
    readonly property bool intent: hover.hovered || under(root) || list.moving || scrolling || draggingGroups > 0 || holdsFocus(Window.activeFocusItem)

    onListLayoutChanged: listShifts += 1

    function under(item: Item): bool {
        return Pointer.under(item, pointer, shifts);
    }

    function holdsFocus(item: Item): bool {
        for (let at = item; at; at = at.parent) {
            if (at === root)
                return true;
        }
        return false;
    }

    // The groups shown now fade out one after another, spaced by motion.duration.stagger; NotificationStore removes only their entries when the fade is over, so one arriving meanwhile stays.
    function clearAll(): void {
        if (!NotificationStore.beginClear(list.count))
            return;
        for (let i = 0; i < list.count; i++) {
            const group = list.itemAtIndex(i) as HistoryGroup;
            if (group)
                group.fadeDelay = Math.min(i, NotificationStore.clearStaggered) * Theme.motion.duration.stagger;
        }
    }

    // One element per app in the order of its newest entry; existing ones are moved rather than recreated, so their delegates stay.
    function sync(): void {
        // No prototype, so an app named like an Object member still gets its group.
        const byApp = Object.create(null);
        const apps = [];
        for (let i = 0; i < NotificationStore.history.count; i++) {
            const entry = NotificationStore.history.get(i);
            if (!(entry.appName in byApp)) {
                byApp[entry.appName] = [];
                apps.push(entry.appName);
            }
            byApp[entry.appName].push({
                key: entry.key,
                appIcon: entry.appIcon,
                summary: entry.summary,
                body: entry.body,
                critical: entry.critical,
                time: entry.time
            });
        }
        for (let i = groups.count - 1; i >= 0; i--) {
            if (!(groups.get(i).app in byApp))
                groups.remove(i);
        }
        apps.forEach((app, i) => {
            let at = -1;
            for (let j = i; j < groups.count && at < 0; j++) {
                if (groups.get(j).app === app)
                    at = j;
            }
            if (at < 0)
                groups.insert(i, {
                    app: app
                });
            else if (at !== i)
                groups.move(at, i, 1);
        });
        root.entries = byApp;
    }

    implicitHeight: column.implicitHeight
    Component.onCompleted: sync()

    ListModel {
        id: groups
    }

    Connections {
        target: NotificationStore.history

        function onCountChanged(): void {
            root.sync();
        }

        function onDataChanged(): void {
            root.sync();
        }

        function onRowsMoved(): void {
            root.sync();
        }
    }

    HoverHandler {
        id: hover
    }

    // First in the item tree, so Tab reaches it before the groups (docs/design.md section 9).
    Rectangle {
        id: clearButton

        objectName: "clearAll"
        x: root.width - width
        y: list.y + list.height + Theme.space.sm
        z: 1
        visible: NotificationStore.history.count > 0
        implicitWidth: Theme.size.control.height
        implicitHeight: Theme.size.control.height
        radius: Theme.radius.xxl
        color: Theme.color.focus
        opacity: root.intent ? 1 : 0
        activeFocusOnTab: true
        Accessible.role: Accessible.Button
        Accessible.name: tooltip.text
        Keys.onSpacePressed: root.clearAll()
        Keys.onReturnPressed: root.clearAll()
        Keys.onEnterPressed: root.clearAll()

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }

        FocusRing {
            shown: clearButton.activeFocus
            cornerRadius: Theme.radius.xxl
        }

        Text {
            anchors.centerIn: parent
            text: "clear_all"
            color: Theme.color.onAccent
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.md
        }

        MouseArea {
            id: clearArea

            anchors.fill: parent
            hoverEnabled: true
            onClicked: root.clearAll()
        }

        Tooltip {
            id: tooltip

            x: -width - Theme.space.xs
            anchors.verticalCenter: parent.verticalCenter
            text: Strings.text("notifications.clear_all")
            hovered: clearArea.containsMouse || root.under(clearButton)
        }
    }

    ColumnLayout {
        id: column

        width: root.width
        spacing: Theme.space.sm

        Rectangle {
            Layout.fillWidth: true
            visible: NotificationStore.serviceTaken
            implicitHeight: errorLabel.implicitHeight + 2 * Theme.space.sm
            radius: Theme.radius.md
            color: Theme.color.dangerSubtle

            Text {
                id: errorLabel

                objectName: "errorText"
                x: Theme.space.md
                y: Theme.space.sm
                width: parent.width - 2 * Theme.space.md
                text: Strings.text("notifications.error.service_taken")
                wrapMode: Text.Wrap
                color: Theme.color.danger
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
                lineHeight: Theme.font.lineHeight.normal
            }
        }

        Text {
            objectName: "title"
            Layout.fillWidth: true
            text: Strings.text("notifications.history.count").replace("{count}", NotificationStore.history.count)
            color: Theme.color.fgMuted
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.lg
            font.features: {
                "tnum": 1
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: Theme.space.lg
            Layout.bottomMargin: Theme.space.lg
            visible: NotificationStore.history.count === 0
            spacing: Theme.space.sm

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: "notifications_off"
                color: Theme.color.fgSubtle
                font.family: Theme.font.family.icon
                font.pixelSize: Theme.size.icon.xl
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: Strings.text("notifications.empty")
                color: Theme.color.fgSubtle
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
            }
        }

        ListView {
            id: list

            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, root.maxListHeight)
            visible: count > 0
            clip: true
            spacing: Theme.space.sm
            boundsBehavior: Flickable.StopAtBounds
            model: groups

            delegate: HistoryGroup {
                property bool trackedDrag: false

                width: ListView.view.width
                entries: root.entries[app] ?? []
                scrolling: ListView.view.moving || root.scrolling
                pointer: root.pointer
                shifts: root.shifts
                onDraggingChanged: {
                    if (dragging === trackedDrag)
                        return;
                    trackedDrag = dragging;
                    root.draggingGroups += dragging ? 1 : -1;
                }
                Component.onDestruction: {
                    if (trackedDrag)
                        root.draggingGroups -= 1;
                }
            }

            remove: Transition {
                NumberAnimation {
                    property: "opacity"
                    to: 0
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
                }
            }

            displaced: Transition {
                NumberAnimation {
                    property: "y"
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                }
            }
        }

        Item {
            visible: clearButton.visible
            implicitHeight: clearButton.height
        }
    }
}
