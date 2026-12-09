pragma ComponentBehavior: Bound

// One dot per workspace on this screen's monitor in fixed-height slots, top to bottom; one capsule over them marks the active one and slides between slots.
import QtQuick
import Quickshell.Hyprland
import Ely.Generated
import qs
import "format.mjs" as Format
import "wheel.mjs" as Wheel

Item {
    id: workspaces

    required property HyprlandMonitor monitor
    readonly property list<HyprlandWorkspace> list: Hyprland.workspaces.values.filter(workspace => workspace.id > 0 && workspace.monitor === monitor).sort((a, b) => a.id - b.id)
    readonly property int activeIndex: list.findIndex(workspace => workspace === monitor?.activeWorkspace)
    readonly property HyprlandWorkspace active: activeIndex >= 0 ? list[activeIndex] : null
    readonly property real slot: Theme.size.bar.workspaceActive
    readonly property real step: slot + Theme.space.xs

    // Test reader: the dots in the order drawn, and the capsule; y is a centre in this item's coordinates.
    function snapshot(): var {
        return {
            dots: list.map((workspace, index) => ({
                        id: workspace.id,
                        active: index === activeIndex,
                        occupied: workspace.toplevels.values.length > 0,
                        y: index * step + slot / 2,
                        height: (slots.itemAt(index) as Slot)?.dotHeight ?? 0
                    })),
            capsule: {
                visible: capsule.visible,
                y: capsule.centerY,
                height: capsule.height
            }
        };
    }

    function activateStep(direction: int): void {
        const next = list[activeIndex + direction];
        if (next === undefined)
            return;
        console.info(`bar: scrolling to workspace ${next.id}`);
        next.activate();
    }

    onActiveChanged: squeeze.restart()

    implicitWidth: Theme.size.bar.width - 2 * Theme.size.frame.thickness
    implicitHeight: list.length > 0 ? list.length * step - Theme.space.xs : 0

    component Slot: Item {
        id: slot

        required property HyprlandWorkspace modelData
        required property int index
        readonly property real dotHeight: dot.height

        y: index * workspaces.step
        width: parent.width
        height: workspaces.slot

        Rectangle {
            id: dot

            anchors.centerIn: parent
            width: Theme.size.bar.workspaceDot
            height: width
            radius: Theme.radius.full
            color: slot.modelData.toplevels.values.length > 0 ? Theme.color.fgMuted : Theme.color.fgDisabled

            Behavior on color {
                ColorAnimation {
                    duration: Theme.motion.duration.base
                }
            }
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

    Repeater {
        id: slots

        model: workspaces.list
        delegate: Slot {}
    }

    // While it slides, the capsule shortens to a dot and lengthens again, each half of the same duration.
    Rectangle {
        id: capsule

        property real centerY: Math.max(0, workspaces.activeIndex) * workspaces.step + workspaces.slot / 2

        visible: workspaces.activeIndex >= 0
        y: centerY - height / 2
        anchors.horizontalCenter: parent.horizontalCenter
        width: Theme.size.bar.workspaceDot
        height: Theme.size.bar.workspaceActive
        radius: Theme.radius.full
        color: Theme.color.fg

        Behavior on centerY {
            NumberAnimation {
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }

        SequentialAnimation {
            id: squeeze

            NumberAnimation {
                target: capsule
                property: "height"
                to: Theme.size.bar.workspaceDot
                duration: Theme.motion.duration.base / 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }

            NumberAnimation {
                target: capsule
                property: "height"
                to: Theme.size.bar.workspaceActive
                duration: Theme.motion.duration.base / 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }
    }

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const step = Wheel.wheelStep(event.angleDelta.y, event.pixelDelta.y);
            if (step !== 0)
                workspaces.activateStep(-step);
        }
    }
}
