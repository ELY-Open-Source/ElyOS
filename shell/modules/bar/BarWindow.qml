// The top bar and the frame under it on one screen (docs/design.md sections 2.8 and 7): a full-width surface radius.frame taller than the bar, which takes input only on the shown bar; the three FrameWindow strips draw the rest of the frame.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Services.SystemTray
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import qs.modules.weather
import "motion.mjs" as Motion
import "layout.mjs" as Layout

PanelWindow {
    id: window

    required property ShellScreen modelData
    required property bool shown
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(modelData)
    readonly property real thickness: Theme.size.frame.thickness
    readonly property real barHeight: Theme.size.bar.height
    // The bar's bottom edge: barHeight when shown, the frame's thickness when hidden.
    property real edge: thickness
    readonly property real gap: Theme.space.lg
    readonly property real trayStep: Theme.size.icon.md + Theme.space.sm
    readonly property real weatherIconWidth: weatherIcon.implicitWidth + 2 * Theme.space.sm
    // The weather item's width with its temperature once there is a forecast.
    readonly property real weatherWidth: weatherIconWidth + (Weather.forecast !== null ? weatherText.implicitWidth + weatherItem.spacing : 0)
    // The bar's least width: no title, the tray folded to the more item, the weather item's icon alone.
    readonly property real least: 2 * thickness + ai.width + workspaces.width + weatherIconWidth + statusItem.width + clockButton.width + session.width + 6 * gap + (tray.items.length === 0 ? 0 : trayStep + gap - Theme.space.sm)
    readonly property bool fits: width === 0 || width >= least
    // The width left for the window title and the tray with that weather item, a gap after each item.
    readonly property real spare: width - 2 * thickness - ai.width - workspaces.width - weatherWidth - statusItem.width - clockButton.width - session.width - 6 * gap
    // The temperature shows while the tray, folded as far as it goes, still fits beside it (layout.mjs).
    readonly property bool temperatureShown: Weather.forecast !== null && Layout.keeps(spare, tray.items.length, trayStep, gap - Theme.space.sm)
    // The width left for the window title and the tray, between the workspaces and the weather item, with a gap after each item.
    readonly property real free: width - 2 * thickness - ai.width - workspaces.width - weatherItem.width - statusItem.width - clockButton.width - session.width - 6 * gap
    // How many tray icons the bar shows and the title's width (layout.mjs).
    readonly property var fit: Layout.fold(free, tray.items.length, trayStep, gap - Theme.space.sm, Theme.size.bar.titleMinWidth)
    readonly property bool hovered: hover.hovered
    readonly property WindowTitle title: titleItem
    readonly property StatusArea status: statusItem
    readonly property Tray trayArea: tray
    // The item under the pointer for the popout: a key of Popout's contents, "none" over an item without a popout, "" elsewhere.
    property string pointed: ""
    property Item pointedItem: null
    // The AI entry, under which the ai-panel opens (docs/design.md section 11).
    readonly property Item aiEntry: ai
    property SystemTrayItem pointedTray: null

    // An item was clicked for its popout (the window title, the more item, a tray icon's right click): it opens at once, pinned.
    signal asked

    function point(key: string, item: Item, on: bool, tray: SystemTrayItem): void {
        if (on) {
            pointedItem = item;
            pointedTray = tray;
            pointed = key;
        } else if (pointedItem === item) {
            pointedItem = null;
            pointedTray = null;
            pointed = "";
        }
    }

    function rect(item: Item): var {
        const origin = item.mapToItem(null, 0, 0);
        return {
            x: origin.x,
            y: origin.y,
            width: item.width,
            height: item.height
        };
    }

    // Test reader: what this screen's bar shows, and where its items are in screen-local logical pixels.
    function snapshot(): var {
        return {
            screen: modelData.name,
            edge: edge,
            least: least,
            input: rect(input),
            workspaces: workspaces.snapshot(),
            title: titleItem.shown,
            titleLines: titleItem.lines,
            tray: tray.snapshot(),
            clockActive: clockButton.active,
            statusActive: statusItem.active,
            clock: clock.text,
            folding: tray.folding,
            weather: {
                glyph: weatherIcon.glyph,
                text: weatherText.visible ? weatherText.text : ""
            },
            status: statusItem.snapshot(),
            ai: {
                glyph: aiIcon.glyph,
                label: aiLabel.mode,
                dot: String(logo.dotColor),
                active: ai.active
            },
            rects: {
                ai: rect(ai),
                workspaces: rect(workspaces),
                title: rect(titleItem),
                tray: rect(tray),
                more: rect(tray.moreItem),
                clock: rect(clockButton),
                weather: rect(weatherItem),
                status: rect(statusItem),
                network: rect(statusItem.networkItem),
                dnd: rect(statusItem.dndItem),
                volume: rect(statusItem.volumeItem),
                session: rect(session)
            }
        };
    }

    // The bar grows from the frame's thickness with drawerIn and shrinks back with drawerOut and the rebound (docs/design.md 1.8 rule 1).
    // The edge follows the wall clock on each frame: Qt Quick's animations advance one refresh interval per frame, which runs slow or fast where frames do not come once per refresh (a virtual machine's display).
    function move(): void {
        console.info(`bar: bar ${shown ? "showing" : "hiding"} from edge ${edge}`);
        motion.path = shown ? {
            from: edge,
            to: barHeight,
            curve: Theme.motion.curve.drawerIn,
            ms: Theme.motion.duration.drawerIn
        } : {
            from: edge,
            to: thickness,
            curve: Theme.motion.curve.drawerOut,
            ms: Theme.motion.duration.drawerOut,
            rebound: {
                nudge: Theme.motion.distance.nudge,
                ms: Theme.motion.duration.fast,
                curve: Theme.motion.curve.decelerate
            }
        };
        motion.startedAt = 0;
        motion.restart();
    }

    onShownChanged: move()
    onFitsChanged: {
        if (!fits)
            console.warn(`bar: ${modelData.name} is ${width} px wide, the bar needs ${least}`);
    }
    Component.onCompleted: move()

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar"
    exclusionMode: ExclusionMode.Ignore
    mask: Region {
        item: input
    }
    color: "transparent"

    implicitHeight: barHeight + Theme.radius.frame

    anchors {
        top: true
        left: true
        right: true
    }

    FrameAnimation {
        id: motion

        property var path
        // When the first frame of the motion was drawn: the motion starts there, so a slow first frame skips none of it.
        property double startedAt

        onTriggered: {
            if (startedAt === 0)
                startedAt = Date.now();
            const at = Motion.edgeAt(path, Date.now() - startedAt);
            window.edge = Math.round(at.edge);
            if (at.done)
                stop();
        }
    }

    Frame {
        width: window.width
        height: window.modelData.height
        edge: window.edge
    }

    // Where the surface takes input: the bar while it is shown; the hidden bar leaves only the frame, which takes none.
    Item {
        id: input

        width: window.shown ? parent.width : 0
        height: window.edge
    }

    // Laid out once at the full height; the growing edge reveals it.
    Item {
        id: bar

        width: parent.width
        height: window.edge
        clip: true

        // Hover reaches an item's ancestors, not its siblings: on the entries' parent it covers the whole bar.
        HoverHandler {
            id: hover
        }

        Row {
            x: window.thickness
            height: window.barHeight
            spacing: window.gap

            BarButton {
                id: ai

                readonly property color modeColor: AiState.mode === "local" ? Theme.color.ai.local : AiState.mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

                anchors.verticalCenter: parent.verticalCenter
                active: PanelState.aiPanelOpen
                onClicked: aiCall.run()
                onModeColorChanged: logo.bounce()

                Logo {
                    id: logo

                    anchors.verticalCenter: parent.verticalCenter
                    dotColor: AiState.unseenError ? Theme.color.danger : ai.modeColor
                    pulsing: AiState.busy && !PanelState.aiPanelOpen
                }

                Icon {
                    id: aiIcon

                    anchors.verticalCenter: parent.verticalCenter
                    glyph: AiState.mode === "cloud" ? "cloud" : "memory"
                    size: Theme.size.icon.sm
                    color: ai.modeColor

                    Behavior on color {
                        ColorAnimation {
                            duration: Theme.motion.duration.base
                        }
                    }
                }

                Text {
                    id: aiLabel

                    readonly property string mode: Strings.text({
                        local: "common.ai.mode.local",
                        cloud: "common.ai.mode.cloud",
                        none: "common.ai.mode.none"
                    }[AiState.mode])

                    anchors.verticalCenter: parent.verticalCenter
                    text: mode
                    color: ai.modeColor
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.xs
                    font.weight: Theme.font.weight.medium

                    Behavior on color {
                        ColorAnimation {
                            duration: Theme.motion.duration.base
                        }
                    }
                }

                HoverHandler {
                    onHoveredChanged: window.point("ai", ai, hovered, null)
                }
            }

            Workspaces {
                id: workspaces

                anchors.verticalCenter: parent.verticalCenter
                monitor: window.monitor
                // What is left once the title has its least and the right group, without the tray, its place.
                room: window.width - 2 * window.thickness - ai.width - window.weatherWidth - statusItem.width - clockButton.width - session.width - 6 * window.gap - Theme.size.bar.titleMinWidth

                HoverHandler {
                    onHoveredChanged: window.point("none", workspaces, hovered, null)
                }
            }

            WindowTitle {
                id: titleItem

                anchors.verticalCenter: parent.verticalCenter
                available: window.fit.title

                HoverHandler {
                    onHoveredChanged: window.point(titleItem.focused === null ? "none" : "window", titleItem, hovered, null)
                }

                TapHandler {
                    acceptedButtons: Qt.LeftButton
                    onTapped: window.asked()
                }
            }
        }

        Row {
            // The bar's width, which the full-width window takes once Hyprland configures it (0 before).
            x: window.width - window.thickness - width
            height: window.barHeight
            spacing: window.gap

            Tray {
                id: tray

                anchors.verticalCenter: parent.verticalCenter
                shown: window.fit.shown
                onPointed: (icon, item, on) => window.point("tray", icon, on, item)
                onPointedMore: (icon, on) => window.point("more", icon, on, null)
                onAsked: window.asked()
            }

            BarButton {
                id: weatherItem

                anchors.verticalCenter: parent.verticalCenter
                onClicked: window.asked()

                Icon {
                    id: weatherIcon

                    anchors.verticalCenter: parent.verticalCenter
                    glyph: Weather.forecast !== null ? Weather.forecast.condition.icon : Weather.status === "unset" ? "location_off" : Weather.status === "error" ? "cloud_off" : "cloud"
                    color: Weather.forecast !== null ? Theme.color.fg : Theme.color.fgSubtle
                }

                Text {
                    id: weatherText

                    anchors.verticalCenter: parent.verticalCenter
                    visible: window.temperatureShown
                    text: Weather.forecast !== null ? Strings.text("weather.temperature").replace("{value}", () => Weather.forecast.temperature) : ""
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                    font.weight: Theme.font.weight.medium
                    font.features: {
                        "tnum": 1
                    }
                }

                HoverHandler {
                    onHoveredChanged: window.point("weather", weatherItem, hovered, null)
                }
            }

            StatusArea {
                id: statusItem

                anchors.verticalCenter: parent.verticalCenter
                onClicked: controlCenterCall.run()
                onPointed: (key, icon, on) => window.point(key, icon, on, null)
            }

            BarButton {
                id: clockButton

                anchors.verticalCenter: parent.verticalCenter
                active: PanelState.controlCenterOpen
                onClicked: controlCenterCall.run()

                Text {
                    id: clock

                    text: Strings.formatDate(systemClock.date, "common.format.time")
                    color: Theme.color.fg
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.md
                    font.weight: Theme.font.weight.medium
                    font.features: {
                        "tnum": 1
                    }
                }

                HoverHandler {
                    onHoveredChanged: window.point("none", clockButton, hovered, null)
                }
            }

            BarButton {
                id: session

                anchors.verticalCenter: parent.verticalCenter
                onClicked: sessionCall.run()

                Icon {
                    glyph: "power_settings_new"
                    color: Theme.color.danger
                }

                HoverHandler {
                    onHoveredChanged: window.point("session", session, hovered, null)
                }
            }
        }
    }

    SystemClock {
        id: systemClock

        precision: SystemClock.Minutes
    }

    IpcCall {
        id: aiCall

        target: "ai-panel"
        method: "toggle"
    }

    IpcCall {
        id: controlCenterCall

        target: "control-center"
        method: "toggle"
    }

    IpcCall {
        id: sessionCall

        target: "session"
        method: "toggle"
    }
}
