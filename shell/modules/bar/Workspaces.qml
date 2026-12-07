pragma ComponentBehavior: Bound

// One dot per workspace on this screen's monitor; the active one is a capsule that slides between fixed-width slots.
import QtQuick
import Quickshell.Hyprland
import Ely.Generated
import qs
import "format.mjs" as Format

Item {
    id: workspaces

    required property HyprlandMonitor monitor
    readonly property list<HyprlandWorkspace> list: Hyprland.workspaces.values.filter(workspace => workspace.id > 0 && workspace.monitor === monitor).sort((a, b) => a.id - b.id)
    readonly property int activeIndex: list.findIndex(workspace => workspace === monitor?.activeWorkspace)
    readonly property real slot: Theme.size.bar.workspaceActive
    readonly property real step: slot + Theme.space.xs

    // Test reader: [{id, active, occupied}] in the order drawn.
    function snapshot(): var {
        return list.map((workspace, index) => ({
                    id: workspace.id,
                    active: index === activeIndex,
                    occupied: workspace.toplevels.values.length > 0
                }));
    }

    function activateStep(direction: int): void {
        const next = list[activeIndex + direction];
        if (next === undefined)
            return;
        console.info(`bar: scrolling to workspace ${next.id}`);
        next.activate();
    }

    implicitWidth: list.length > 0 ? list.length * step - Theme.space.xs : 0
    implicitHeight: Theme.size.bar.height

    Rectangle {
        visible: workspaces.activeIndex >= 0
        x: workspaces.activeIndex * workspaces.step
        anchors.verticalCenter: parent.verticalCenter
        width: workspaces.slot
        height: Theme.size.bar.workspaceDot
        radius: Theme.radius.full
        color: Theme.color.fg

        Behavior on x {
            NumberAnimation {
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }
    }

    Repeater {
        model: workspaces.list

        Item {
            id: slot

            required property HyprlandWorkspace modelData
            required property int index

            x: index * workspaces.step
            width: workspaces.slot
            height: parent.height

            Rectangle {
                anchors.centerIn: parent
                visible: slot.index !== workspaces.activeIndex
                width: Theme.size.bar.workspaceDot
                height: width
                radius: Theme.radius.full
                color: slot.modelData.toplevels.values.length > 0 ? Theme.color.fgMuted : Theme.color.fgDisabled
            }

            HoverHandler {
                id: hover
            }

            TapHandler {
                acceptedButtons: Qt.LeftButton
                onTapped: {
                    console.info(`bar: switching to workspace ${slot.modelData.id}`);
                    slot.modelData.activate();
                }
            }

            Tooltip {
                target: slot
                text: Format.fill(Strings.text("bar.workspace.tooltip"), {
                    index: slot.modelData.id
                })
                hovered: hover.hovered
            }
        }
    }

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => workspaces.activateStep(event.angleDelta.y > 0 ? -1 : 1)
    }
}
