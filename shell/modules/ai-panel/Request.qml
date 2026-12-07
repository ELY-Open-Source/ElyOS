// One streamed chat completion: reads a cloud provider's key from the Secret Service keyring, then runs curl with the whole request on its stdin.
// Every end (reply complete, bad data, error, timeout, no key, a process that fails to start, stop) goes one way: the first result is kept, secret-tool and curl are stopped,
// and only once neither runs does finished(result) go out, once.
// Logs name the provider, the error category, exit codes and the HTTP status only: never the key, the conversation or what the server sent.
import QtQuick
import Quickshell
import Quickshell.Io
import "chat.mjs" as Chat

Scope {
    id: request

    required property var provider
    required property var messages
    required property var config
    // The assistant row this request fills.
    required property int row

    // The first result, or null: { done: true }, { stopped: true } or { error: <strings key>, args }.
    property var result: null
    property bool sent: false
    property bool lookupExited: false
    property bool transferExited: false
    property var stream: Chat.newStream(config.receiveLimit, config.eventLimit)
    property string detail: ""

    signal chunk(string text)
    // The request's only end: neither secret-tool nor curl runs any more, so nothing more is sent or received.
    signal finished(var result)

    function begin(): void {
        console.info(`ai-panel: request to provider "${provider.name}" (${provider.kind})`);
        firstChunk.start();
        if (provider.kind === "cloud")
            lookup.running = true;
        else
            transfer.send("");
    }

    function stop(): void {
        if (result === null)
            console.info(`ai-panel: request to provider "${provider.name}" stopped`);
        finish({
            stopped: true
        });
    }

    function finish(outcome: var): void {
        if (result !== null)
            return;
        result = outcome;
        firstChunk.stop();
        lookup.running = false;
        transfer.running = false;
        if (outcome.error)
            console.warn(`ai-panel: request to provider "${provider.name}" failed: ${outcome.error}`);
        else if (outcome.done)
            console.info(`ai-panel: request to provider "${provider.name}" done`);
        checkFinished();
    }

    function checkFinished(): void {
        if (result === null || sent || lookup.running || transfer.running)
            return;
        sent = true;
        console.info(`ai-panel: request to provider "${provider.name}" finished`);
        finished(result);
    }

    function onReceived(received: var): void {
        if (result !== null)
            return;
        for (const event of Chat.readStream(stream, received)) {
            if (result !== null)
                return;
            const end = Chat.ending(event);
            if (event.status !== undefined) {
                console.info(`ai-panel: provider "${provider.name}" answered HTTP ${event.status}`);
            } else if ((end === null || end === "finished") && event.content !== "") {
                firstChunk.stop();
                chunk(event.content);
            }
            if (end === "status") {
                finish(Chat.outcome(event.status, "", provider.name));
            } else if (end === "done" || end === "finished") {
                finish({
                    done: true
                });
            } else if (end !== null) {
                const sent = {
                    overflow: "more than the receive or event limit",
                    invalid: "data that is not UTF-8",
                    malformed: "data that is not a chat completion chunk",
                    error: "an error event"
                };
                console.warn(`ai-panel: provider "${provider.name}" sent ${sent[end]}`);
                finish({
                    error: "ai.error.interrupted",
                    args: {}
                });
            }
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
            transfer.send(key);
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

    Process {
        id: transfer

        function send(key: string): void {
            running = true;
            write(Chat.curlConfig(request.provider, key, request.messages));
            stdinEnabled = false;
        }

        // --disable must come first: curl then skips ~/.curlrc and every other default config, so only this request's config applies.
        command: [request.config.curl, "--disable", "--config", "-"]
        stdinEnabled: true
        // All of stdout so far on each read, as bytes: chat.mjs frames it into lines itself, as SplitParser misses a marker right after another and knows no CR line ends.
        stdout: StdioCollector {
            id: received

            waitForEnd: false
            onDataChanged: request.onReceived(received.data)
        }
        stderr: SplitParser {
            onRead: line => {
                if (line.trim() !== "")
                    request.detail = line.trim();
            }
        }

        onExited: (exitCode, exitStatus) => {
            request.transferExited = true;
            console.info(`ai-panel: curl for provider "${request.provider.name}" exited ${exitCode} (status ${exitStatus}), HTTP ${request.stream.status}`);
            request.finish(Chat.outcome(request.stream.status, request.detail, request.provider.name));
        }
        onRunningChanged: {
            if (!running && !request.transferExited && request.result === null) {
                console.error(`ai-panel: curl ${request.config.curl} failed to start`);
                request.finish({
                    error: "ai.error.network",
                    args: {
                        detail: ""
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
