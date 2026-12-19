// One conversation row of docs/design.md section 11: a user bubble, or an assistant reply with its destination label, caret, ai.stopped, error block, actions and feedback.
import QtQuick
import QtQuick.Layouts
import Quickshell
import Ely.Generated
import qs
import qs.components

Item {
    id: message

    required property int index
    required property string author
    required property string body
    required property string phase
    required property string mode
    required property string modelName
    required property string providerName
    required property string errorKey
    required property string errorArgs
    required property string feedback
    required property bool feedbackFailed
    required property Chat chat
    required property real contentWidth
    // The pointer in the list's content coordinates, (-1, -1) off the list (ChatView.listPointer).
    required property point pointer
    // Whether the list is scrolling: every reply then shows its actions (docs/design.md 2.10).
    required property bool scrolling
    readonly property bool pointed: pointer.x >= 0 && pointer.x < width && pointer.y >= y && pointer.y < y + height
    readonly property bool last: index === chat.messages.count - 1
    readonly property bool assistant: author === "assistant"
    readonly property bool actionsShown: actions.shown
    readonly property color modeColor: mode === "cloud" ? Theme.color.ai.cloud : Theme.color.ai.local

    function under(item: Item): bool {
        if (pointer.x < 0)
            return false;
        const at = item.mapFromItem(message, pointer.x, pointer.y - y);
        return at.x >= 0 && at.y >= 0 && at.x < item.width && at.y < item.height;
    }

    width: contentWidth
    implicitHeight: assistant ? reply.implicitHeight : bubble.height

    Rectangle {
        id: bubble

        visible: !message.assistant
        anchors.right: parent.right
        width: Math.min(userText.implicitWidth, message.contentWidth * 0.8 - 2 * Theme.space.md) + 2 * Theme.space.md
        height: userText.height + 2 * Theme.space.sm
        radius: Theme.radius.lg
        color: Theme.color.overlay

        Label {
            id: userText

            x: Theme.space.md
            y: Theme.space.sm
            width: bubble.width - 2 * Theme.space.md
            text: message.body
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            lineHeight: Theme.font.lineHeight.normal
        }
    }

    ColumnLayout {
        id: reply

        visible: message.assistant
        width: message.contentWidth
        spacing: Theme.space.sm

        Row {
            visible: message.phase === "waiting"
            spacing: Theme.space.sm

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.size.control.statusDot
                height: width
                radius: width / 2
                color: message.modeColor

                SequentialAnimation on scale {
                    running: message.phase === "waiting"
                    loops: Animation.Infinite

                    NumberAnimation {
                        from: 1
                        to: 1.3
                        duration: Theme.motion.duration.bootLoop / 2
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                    }
                    NumberAnimation {
                        from: 1.3
                        to: 1
                        duration: Theme.motion.duration.bootLoop / 2
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                    }
                }
            }

            Label {
                text: Strings.text("ai.thinking")
                color: Theme.color.fgSubtle
            }
        }

        TextEdit {
            id: replyText

            Layout.fillWidth: true
            visible: message.body !== ""
            readOnly: true
            selectByMouse: true
            textFormat: TextEdit.MarkdownText
            text: message.body
            wrapMode: TextEdit.Wrap
            color: Theme.color.fg
            selectionColor: Qt.alpha(Theme.color.focus, Theme.opacity.selection)
            selectedTextColor: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
            onLinkActivated: link => Qt.openUrlExternally(link)

            Rectangle {
                id: caret

                readonly property rect end: replyText.positionToRectangle(replyText.length)

                visible: message.phase === "streaming" && blink.lit
                x: end.x
                y: end.y
                width: Theme.border.width.focus
                height: end.height
                color: Theme.color.fg

                Timer {
                    id: blink

                    property bool lit: true

                    interval: Theme.motion.duration.caretBlink
                    repeat: true
                    running: message.phase === "streaming"
                    onRunningChanged: lit = true
                    onTriggered: lit = !lit
                }
            }

            HoverHandler {
                cursorShape: replyText.hoveredLink === "" ? Qt.IBeamCursor : Qt.PointingHandCursor
            }
        }

        Label {
            visible: message.phase === "stopped"
            text: Strings.text("ai.stopped")
            color: Theme.color.fgSubtle
            font.pixelSize: Theme.font.size.sm
        }

        Label {
            objectName: message.last ? "feedbackFailed" : ""
            visible: message.feedbackFailed
            text: Strings.text("ai.feedback.failed")
            color: Theme.color.fgSubtle
            font.pixelSize: Theme.font.size.sm
        }

        Rectangle {
            id: errorBlock

            Layout.fillWidth: true
            visible: message.phase === "error"
            implicitHeight: errorRow.implicitHeight + 2 * Theme.space.sm
            radius: Theme.radius.lg
            color: Theme.color.dangerSubtle

            RowLayout {
                id: errorRow

                anchors.fill: parent
                anchors.leftMargin: Theme.space.md
                anchors.rightMargin: Theme.space.md
                spacing: Theme.space.sm

                Icon {
                    Layout.alignment: Qt.AlignTop
                    glyph: "error"
                    size: Theme.size.icon.md
                    color: Theme.color.danger
                }

                Label {
                    Layout.fillWidth: true
                    text: message.chat.errorText(message.errorKey, message.errorArgs)
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    lineHeight: Theme.font.lineHeight.normal
                }

                Rectangle {
                    id: errorRetry

                    objectName: message.last ? "errorRetry" : ""
                    visible: message.last
                    implicitWidth: retryLabel.implicitWidth + 2 * Theme.space.sm
                    implicitHeight: Theme.size.control.height
                    radius: Theme.radius.md
                    color: errorRetryArea.pressed ? Theme.color.active : errorRetryArea.containsMouse ? Theme.color.hover : "transparent"
                    activeFocusOnTab: visible
                    Keys.onReturnPressed: message.chat.retry()
                    Keys.onSpacePressed: message.chat.retry()

                    Label {
                        id: retryLabel

                        anchors.centerIn: parent
                        text: Strings.text("ai.retry")
                        font.weight: Theme.font.weight.medium
                    }

                    MouseArea {
                        id: errorRetryArea

                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: message.chat.retry()
                    }

                    FocusRing {
                        shown: errorRetry.activeFocus
                        cornerRadius: errorRetry.radius
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.space.xs

            ModeBadge {
                objectName: message.last ? "via" : ""
                mode: message.mode
                text: message.assistant ? message.chat.viaText(message.mode, message.modelName) : ""
            }

            Item {
                Layout.fillWidth: true
            }

            Reveal {
                id: actions

                objectName: message.last ? "actions" : ""
                area: message
                active: message.pointed || message.scrolling

                IconButton {
                    id: adopt

                    objectName: message.last ? "adopt" : ""
                    visible: message.phase === "done"
                    glyph: "thumb_up"
                    glyphColor: message.feedback === "adopted" ? Theme.color.focus : Theme.color.fg
                    label: Strings.text(message.feedback === "adopted" ? "ai.feedback.adopted" : "ai.feedback.adopt")
                    hovered: message.under(adopt)
                    tipSide: "above"
                    onClicked: message.chat.feedback(message.index, "adopted")
                }

                IconButton {
                    id: reject

                    objectName: message.last ? "reject" : ""
                    visible: message.phase === "done"
                    glyph: "thumb_down"
                    glyphColor: message.feedback === "rejected" ? Theme.color.focus : Theme.color.fg
                    label: Strings.text(message.feedback === "rejected" ? "ai.feedback.rejected" : "ai.feedback.reject")
                    hovered: message.under(reject)
                    tipSide: "above"
                    onClicked: message.chat.feedback(message.index, "rejected")
                }

                IconButton {
                    id: copy

                    property bool copied: false

                    visible: message.phase === "done" || message.phase === "stopped"
                    glyph: copied ? "check" : "content_copy"
                    label: Strings.text("ai.copy")
                    hovered: message.under(copy)
                    tipSide: "above"
                    onClicked: {
                        Quickshell.clipboardText = message.body;
                        copied = true;
                        copiedHold.restart();
                    }

                    Timer {
                        id: copiedHold

                        interval: Theme.motion.duration.osdHold
                        onTriggered: copy.copied = false
                    }
                }

                IconButton {
                    id: retry

                    objectName: message.last ? "retry" : ""
                    visible: message.last && (message.phase === "done" || message.phase === "stopped")
                    glyph: "refresh"
                    label: Strings.text("ai.retry")
                    hovered: message.under(retry)
                    tipSide: "above"
                    onClicked: message.chat.retry()
                }
            }
        }
    }
}
