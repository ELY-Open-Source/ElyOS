pragma ComponentBehavior: Bound

// The control center (docs/design.md section 10): its view with tabs, tiles and sliders, shown by the bar's popout as PanelState.controlView, and the control-center IPC target.
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Io
import Quickshell.Services.Pipewire
import Ely.Generated
import qs
import qs.state
import qs.modules.notifications
import "../bar/format.mjs" as Format

Scope {
    id: root

    // The error bar's text; "" hides it.
    property string error: ""
    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property bool muted: audioReady && sink.audio.muted
    readonly property real volume: audioReady ? sink.audio.volume * 100 : 0
    readonly property ObjectModel adapters: Bluetooth.adapters
    // Bluetooth.defaultAdapter is the first adapter; its type is not exposed to QML tooling, so it is read from the list.
    readonly property var adapter: adapters.values[0] ?? null

    function setOpen(open: bool): void {
        if (open === PanelState.controlCenterOpen)
            return;
        console.info(`control-center: ${open ? "opening" : "closing"}`);
        PanelState.controlCenterOpen = open;
    }

    function showError(text: string): void {
        root.error = text;
        errorHold.restart();
    }

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (!PanelState.controlCenterOpen)
                return;
            brightness.reload();
            for (const group of [tiles, sliders])
                group.enter();
            // After the bar's popout has taken the view.
            Qt.callLater(view.forceActiveFocus);
        }

        function onAiPanelOpenChanged(): void {
            // One surface from the bar at a time: the AI panel opening closes this one (section 2.1).
            if (PanelState.aiPanelOpen)
                root.setOpen(false);
        }
    }

    Wifi {
        id: wifi

        onFailed: detail => root.showError(Format.fill(Strings.text("control.wifi.error"), {
                detail: detail
            }))
    }

    Brightness {
        id: brightness
    }

    PwObjectTracker {
        objects: [root.sink]
    }

    Timer {
        id: errorHold

        interval: Theme.motion.duration.errorHold
        onTriggered: root.error = ""
    }

    IpcHandler {
        target: "control-center"

        function toggle(): void {
            root.setOpen(!PanelState.controlCenterOpen);
        }

        function open(): void {
            root.setOpen(true);
        }

        function close(): void {
            root.setOpen(false);
        }

        // Test reader: what the view shows, which control has the keyboard focus, and where the controls are in the popout surface's logical pixels.
        function state(): string {
            const rect = item => {
                const at = item.mapToItem(null, 0, 0);
                return {
                    x: at.x,
                    y: at.y,
                    width: item.width,
                    height: item.height
                };
            };
            const tile = item => ({
                        available: item.available,
                        on: item.on,
                        glyph: item.glyph,
                        label: item.label,
                        detail: item.detail,
                        opacity: item.opacity,
                        radius: item.radius,
                        tooltip: item.tooltipShowing ? item.tooltip : ""
                    });
            const row = item => ({
                        available: item.available,
                        percent: Math.round(item.shown),
                        muted: item.muted,
                        glyph: item.glyph,
                        iconOpacity: item.icon.opacity,
                        valueText: item.valueText,
                        dragging: item.dragging,
                        // Where the thumb's centre is, in percent of the track.
                        thumb: (item.thumb.x + item.thumb.width / 2 - item.track.x) / item.track.width * 100,
                        // Where the fill ends, in percent of the track.
                        fill: item.fill.width / item.track.width * 100
                    });
            return JSON.stringify({
                open: PanelState.controlCenterOpen,
                shown: view.parent !== null && view.visible,
                settled: view.settled,
                active: view.visible && view.Window.active,
                focused: view.Window.activeFocusItem?.objectName ?? "",
                tabs: view.tabs,
                tab: view.tab,
                overviewOpacity: overview.opacity,
                overviewEnabled: overview.enabled,
                scroll: {
                    y: overview.contentY,
                    height: overview.height,
                    content: overview.contentHeight
                },
                error: root.error,
                wifiSwitching: wifi.switching,
                brightnessWrites: brightness.writes,
                tiles: {
                    wifi: tile(wifiTile),
                    bluetooth: tile(bluetoothTile),
                    dnd: tile(dndTile)
                },
                volume: row(volumeRow),
                brightness: row(brightnessRow),
                rects: {
                    view: rect(view),
                    page: rect(view.page),
                    pages: rect(pages),
                    overviewPage: rect(overview),
                    overview: rect(tabRow.itemAt(0)),
                    performance: rect(tabRow.itemAt(2)),
                    wifi: rect(wifiTile),
                    bluetooth: rect(bluetoothTile),
                    dnd: rect(dndTile),
                    volumeIcon: rect(volumeRow.icon),
                    volumeTrack: rect(volumeRow.track),
                    brightnessTrack: rect(brightnessRow.track)
                }
            });
        }
    }

    FocusScope {
        id: view

        // The most the popout gives it, the pointer in the popout's coordinates (its one HoverHandler, as hover handlers inside the popout see no pointer) and whether the popout rests at its size; the popout sets them.
        property real maxHeight: 0
        property point pointer: Qt.point(-1, -1)
        property bool settled: false
        readonly property list<string> tabs: ["overview", "media", "performance", "notifications"]
        property string tab: "overview"
        // The current tab's page; the media, performance and notifications pages get their contents in T29b.
        readonly property Page page: tab === "overview" ? overview : emptyPage
        // A page fading out keeps its room until it has faded, so the drawer's own edge clips it (section 10).
        readonly property list<Item> shownPages: [overview, emptyPage].filter(item => item.visible)
        readonly property Item focusedItem: Window.activeFocusItem

        function choose(name: string): void {
            if (!tabs.includes(name))
                throw new Error(`control-center: no tab named "${name}"`);
            console.info(`control-center: tab ${name}`);
            tab = name;
        }

        function step(by: int): void {
            const index = Math.max(0, Math.min(tabs.length - 1, tabs.indexOf(tab) + by));
            choose(tabs[index]);
        }

        implicitWidth: Math.max(tabRow.width, page.implicitWidth)
        implicitHeight: Math.min(maxHeight, tabRow.height + Theme.space.lg + page.implicitHeight)
        width: implicitWidth
        height: implicitHeight
        focus: true
        Component.onCompleted: PanelState.controlView = view
        onFocusedItemChanged: page.reveal(focusedItem)

        Row {
            id: tabRow

            readonly property Item current: itemAt(view.tabs.indexOf(view.tab))

            function itemAt(index: int): Item {
                return tabItems.itemAt(index);
            }

            anchors.horizontalCenter: parent.horizontalCenter
            objectName: "tabs"
            activeFocusOnTab: true
            Keys.onLeftPressed: view.step(-1)
            Keys.onRightPressed: view.step(1)

            Repeater {
                id: tabItems

                model: view.tabs

                Column {
                    id: tabItem

                    required property string modelData
                    readonly property bool current: view.tab === modelData
                    readonly property Item text: tabLabel

                    objectName: `tab-${modelData}`
                    leftPadding: Theme.space.lg
                    rightPadding: Theme.space.lg
                    bottomPadding: Theme.space.sm

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: ({
                                overview: "dashboard",
                                media: "music_note",
                                performance: "speed",
                                notifications: "notifications"
                            })[tabItem.modelData]
                        color: tabItem.current ? Theme.color.focus : Theme.color.fgMuted
                        font.family: Theme.font.family.icon
                        font.pixelSize: Theme.size.icon.lg
                    }

                    Text {
                        id: tabLabel

                        anchors.horizontalCenter: parent.horizontalCenter
                        text: Strings.text(({
                                overview: "control.tab.overview",
                                media: "control.tab.media",
                                performance: "control.tab.performance",
                                notifications: "control.tab.notifications"
                            })[tabItem.modelData])
                        color: tabItem.current ? Theme.color.focus : Theme.color.fgMuted
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                    }

                    TapHandler {
                        acceptedButtons: Qt.LeftButton
                        onTapped: view.choose(tabItem.modelData)
                    }
                }
            }
        }

        FocusRing {
            anchors.fill: tabRow
            shown: tabRow.activeFocus
        }

        // Under the current tab's text, as wide as it; it slides to a newly chosen tab.
        Rectangle {
            readonly property Item label: tabRow.current === null ? null : tabRow.current.text

            x: label === null ? 0 : tabRow.x + tabRow.current.x + label.x
            y: tabRow.height - height
            width: label === null ? 0 : label.width
            height: Theme.border.width.focus
            radius: Theme.radius.full
            color: Theme.color.focus

            Behavior on x {
                NumberAnimation {
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
                }
            }

            Behavior on width {
                NumberAnimation {
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
                }
            }
        }

        Item {
            id: pages

            y: tabRow.height + Theme.space.lg
            width: Math.max(view.width, ...view.shownPages.map(item => item.implicitWidth))
            height: Math.min(view.maxHeight - y, Math.max(0, ...view.shownPages.map(item => item.implicitHeight)))

            // The media, performance and notifications tabs share it until T29b gives each its contents.
            Page {
                id: emptyPage

                current: view.tab !== "overview"
                width: pages.width
                height: pages.height
            }

            Page {
                id: overview

                current: view.tab === "overview"
                width: pages.width
                height: pages.height
                implicitWidth: Theme.size.controlCenter.width
                implicitHeight: overviewColumn.implicitHeight

                ColumnLayout {
                    id: overviewColumn

                    width: parent.width
                    spacing: Theme.space.lg

                    Rectangle {
                        id: errorBar

                        Layout.fillWidth: true
                        visible: root.error !== ""
                        implicitHeight: errorLabel.implicitHeight + 2 * Theme.space.sm
                        radius: Theme.radius.md
                        color: Theme.color.dangerSubtle
                        transform: Translate {
                            id: errorShift
                        }

                        onVisibleChanged: {
                            if (visible)
                                errorEnter.restart();
                        }

                        ParallelAnimation {
                            id: errorEnter

                            NumberAnimation {
                                target: errorBar
                                property: "opacity"
                                from: 0
                                to: 1
                                duration: Theme.motion.duration.base
                            }

                            NumberAnimation {
                                target: errorShift
                                property: "y"
                                from: -Theme.motion.distance.nudge
                                to: 0
                                duration: Theme.motion.duration.base
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                            }
                        }

                        Text {
                            id: errorLabel

                            x: Theme.space.md
                            y: Theme.space.sm
                            width: parent.width - 2 * Theme.space.md
                            // Carries NetworkManager's message.
                            text: root.error
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            color: Theme.color.danger
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                            lineHeight: Theme.font.lineHeight.normal
                        }
                    }

                    Group {
                        id: tiles

                        Layout.fillWidth: true
                        order: 0

                        GridLayout {
                            Layout.fillWidth: true
                            columns: 3
                            rowSpacing: Theme.space.sm
                            columnSpacing: Theme.space.sm
                            uniformCellWidths: true

                            Tile {
                                id: wifiTile

                                Layout.fillWidth: true
                                pointer: view.pointer
                                objectName: "wifi"
                                available: wifi.available
                                on: wifi.available && wifi.on
                                glyph: on ? "wifi" : "wifi_off"
                                label: Strings.text("control.wifi.label")
                                detail: !wifi.available ? Strings.text("control.wifi.unavailable") : !wifi.on ? Strings.text("control.wifi.off") : wifi.ssid !== "" ? Format.fill(Strings.text("control.wifi.connected"), {
                                    ssid: wifi.ssid
                                }) : Strings.text("control.wifi.disconnected")
                                onToggled: wifi.toggle()
                            }

                            Tile {
                                id: bluetoothTile

                                Layout.fillWidth: true
                                pointer: view.pointer
                                objectName: "bluetooth"
                                available: root.adapter !== null
                                on: available && root.adapter.enabled
                                glyph: on ? "bluetooth" : "bluetooth_disabled"
                                label: Strings.text("control.bluetooth.label")
                                detail: !available ? Strings.text("control.bluetooth.unavailable") : on ? Strings.text("control.bluetooth.on") : Strings.text("control.bluetooth.off")
                                // Says why the tile is dimmed (docs/design.md section 10).
                                tooltip: available ? "" : detail
                                onToggled: root.adapter.enabled = !root.adapter.enabled
                            }

                            Tile {
                                id: dndTile

                                Layout.fillWidth: true
                                pointer: view.pointer
                                objectName: "dnd"
                                available: true
                                on: NotificationState.dnd
                                glyph: "do_not_disturb_on"
                                label: Strings.text("control.dnd.label")
                                detail: on ? Strings.text("control.dnd.on") : Strings.text("control.dnd.off")
                                onToggled: NotificationState.setDnd(!NotificationState.dnd)
                            }
                        }
                    }

                    Group {
                        id: sliders

                        Layout.fillWidth: true
                        order: 1

                        SliderRow {
                            id: volumeRow

                            Layout.fillWidth: true
                            objectName: "volume"
                            available: root.audioReady
                            value: root.volume
                            muted: root.muted
                            glyph: !available || muted ? "volume_off" : Math.round(shown) === 0 ? "volume_mute" : shown <= 50 ? "volume_down" : "volume_up"
                            label: Strings.text("control.volume.label")
                            valueOverride: !available ? Strings.text("control.volume.unavailable") : muted ? Strings.text("control.volume.muted") : ""
                            valueTexts: [Strings.text("common.percent").replace("{value}", "100"), Strings.text("control.volume.muted"), Strings.text("control.volume.unavailable")]
                            iconClickable: true
                            onMoved: percent => root.sink.audio.volume = percent / 100
                            onIconClicked: root.sink.audio.muted = !root.sink.audio.muted
                        }

                        SliderRow {
                            id: brightnessRow

                            Layout.fillWidth: true
                            objectName: "brightness"
                            available: brightness.available
                            value: brightness.percent
                            glyph: "brightness_medium"
                            label: Strings.text("control.brightness.label")
                            valueOverride: available ? "" : Strings.text("control.brightness.unavailable")
                            valueTexts: [Strings.text("common.percent").replace("{value}", "100"), Strings.text("control.brightness.unavailable")]
                            onMoved: percent => brightness.set(percent)
                        }
                    }
                }
            }
        }
    }

    // A tab's page: it scrolls when taller than the room the popout gives (an error of many lines on a small screen), keeps its place while it fades out, is back at its top once it has gone, and takes input only while its tab is chosen (section 10).
    component Page: Flickable {
        required property bool current

        // Scrolls item into view when it is a control on this page that takes the keyboard focus.
        function reveal(item: Item): void {
            let parent = item;
            while (parent !== null && parent !== contentItem)
                parent = parent.parent;
            if (parent === null)
                return;
            const top = item.mapToItem(contentItem, 0, 0).y;
            contentY = Math.max(0, Math.min(contentHeight - height, top + item.height > contentY + height ? top + item.height - height : top < contentY ? top : contentY));
        }

        contentWidth: implicitWidth
        contentHeight: implicitHeight
        clip: true
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        opacity: current ? 1 : 0
        enabled: current
        visible: opacity > 0
        onVisibleChanged: {
            if (!visible)
                contentY = 0;
        }

        Behavior on opacity {
            NumberAnimation {
                duration: current ? Theme.motion.duration.base : Theme.motion.duration.fast
            }
        }
    }
}
