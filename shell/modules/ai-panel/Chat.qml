// The conversation and the provider choice of the ai-panel (docs/design.md section 11): who a message goes to, and the privacy rules of "local only".
import QtQuick
import Quickshell
import Quickshell.Io
import qs
import "chat.mjs" as ChatText

Scope {
    id: chat

    readonly property var config: JSON.parse(configFile.text())
    readonly property var providers: config.providers
    property string selectedName: initialSelection(config.localOnly)
    property bool localOnly: config.localOnly
    readonly property var selected: providers.find(provider => provider.name === selectedName) ?? null
    readonly property string mode: selected === null ? "none" : selected.kind
    // The unavailable page's text key, or "" when a message can be sent.
    readonly property string unavailable: providers.length === 0 ? "ai.unavailable.no_provider" : (localOnly && !providers.some(provider => provider.kind === "local")) ? "ai.error.no_local_provider" : ""
    property Request current: null
    readonly property bool busy: current !== null
    readonly property alias messages: conversation

    // A reply ended with an error.
    signal failed

    function initialSelection(onlyLocal: bool): string {
        const usable = providers.filter(provider => !onlyLocal || provider.kind === "local");
        const preferred = usable.find(provider => provider.name === config.defaultProvider) ?? usable.find(provider => provider.kind === "local") ?? usable[0];
        return preferred?.name ?? "";
    }

    function errorText(key: string, args: string): string {
        return key === "" ? "" : ChatText.fill(Strings.text(key), JSON.parse(args));
    }

    function viaText(mode: string, modelName: string): string {
        return ChatText.fill(Strings.text("ai.message.via"), {
            mode: Strings.text(`common.ai.mode.${mode}`),
            model: modelName
        });
    }

    // Sends text as a user message; false when nothing was sent (empty, a reply in progress, or no usable provider).
    function send(text: string): bool {
        const message = text.trim();
        if (message === "" || busy || unavailable !== "" || selected === null)
            return false;
        conversation.append({
            author: "user",
            body: message,
            phase: "done",
            mode: "",
            modelName: "",
            providerName: "",
            errorKey: "",
            errorArgs: "{}"
        });
        start();
        return true;
    }

    function start(): void {
        const provider = selected;
        // The privacy rule of section 11: with "local only" on, no path sends to a cloud provider.
        if (localOnly && provider.kind !== "local")
            throw new Error(`ai-panel: refusing to send to cloud provider "${provider.name}" with local only on`);
        const history = [];
        for (let i = 0; i < conversation.count; i++) {
            const item = conversation.get(i);
            if (item.author === "user" || ((item.phase === "done" || item.phase === "stopped") && item.body !== ""))
                history.push({
                    role: item.author,
                    content: item.body
                });
        }
        conversation.append({
            author: "assistant",
            body: "",
            phase: "waiting",
            mode: provider.kind,
            modelName: provider.model,
            providerName: provider.name,
            errorKey: "",
            errorArgs: "{}"
        });
        const index = conversation.count - 1;
        const request = requestComponent.createObject(chat, {
            provider,
            messages: history,
            config
        });
        request.chunk.connect(text => {
            if (current !== request)
                return;
            conversation.setProperty(index, "body", conversation.get(index).body + text);
            conversation.setProperty(index, "phase", "streaming");
        });
        request.completed.connect(result => {
            if (current !== request)
                return;
            current = null;
            if (result.done) {
                conversation.setProperty(index, "phase", "done");
            } else {
                conversation.setProperty(index, "phase", "error");
                conversation.setProperty(index, "errorKey", result.error);
                conversation.setProperty(index, "errorArgs", JSON.stringify(result.args));
                chat.failed();
            }
            request.destroy();
        });
        current = request;
        request.begin();
    }

    // Stops the reply in progress; it keeps what arrived and ends with ai.stopped.
    function stop(): void {
        if (current === null)
            return;
        const request = current;
        current = null;
        request.abort();
        conversation.setProperty(conversation.count - 1, "phase", "stopped");
        request.destroy();
    }

    // Drops the last reply or error block and asks again with the same user message.
    function retry(): void {
        if (busy || conversation.count === 0 || unavailable !== "" || selected === null || conversation.get(conversation.count - 1).author !== "assistant")
            return;
        conversation.remove(conversation.count - 1);
        start();
    }

    function newChat(): void {
        stop();
        conversation.clear();
    }

    function select(name: string): void {
        const provider = providers.find(candidate => candidate.name === name);
        if (busy || provider === undefined || (localOnly && provider.kind !== "local"))
            return;
        selectedName = name;
    }

    // Section 11's order: first end a cloud reply in progress, then move the selection to the first local provider.
    function setLocalOnly(on: bool): void {
        if (on && current !== null && current.provider.kind !== "local")
            stop();
        localOnly = on;
        if (on && mode !== "local")
            selectedName = initialSelection(true);
        else if (!on && selectedName === "")
            selectedName = initialSelection(false);
    }

    function lastUserText(): string {
        for (let i = conversation.count - 1; i >= 0; i--) {
            if (conversation.get(i).author === "user")
                return conversation.get(i).body;
        }
        return "";
    }

    ListModel {
        id: conversation
    }

    Component {
        id: requestComponent

        Request {}
    }

    FileView {
        id: configFile

        path: "/etc/ely/ai.json"
        blockLoading: true
    }
}
