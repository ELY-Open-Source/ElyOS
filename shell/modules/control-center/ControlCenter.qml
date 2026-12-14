pragma ComponentBehavior: Bound

// The control center (docs/design.md section 10): its view with the overview, media, performance and notifications tabs, shown by the bar's popout as PanelState.controlView, and the control-center IPC target.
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
import qs.components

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
            if (!PanelState.controlCenterOpen) {
                // The next opening starts at the view, so its page is at its top (section 10).
                if (view.innerFocus !== null) {
                    console.info(`control-center: closing drops the focus on ${view.innerFocus.objectName}`);
                    view.innerFocus.focus = false;
                    view.innerFocus = null;
                }
                return;
            }
            brightness.reload();
            for (const group of [tiles, sliders, mediaGroup, timeGroup])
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

    Media {
        id: media

        polling: PanelState.controlCenterOpen
    }

    Resources {
        id: resources

        polling: PanelState.controlCenterOpen
    }

    SystemClock {
        id: clock

        precision: SystemClock.Minutes
    }

    PwObjectTracker {
        objects: [root.sink]
    }

    Timer {
        id: errorHold

        interval: Theme.motion.duration.errorHold
        onTriggered: root.error = ""
    }

    Connections {
        target: PanelState

        function onControlCenterToggleRequested(): void {
            ipc.toggle();
        }

        function onControlCenterCloseRequested(): void {
            ipc.close();
        }
    }

    IpcHandler {
        id: ipc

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
                        hovered: item.hovered,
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
            const named = (item, name, found) => {
                if (item.objectName === name && item.visible)
                    found.push(item);
                for (const child of item.children)
                    named(child, name, found);
                return found;
            };
            const today = calendar.grid.children.find(cell => cell.today ?? false);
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
                wide: overview.wide,
                media: {
                    player: media.player?.identity ?? "",
                    title: media.title,
                    artist: media.artist,
                    playing: media.player?.isPlaying ?? false,
                    progress: media.progress,
                    position: media.position,
                    seekAvailable: mediaPage.seek.available,
                    seekDragging: mediaPage.seek.dragging,
                    chosen: media.chosen?.identity ?? "",
                    seekPressed: mediaPage.seek.pressed,
                    cover: media.cover,
                    previousTooltip: mediaCard.buttons.previousButton.tooltipText,
                    playTooltip: mediaCard.buttons.playButton.tooltipText
                },
                calendar: {
                    title: calendar.title,
                    today: today === undefined ? "" : String(today.modelData.getDate()),
                    days: calendar.days.length
                },
                clock: [hourText.text, minuteText.text],
                resources: {
                    polls: resources.polls,
                    cpu: resources.cpu,
                    memory: resources.memory,
                    storage: resources.storage,
                    battery: resources.batteryPercent
                },
                gauges: gauges.children.filter(item => item.visible && item.name !== undefined).map(item => item.name),
                gaugesBuilt: gauges.built,
                blocking: blocker.visible,
                // The opacity of the secondary buttons that show on intent (2.10).
                actions: {
                    calendar: calendar.previousButton.parent.opacity,
                    card: mediaCard.buttons.nextButton.parent.opacity,
                    page: mediaPage.buttons.nextButton.parent.opacity,
                    clearAll: named(notificationsPage, "clearAll", []).map(item => item.opacity)
                },
                // The badges of the notifications page's groups, and each group's app and titles.
                badges: named(notificationsPage, "group", []).map(group => parseInt(group.badgeText)),
                groups: named(notificationsPage, "group", []).map(group => ({
                            app: group.appText,
                            summaries: group.entries.map(entry => entry.summary),
                            offset: group.offset,
                            closes: named(group, "close", []).map(item => ({
                                        opacity: item.opacity,
                                        rect: rect(item)
                                    }))
                        })),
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
                    media: rect(tabRow.itemAt(1)),
                    performance: rect(tabRow.itemAt(2)),
                    notifications: rect(tabRow.itemAt(3)),
                    wifi: rect(wifiTile),
                    bluetooth: rect(bluetoothTile),
                    dnd: rect(dndTile),
                    volumeIcon: rect(volumeRow.icon),
                    volumeTrack: rect(volumeRow.track),
                    brightnessTrack: rect(brightnessRow.track),
                    mediaCard: rect(mediaCard),
                    cardPrevious: rect(mediaCard.buttons.previousButton),
                    cardPlay: rect(mediaCard.buttons.playButton),
                    pagePlay: rect(mediaPage.buttons.playButton),
                    seekTrack: rect(mediaPage.seek.track),
                    calendarPrevious: rect(calendar.previousButton),
                    calendarNext: rect(calendar.nextButton),
                    calendarToday: rect(calendar.todayButton)
                }
            });
        }
    }

    FocusScope {
        id: view

        // The most the popout gives it, the pointer in the popout's coordinates (its one HoverHandler, as hover handlers inside the popout see no pointer) and whether the popout rests at its size; the popout sets them.
        property real maxHeight: 0
        // The widest the popout gives it; the popout sets it.
        property real maxWidth: Infinity
        property point pointer: Qt.point(-1, -1)
        property bool settled: false
        // What moves the layout under a still pointer: a tab switch, the popout settling or resizing, a page scrolling or changing height; each change counts in shifts, which reruns the hit tests (Pointer.under). An item moving inside a page whose height stays is not in it.
        readonly property list<real> layout: [tabs.indexOf(tab), settled ? 1 : 0, pages.width, pages.height, overview.contentY, overview.contentHeight, mediaTab.contentY, mediaTab.contentHeight, performance.contentY, performance.contentHeight, notificationsTab.contentY, notificationsTab.contentHeight]
        property int shifts: 0
        readonly property list<string> tabs: ["overview", "media", "performance", "notifications"]
        property string tab: "overview"
        readonly property Page page: ({
                overview: overview,
                media: mediaTab,
                performance: performance,
                notifications: notificationsTab
            })[tab]
        // A page fading out keeps its room until it has faded, so the drawer's own edge clips it (section 10).
        readonly property list<Item> shownPages: [overview, mediaTab, performance, notificationsTab].filter(item => item.visible)
        readonly property Item focusedItem: Window.activeFocusItem
        // The last item in this view that had the keyboard focus; the popout's other faces share its window.
        property Item innerFocus: null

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
        onFocusedItemChanged: {
            let inside = focusedItem;
            while (inside !== null && inside !== view)
                inside = inside.parent;
            if (inside === view && focusedItem !== view)
                innerFocus = focusedItem;
            page.reveal(focusedItem);
        }
        onLayoutChanged: shifts += 1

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

            Page {
                id: overview

                // The media column beside the tiles when the popout has room for it, else under them.
                readonly property bool wide: view.maxWidth >= Theme.size.controlCenter.width + Theme.space.lg + Theme.size.controlCenter.mediaCard

                current: view.tab === "overview"
                width: pages.width
                height: pages.height
                implicitWidth: wide ? Theme.size.controlCenter.width + Theme.space.lg + Theme.size.controlCenter.mediaCard : Theme.size.controlCenter.width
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

                    GridLayout {
                        Layout.fillWidth: true
                        columns: overview.wide ? 2 : 1
                        rowSpacing: Theme.space.lg
                        columnSpacing: Theme.space.lg

                        ColumnLayout {
                            Layout.preferredWidth: Theme.size.controlCenter.width
                            Layout.row: 0
                            Layout.column: 0
                            Layout.alignment: Qt.AlignTop
                            spacing: Theme.space.lg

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
                                        shifts: view.shifts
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
                                        shifts: view.shifts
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
                                        shifts: view.shifts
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

                        // After the tiles and sliders in the item tree, so Tab reaches the media buttons before the calendar (section 10).
                        Group {
                            id: mediaGroup

                            Layout.preferredWidth: Theme.size.controlCenter.mediaCard
                            Layout.row: overview.wide ? 0 : 1
                            Layout.column: overview.wide ? 1 : 0
                            Layout.rowSpan: overview.wide ? 2 : 1
                            Layout.alignment: overview.wide ? Qt.AlignTop : Qt.AlignHCenter
                            order: 2

                            MediaCard {
                                id: mediaCard

                                Layout.fillWidth: true
                                media: media
                                pointer: view.pointer
                                shifts: view.shifts
                                scrolling: overview.moving
                            }
                        }

                        Group {
                            id: timeGroup

                            Layout.preferredWidth: Theme.size.controlCenter.width
                            Layout.row: overview.wide ? 1 : 2
                            Layout.column: 0
                            order: 3

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.space.lg

                                // Hours, three dots and minutes stacked, 24-hour.
                                ColumnLayout {
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 0

                                    Text {
                                        id: hourText

                                        Layout.alignment: Qt.AlignHCenter
                                        text: Qt.formatDateTime(clock.date, Strings.text("common.format.hour"))
                                        color: Theme.color.focus
                                        font.family: Theme.font.family.sans
                                        font.pixelSize: Theme.font.size.headline
                                        font.weight: Theme.font.weight.medium
                                        font.features: {
                                            "tnum": 1
                                        }
                                    }

                                    Text {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: "•••"
                                        color: Theme.color.fgSubtle
                                        font.family: Theme.font.family.sans
                                        font.pixelSize: Theme.font.size.md
                                    }

                                    Text {
                                        id: minuteText

                                        Layout.alignment: Qt.AlignHCenter
                                        text: Qt.formatDateTime(clock.date, Strings.text("common.format.minute"))
                                        color: Theme.color.focus
                                        font.family: Theme.font.family.sans
                                        font.pixelSize: Theme.font.size.headline
                                        font.weight: Theme.font.weight.medium
                                        font.features: {
                                            "tnum": 1
                                        }
                                    }
                                }

                                Calendar {
                                    id: calendar

                                    Layout.fillWidth: true
                                    now: clock.date
                                    pointer: view.pointer
                                    shifts: view.shifts
                                    scrolling: overview.moving
                                }

                                ColumnLayout {
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: Theme.space.sm

                                    Repeater {
                                        model: [
                                            {
                                                key: "cpu",
                                                glyph: "developer_board",
                                                label: Strings.text("control.resource.cpu")
                                            },
                                            {
                                                key: "memory",
                                                glyph: "memory_alt",
                                                label: Strings.text("control.resource.memory")
                                            },
                                            {
                                                key: "storage",
                                                glyph: "hard_drive",
                                                label: Strings.text("control.resource.storage")
                                            }
                                        ]

                                        Ring {
                                            id: ring

                                            required property var modelData

                                            diameter: Theme.size.controlCenter.resourceRing
                                            value: resources[modelData.key]
                                            Accessible.role: Accessible.ProgressBar
                                            Accessible.name: Format.fill(modelData.label, {
                                                percent: Math.round(value ?? 0)
                                            })

                                            Text {
                                                anchors.centerIn: parent
                                                text: ring.modelData.glyph
                                                color: Theme.color.fg
                                                font.family: Theme.font.family.icon
                                                font.pixelSize: Theme.size.icon.lg
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Page {
                id: mediaTab

                current: view.tab === "media"
                width: pages.width
                height: pages.height
                implicitWidth: Math.min(view.maxWidth, Theme.size.controlCenter.width + Theme.space.lg + Theme.size.controlCenter.mediaCard)
                implicitHeight: mediaPage.implicitHeight

                MediaPage {
                    id: mediaPage

                    width: parent.width
                    media: media
                    pointer: view.pointer
                    shifts: view.shifts
                    scrolling: mediaTab.moving
                }
            }

            Page {
                id: performance

                current: view.tab === "performance"
                width: pages.width
                height: pages.height
                implicitWidth: Math.min(view.maxWidth, gauges.natural)
                implicitHeight: gauges.implicitHeight

                // The gauges in a row, wrapped onto more rows when the popout is narrower.
                Flow {
                    id: gauges

                    readonly property real natural: gaugeRepeater.count * Theme.size.controlCenter.gauge + (gaugeRepeater.count - 1) * Theme.space.lg
                    // Gauges made so far, for the test reader.
                    property int built: 0

                    width: parent.width
                    spacing: Theme.space.lg

                    Repeater {
                        id: gaugeRepeater

                        // Without the readings, so a poll moves the arcs rather than rebuilding the gauges.
                        model: [
                            {
                                key: "cpu",
                                reading: "cpu",
                                name: Strings.text("control.resource.cpu.name"),
                                label: Strings.text("control.resource.cpu")
                            },
                            {
                                key: "memory",
                                reading: "memory",
                                name: Strings.text("control.resource.memory.name"),
                                label: Strings.text("control.resource.memory")
                            },
                            {
                                key: "storage",
                                reading: "storage",
                                name: Strings.text("control.resource.storage.name"),
                                label: Strings.text("control.resource.storage")
                            },
                            {
                                key: "battery",
                                reading: "batteryPercent",
                                name: Strings.text("control.resource.battery.name"),
                                label: Strings.text("control.resource.battery")
                            }
                        ].filter(gauge => gauge.key !== "battery" || resources.hasBattery)

                        Ring {
                            id: gauge

                            required property var modelData
                            readonly property string name: modelData.key

                            diameter: Theme.size.controlCenter.gauge
                            value: resources[modelData.reading]
                            Component.onCompleted: gauges.built++
                            Accessible.role: Accessible.ProgressBar
                            Accessible.name: Format.fill(modelData.label, {
                                percent: Math.round(value ?? 0)
                            })

                            Column {
                                anchors.centerIn: parent

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: Strings.text("common.percent").replace("{value}", () => Math.round(gauge.value ?? 0))
                                    color: Theme.color.fg
                                    font.family: Theme.font.family.sans
                                    font.pixelSize: Theme.font.size.headline
                                    font.features: {
                                        "tnum": 1
                                    }
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: gauge.modelData.name
                                    color: Theme.color.fgMuted
                                    font.family: Theme.font.family.sans
                                    font.pixelSize: Theme.font.size.sm
                                }
                            }
                        }
                    }
                }
            }

            Page {
                id: notificationsTab

                current: view.tab === "notifications"
                width: pages.width
                height: pages.height
                implicitWidth: Theme.size.controlCenter.width
                // The history's "clear all" sits under its list, outside its implicit height.
                implicitHeight: notificationsPage.implicitHeight + Theme.space.sm + Theme.size.control.height

                // Loaded while the control center is open, as the history test window mounts it.
                Loader {
                    id: notificationsPage

                    width: parent.width
                    active: PanelState.controlCenterOpen

                    sourceComponent: NotificationHistory {
                        pointer: view.pointer
                        embedderShifts: view.shifts
                        scrolling: notificationsTab.moving
                    }
                }
            }

            // While a page fades out, clicks and wheels on the pages go nowhere: the fading page is disabled, so they would pass through it to the new one.
            MouseArea {
                id: blocker

                anchors.fill: parent
                z: 1
                visible: view.shownPages.length > 1
                acceptedButtons: Qt.AllButtons
                onWheel: wheel => wheel.accepted = true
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
            if (height <= 0) {
                console.info(`control-center: ${item.objectName} waits for its page to be laid out before it scrolls into view`);
                return;
            }
            const top = item.mapToItem(contentItem, 0, 0).y;
            const from = contentY;
            contentY = Math.max(0, Math.min(contentHeight - height, top + item.height > contentY + height ? top + item.height - height : top < contentY ? top : contentY));
            console.info(`control-center: ${item.objectName} at ${top}–${top + item.height} of ${contentHeight} in a page ${height} high scrolls it from ${from} to ${contentY}`);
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
        onHeightChanged: {
            if (Window.activeFocusItem !== null)
                reveal(Window.activeFocusItem);
        }

        // Fading in takes base and fading out fast; the target is set before the animation starts, which `current` is not.
        Behavior on opacity {
            id: fade

            NumberAnimation {
                duration: fade.targetValue > 0 ? Theme.motion.duration.base : Theme.motion.duration.fast
            }
        }
    }
}
