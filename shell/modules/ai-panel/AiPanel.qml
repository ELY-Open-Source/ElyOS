pragma ComponentBehavior: Bound

// The ai-panel of docs/design.md section 11: the conversation with the configured providers, the ai-panel IPC target, AiState and PanelState.aiPanelOpen; its view is shown in the bar's popout under the AI entry (PanelState.aiView).
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs
import qs.components
import qs.state

Scope {
    id: root

    readonly property bool open: PanelState.aiPanelOpen
    // The refused texts last put at the start of the input.
    property string refused: ""

    // Until the bridge says otherwise there is no current intent, also when it never runs (TASKS.md D59).
    Component.onCompleted: tellIntent({
        id: 0,
        created: 0
    })

    // Tells the ely-hyprland plugin the current intent, {id: 0, created: 0} for none (TASKS.md D59).
    function tellIntent(told: var): void {
        console.info(`ai-panel: tells Hyprland the current intent is ${told.id} created ${told.created}`);
        Hyprland.dispatch(`function() hl.plugin.ely.intent(${told.id}, ${told.created}) end`);
    }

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
        // Refused texts wait in the input in the order asked: after the texts refused before them while those are still there unchanged, ahead of whatever is typed.
        onRefused: texts => {
            console.warn(`ai-panel: ask could not send ${texts.length} text(s) (${conversation.unavailable === "" ? "no usable provider" : conversation.unavailable}); they wait in the input`);
            const typed = view.input.text;
            const earlier = root.refused !== "" && (typed === root.refused || typed.startsWith(`${root.refused}\n`)) ? root.refused : "";
            const rest = typed.slice(earlier === "" ? 0 : earlier.length + 1);
            root.refused = (earlier === "" ? [] : [earlier]).concat(texts).join("\n");
            view.input.text = [root.refused].concat(rest === "" ? [] : [rest]).join("\n");
        }
    }

    Confirm {
        id: confirmation

        bridge: conversation.line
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

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen)
                PanelState.aiPanelOpen = false;
        }

        function onAiPanelOpenChanged(): void {
            if (PanelState.aiPanelOpen) {
                AiState.unseenError = false;
                // After the bar's popout has taken the view.
                Qt.callLater(view.focusInput);
            } else
                view.menuOpen = false;
        }
    }

    // The ely-hyprland plugin's AI entry and intent-aware workspaces (TASKS.md D59).
    Connections {
        target: Hyprland

        function onRawEvent(event: HyprlandEvent): void {
            if (event.name !== "ely")
                return;
            const [kind, ...fields] = event.data.split(",");
            if (kind === "ai")
                ipc.toggle();
            else if (kind === "intent")
                console.info(`ai-panel: Hyprland keeps intent ${fields[0]} created ${fields[1]} on workspace ${fields[2]}`);
            else if (kind === "intent_focus")
                console.info(`ai-panel: Hyprland focused workspace ${fields[0]} for the current intent`);
            else
                console.error(`ai-panel: an ely event of no known kind: ${event.data}`);
        }
    }

    Connections {
        target: conversation

        function onIntentTold(): void {
            root.tellIntent(conversation.intent ?? {
                id: 0,
                created: 0
            });
        }
    }

    Connections {
        target: PanelState

        function onAiPanelToggleRequested(): void {
            ipc.toggle();
        }

        function onAiPanelCloseRequested(): void {
            ipc.close();
        }

        function onAiAskRequested(text: string): void {
            ipc.ask(text);
        }

        function onSettingsDraftRequested(tag: int, text: string): void {
            conversation.line.draft(tag, text);
        }
    }

    Connections {
        target: conversation.line

        function onDrafted(tag: int, patch: string, error: string): void {
            AiState.settingsDrafted(tag, patch, error);
        }
    }

    IpcHandler {
        id: ipc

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
                const row = view.list.itemAtIndex(i) as Message;
                messages.push({
                    author: item.author,
                    body: item.body,
                    phase: item.phase,
                    mode: item.mode,
                    via: item.author === "assistant" ? conversation.viaText(item.mode, item.modelName) : "",
                    stopped: item.phase === "stopped" ? Strings.text("ai.stopped") : "",
                    error: conversation.errorText(item.errorKey, item.errorArgs),
                    feedback: item.feedback,
                    feedbackFailed: item.feedbackFailed ? Strings.text("ai.feedback.failed") : "",
                    actions: item.author === "assistant" && row !== null ? row.actionsShown : null
                });
            }
            return JSON.stringify({
                aiPanelOpen: PanelState.aiPanelOpen,
                settled: view.settled,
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
                menuOpen: view.menuOpen,
                inputFocused: view.input.activeFocus,
                follow: view.list.follow,
                moving: view.list.moving,
                queued: conversation.queue.map(item => item.kind),
                atEnd: view.list.atYEnd,
                trace: conversation.trace,
                input: view.input.text,
                intent: view.intentLine.visible ? {
                    text: view.intentLine.text,
                    lines: view.intentLine.lineCount,
                    height: view.intentLine.height
                } : null,
                sendTooltip: view.sendButton.tooltipText,
                messages
            });
        }

        // Test reader: the confirmation popup as shown, as JSON.
        function confirm(): string {
            return confirmation.state();
        }

        // Test reader: "x y width height" of the visible control with this objectName, in the coordinates of the popout surface that shows it, which starts at its screen's top left.
        function rect(name: string): string {
            const item = root.find(view, name);
            if (item === null)
                throw new Error(`ai-panel: no visible control named "${name}"`);
            const origin = item.mapToItem(null, 0, 0);
            return `${origin.x} ${origin.y} ${item.width} ${item.height}`;
        }

        // Test reader: the text the visible Text with this objectName shows.
        function text(name: string): string {
            const item = root.find(view, name) as Text;
            if (item === null)
                throw new Error(`ai-panel: no visible Text named "${name}"`);
            return item.text;
        }

        // Test reader: the tooltip and screen reader name of the visible button with this objectName.
        function label(name: string): string {
            const item = root.find(view, name) as IconButton;
            if (item === null)
                throw new Error(`ai-panel: no visible button named "${name}"`);
            return item.label;
        }

        // Test reader: the opacity of the visible control with this objectName, faded in or out (docs/design.md 2.10).
        function shown(name: string): real {
            const item = root.find(view, name);
            if (item === null)
                throw new Error(`ai-panel: no visible control named "${name}"`);
            return item.opacity;
        }
    }

    ChatView {
        id: view

        chat: conversation
        onCloseRequested: PanelState.aiPanelOpen = false
        Component.onCompleted: PanelState.aiView = view
    }
}
