// The sidebar and the frame beside it on one screen (docs/design.md sections 2.8 and 7): a full-height surface radius.frame wider than the sidebar, which takes input only on the shown sidebar; the three FrameWindow strips draw the rest of the frame.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Services.SystemTray
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import "motion.mjs" as Motion

PanelWindow {
    id: window

    required property ShellScreen modelData
    required property bool shown
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(modelData)
    readonly property real thickness: Theme.size.frame.thickness
    readonly property real barWidth: Theme.size.bar.width
    // The sidebar's right edge: barWidth when shown, the frame's thickness when hidden.
    property real edge: thickness
    readonly property bool hovered: hover.hovered
    readonly property WindowTitle title: titleItem
    readonly property StatusArea status: statusItem
    // The item under the pointer for the popout: a key of Popout's contents, "none" over an item without a popout, "" elsewhere.
    property string pointed: ""
    property Item pointedItem: null
    property SystemTrayItem pointedTray: null

    // A tray icon was right-clicked: its menu opens at once.
    signal asked

    component ClockLine: Text {
        color: Theme.color.fg
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.md
        font.weight: Theme.font.weight.medium
        font.features: {
            "tnum": 1
        }
    }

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

    // Test reader: what this screen's sidebar shows, and where its items are in screen-local logical pixels.
    function snapshot(): var {
        return {
            screen: modelData.name,
            edge: edge,
            input: rect(input),
            workspaces: workspaces.snapshot(),
            title: titleItem.shown,
            titleLines: titleItem.lines,
            tray: tray.snapshot(),
            clockActive: clockButton.active,
            statusActive: statusItem.active,
            clock: [hour.text, minute.text],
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
                clock: rect(clockButton),
                status: rect(statusItem),
                network: rect(statusItem.networkItem),
                dnd: rect(statusItem.dndItem),
                volume: rect(statusItem.volumeItem),
                session: rect(session)
            }
        };
    }

    // The sidebar grows from the frame's thickness with drawerIn and shrinks back with drawerOut and the rebound (docs/design.md 1.8 rule 1).
    // The edge follows the wall clock on each frame: Qt Quick's animations advance one refresh interval per frame, which runs slow or fast where frames do not come once per refresh (a virtual machine's display).
    function move(): void {
        console.info(`bar: sidebar ${shown ? "showing" : "hiding"} from edge ${edge}`);
        motion.path = shown ? {
            from: edge,
            to: barWidth,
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
    Component.onCompleted: move()

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar"
    exclusionMode: ExclusionMode.Ignore
    mask: Region {
        item: input
    }
    color: "transparent"

    implicitWidth: barWidth + Theme.radius.frame

    anchors {
        top: true
        bottom: true
        left: true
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
        width: window.modelData.width
        height: window.height
        edge: window.edge
    }

    // Where the surface takes input: the sidebar while it is shown; the hidden sidebar leaves only the frame, which takes none.
    Item {
        id: input

        width: window.shown ? window.edge : 0
        height: parent.height
    }

    // Laid out once at the full width; the growing edge reveals it.
    Item {
        id: sidebar

        width: window.edge
        height: parent.height
        clip: true

        // Hover reaches an item's ancestors, not its siblings: on the entries' parent it covers the whole sidebar.
        HoverHandler {
            id: hover
        }

        Column {
            id: topGroup

            x: (window.barWidth - width) / 2
            y: window.thickness
            spacing: Theme.space.lg

            BarButton {
                id: ai

                readonly property color modeColor: AiState.mode === "local" ? Theme.color.ai.local : AiState.mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

                active: PanelState.aiPanelOpen
                onClicked: aiCall.run()
                onModeColorChanged: logo.bounce()

                Logo {
                    id: logo

                    anchors.horizontalCenter: parent.horizontalCenter
                    dotColor: AiState.unseenError ? Theme.color.danger : ai.modeColor
                    pulsing: AiState.busy && !PanelState.aiPanelOpen
                }

                Icon {
                    id: aiIcon

                    anchors.horizontalCenter: parent.horizontalCenter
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

                    anchors.horizontalCenter: parent.horizontalCenter
                    // Chinese reads top to bottom one character per line.
                    text: Array.from(mode).join("\n")
                    horizontalAlignment: Text.AlignHCenter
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

                anchors.horizontalCenter: parent.horizontalCenter
                monitor: window.monitor
                // Down to the bottom group, keeping the spacing to a title of no height.
                room: bottomGroup.y - 2 * Theme.space.lg - topGroup.y - y

                HoverHandler {
                    onHoveredChanged: window.point("none", workspaces, hovered, null)
                }
            }

            WindowTitle {
                id: titleItem

                anchors.horizontalCenter: parent.horizontalCenter
                available: bottomGroup.y - Theme.space.lg - topGroup.y - y

                HoverHandler {
                    onHoveredChanged: window.point(titleItem.window === null ? "none" : "window", titleItem, hovered, null)
                }
            }
        }

        Column {
            id: bottomGroup

            x: (window.barWidth - width) / 2
            // The screen's height, which the full-height window takes once Hyprland configures it (0 before).
            y: window.modelData.height - window.thickness - height
            spacing: Theme.space.lg

            Tray {
                id: tray

                anchors.horizontalCenter: parent.horizontalCenter
                onPointed: (icon, item, on) => window.point("tray", icon, on, item)
                onAsked: window.asked()
            }

            BarButton {
                id: clockButton

                active: PanelState.controlCenterOpen
                onClicked: controlCenterCall.run()

                Icon {
                    anchors.horizontalCenter: parent.horizontalCenter
                    glyph: "calendar_month"
                }

                ClockLine {
                    id: hour

                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Strings.formatDate(systemClock.date, "common.format.hour")
                }

                ClockLine {
                    id: minute

                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Strings.formatDate(systemClock.date, "common.format.minute")
                }

                HoverHandler {
                    onHoveredChanged: window.point("none", clockButton, hovered, null)
                }
            }

            StatusArea {
                id: statusItem

                onClicked: controlCenterCall.run()
                onPointed: (key, icon, on) => window.point(key, icon, on, null)
            }

            BarButton {
                id: session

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
