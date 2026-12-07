// One streamed chat completion: reads a cloud provider's key from the Secret Service keyring, then runs curl with the whole request on its stdin.
import QtQuick
import Quickshell
import Quickshell.Io
import "chat.mjs" as Chat

Scope {
    id: request

    required property var provider
    required property var messages
    required property var config

    property bool closed: false
    property int status: 0
    property bool finished: false
    property bool received: false
    property string detail: ""
    property bool transferExited: false

    signal chunk(string text)
    signal completed(var result)

    function begin(): void {
        console.info(`ai-panel: request to provider "${provider.name}" (${provider.kind}, model ${provider.model})`);
        if (provider.kind === "cloud")
            lookup.running = true;
        else
            transfer.send("");
    }

    // Stops the request for good: no more bytes go out or come in, and no further signals.
    function abort(): void {
        if (closed)
            return;
        closed = true;
        firstChunk.stop();
        lookup.running = false;
        transfer.running = false;
        console.info(`ai-panel: request to provider "${provider.name}" aborted`);
    }

    function end(result: var): void {
        if (closed)
            return;
        closed = true;
        firstChunk.stop();
        if (result.error)
            console.warn(`ai-panel: request to provider "${provider.name}" failed: ${result.error} ${JSON.stringify(result.args)}`);
        else
            console.info(`ai-panel: request to provider "${provider.name}" done`);
        request.completed(result);
    }

    function onEventLine(line: string): void {
        if (closed)
            return;
        let event;
        try {
            event = Chat.parseEventLine(line);
        } catch (error) {
            console.error(`ai-panel: provider "${provider.name}" sent an event that is not JSON (${error}): ${line}`);
            transfer.running = false;
            end({
                error: "ai.error.interrupted",
                args: {}
            });
            return;
        }
        if (event === null)
            return;
        if (event.error !== undefined) {
            console.error(`ai-panel: provider "${provider.name}" sent an error event: ${event.error}`);
            transfer.running = false;
            end({
                error: "ai.error.interrupted",
                args: {}
            });
            return;
        }
        if (event.done || event.finished)
            finished = true;
        if (event.content !== undefined && event.content !== "") {
            received = true;
            firstChunk.stop();
            request.chunk(event.content);
        }
    }

    Process {
        id: lookup

        command: [request.config.secretTool, "lookup", "ely-ai-provider", request.provider.name]
        stdout: StdioCollector {
            id: secret
        }
        stderr: StdioCollector {
            id: lookupErrors
        }

        onExited: (exitCode, exitStatus) => {
            if (request.closed)
                return;
            const key = secret.text.replace(/\n$/, "");
            if (key === "") {
                console.warn(`ai-panel: no key for provider "${request.provider.name}" in the keyring (secret-tool exit ${exitCode}, status ${exitStatus}): ${lookupErrors.text.trim()}`);
                request.end({
                    error: "ai.error.no_key",
                    args: {
                        provider: request.provider.name
                    }
                });
                return;
            }
            transfer.send(key);
        }
    }

    Process {
        id: transfer

        function send(key: string): void {
            running = true;
            write(Chat.curlConfig(request.provider, key, request.messages));
            stdinEnabled = false;
            firstChunk.start();
        }

        command: [request.config.curl, "--config", "-"]
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => request.onEventLine(line)
        }
        stderr: SplitParser {
            onRead: line => {
                const text = line.trim();
                if (text.startsWith(Chat.STATUS_MARKER))
                    request.status = Number(text.slice(Chat.STATUS_MARKER.length));
                else if (text !== "")
                    request.detail = text;
            }
        }

        onExited: (exitCode, exitStatus) => {
            request.transferExited = true;
            if (request.closed)
                return;
            console.info(`ai-panel: curl for provider "${request.provider.name}" exited ${exitCode} (${exitStatus}), HTTP ${request.status}`);
            request.end(Chat.outcome(exitCode, request.status, request.finished, request.detail, request.provider.name));
        }
        // Quickshell reports a command that fails to start only by running turning false, without exited.
        onRunningChanged: {
            if (!running && !request.transferExited && !request.closed) {
                console.error(`ai-panel: curl ${request.config.curl} failed to start`);
                request.end({
                    error: "ai.error.network",
                    args: {
                        detail: ""
                    }
                });
            }
        }
    }

    Timer {
        id: firstChunk

        interval: request.config.firstChunkTimeoutMs
        onTriggered: {
            transfer.running = false;
            request.end({
                error: "ai.error.timeout",
                args: {}
            });
        }
    }
}
