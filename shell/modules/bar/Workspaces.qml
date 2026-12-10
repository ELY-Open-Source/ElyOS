pragma ComponentBehavior: Bound

// The workspace capsule of docs/design.md section 7: the page of size.bar.workspacesShown slots that holds the active workspace, each empty, occupied with its apps' icons, or active under the color.focus capsule.
import QtQuick
import Quickshell.Hyprland
import Ely.Generated
import "wheel.mjs" as Wheel

Rectangle {
    id: workspaces

    required property HyprlandMonitor monitor
    // The width the capsule may take; past it the slots list fewer app icons (docs/design.md section 7).
    property real room: Infinity
    readonly property list<HyprlandWorkspace> list: Hyprland.workspaces.values.filter(workspace => workspace.id > 0 && workspace.monitor === monitor)
    readonly property int activeId: monitor?.activeWorkspace?.id ?? 0
    readonly property real pad: (height - Theme.size.bar.workspaceActive) / 2
    readonly property real iconStep: Theme.size.icon.sm + Theme.space.xs
    // The page's workspaces, left to right: {id, kind, apps} with every app of each.
    readonly property var page: pageOf()
    // The app icons each slot lists at most: 3, less when the page does not fit room.
    readonly property int cap: fit()
    // One entry per slot, left to right: {id, kind, apps, x, width}; always size.bar.workspacesShown long.
    readonly property var slots: place()
    readonly property var activeSlot: slots.find(slot => slot.kind === "active") ?? null
    readonly property bool hasActive: activeSlot !== null
    readonly property real targetLeft: hasActive ? activeSlot.x : 0
    readonly property real targetRight: hasActive ? activeSlot.x + activeSlot.width : 0

    function pageOf(): var {
        const shown = Theme.size.bar.workspacesShown;
        const first = Math.floor(Math.max(activeId - 1, 0) / shown) * shown + 1;
        return Array.from({
            length: shown
        }, (_, index) => {
            const id = first + index;
            const workspace = list.find(w => w.id === id);
            const toplevels = workspace === undefined ? [] : workspace.toplevels.values;
            const appIds = toplevels.map(toplevel => toplevel.wayland?.appId ?? "").filter(appId => appId !== "");
            return {
                id: id,
                kind: id === activeId ? "active" : toplevels.length > 0 ? "occupied" : "empty",
                apps: appIds.filter((appId, i) => appIds.indexOf(appId) === i)
            };
        });
    }

    function fit(): int {
        let most = 3;
        while (most > 0 && 2 * pad + page.reduce((sum, slot) => sum + Theme.size.bar.workspaceSlot + Math.min(slot.apps.length, most) * iconStep, 0) > room)
            most--;
        return most;
    }

    function place(): var {
        let x = pad;
        return page.map(slot => {
            const apps = slot.apps.slice(0, cap);
            const width = Theme.size.bar.workspaceSlot + apps.length * iconStep;
            const placed = {
                id: slot.id,
                kind: slot.kind,
                apps: apps,
                x: x,
                width: width
            };
            x += width;
            return placed;
        });
    }

    // Test reader: the slots left to right, x in this item's coordinates, and the capsule.
    function snapshot(): var {
        return {
            slots: slots,
            capsule: {
                visible: capsule.visible,
                x: capsule.leading,
                width: capsule.trailing - capsule.leading,
                height: capsule.height,
                settled: !edges.running && capsule.leading === targetLeft && capsule.trailing === targetRight
            }
        };
    }

    function goTo(id: int): void {
        console.info(`bar: switching to workspace ${id}`);
        Hyprland.dispatch("hl.dsp.focus({ workspace = " + id + " })");
    }

    // The edge on the side it moves to leaves first and arrives in motion.duration.base, the other in motion.duration.slow (docs/design.md section 7).
    function move(): void {
        const right = targetLeft > capsule.leading;
        leftEdge.to = targetLeft;
        rightEdge.to = targetRight;
        leftEdge.duration = right ? Theme.motion.duration.slow : Theme.motion.duration.base;
        rightEdge.duration = right ? Theme.motion.duration.base : Theme.motion.duration.slow;
        edges.restart();
    }

    onCapChanged: console.info(`bar: at most ${cap} app icons per workspace slot to fit ${room} px`)
    onTargetLeftChanged: Qt.callLater(move)
    onTargetRightChanged: Qt.callLater(move)
    Component.onCompleted: {
        capsule.leading = targetLeft;
        capsule.trailing = targetRight;
    }

    implicitWidth: 2 * pad + slots.reduce((sum, slot) => sum + slot.width, 0)
    implicitHeight: Theme.size.bar.height - 2 * Theme.space.xs
    radius: Theme.radius.full
    color: Theme.color.surface

    // Hover fills sit under the capsule. A page always has size.bar.workspacesShown slots, so the delegates stay and read their entry.
    Repeater {
        model: Theme.size.bar.workspacesShown

        Rectangle {
            required property int index
            readonly property var entry: workspaces.slots[index]

            x: entry.x
            y: workspaces.pad
            width: entry.width
            height: Theme.size.bar.workspaceActive
            radius: Theme.radius.full
            color: Theme.color.hover
            opacity: hover.hovered && entry.kind !== "active" ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.motion.duration.fast
                }
            }

            HoverHandler {
                id: hover
            }
        }
    }

    Rectangle {
        id: capsule

        property real leading
        property real trailing

        visible: workspaces.hasActive
        x: leading
        y: workspaces.pad
        width: trailing - leading
        height: Theme.size.bar.workspaceActive
        radius: Theme.radius.full
        color: Theme.color.focus
    }

    ParallelAnimation {
        id: edges

        NumberAnimation {
            id: leftEdge

            target: capsule
            property: "leading"
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
        }

        NumberAnimation {
            id: rightEdge

            target: capsule
            property: "trailing"
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.emphasized, 1, 1]
        }
    }

    Repeater {
        model: Theme.size.bar.workspacesShown

        Item {
            id: slot

            required property int index
            readonly property var entry: workspaces.slots[index]
            readonly property string kind: entry.kind

            x: entry.x
            y: workspaces.pad
            width: entry.width
            height: Theme.size.bar.workspaceActive

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                x: (Theme.size.bar.workspaceSlot - width) / 2
                width: slot.kind === "active" ? 2 * Theme.size.bar.workspaceDot : Theme.size.bar.workspaceDot
                height: width
                // radius.sm on the 8 px square would draw a circle (TASKS.md T27).
                radius: slot.kind === "occupied" ? Theme.radius.sm / 2 : Theme.radius.full
                color: slot.kind === "active" ? Theme.color.onAccent : slot.kind === "occupied" ? Theme.color.fgMuted : Theme.color.fgDisabled

                Behavior on color {
                    ColorAnimation {
                        duration: Theme.motion.duration.fast
                    }
                }
            }

            Repeater {
                model: slot.entry.apps

                AppIcon {
                    required property string modelData
                    required property int index

                    appId: modelData
                    tint: slot.kind === "active" ? Theme.color.onAccent : Theme.color.fgMuted
                    x: Theme.size.bar.workspaceSlot - Theme.space.sm + index * workspaces.iconStep
                    y: (Theme.size.bar.workspaceActive - Theme.size.icon.sm) / 2
                    implicitSize: Theme.size.icon.sm
                }
            }

            TapHandler {
                acceptedButtons: Qt.LeftButton
                onTapped: workspaces.goTo(slot.entry.id)
            }
        }
    }

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const next = workspaces.activeId - Wheel.wheelStep(event.angleDelta.y, event.pixelDelta.y);
            if (workspaces.hasActive && next !== workspaces.activeId && next >= 1)
                workspaces.goTo(next);
        }
    }
}
