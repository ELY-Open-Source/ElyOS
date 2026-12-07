// The login flow (greeter/login.mjs) over Quickshell's Greetd, a watch on greetd's socket and the attempt timeout; holds the password between submit and greetd's first question.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Greetd
import "login.mjs" as Flow

Scope {
    id: login

    required property string user
    required property list<string> session
    required property int timeoutSeconds
    // Every UI state this process has been in, for the test reader.
    property list<string> trail
    property var state: Flow.initial(Greetd.available)
    readonly property string ui: state.ui
    // The password from submit until the attempt ends, and the field's text of the latest submit.
    property string pending: ""
    property string typed: ""
    property bool watched: false

    signal clearField
    signal shake
    signal launching

    function name(value: int): string {
        switch (value) {
        case GreetdState.Inactive:
            return "Inactive";
        case GreetdState.Authenticating:
            return "Authenticating";
        case GreetdState.ReadyToLaunch:
            return "ReadyToLaunch";
        case GreetdState.Launching:
            return "Launching";
        case GreetdState.Launched:
            return "Launched";
        }
        throw new Error(`greeter: unknown Greetd state ${value}`);
    }

    function dispatch(event: var): void {
        const before = state.ui;
        const result = Flow.step(state, event);
        state = result.state;
        if (state.ui !== before) {
            trail = [...trail, state.ui];
            console.info(`greeter: ${before} -> ${state.ui} on ${event.type}${state.reason !== "" ? ` (${state.reason})` : ""}`);
        }
        for (const effect of result.effects)
            run(effect);
        if (state.attempt === null)
            pending = "";
    }

    function run(effect: var): void {
        if (effect.log !== undefined) {
            console.warn(`greeter: ${effect.log}`);
        } else if (effect === "create") {
            pending = typed;
            Greetd.createSession(user);
            dispatch({
                type: "created",
                authenticating: Greetd.state === GreetdState.Authenticating
            });
        } else if (effect === "answer") {
            Greetd.respond(pending);
        } else if (effect === "respond") {
            Greetd.respond(typed);
        } else if (effect === "clear") {
            clearField();
        } else if (effect === "shake") {
            shake();
        } else if (effect === "launch") {
            if (Greetd.state !== GreetdState.ReadyToLaunch)
                console.error(`greeter: launching while Greetd is ${name(Greetd.state)}`);
            launching();
            Greetd.launch(session, [], true);
        } else {
            throw new Error(`greeter: unknown effect ${JSON.stringify(effect)}`);
        }
    }

    // The field's text: the password in "submit", the answer to greetd's question in "respond".
    function submit(text: string): void {
        if (text === "")
            return;
        typed = text;
        dispatch({
            type: "submit"
        });
        typed = "";
    }

    Component.onCompleted: {
        trail = [state.ui];
        if (!Greetd.available)
            console.error("greeter: GREETD_SOCK is not set, greetd cannot be reached");
        console.info(`greeter: users log in as ${JSON.stringify(session)}; attempts time out after ${timeoutSeconds} s`);
    }

    Connections {
        target: Greetd

        function onStateChanged(): void {
            login.dispatch({
                type: "backend",
                state: login.name(Greetd.state)
            });
        }

        function onAuthMessage(message: string, error: bool, responseRequired: bool, echoResponse: bool): void {
            console.info(`greeter: greetd ${responseRequired ? "asks" : error ? "reports an error" : "says"}: ${message}`);
            login.dispatch({
                type: "prompt",
                required: responseRequired
            });
        }

        function onAuthFailure(message: string): void {
            console.info(`greeter: authentication failed: ${message}`);
            login.dispatch({
                type: "authFailure"
            });
        }

        function onReadyToLaunch(): void {
            login.dispatch({
                type: "ready"
            });
        }

        function onLaunched(): void {
            console.info("greeter: greetd took the session, quitting");
            login.dispatch({
                type: "launched"
            });
        }

        function onError(error: string): void {
            console.error(`greeter: greetd error: ${error}`);
            login.dispatch({
                type: "error",
                detail: error
            });
        }
    }

    // Quickshell's Greetd does not report its socket closing or failing to connect (connection.cpp connects neither signal); a second connection to the socket does.
    Socket {
        path: Quickshell.env("GREETD_SOCK") ?? ""
        connected: Greetd.available
        onConnectedChanged: {
            if (connected) {
                login.watched = true;
                console.info("greeter: connected to greetd");
            } else if (login.watched) {
                console.error("greeter: the connection to greetd closed");
                login.dispatch({
                    type: "lost"
                });
            }
        }
        onError: error => {
            console.error(`greeter: greetd socket error ${error}`);
            login.dispatch({
                type: "lost"
            });
        }
    }

    Timer {
        interval: login.timeoutSeconds * 1000
        running: Flow.waiting(login.ui)
        onTriggered: login.dispatch({
            type: "timeout"
        })
    }
}
