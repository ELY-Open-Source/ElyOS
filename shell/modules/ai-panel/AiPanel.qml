pragma ComponentBehavior: Bound

// The ai-panel of docs/design.md section 11: a right-hand drawer chatting with the configured providers, the ai-panel IPC target, and AiState / PanelState.aiPanelOpen.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state

Scope {
    id: root

    readonly property bool open: PanelState.aiPanelOpen
    property bool menuOpen: false

    function find(item: Item, name: string): Item {
        if (item.objectName === name && item.visible)
            return item;
        for (const child of item.children) {
            const found = find(child, name);
            if (found !== null)
                return found;
        }
        return null;
    }

    Chat {
        id: conversation

        onFailed: if (!root.open)
            AiState.unseenError = true
        // Refused texts wait in the input in the order asked, ahead of whatever is already typed there.
        onRefused: texts => {
            console.warn(`ai-panel: ask could not send ${texts.length} text(s) (${conversation.unavailable === "" ? "no usable provider" : conversation.unavailable}); they wait in the input`);
            composer.input.text = texts.concat(composer.input.text === "" ? [] : [composer.input.text]).join("\n");
        }
    }

    Binding {
        target: AiState
        property: "mode"
        value: conversation.mode
    }

    Binding {
        target: AiState
        property: "busy"
        value: conversation.busy
    }

    Binding {
        target: AiState
        property: "provider"
        value: conversation.selected?.name ?? ""
    }

    Binding {
        target: AiState
        property: "model"
        value: conversation.selected?.model ?? ""
    }

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen)
                PanelState.aiPanelOpen = false;
        }

        function onAiPanelOpenChanged(): void {
            if (PanelState.aiPanelOpen) {
                AiState.unseenError = false;
                composer.input.forceActiveFocus();
            } else {
                root.menuOpen = false;
            }
        }
    }

    IpcHandler {
        target: "ai-panel"

        function toggle(): void {
            PanelState.aiPanelOpen = !PanelState.aiPanelOpen;
        }

        function open(): void {
            PanelState.aiPanelOpen = true;
        }

        function close(): void {
            PanelState.aiPanelOpen = false;
        }

        // Opens the panel and sends text at once; a reply in progress is stopped first, and with no usable provider the text waits in the input.
        function ask(text: string): void {
            PanelState.aiPanelOpen = true;
            conversation.ask(text);
        }

        // Test reader: the panel state and the conversation as shown, as JSON.
        function state(): string {
            const messages = [];
            for (let i = 0; i < conversation.messages.count; i++) {
                const item = conversation.messages.get(i);
                messages.push({
                    author: item.author,
                    body: item.body,
                    phase: item.phase,
                    mode: item.mode,
                    via: item.author === "assistant" ? conversation.viaText(item.mode, item.modelName) : "",
                    stopped: item.phase === "stopped" ? Strings.text("ai.stopped") : "",
                    error: conversation.errorText(item.errorKey, item.errorArgs)
                });
            }
            return JSON.stringify({
                aiPanelOpen: PanelState.aiPanelOpen,
                settled: window.visible && window.shift === 0,
                mode: AiState.mode,
                modeText: Strings.text({
                    local: "common.ai.mode.local",
                    cloud: "common.ai.mode.cloud",
                    none: "common.ai.mode.none"
                }[AiState.mode]),
                busy: AiState.busy,
                unseenError: AiState.unseenError,
                localOnly: conversation.localOnly,
                selected: conversation.selectedName,
                unavailable: conversation.unavailable === "" ? "" : Strings.text(conversation.unavailable),
                menuOpen: root.menuOpen,
                inputFocused: composer.input.activeFocus,
                follow: list.follow,
                moving: list.moving,
                queued: conversation.queue.map(item => item.kind),
                atEnd: list.atYEnd,
                trace: conversation.trace,
                input: composer.input.text,
                messages
            });
        }

        // Test reader: "x y width height" of the visible control with this objectName, in the panel window's coordinates.
        function rect(name: string): string {
            const item = root.find(window.contentItem, name);
            if (item === null)
                throw new Error(`ai-panel: no visible control named "${name}"`);
            const area = window.itemRect(item);
            return `${area.x} ${area.y} ${area.width} ${area.height}`;
        }
    }

    PanelWindow {
        id: window

        // The panel's left margin inside the window leaves room for its shadow.
        readonly property real shadowRoom: Theme.shadow.floating[Theme.shadow.floating.length - 1].blur
        // 0 when the panel is in place, 1 when it is out of the screen to the right.
        property real shift: root.open ? 0 : 1

        visible: root.open || shift < 1
        screen: Quickshell.screens.find(screen => screen.name === Hyprland.focusedMonitor?.name) ?? null
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.namespace: "ely-ai-panel"
        WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        implicitWidth: Theme.size.aiPanel.width + Theme.space.sm + shadowRoom
        color: "transparent"
        // No exclusive zone (docs/design.md section 1.7): the drawer floats over windows instead of narrowing the desktop; Normal still keeps it below the bar.
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        mask: Region {
            item: panel
        }

        anchors {
            top: true
            bottom: true
            right: true
        }

        Behavior on shift {
            NumberAnimation {
                duration: root.open ? Theme.motion.duration.slow : Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...(root.open ? Theme.motion.curve.decelerate : Theme.motion.curve.accelerate), 1, 1]
            }
        }

        FocusScope {
            id: panel

            x: window.shadowRoom + window.shift * (Theme.size.aiPanel.width + Theme.space.sm + window.shadowRoom)
            y: Theme.space.sm
            width: Theme.size.aiPanel.width
            height: window.height - 2 * Theme.space.sm
            opacity: 1 - window.shift
            focus: true

            Keys.onEscapePressed: PanelState.aiPanelOpen = false
            Keys.onPressed: event => {
                if (event.key === Qt.Key_L && (event.modifiers & Qt.ControlModifier)) {
                    event.accepted = true;
                    conversation.newChat();
                }
            }

            // Every layer of shadow.floating, beneath the panel's background; both move and fade with the panel.
            Repeater {
                model: Theme.shadow.floating

                RectangularShadow {
                    required property var modelData

                    anchors.fill: parent
                    radius: Theme.radius.xl
                    offset.x: modelData.x
                    offset.y: modelData.y
                    blur: modelData.blur
                    color: Qt.alpha(Theme.color.shadow, modelData.opacity)
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.radius.xl
                color: Qt.alpha(Theme.color.surface, Theme.opacity.layer.panel)
                border.width: Theme.border.width.hairline
                border.color: Theme.color.border
            }

            Header {
                id: header

                width: parent.width
                chat: conversation
                menuOpen: root.menuOpen
                onMenuRequested: root.menuOpen = !root.menuOpen
                onCloseRequested: PanelState.aiPanelOpen = false
            }

            Item {
                id: body

                anchors.top: header.bottom
                anchors.bottom: composer.top
                width: parent.width
                clip: true

                ListView {
                    id: list
                    objectName: "messages"

                    property bool follow: true

                    visible: conversation.unavailable === "" && conversation.messages.count > 0
                    anchors.fill: parent
                    anchors.margins: Theme.space.lg
                    spacing: Theme.space.lg
                    model: conversation.messages
                    boundsBehavior: Flickable.StopAtBounds
                    onContentHeightChanged: if (follow)
                        positionViewAtEnd()
                    onCountChanged: if (follow)
                        positionViewAtEnd()
                    // Following stops as soon as the user starts scrolling, so later chunks cannot pull the view back down mid-scroll.
                    onMovementStarted: follow = false
                    onMovementEnded: follow = atYEnd

                    delegate: Message {
                        chat: conversation
                        contentWidth: list.width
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
                    objectName: "toBottom"
                    visible: list.visible && !list.follow
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: Theme.space.sm
                    radius: width / 2
                    restColor: Theme.color.overlay
                    icon: "expand_more"
                    onClicked: {
                        list.follow = true;
                        list.positionViewAtEnd();
                    }
                }

                Column {
                    visible: conversation.unavailable === "" && conversation.messages.count === 0
                    anchors.centerIn: parent
                    width: parent.width - 2 * Theme.space.lg
                    spacing: Theme.space.md

                    Mark {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: Theme.size.mark.greeter
                        dotColor: header.modeColor
                    }

                    Label {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: Strings.text("ai.welcome.title")
                        font.pixelSize: Theme.font.size.xl
                        font.weight: Theme.font.weight.medium
                    }

                    Label {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: Strings.text("ai.welcome.body")
                        color: Theme.color.fgMuted
                        wrapMode: Text.Wrap
                    }

                    Flow {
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
                                Keys.onReturnPressed: conversation.send(Strings.text(modelData))
                                Keys.onSpacePressed: conversation.send(Strings.text(modelData))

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
                                    onClicked: conversation.send(Strings.text(suggestion.modelData))
                                }

                                FocusRing {
                                    shown: suggestion.activeFocus
                                    cornerRadius: suggestion.radius
                                }
                            }
                        }
                    }
                }

                Column {
                    visible: conversation.unavailable !== ""
                    anchors.centerIn: parent
                    width: parent.width - 2 * Theme.space.lg
                    spacing: Theme.space.md

                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: Theme.space.sm

                        Icon {
                            name: "memory"
                            size: Theme.size.icon.xl
                            color: Theme.color.fgSubtle
                        }

                        Icon {
                            name: "cloud"
                            size: Theme.size.icon.xl
                            color: Theme.color.fgSubtle
                        }
                    }

                    Label {
                        objectName: "unavailable"
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: conversation.unavailable === "" ? "" : Strings.text(conversation.unavailable)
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
                chat: conversation
                usable: conversation.unavailable === ""
                onSent: {
                    list.follow = true;
                }
            }

            ProviderMenu {
                x: header.selector.x + Theme.space.lg
                y: header.height
                width: panel.width - x - Theme.space.lg
                chat: conversation
                open: root.menuOpen
                onDismissed: {
                    root.menuOpen = false;
                    composer.input.forceActiveFocus();
                }
            }
        }
    }
}
