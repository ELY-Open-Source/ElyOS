// The ai-panel title bar of docs/design.md section 11: mark and title, the provider selector, "local only", new chat and close.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs

Item {
    id: header

    required property Chat chat
    property bool menuOpen: false
    readonly property alias selector: selector
    readonly property color modeColor: chat.mode === "local" ? Theme.color.ai.local : chat.mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

    signal menuRequested
    signal closeRequested

    implicitHeight: Theme.size.control.height + 2 * Theme.space.sm

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.space.lg
        anchors.rightMargin: Theme.space.lg
        spacing: Theme.space.sm

        Mark {
            Layout.preferredWidth: Theme.size.mark.bar
            dotColor: header.modeColor
        }

        Label {
            text: Strings.text("ai.title")
            font.weight: Theme.font.weight.semibold
        }

        Rectangle {
            id: selector

            readonly property bool usable: !header.chat.busy && header.chat.providers.length > 0

            objectName: "provider"
            Layout.preferredWidth: selectorRow.implicitWidth + 2 * Theme.space.sm
            Layout.minimumWidth: 0
            Layout.preferredHeight: Theme.size.control.height
            radius: Theme.radius.md
            color: selectorArea.containsMouse && usable ? Theme.color.hover : "transparent"
            opacity: usable ? 1 : Theme.opacity.disabled
            activeFocusOnTab: usable
            Keys.onReturnPressed: if (usable)
                header.menuRequested()
            Keys.onSpacePressed: if (usable)
                header.menuRequested()

            RowLayout {
                id: selectorRow

                anchors.fill: parent
                anchors.leftMargin: Theme.space.sm
                anchors.rightMargin: Theme.space.sm
                spacing: Theme.space.xs

                ModeBadge {
                    mode: header.chat.mode
                }

                Label {
                    Layout.preferredWidth: implicitWidth
                    Layout.minimumWidth: 0
                    text: header.chat.selected?.name ?? ""
                    color: Theme.color.fgMuted
                    font.pixelSize: Theme.font.size.sm
                    elide: Text.ElideRight
                }

                Label {
                    Layout.preferredWidth: implicitWidth
                    Layout.minimumWidth: 0
                    text: header.chat.selected?.model ?? ""
                    color: Theme.color.fgMuted
                    font.pixelSize: Theme.font.size.sm
                    elide: Text.ElideRight
                }

                Icon {
                    name: "expand_more"
                    color: Theme.color.fgMuted
                }
            }

            MouseArea {
                id: selectorArea

                anchors.fill: parent
                hoverEnabled: true
                onClicked: if (selector.usable)
                    header.menuRequested()
            }

            FocusRing {
                shown: selector.activeFocus
                cornerRadius: selector.radius
            }

            Tip {
                text: Strings.text("ai.provider.picker")
                hovered: selectorArea.containsMouse && !header.menuOpen
            }
        }

        Item {
            Layout.fillWidth: true
        }

        Label {
            text: Strings.text("ai.local_only.label")
            color: Theme.color.fgMuted
            font.pixelSize: Theme.font.size.sm

            HoverHandler {
                id: localOnlyLabelHover
            }
        }

        Toggle {
            id: localOnly

            objectName: "localOnly"
            checked: header.chat.localOnly
            onToggled: header.chat.setLocalOnly(!header.chat.localOnly)

            MouseArea {
                id: localOnlyArea

                anchors.fill: parent
                hoverEnabled: true
                onClicked: localOnly.toggled()
            }

            Tip {
                text: Strings.text("ai.local_only.hint")
                hovered: localOnlyArea.containsMouse || localOnlyLabelHover.hovered
                alignRight: true
            }
        }

        IconButton {
            objectName: "newChat"
            icon: "add_comment"
            tip: Strings.text("ai.new_chat")
            tipAlignRight: true
            onClicked: header.chat.newChat()
        }

        IconButton {
            objectName: "close"
            icon: "close"
            tip: Strings.text("common.close")
            tipAlignRight: true
            onClicked: header.closeRequested()
        }
    }

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Theme.border.width.hairline
        color: Theme.color.border
    }
}
