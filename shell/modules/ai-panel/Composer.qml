// The ai-panel input area of docs/design.md section 11: a growing multi-line field and the send / stop button.
import QtQuick
import Ely.Generated
import qs

Item {
    id: composer

    required property Chat chat
    readonly property alias input: edit
    property bool usable: true

    signal sent

    function submit(): void {
        if (chat.send(edit.text)) {
            edit.clear();
            sent();
        }
    }

    implicitHeight: field.height + 2 * Theme.space.md

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Theme.border.width.hairline
        color: Theme.color.border
    }

    Rectangle {
        id: field

        x: Theme.space.md
        y: Theme.space.md
        width: composer.width - 3 * Theme.space.md - action.width
        height: Math.max(Theme.size.aiPanel.inputMinHeight, Math.min(Theme.size.aiPanel.inputMaxHeight, edit.contentHeight + 2 * Theme.space.md))
        radius: Theme.radius.md
        color: Theme.color.sunken
        border.width: edit.activeFocus ? Theme.border.width.focus : Theme.border.width.hairline
        border.color: edit.activeFocus ? Theme.color.focus : Theme.color.borderStrong
        opacity: composer.usable ? 1 : Theme.opacity.disabled

        Flickable {
            id: scroller

            anchors.fill: parent
            anchors.margins: Theme.space.md
            contentHeight: edit.contentHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            TextEdit {
                id: edit

                objectName: "input"
                width: scroller.width
                enabled: composer.usable
                wrapMode: TextEdit.Wrap
                color: Theme.color.fg
                selectionColor: Qt.alpha(Theme.color.focus, Theme.opacity.selection)
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
                activeFocusOnTab: true
                onCursorRectangleChanged: {
                    if (cursorRectangle.y < scroller.contentY)
                        scroller.contentY = cursorRectangle.y;
                    else if (cursorRectangle.y + cursorRectangle.height > scroller.contentY + scroller.height)
                        scroller.contentY = cursorRectangle.y + cursorRectangle.height - scroller.height;
                }
                Keys.onPressed: event => {
                    if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !(event.modifiers & Qt.ShiftModifier)) {
                        event.accepted = true;
                        composer.submit();
                    } else if (event.key === Qt.Key_Up && text === "") {
                        event.accepted = true;
                        text = composer.chat.lastUserText();
                        cursorPosition = length;
                    }
                }

                Label {
                    visible: edit.text === "" && !edit.inputMethodComposing
                    text: Strings.text("ai.input.placeholder")
                    color: Theme.color.fgSubtle
                    font.pixelSize: Theme.font.size.md
                }
            }
        }
    }

    IconButton {
        id: action

        objectName: "send"
        anchors.right: parent.right
        anchors.rightMargin: Theme.space.md
        anchors.bottom: field.bottom
        width: Theme.size.aiPanel.inputMinHeight
        height: width
        radius: width / 2
        active: composer.usable
        icon: composer.chat.busy ? "stop" : "send"
        tip: Strings.text(composer.chat.busy ? "ai.stop" : "ai.send")
        tipAbove: true
        tipAlignRight: true
        restColor: Theme.color.accent
        hoverColor: Theme.color.accentHover
        iconColor: Theme.color.onAccent
        onClicked: composer.chat.busy ? composer.chat.stop(null) : composer.submit()
    }
}
