// The ai-panel title row of docs/design.md section 11: mark and title, the provider selector, "local only", new chat and close.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs
import qs.components
import "../bar/pointer.mjs" as Pointer

Item {
    id: header

    required property Chat chat
    property bool menuOpen: false
    // The pointer in the window's coordinates, (-1, -1) off the popout (ChatView.pointer).
    required property point pointer
    readonly property bool pointed: {
        const at = mapFromItem(null, pointer.x, pointer.y);
        return pointer.x >= 0 && at.x >= 0 && at.y >= 0 && at.x < width && at.y < height;
    }
    readonly property alias selector: selector
    readonly property color modeColor: chat.mode === "local" ? Theme.color.ai.local : chat.mode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle

    signal menuRequested
    signal closeRequested

    implicitHeight: Theme.size.control.height + 2 * Theme.space.sm

    RowLayout {
        anchors.fill: parent
        spacing: Theme.space.sm

        Mark {
            Layout.preferredWidth: Theme.size.mark.bar
            dotColor: header.modeColor
            onDotColorChanged: pop()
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
                    objectName: "providerLabel"
                    Layout.preferredWidth: implicitWidth
                    Layout.minimumWidth: 0
                    text: header.chat.providerLabel(header.chat.selected)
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
                    glyph: "expand_more"
                    size: Theme.size.icon.sm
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

            Tooltip {
                x: (parent.width - width) / 2
                y: parent.height + Theme.space.xs
                z: 10
                maxWidth: Theme.size.aiPanel.width - 4 * Theme.space.lg + 2 * Theme.space.sm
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
        }

        Toggle {
            id: localOnly

            objectName: "localOnly"
            checked: header.chat.localOnly
            onToggled: header.chat.setLocalOnly(!header.chat.localOnly)

            MouseArea {
                anchors.fill: parent
                onClicked: localOnly.toggled()
            }
        }

        Reveal {
            objectName: "headerActions"
            area: header
            active: header.pointed

            IconButton {
                id: newChat

                objectName: "newChat"
                glyph: "add_comment"
                label: Strings.text("ai.new_chat")
                hovered: Pointer.under(newChat, header.pointer, 0)
                onClicked: header.chat.newChat()
            }
        }

        IconButton {
            id: closeButton

            objectName: "close"
            glyph: "close"
            label: Strings.text("common.close")
            hovered: Pointer.under(closeButton, header.pointer, 0)
            onClicked: header.closeRequested()
        }
    }
}
