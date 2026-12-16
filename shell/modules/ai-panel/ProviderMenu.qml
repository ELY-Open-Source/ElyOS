// The provider drop-down of docs/design.md section 11: local and cloud groups; the cloud group is unusable while "local only" is on.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import Ely.Generated
import qs
import "../bar/motion.mjs" as Motion
import qs.components

Item {
    id: menu

    required property Chat chat
    property bool open: false
    // Index into the usable providers of the keyboard highlight.
    property int highlighted: 0
    readonly property var usable: chat.providers.filter(provider => !chat.localOnly || provider.kind === "local")
    // The popout's room below the selector; a taller menu scrolls (ChatView sets it).
    required property real maxHeight
    // The view's height below the selector: the menu's motion overshoots no further, as a drawer stops at its bound (docs/design.md 1.8).
    required property real room
    // The height of the whole menu, and how much of it is drawn: a small drawer from the selector's bottom edge on the spring of 1.8's liquid motion.
    readonly property int full: Math.min(Math.floor(maxHeight), Math.round(column.implicitHeight + 2 * Theme.space.sm))
    property real drawn: 0
    property Item highlightedItem: null

    signal dismissed

    // Scrolls the keyboard highlight into the open menu's view, never past the rows' ends.
    function reveal(): void {
        if (!open || highlightedItem === null)
            return;
        const view = full - 2 * Theme.space.sm;
        const top = highlightedItem.mapToItem(column, 0, 0).y;
        rows.contentY = Math.max(0, Math.min(column.implicitHeight - view, Math.max(top + highlightedItem.height - view, Math.min(rows.contentY, top))));
    }

    function pick(name: string): void {
        chat.select(name);
        dismissed();
    }

    height: drawn
    visible: drawn > 0
    focus: open
    onOpenChanged: {
        if (open) {
            highlighted = Math.max(0, usable.findIndex(provider => provider.name === chat.selectedName));
            reveal();
        }
        motion.go();
    }
    onFullChanged: {
        reveal();
        if (open)
            motion.go();
    }
    onHighlightedItemChanged: reveal()

    Keys.onUpPressed: highlighted = Math.max(0, highlighted - 1)
    Keys.onDownPressed: highlighted = Math.min(usable.length - 1, highlighted + 1)
    Keys.onReturnPressed: if (usable.length > 0)
        pick(usable[highlighted].name)
    Keys.onEscapePressed: dismissed()

    FrameAnimation {
        id: motion

        property var path: ({})
        // Each drawn frame as [ms since the first, drawn height]: rule 6's timing for the liquid motion (docs/design.md 1.8).
        property var frames: []
        property double startedAt: 0

        // Where the motion is t ms after its first frame: the spring bounded by the menu's room, as drawn and logged.
        function at(t: real): var {
            return Motion.drawerAt({
                reach: path
            }, t, {
                left: 0,
                right: 0,
                reach: Math.floor(menu.room)
            });
        }

        // From the drawn height at the running motion's drawn velocity to the open or closed height.
        function go(): void {
            const velocity = running && frames.length > 0 ? at(frames[frames.length - 1][0]).velocities.reach : 0;
            path = {
                from: Math.round(menu.drawn),
                to: menu.open ? menu.full : 0,
                velocity: velocity,
                spring: {
                    stiffness: Theme.motion.spring.stiffness,
                    dampingRatio: Theme.motion.spring.dampingRatio
                },
                closing: !menu.open
            };
            frames = [];
            startedAt = 0;
            restart();
        }

        onTriggered: {
            const now = Date.now();
            if (startedAt === 0)
                startedAt = now;
            const frame = at(now - startedAt);
            menu.drawn = Math.round(frame.edges.reach);
            frames.push([now - startedAt, menu.drawn]);
            if (!frame.done)
                return;
            stop();
            console.info(`ai-panel: provider menu ${menu.open ? "open" : "close"} motion ended at ${menu.drawn}; frames ${JSON.stringify(frames)}`);
        }
    }

    Repeater {
        model: Theme.shadow.floating

        RectangularShadow {
            required property var modelData

            anchors.fill: parent
            radius: Theme.radius.xxl
            offset.x: modelData.x
            offset.y: modelData.y
            blur: modelData.blur
            color: Qt.alpha(Theme.color.shadow, modelData.opacity)
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.radius.xxl
        color: Theme.color.bg
        clip: true

        Flickable {
            id: rows

            anchors.fill: parent
            anchors.margins: Theme.space.sm
            contentHeight: column.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            Column {
                id: column

                width: rows.width
                onImplicitHeightChanged: menu.reveal()

                Repeater {
                    model: ["local", "cloud"]

                    Column {
                        id: group

                        required property string modelData
                        readonly property bool disabled: modelData === "cloud" && menu.chat.localOnly
                        readonly property var members: menu.chat.providers.filter(provider => provider.kind === modelData)

                        visible: members.length > 0

                        Row {
                            spacing: Theme.space.sm
                            leftPadding: Theme.space.sm
                            rightPadding: Theme.space.sm
                            height: Theme.size.control.height

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: Strings.text({
                                    local: "ai.provider.group.local",
                                    cloud: "ai.provider.group.cloud"
                                }[group.modelData])
                                color: Theme.color.fgSubtle
                                font.pixelSize: Theme.font.size.sm
                                font.weight: Theme.font.weight.medium
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: group.disabled
                                text: Strings.text("ai.provider.disabled_local_only")
                                color: Theme.color.fgSubtle
                                font.pixelSize: Theme.font.size.sm
                            }
                        }

                        Repeater {
                            model: group.members

                            Rectangle {
                                id: item

                                required property var modelData
                                readonly property bool highlighted: !group.disabled && menu.usable[menu.highlighted]?.name === modelData.name

                                objectName: `provider:${modelData.name}`
                                width: column.width
                                height: Theme.size.control.height
                                radius: Theme.radius.lg
                                color: highlighted || (itemArea.containsMouse && !group.disabled) ? Theme.color.hover : "transparent"
                                opacity: group.disabled ? Theme.opacity.disabled : 1
                                onHighlightedChanged: if (highlighted)
                                    menu.highlightedItem = item
                                Component.onCompleted: if (highlighted)
                                    menu.highlightedItem = item

                                Row {
                                    id: itemRow

                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Theme.space.sm
                                    spacing: Theme.space.sm

                                    Icon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        glyph: group.modelData === "cloud" ? "cloud" : "memory"
                                        size: Theme.size.icon.sm
                                        color: group.modelData === "cloud" ? Theme.color.ai.cloud : Theme.color.ai.local
                                    }

                                    Label {
                                        objectName: `providerLabel:${item.modelData.name}`
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: menu.chat.providerLabel(item.modelData)
                                    }

                                    Label {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: item.modelData.model
                                        color: Theme.color.fgMuted
                                        font.pixelSize: Theme.font.size.sm
                                    }

                                    Icon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: menu.chat.selectedName === item.modelData.name
                                        glyph: "check"
                                        size: Theme.size.icon.sm
                                    }
                                }

                                MouseArea {
                                    id: itemArea

                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: if (!group.disabled)
                                        menu.pick(item.modelData.name)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
