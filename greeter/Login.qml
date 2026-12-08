// The login flow (greeter/login.mjs) over this greeter's own connection to greetd's socket, the timeout and the reconnect timer; holds the password between submit and greetd's first question.
import QtQuick
import Quickshell
import Quickshell.Io
import "login.mjs" as Flow

Scope {
    id: login

    required property string user
    required property list<string> session
    required property int timeoutSeconds
    // How often an unreachable greeter with no attempt left tries greetd again.
    readonly property int retrySeconds: 2
    // Every UI state this process has been in, for the test reader.
    property list<string> trail
    property var state: Flow.initial(socketPath !== "")
    readonly property string ui: state.ui
    readonly property string socketPath: Quickshell.env("GREETD_SOCK") ?? ""
    // The password from submit until the attempt ends, and the field's text of the latest submit.
    property string pending: ""
    property string typed: ""
    // Where the next greetd reply starts in what this connection has received.
    property int offset: 0

    signal clearField
    signal shake
    signal remember

    function dispatch(event: var): void {
        const before = state;
        const result = Flow.step(state, event);
        state = result.state;
        if (state.ui !== before.ui) {
            trail = [...trail, state.ui];
            console.info(`greeter: ${before.ui} -> ${state.ui} on ${event.type}${state.reason !== "" ? ` (${state.reason})` : ""}`);
        }
        // The timeout counts from the latest sign of progress: a new waiting state or a reply.
        if (!Flow.waiting(state))
            timeout.stop();
        else if (!Flow.waiting(before) || state.ui !== before.ui || event.type === "reply")
            timeout.restart();
        for (const effect of result.effects)
            run(effect);
        if (state.attempt === null)
            pending = "";
    }

    function request(purpose: string): var {
        switch (purpose) {
        case "cancel":
        case "cleanup":
        case "rebuild":
            return {
                type: "cancel_session"
            };
        case "create":
            return {
                type: "create_session",
                username: user
            };
        case "answer":
            return {
                type: "post_auth_message_response",
                response: pending
            };
        case "ack":
            return {
                type: "post_auth_message_response",
                response: null
            };
        case "respond":
            return {
                type: "post_auth_message_response",
                response: typed
            };
        case "start":
            return {
                type: "start_session",
                cmd: session,
                env: []
            };
        }
        throw new Error(`greeter: unknown request purpose ${purpose}`);
    }

    function run(effect: var): void {
        if (effect.log !== undefined) {
            console.warn(`greeter: ${effect.log}`);
        } else if (effect.send !== undefined) {
            const message = request(effect.send);
            console.info(`greeter: -> ${message.type} (${effect.send})`);
            socket.write(Flow.encode(message));
            socket.flush();
        } else if (effect === "connect") {
            offset = 0;
            socket.connected = true;
        } else if (effect === "disconnect") {
            socket.connected = false;
        } else if (effect === "clear") {
            clearField();
        } else if (effect === "shake") {
            shake();
        } else if (effect === "remember") {
            remember();
        } else if (effect === "quit") {
            Qt.quit();
        } else {
            throw new Error(`greeter: unknown effect ${JSON.stringify(effect)}`);
        }
    }

    // After Socket's own handling of the end, so a new connection is not opened from inside it.
    function closedLater(): void {
        Qt.callLater(() => dispatch({
                type: "closed"
            }));
    }

    // The field's text: the password in "submit", the answer to greetd's question in "respond".
    function submit(text: string): void {
        if (text === "")
            return;
        typed = text;
        if (ui === "submit")
            pending = text;
        dispatch({
            type: "submit"
        });
        typed = "";
    }

    Component.onCompleted: {
        trail = [state.ui];
        if (socketPath === "")
            console.error("greeter: GREETD_SOCK is not set, greetd cannot be reached");
        console.info(`greeter: users log in as ${JSON.stringify(session)}; attempts time out after ${timeoutSeconds} s`);
        dispatch({
            type: "start"
        });
    }

    Socket {
        id: socket

        path: login.socketPath
        onConnectedChanged: {
            if (connected) {
                console.info("greeter: connected to greetd");
                login.dispatch({
                    type: "connected"
                });
            } else {
                console.info("greeter: the connection to greetd ended");
                // Socket would connect again on its own while connected stays true; it has no socket left here, so this only clears that.
                socket.connected = false;
                login.closedLater();
            }
        }
        // Socket goes on using its socket after emitting error (socket.cpp, onSocketError), so nothing here may close it; a connected one reports its end next.
        onError: error => {
            console.error(`greeter: greetd socket error ${error}`);
            if (!socket.connected)
                login.closedLater();
        }

        parser: StdioCollector {
            waitForEnd: false
            onDataChanged: {
                const bytes = new Uint8Array(this.data);
                let result;
                try {
                    result = Flow.frames(bytes, login.offset);
                } catch (error) {
                    login.dispatch({
                        type: "malformed",
                        detail: error.message
                    });
                    return;
                }
                login.offset = result.offset;
                for (const reply of result.replies) {
                    console.info(`greeter: <- ${reply.type}${reply.type === "error" ? ` ${reply.error_type}` : reply.type === "auth_message" ? ` ${reply.auth_message_type}` : ""}`);
                    login.dispatch({
                        type: "reply",
                        reply
                    });
                }
            }
        }
    }

    Timer {
        id: timeout

        interval: login.timeoutSeconds * 1000
        onTriggered: login.dispatch({
            type: "timeout"
        })
    }

    Timer {
        interval: login.retrySeconds * 1000
        repeat: true
        running: Flow.retrying(login.state)
        onTriggered: login.dispatch({
            type: "retry"
        })
    }
}
