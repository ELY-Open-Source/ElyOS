// The ai-panel input area of docs/design.md section 11: a growing multi-line field and the send / stop button.
import QtQuick
import Ely.Generated
import qs
import qs.components
import "../bar/pointer.mjs" as Pointer

Item {
    id: composer

    required property Chat chat
    required property point pointer
    property real shifts: 0
    readonly property alias input: edit
    readonly property alias sendButton: action
    property bool usable: true

    signal sent

    function submit(): void {
        if (chat.send(edit.text)) {
            edit.clear();
            sent();
        }
    }

    implicitHeight: field.height + Theme.space.sm

    Rectangle {
        id: field

        y: Theme.space.sm
        width: composer.width - Theme.space.sm - action.width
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
                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                        // Tab moves the focus between the panel's controls (docs/design.md section 11) instead of typing a tab.
                        event.accepted = true;
                        nextItemInFocusChain(event.key === Qt.Key_Tab).forceActiveFocus();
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
        anchors.bottom: field.bottom
        width: Theme.size.aiPanel.inputMinHeight
        height: width
        cornerRadius: width / 2
        active: composer.usable
        glyph: composer.chat.busy ? "stop" : "send"
        label: Strings.text(composer.chat.busy ? "ai.stop" : "ai.send")
        hovered: Pointer.under(action, composer.pointer, composer.shifts)
        tipSide: "above"
        restColor: Theme.color.focus
        hoverColor: Theme.color.focus
        glyphColor: Theme.color.onAccent
        onClicked: composer.chat.busy ? composer.chat.stop() : composer.submit()
    }
}
