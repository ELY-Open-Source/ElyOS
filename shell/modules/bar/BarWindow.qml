// The bar on one screen (docs/design.md section 7): AI entry, workspaces and title on the left, the clock centred on the screen, status area and session button on the right.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state

PanelWindow {
    id: window

    required property ShellScreen modelData
    required property bool shown
    // False until the first frame, so the bar slides in when the session starts.
    property bool entered: false
    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(modelData)
    readonly property real barHeight: Theme.size.bar.height

    function rect(item: Item): var {
        const origin = item.mapToItem(null, 0, 0);
        return {
            x: origin.x,
            y: origin.y,
            width: item.width,
            height: item.height
        };
    }

    // Test reader: what this screen's bar shows, and where its buttons are in screen-local logical pixels.
    function snapshot(): var {
        return {
            screen: modelData.name,
            exclusiveZone: exclusiveZone,
            workspaces: workspaces.snapshot(),
            title: title.shown,
            titleLines: title.lines,
            clockActive: clockButton.active,
            statusActive: status.active,
            clock: clock.text,
            status: status.snapshot(),
            ai: {
                label: aiLabel.text,
                dot: String(logo.dotColor),
                active: ai.active
            },
            rects: {
                ai: rect(ai),
                workspaces: rect(workspaces),
                title: rect(title),
                clock: rect(clockButton),
                status: rect(status),
                volume: rect(status.volumeItem),
                session: rect(session)
            }
        };
    }

    screen: modelData
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: "ely-bar"
    exclusionMode: ExclusionMode.Normal
    exclusiveZone: shown ? barHeight : 0
    // Below the bar, a click-through strip as tall as a tool tip and its gap.
    implicitHeight: barHeight + Theme.space.xs + Math.ceil(tooltipFont.lineSpacing) + 2 * Theme.space.xs
    mask: Region {
        item: content
    }
    color: "transparent"
    visible: shown || content.y > -barHeight

    anchors {
        top: true
        left: true
        right: true
    }

    Component.onCompleted: entered = true

    Rectangle {
        id: content

        width: parent.width
        height: window.barHeight
        y: window.entered && window.shown ? 0 : -window.barHeight
        color: Qt.rgba(Theme.color.bg.r, Theme.color.bg.g, Theme.color.bg.b, Theme.opacity.layer.bar)

        Behavior on y {
            NumberAnimation {
                duration: Theme.motion.duration.slow
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...(window.shown ? Theme.motion.curve.decelerate : Theme.motion.curve.accelerate), 1, 1]
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: Theme.border.width.hairline
            color: Theme.color.border
        }

        Row {
            id: leftGroup

            anchors.left: parent.left
            anchors.leftMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            BarButton {
                id: ai

                readonly property color modeColor: AiState.mode === "local" ? Theme.color.ai.local : AiState.mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

                anchors.verticalCenter: parent.verticalCenter
                active: PanelState.aiPanelOpen
                tooltip: Strings.text("bar.ai.tooltip")
                onClicked: aiCall.run()
                onModeColorChanged: logo.bounce()

                Logo {
                    id: logo

                    anchors.verticalCenter: parent.verticalCenter
                    dotColor: AiState.unseenError ? Theme.color.danger : ai.modeColor
                    pulsing: AiState.busy && !PanelState.aiPanelOpen
                }

                Text {
                    id: aiLabel

                    anchors.verticalCenter: parent.verticalCenter
                    text: Strings.text({
                        local: "common.ai.mode.local",
                        cloud: "common.ai.mode.cloud",
                        none: "common.ai.mode.none"
                    }[AiState.mode])
                    color: ai.modeColor
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                    font.weight: Theme.font.weight.medium

                    Behavior on color {
                        ColorAnimation {
                            duration: Theme.motion.duration.base
                        }
                    }
                }
            }

            Workspaces {
                id: workspaces

                anchors.verticalCenter: parent.verticalCenter
                monitor: window.monitor
            }

            WindowTitle {
                id: title

                anchors.verticalCenter: parent.verticalCenter
                available: clockButton.x - Theme.space.sm - leftGroup.x - x
            }
        }

        BarButton {
            id: clockButton

            anchors.centerIn: parent
            active: PanelState.controlCenterOpen
            tooltip: Strings.formatDate(clock.date, "common.format.date_long")
            onClicked: controlCenterCall.run()

            Text {
                id: clock

                readonly property date date: systemClock.date

                text: `${Strings.formatDate(date, "common.format.time")} ${Strings.formatDate(date, "common.format.weekday_short")}`
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
                font.weight: Theme.font.weight.medium
                font.features: {
                    "tnum": 1
                }
            }
        }

        Row {
            anchors.right: parent.right
            anchors.rightMargin: Theme.space.sm
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.space.sm

            StatusArea {
                id: status

                anchors.verticalCenter: parent.verticalCenter
                onClicked: controlCenterCall.run()
            }

            BarButton {
                id: session

                anchors.verticalCenter: parent.verticalCenter
                tooltip: Strings.text("bar.session.tooltip")
                onClicked: sessionCall.run()

                Icon {
                    glyph: "power_settings_new"
                }
            }
        }
    }

    FontMetrics {
        id: tooltipFont

        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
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
