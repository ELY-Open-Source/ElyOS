// One chat turn through elyd, a cloud key read from the keyring first; finished(result) goes out once, after secret-tool and elyd's turn have both ended (logs never hold a key or a text).
import QtQuick
import Quickshell
import Quickshell.Io
import "chat.mjs" as Chat

Scope {
    id: request

    required property var provider
    required property string session
    required property string text
    // The turn replaces the session's last turn in elyd (docs/elyd.md section 3).
    required property bool retry
    required property var config
    required property Bridge bridge
    // The assistant row this request fills.
    required property int row

    // The first result, or null: { done: true, route }, { stopped: true } or { error: <strings key>, args }.
    property var result: null
    property bool sent: false
    property bool lookupExited: false
    property int tag: -1
    // Between start and started or refused.
    property bool starting: false
    // elyd's request, and whether elyd still runs it: between started and its done or failed.
    property string requestId: ""
    property bool inElyd: false

    signal chunk(string text)
    // elyd took the turn: it is in the session's history from here on.
    signal started
    // The request's only end: neither secret-tool nor elyd's turn runs any more, so nothing more is sent or received.
    signal finished(var result)

    function begin(): void {
        console.info(`ai-panel: request to provider "${provider.name}" (${provider.kind})`);
        firstChunk.start();
        if (provider.kind === "cloud")
            lookup.running = true;
        else
            startTurn(null);
    }

    function startTurn(key: var): void {
        starting = true;
        tag = bridge.start(session, text, provider.name === config.builtin ? null : provider.name, key, retry);
    }

    // A stop after the first asks elyd again to cancel a turn it still runs.
    function stop(): void {
        if (result !== null) {
            if (inElyd) {
                console.info(`ai-panel: asking elyd again to cancel ${requestId}`);
                bridge.cancel(requestId);
            }
            return;
        }
        console.info(`ai-panel: request to provider "${provider.name}" stopped`);
        finish({
            stopped: true
        });
    }

    // "Local only" turned on: a cloud request still reading its key stops there; elyd itself ends one it already runs.
    function stopLookup(): void {
        if (lookup.running && result === null) {
            console.info(`ai-panel: request to provider "${provider.name}" stopped before elyd had it: local only is on`);
            finish({
                stopped: true
            });
        }
    }

    function finish(outcome: var): void {
        if (result !== null)
            return;
        result = outcome;
        firstChunk.stop();
        lookup.running = false;
        if (inElyd)
            bridge.cancel(requestId);
        if (outcome.error)
            console.warn(`ai-panel: request to provider "${provider.name}" failed: ${outcome.error}`);
        else if (outcome.done)
            console.info(`ai-panel: request to provider "${provider.name}" done via ${outcome.route}`);
        checkFinished();
    }

    function checkFinished(): void {
        if (result === null || sent || lookup.running || starting || inElyd)
            return;
        sent = true;
        console.info(`ai-panel: request to provider "${provider.name}" finished`);
        finished(result);
    }

    Connections {
        target: request.bridge

        function onStarted(tag: int, id: string): void {
            if (tag !== request.tag)
                return;
            request.starting = false;
            request.requestId = id;
            request.inElyd = true;
            console.info(`ai-panel: request to provider "${request.provider.name}" is elyd's ${id}`);
            request.started();
            if (request.result !== null)
                request.bridge.cancel(id);
        }

        function onRefused(tag: int, error: string): void {
            if (tag !== request.tag)
                return;
            request.starting = false;
            console.warn(`ai-panel: elyd refused the request to provider "${request.provider.name}": ${error}`);
            request.finish(Chat.refusal(error));
            request.checkFinished();
        }

        function onDelta(id: string, text: string): void {
            if (id !== request.requestId || request.result !== null)
                return;
            firstChunk.stop();
            request.chunk(text);
        }

        function onDone(id: string, route: string): void {
            if (id !== request.requestId)
                return;
            request.inElyd = false;
            request.finish({
                done: true,
                route
            });
            request.checkFinished();
        }

        function onFailed(id: string, error: string): void {
            if (id !== request.requestId)
                return;
            request.inElyd = false;
            const end = Chat.outcome(error, request.provider.name);
            if (end === null)
                console.error(`ai-panel: elyd ended ${id} with an error it does not name: ${error}`);
            request.finish(end ?? {
                error: "ai.error.failed",
                args: {}
            });
            request.checkFinished();
        }

        function onCancelRefused(id: string, error: string): void {
            if (id !== request.requestId)
                return;
            if (error === "NotFound") {
                console.info(`ai-panel: ${id} had already ended when it was cancelled; its end follows`);
                return;
            }
            console.error(`ai-panel: elyd did not cancel ${id} of provider "${request.provider.name}": ${error}; the turn runs until elyd ends it`);
        }

        function onLost(): void {
            const inTurn = request.starting || request.inElyd;
            request.starting = false;
            request.inElyd = false;
            request.finish(inTurn ? {
                error: "ai.error.failed",
                args: {}
            } : Chat.refusal("unavailable"));
            request.checkFinished();
        }
    }

    Process {
        id: lookup

        command: [request.config.secretTool, "lookup", "ely-ai-provider", request.provider.name]
        stdout: StdioCollector {
            id: secret
        }

        onExited: (exitCode, exitStatus) => {
            request.lookupExited = true;
            if (request.result !== null)
                return;
            const key = secret.text.replace(/\n$/, "");
            if (exitCode !== 0 || exitStatus !== 0 || key === "") {
                console.warn(`ai-panel: no key for provider "${request.provider.name}" from the keyring (secret-tool exit ${exitCode}, status ${exitStatus})`);
                request.finish({
                    error: "ai.error.no_key",
                    args: {
                        provider: request.provider.name
                    }
                });
                return;
            }
            request.startTurn(key);
        }
        // Quickshell reports a command that fails to start only by running turning false, without exited.
        onRunningChanged: {
            if (!running && !request.lookupExited && request.result === null) {
                console.error(`ai-panel: secret-tool ${request.config.secretTool} failed to start`);
                request.finish({
                    error: "ai.error.no_key",
                    args: {
                        provider: request.provider.name
                    }
                });
            }
            request.checkFinished();
        }
    }

    Timer {
        id: firstChunk

        interval: request.config.firstChunkTimeoutMs
        onTriggered: request.finish({
            error: "ai.error.timeout",
            args: {}
        })
    }
}
