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
    // Test reader: provider changes and finished requests, in order.
    property var trace: []
    // Waiting for the request in progress to finish, in order: { kind: "send", text } or { kind: "clear" }. A clear only ever comes before sends.
    property var queue: []

    // A reply ended with an error.
    signal failed
    // Asked texts that send() refused, in the order asked; nothing of them was sent.
    signal refused(var texts)

    onSelectedNameChanged: trace.push(`select:${selectedName}`)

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
            mode: Strings.text({
                local: "common.ai.mode.local",
                cloud: "common.ai.mode.cloud",
                none: "common.ai.mode.none"
            }[mode]),
            model: modelName
        });
    }

    // Whether a new request can go out now: nothing in progress and a provider the privacy rule allows.
    function ready(): bool {
        return !busy && unavailable === "" && selected !== null && !(localOnly && selected.kind !== "local");
    }

    // Sends text as a user message; false when nothing was sent (empty, a reply in progress, or no usable provider), and then nothing is added.
    function send(text: string): bool {
        const message = text.trim();
        if (message === "" || !ready())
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
            config,
            row: index
        });
        request.chunk.connect(text => {
            if (current !== request)
                return;
            conversation.setProperty(index, "body", conversation.get(index).body + text);
            conversation.setProperty(index, "phase", "streaming");
        });
        request.finished.connect(result => chat.finish(request, result));
        current = request;
        request.begin();
    }

    // The fixed order once a request has finished (its processes have exited): the reply's last state, then a pending switch to "local only", then the queue in order.
    function finish(request: Request, result: var): void {
        const index = request.row;
        trace.push(`finished:${request.provider.kind}`);
        if (index >= conversation.count) {
            console.error(`ai-panel: the row of the request to provider "${request.provider.name}" is gone`);
        } else if (result.done) {
            conversation.setProperty(index, "phase", "done");
        } else if (result.stopped) {
            conversation.setProperty(index, "phase", "stopped");
        } else {
            conversation.setProperty(index, "phase", "error");
            conversation.setProperty(index, "errorKey", result.error);
            conversation.setProperty(index, "errorArgs", JSON.stringify(result.args));
            chat.failed();
        }
        current = null;
        request.destroy();
        applyLocalOnly();
        runQueue();
    }

    // Runs the queue in order until an item starts a request; the items after it wait for that request to finish.
    // Once a send is refused, it and every send after it are taken off the queue unsent and go out together in refused.
    function runQueue(): void {
        const held = [];
        while (current === null && queue.length > 0) {
            const item = queue[0];
            queue = queue.slice(1);
            if (item.kind === "clear")
                conversation.clear();
            else if (held.length > 0 || !send(item.text))
                held.push(item.text);
        }
        if (held.length > 0)
            refused(held);
    }

    // Stops the reply in progress; it stays busy until secret-tool and curl have exited, then keeps what arrived and ends with ai.stopped.
    function stop(): void {
        if (current !== null)
            current.stop();
    }

    // Sends text once nothing is in progress and everything queued before it has gone out (a reply in progress is stopped); blank text is ignored, and a text send() refuses goes out in refused.
    function ask(text: string): void {
        if (text.trim() === "") {
            console.warn("ai-panel: ask with empty text ignored");
            return;
        }
        if (current === null) {
            if (!send(text))
                refused([text]);
            return;
        }
        queue = queue.concat([
            {
                kind: "send",
                text
            }
        ]);
        console.info("ai-panel: ask stops the reply in progress");
        current.stop();
    }

    // Empties the conversation once nothing is in progress; sends queued before it are dropped, sends asked after it follow it.
    function newChat(): void {
        if (current === null) {
            conversation.clear();
            return;
        }
        queue = queue.filter(item => item.kind !== "send").concat([
            {
                kind: "clear"
            }
        ]);
        current.stop();
    }

    // The one check of the rule that a request in progress always has its reply row in the conversation; a request without one is stopped.
    function checkCurrentRow(): void {
        if (current !== null && (current.row >= conversation.count || conversation.get(current.row).author !== "assistant")) {
            console.error(`ai-panel: the request to provider "${current.provider.name}" has no reply row; stopping it`);
            current.stop();
        }
    }

    // Drops the last reply or error block and asks again with the same user message.
    function retry(): void {
        if (!ready() || conversation.count === 0 || conversation.get(conversation.count - 1).author !== "assistant")
            return;
        conversation.remove(conversation.count - 1);
        start();
    }

    function select(name: string): void {
        const provider = providers.find(candidate => candidate.name === name);
        if (busy || provider === undefined || (localOnly && provider.kind !== "local"))
            return;
        selectedName = name;
    }

    // Section 11's order: "local only" takes effect at once, so no new request can go to the cloud; a cloud reply in progress is stopped,
    // and only once it has finished does the selection move to the first local provider.
    function setLocalOnly(on: bool): void {
        localOnly = on;
        if (!on) {
            if (selectedName === "")
                selectedName = initialSelection(false);
            return;
        }
        if (current === null)
            applyLocalOnly();
        else if (current.provider.kind !== "local")
            current.stop();
    }

    function applyLocalOnly(): void {
        if (localOnly && mode !== "local")
            selectedName = providers.find(provider => provider.kind === "local")?.name ?? "";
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

        onCountChanged: chat.checkCurrentRow()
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
