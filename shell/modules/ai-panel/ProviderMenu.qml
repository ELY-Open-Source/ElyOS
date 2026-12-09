// The provider drop-down of docs/design.md section 11: local and cloud groups; the cloud group is unusable while "local only" is on.
pragma ComponentBehavior: Bound

import QtQuick
import Ely.Generated
import qs

Rectangle {
    id: menu

    required property Chat chat
    property bool open: false
    // Index into the usable providers of the keyboard highlight.
    property int highlighted: 0
    readonly property var usable: chat.providers.filter(provider => !chat.localOnly || provider.kind === "local")

    signal dismissed

    function pick(name: string): void {
        chat.select(name);
        dismissed();
    }

    height: column.implicitHeight + 2 * Theme.space.xs
    radius: Theme.radius.lg
    color: Theme.color.overlay
    border.width: Theme.border.width.hairline
    border.color: Theme.color.border
    transformOrigin: Item.TopLeft
    scale: open ? 1 : Theme.motion.scale.enter
    opacity: open ? 1 : 0
    visible: opacity > 0
    focus: open
    onOpenChanged: if (open)
        highlighted = Math.max(0, usable.findIndex(provider => provider.name === chat.selectedName))

    Keys.onUpPressed: highlighted = Math.max(0, highlighted - 1)
    Keys.onDownPressed: highlighted = Math.min(usable.length - 1, highlighted + 1)
    Keys.onReturnPressed: if (usable.length > 0)
        pick(usable[highlighted].name)
    Keys.onEscapePressed: dismissed()

    Behavior on opacity {
        NumberAnimation {
            duration: menu.open ? Theme.motion.duration.base : Theme.motion.duration.fast
        }
    }
    Behavior on scale {
        NumberAnimation {
            duration: menu.open ? Theme.motion.duration.base : Theme.motion.duration.fast
        }
    }

    Column {
        id: column

        x: Theme.space.xs
        y: Theme.space.xs
        width: menu.width - 2 * Theme.space.xs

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
                        radius: Theme.radius.md
                        color: highlighted || (itemArea.containsMouse && !group.disabled) ? Theme.color.hover : "transparent"
                        opacity: group.disabled ? Theme.opacity.disabled : 1

                        Row {
                            id: itemRow

                            anchors.verticalCenter: parent.verticalCenter
                            x: Theme.space.sm
                            spacing: Theme.space.sm

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: group.modelData === "cloud" ? "cloud" : "memory"
                                color: group.modelData === "cloud" ? Theme.color.ai.cloud : Theme.color.ai.local
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: item.modelData.name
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
                                name: "check"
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
