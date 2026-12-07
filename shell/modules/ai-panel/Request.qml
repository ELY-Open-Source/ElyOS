// One streamed chat completion: reads a cloud provider's key from the Secret Service keyring, then runs curl with the whole request on its stdin.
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

    // No more chunk or completed signals once true.
    property bool closed: false
    property bool aborted: false
    property int status: 0
    property string detail: ""
    property bool lookupExited: false
    property bool transferExited: false
    property bool releaseSent: false

    signal chunk(string text)
    signal completed(var result)
    // After abort(): neither secret-tool nor curl runs any more, so nothing more is sent or received.
    signal released

    function begin(): void {
        console.info(`ai-panel: request to provider "${provider.name}" (${provider.kind})`);
        firstChunk.start();
        if (provider.kind === "cloud")
            lookup.running = true;
        else
            transfer.send("");
    }

    function abort(): void {
        if (aborted)
            return;
        aborted = true;
        closed = true;
        firstChunk.stop();
        lookup.running = false;
        transfer.running = false;
        console.info(`ai-panel: request to provider "${provider.name}" aborted`);
        checkReleased();
    }

    function checkReleased(): void {
        if (aborted && !releaseSent && !lookup.running && !transfer.running) {
            releaseSent = true;
            console.info(`ai-panel: request to provider "${provider.name}" released`);
            released();
        }
    }

    function end(result: var): void {
        if (closed)
            return;
        closed = true;
        firstChunk.stop();
        lookup.running = false;
        transfer.running = false;
        if (result.error)
            console.warn(`ai-panel: request to provider "${provider.name}" failed: ${result.error}`);
        else
            console.info(`ai-panel: request to provider "${provider.name}" done`);
        completed(result);
    }

    function onEvent(block: string): void {
        if (closed)
            return;
        const event = Chat.parseEvent(block);
        if (event === null)
            return;
        if (event.malformed || event.error) {
            console.warn(`ai-panel: provider "${provider.name}" sent ${event.malformed ? "data that is not JSON" : "an error event"}`);
            end({
                error: "ai.error.interrupted",
                args: {}
            });
            return;
        }
        if (event.content !== undefined && event.content !== "") {
            firstChunk.stop();
            chunk(event.content);
        }
        if (event.done || event.finished)
            end({
                done: true
            });
    }

    Process {
        id: lookup

        command: [request.config.secretTool, "lookup", "ely-ai-provider", request.provider.name]
        stdout: StdioCollector {
            id: secret
        }

        onExited: (exitCode, exitStatus) => {
            request.lookupExited = true;
            if (request.closed)
                return;
            const key = secret.text.replace(/\n$/, "");
            if (exitCode !== 0 || exitStatus !== 0 || key === "") {
                console.warn(`ai-panel: no key for provider "${request.provider.name}" from the keyring (secret-tool exit ${exitCode}, status ${exitStatus})`);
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
        // Quickshell reports a command that fails to start only by running turning false, without exited.
        onRunningChanged: {
            if (!running && !request.lookupExited && !request.closed) {
                console.error(`ai-panel: secret-tool ${request.config.secretTool} failed to start`);
                request.end({
                    error: "ai.error.no_key",
                    args: {
                        provider: request.provider.name
                    }
                });
            }
            request.checkReleased();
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
        stdout: SplitParser {
            splitMarker: "\n\n"
            onRead: block => request.onEvent(block)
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
            console.info(`ai-panel: curl for provider "${request.provider.name}" exited ${exitCode} (status ${exitStatus}), HTTP ${request.status}`);
            if (!request.closed)
                request.end(Chat.outcome(request.status, request.detail, request.provider.name));
        }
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
            request.checkReleased();
        }
    }

    Timer {
        id: firstChunk

        interval: request.config.firstChunkTimeoutMs
        onTriggered: request.end({
            error: "ai.error.timeout",
            args: {}
        })
    }
}
