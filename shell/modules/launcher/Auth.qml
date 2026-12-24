// The session's polkit authentication agent (docs/design.md section 8, TASKS.md D95 (1)): a program's request for a password, which the launcher shows as its "auth" layer.
import QtQuick
import Quickshell
import Quickshell.Services.Polkit
import qs
import "../bar/format.mjs" as Format

Scope {
    id: root

    readonly property AuthFlow flow: agent.flow
    // The agent says it is active before it gives the request.
    readonly property bool active: agent.isActive && flow !== null
    // A request waits for its password, or has broken down and its error has not been read.
    readonly property bool asking: active || broken !== ""
    readonly property bool ready: active && flow.isResponseRequired
    readonly property bool visibleAnswer: ready && flow.responseVisible
    readonly property string placeholder: visibleAnswer ? flow.inputPrompt : Strings.text(answered && !ready ? "auth.verifying" : "auth.password.placeholder")
    // What the program asks for, and the account whose password it takes unless that is the user's own.
    readonly property string message: !active ? "" : flow.selectedIdentity.string === user ? flow.message : `${flow.message}\n${Format.fill(Strings.text("auth.account"), {
        user: flow.selectedIdentity.displayName
    })}`
    readonly property string error: broken !== "" ? broken : wrong ? Strings.text("auth.error.failed") : ""
    readonly property string user: Quickshell.env("USER")
    // The last password was not right.
    property bool wrong: false
    // The text of a request that ended by itself, without having taken an answer.
    property string broken: ""
    // An answer was given since the request last asked for one.
    property bool answered: false
    property bool choosing: false

    signal started
    // The user took the request back.
    signal withdrawn

    function submit(answer: string): void {
        if (!ready || answer === "")
            return;
        console.info("launcher: answers the authentication request");
        wrong = false;
        answered = true;
        flow.submit(answer);
    }

    function cancel(): void {
        broken = "";
        if (!active)
            return;
        console.info("launcher: takes the authentication request back");
        withdrawn();
        flow.cancelAuthenticationRequest();
    }

    // The request is over without the user: its error is there before it goes, so the launcher shows this layer until Esc.
    function end(request: AuthFlow, detail: string): void {
        if (!active || flow !== request)
            return;
        broken = Format.fill(Strings.text("auth.error.unavailable"), {
            detail
        });
        request.cancelAuthenticationRequest();
    }

    PolkitAgent {
        id: agent

        path: "/org/elyos/PolkitAgent"
        onIsRegisteredChanged: console.info(`launcher: ${isRegistered ? "is" : "is not"} the session's polkit agent`)
        onAuthenticationRequestStarted: {
            console.info(`launcher: ${flow.actionId} asks for a password`);
            root.wrong = false;
            root.broken = "";
            root.answered = false;
            // Its first identity may be another administrator.
            const own = [...flow.identities].find(identity => !identity.isGroup && identity.string === root.user);
            if (own !== undefined) {
                root.choosing = true;
                flow.selectedIdentity = own;
                root.choosing = false;
            }
            root.started();
        }
    }

    Connections {
        target: root.flow

        // A new round of the same request follows by itself.
        function onAuthenticationFailed(): void {
            if (root.choosing)
                return;
            if (root.answered) {
                console.info("launcher: the password was not right");
                root.answered = false;
                root.wrong = true;
                return;
            }
            const request = root.flow;
            const detail = request.supplementaryMessage;
            console.error(`launcher: the authentication ended without asking for a password: ${detail}`);
            Qt.callLater(() => root.end(request, detail));
        }

        function onAuthenticationSucceeded(): void {
            console.info("launcher: authenticated");
        }
    }
}
