pragma ComponentBehavior: Bound

// The ai-panel's one surface of docs/design.md section 11: title row, current task, messages and input, shown in the bar's popout under the AI entry; as tall as its contents up to maxHeight.
import QtQuick
import Ely.Generated
import qs
import qs.components
import "../bar/pointer.mjs" as Pointer

FocusScope {
    id: view

    required property Chat chat
    // The most the popout gives it, set by the popout that shows it.
    property real maxHeight: 0
    // The popout shows it at its size, no motion running; set by that popout.
    property bool settled: false
    property bool menuOpen: false
    // The pointer in the window's coordinates while it is on the popout, else (-1, -1); the popout's one HoverHandler sets it, as for the tray menu, since hover handlers inside the popout see no pointer (TASKS.md T34).
    property point pointer: Qt.point(-1, -1)
    // The pointer in the message list's content coordinates, which a scroll moves under a still pointer; (-1, -1) off the list.
    readonly property point listPointer: {
        const at = messageList.mapFromItem(null, pointer.x, pointer.y);
        return pointer.x >= 0 && at.x >= 0 && at.y >= 0 && at.x < messageList.width && at.y < messageList.height ? Qt.point(at.x, at.y + messageList.contentY) : Qt.point(-1, -1);
    }
    readonly property alias intentLine: intent
    readonly property alias input: composer.input
    readonly property alias sendButton: composer.sendButton
    readonly property alias list: messageList
    // The messages' natural height: the list, the suggestions or the unavailable page with their margins.
    readonly property real bodyHeight: (conversationShown ? messageList.contentHeight : chat.unavailable !== "" ? unavailablePage.implicitHeight : suggestions.implicitHeight) + 2 * Theme.space.lg
    readonly property bool conversationShown: chat.unavailable === "" && chat.messages.count > 0

    signal closeRequested

    function focusInput(): void {
        composer.input.forceActiveFocus();
    }

    implicitWidth: Theme.size.aiPanel.width - 2 * Theme.space.lg
    implicitHeight: Math.min(maxHeight, Math.max(header.height + intent.height + bodyHeight + composer.height, menuOpen ? header.height + menu.full + Theme.space.sm : 0))
    width: implicitWidth
    height: implicitHeight

    Keys.onPressed: event => {
        if (event.key === Qt.Key_L && (event.modifiers & Qt.ControlModifier)) {
            event.accepted = true;
            chat.newChat();
        }
    }

    Header {
        id: header

        width: parent.width
        chat: view.chat
        pointer: view.pointer
        menuOpen: view.menuOpen
        onMenuRequested: view.menuOpen = !view.menuOpen
        onCloseRequested: view.closeRequested()
    }

    Label {
        id: intent
        objectName: "intent"

        anchors.top: header.bottom
        width: parent.width
        height: visible ? implicitHeight : 0
        visible: view.chat.intent !== null
        text: visible ? Strings.text("ai.intent.current").replace("{title}", () => view.chat.intent.title) : ""
        textFormat: Text.PlainText
        wrapMode: Text.NoWrap
        maximumLineCount: 1
        color: Theme.color.fgMuted
        font.pixelSize: Theme.font.size.sm
        elide: Text.ElideRight
    }

    Item {
        id: body

        anchors.top: intent.bottom
        anchors.bottom: composer.top
        width: parent.width
        clip: true

        ListView {
            id: messageList
            objectName: "messages"

            property bool follow: true

            visible: view.conversationShown
            anchors.fill: parent
            anchors.topMargin: Theme.space.lg
            anchors.bottomMargin: Theme.space.lg
            spacing: Theme.space.lg
            model: view.chat.messages
            boundsBehavior: Flickable.StopAtBounds
            onContentHeightChanged: if (follow)
                positionViewAtEnd()
            onHeightChanged: if (follow)
                positionViewAtEnd()
            onCountChanged: if (follow)
                positionViewAtEnd()
            // Following stops as soon as the user starts scrolling, so later chunks cannot pull the view back down mid-scroll.
            onMovementStarted: follow = false
            onMovementEnded: follow = atYEnd

            delegate: Message {
                chat: view.chat
                contentWidth: messageList.width
                pointer: view.listPointer
                scrolling: messageList.moving
            }

            add: Transition {
                NumberAnimation {
                    property: "y"
                    from: ViewTransition.destination.y + Theme.motion.distance.nudge
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
                NumberAnimation {
                    property: "opacity"
                    from: 0
                    to: 1
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                }
            }
        }

        IconButton {
            id: toBottom

            objectName: "toBottom"
            visible: messageList.visible && !messageList.follow
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Theme.space.sm
            cornerRadius: width / 2
            restColor: Theme.color.overlay
            glyph: "expand_more"
            label: ""
            hovered: Pointer.under(toBottom, view.pointer, view.height)
            onClicked: {
                messageList.follow = true;
                messageList.positionViewAtEnd();
            }
        }

        // An empty conversation: the suggestions only (docs/design.md 2.10).
        Flow {
            id: suggestions

            visible: view.chat.unavailable === "" && view.chat.messages.count === 0
            anchors.centerIn: parent
            width: parent.width
            spacing: Theme.space.sm

            Repeater {
                model: ["ai.suggestion.1", "ai.suggestion.2", "ai.suggestion.3"]

                Rectangle {
                    id: suggestion

                    required property string modelData

                    objectName: modelData
                    width: suggestionText.implicitWidth + 2 * Theme.space.md
                    height: Theme.size.control.height
                    radius: Theme.radius.full
                    color: suggestionArea.containsMouse ? Theme.color.hover : Theme.color.overlay
                    activeFocusOnTab: true
                    Keys.onReturnPressed: view.chat.send(Strings.text(modelData))
                    Keys.onSpacePressed: view.chat.send(Strings.text(modelData))

                    Label {
                        id: suggestionText

                        anchors.centerIn: parent
                        text: Strings.text(suggestion.modelData)
                        font.pixelSize: Theme.font.size.sm
                    }

                    MouseArea {
                        id: suggestionArea

                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: view.chat.send(Strings.text(suggestion.modelData))
                    }

                    FocusRing {
                        shown: suggestion.activeFocus
                        cornerRadius: suggestion.radius
                    }
                }
            }
        }

        Column {
            id: unavailablePage

            visible: view.chat.unavailable !== ""
            anchors.centerIn: parent
            width: parent.width
            spacing: Theme.space.md

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Theme.space.sm

                Icon {
                    glyph: "memory"
                    size: Theme.size.icon.xl
                    color: Theme.color.fgSubtle
                }

                Icon {
                    glyph: "cloud"
                    size: Theme.size.icon.xl
                    color: Theme.color.fgSubtle
                }
            }

            Label {
                objectName: "unavailable"
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: view.chat.unavailable === "" ? "" : Strings.text(view.chat.unavailable)
                color: Theme.color.fgMuted
                wrapMode: Text.Wrap
                lineHeight: Theme.font.lineHeight.normal
            }
        }
    }

    Composer {
        id: composer

        anchors.bottom: parent.bottom
        width: parent.width
        chat: view.chat
        pointer: view.pointer
        shifts: view.height
        usable: view.chat.unavailable === ""
        onSent: messageList.follow = true
    }

    ProviderMenu {
        id: menu

        objectName: "providerMenu"
        x: header.selector.x
        y: header.selector.y + header.selector.height
        width: view.width - x
        maxHeight: view.maxHeight - y - Theme.space.sm
        room: view.height - y
        chat: view.chat
        open: view.menuOpen
        onDismissed: {
            view.menuOpen = false;
            view.focusInput();
        }
    }
}
