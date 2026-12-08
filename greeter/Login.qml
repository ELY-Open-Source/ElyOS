pragma ComponentBehavior: Bound

// The login flow (greeter/login.mjs) over this greeter's own connections to greetd's socket, one Socket each, with the request deadline and the reconnect timer; holds the password between submit and greetd's first question.
import QtQuick
import Quickshell
import Quickshell.Io
import "login.mjs" as Flow
import "modules/ai-panel/utf8.mjs" as Utf8

Scope {
    id: login

    required property string user
    required property list<string> session
    required property int timeoutSeconds
    // How often an unreachable greeter with no connection tries greetd again.
    readonly property int retrySeconds: 2
    // Every UI state this process has been in, for the test reader.
    property list<string> trail
    property var state: Flow.initial(socketPath !== "")
    readonly property string ui: state.ui
    readonly property string socketPath: Quickshell.env("GREETD_SOCK") ?? ""
    // The password from submit until the attempt ends, and the field's text of the latest submit.
    property string pending: ""
    property string typed: ""
    // The current connection, null while there is none, and where its next greetd reply starts in what it has received.
    property Socket connection: null
    property int offset: 0
    readonly property string deadline: Flow.deadlineKey(state)

    signal clearField
    signal shake
    signal remember
    signal fadeOut
    signal fadeIn

    // Each request, and the opening of each connection, has timeoutSeconds; a new one restarts the count.
    onDeadlineChanged: {
        if (deadline === "")
            deadlineTimer.stop();
        else
            deadlineTimer.restart();
    }

    function dispatch(event: var): void {
        const before = state;
        const result = Flow.step(state, event);
        state = result.state;
        if (state.ui !== before.ui) {
            trail = [...trail, state.ui];
            console.info(`greeter: ${before.ui} -> ${state.ui} on ${event.type}${state.reason !== "" ? ` (${state.reason})` : ""}`);
        }
        for (const effect of result.effects)
            run(effect);
        if (state.attempt === null)
            pending = "";
    }

    function request(purpose: string): var {
        switch (Flow.wire(purpose)) {
        case "cancel_session":
            return {
                type: "cancel_session"
            };
        case "create_session":
            return {
                type: "create_session",
                username: user
            };
        case "start_session":
            return {
                type: "start_session",
                cmd: session,
                env: []
            };
        case "post_auth_message_response":
            return {
                type: "post_auth_message_response",
                response: purpose === "answer" ? pending : purpose === "respond" ? typed : null
            };
        }
        throw new Error(`greeter: unknown request purpose ${purpose}`);
    }

    function run(effect: var): void {
        if (effect.log !== undefined) {
            console.warn(`greeter: ${effect.log}`);
        } else if (effect.send !== undefined) {
            const message = request(effect.send);
            let bytes;
            try {
                bytes = Flow.encode(message);
            } catch (error) {
                // Ends this attempt like a broken connection; neither error message carries the text.
                console.error(`greeter: cannot encode ${message.type} (${effect.send}): ${error.message}`);
                dispatch({
                    type: "unsendable",
                    detail: `${message.type} (${effect.send})`
                });
                return;
            }
            console.info(`greeter: -> ${message.type} (${effect.send})`);
            connection.write(bytes);
            connection.flush();
        } else if (effect === "connect") {
            offset = 0;
            connection = socketComponent.createObject(login, {
                serial: state.connection
            });
            connection.connected = true;
        } else if (effect === "disconnect") {
            const old = connection;
            connection = null;
            old.connected = false;
            old.destroy();
        } else if (effect === "fadeOut") {
            fadeOut();
        } else if (effect === "fadeIn") {
            fadeIn();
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

    // After Socket's own handling of the end, so nothing is closed or opened from inside it.
    function closedLater(serial: int): void {
        Qt.callLater(() => dispatch({
                type: "closed",
                connection: serial
            }));
    }

    function received(serial: int, data: var): void {
        if (serial !== state.connection || state.link !== "open")
            return;
        let result;
        try {
            result = Flow.frames(new Uint8Array(data), offset, Utf8.utf8);
        } catch (error) {
            dispatch({
                type: "malformed",
                detail: error.message
            });
            return;
        }
        offset = result.offset;
        for (const reply of result.replies) {
            if (serial !== state.connection || state.link !== "open")
                return;
            console.info(`greeter: <- ${reply.type}${reply.type === "error" ? ` ${reply.error_type}` : reply.type === "auth_message" ? ` ${reply.auth_message_type}` : ""}`);
            dispatch({
                type: "reply",
                reply
            });
        }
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
        console.info(`greeter: users log in as ${JSON.stringify(session)}; requests time out after ${timeoutSeconds} s`);
        dispatch({
            type: "start"
        });
    }

    Component {
        id: socketComponent

        Socket {
            id: socket

            required property int serial

            path: login.socketPath
            onConnectedChanged: {
                if (socket.connected) {
                    console.info(`greeter: connection ${socket.serial} to greetd open`);
                    login.dispatch({
                        type: "connected",
                        connection: socket.serial
                    });
                } else {
                    console.info(`greeter: connection ${socket.serial} to greetd ended`);
                    // Socket would connect again on its own while connected stays true.
                    socket.connected = false;
                    login.closedLater(socket.serial);
                }
            }
            // Socket goes on using its socket after emitting error (socket.cpp, onSocketError), so nothing here may close it; a connected one reports its end next.
            onError: error => {
                console.error(`greeter: connection ${socket.serial} to greetd: socket error ${error}`);
                if (!socket.connected)
                    login.closedLater(socket.serial);
            }

            parser: StdioCollector {
                waitForEnd: false
                onDataChanged: login.received(socket.serial, this.data)
            }
        }
    }

    Timer {
        id: deadlineTimer

        interval: login.timeoutSeconds * 1000
        onTriggered: login.dispatch({
            type: "deadline"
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
