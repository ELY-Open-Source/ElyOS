// The panel's line to elyd: ely-shell-bridge as the user unit ely-shell.service (docs/elyd.md section 2), JSON lines both ways; logs never hold a text or a key.
import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: bridge

    required property var config
    // elyd's "local only", or null while elyd has not said: before its first answer, after it left the bus, or with the bridge not running.
    property var localOnly: null
    // elyd's current intent as {id, created, title}, or null when there is none or elyd cannot say.
    property var intent: null
    property int nextTag: 0
    // The tag of the last draft elyd has not answered, -1 without one.
    property int drafting: -1

    signal started(int tag, string request)
    signal refused(int tag, string error)
    signal delta(string request, string text)
    signal done(string request, string route)
    signal failed(string request, string error)
    // elyd ended nothing on cancel: error is its name, NotFound for a turn that had already ended.
    signal cancelRefused(string request, string error)
    // elyd left the bus or the bridge ended: no turn in progress will end with a signal.
    signal lost
    // Each time the bridge says the current intent, also when it is unchanged; and when the bridge can no longer say.
    signal intentTold
    // elyd did not change local only: error is its name, held the value elyd now holds or null when it cannot say.
    signal localOnlyRefused(string error, var held)
    // elyd asks the user to confirm the permissions of a Skill's run and refuses it itself after seconds, and took no answer for request: error is its name (TASKS.md D63).
    signal confirmRequested(string request, string skill, string kind, var permissions, int seconds)
    signal answerRefused(string request, string error)
    // elyd wrote the user's reaction to a finished turn (docs/elyd.md section 3, Chat.Feedback), or did not: error is its name.
    signal feedbackTaken(string request, string kind)
    signal feedbackRefused(string request, string kind, string error)
    // What elyd made of a sentence about the settings: the patch as JSON, or the error's name with patch "".
    signal drafted(int tag, string patch, string error)

    // Starts a turn; started or refused follows with the returned tag. provider null is elyd's own chat model; credential null for a local provider; retry replaces the session's last turn.
    function start(session: string, text: string, provider: var, credential: var, retry: bool): int {
        const tag = nextTag++;
        if (!process.running) {
            console.warn(`ai-panel: start ${tag} refused, the bridge is not running`);
            Qt.callLater(() => bridge.refused(tag, "unavailable"));
            return tag;
        }
        const command = {
            tag,
            session,
            text
        };
        if (provider !== null)
            command.provider = provider;
        if (credential !== null)
            command.credential = credential;
        if (retry)
            command.retry = true;
        send({
            start: command
        });
        return tag;
    }

    function cancel(request: string): void {
        send({
            cancel: {
                request
            }
        });
    }

    function setLocalOnly(enabled: bool): void {
        if (!process.running) {
            console.warn("ai-panel: local only not set, the bridge is not running");
            Qt.callLater(() => bridge.localOnlyRefused("unavailable", null));
            return;
        }
        send({
            setLocalOnly: {
                enabled
            }
        });
    }

    function answer(request: string, allow: bool): void {
        if (!process.running) {
            console.warn(`ai-panel: answer to ${request} not sent, the bridge is not running`);
            Qt.callLater(() => bridge.answerRefused(request, "unavailable"));
            return;
        }
        send({
            answer: {
                request,
                allow
            }
        });
    }

    // kind is adopted or rejected.
    function feedback(request: string, kind: string): void {
        if (!process.running) {
            console.warn(`ai-panel: feedback on ${request} not sent, the bridge is not running`);
            Qt.callLater(() => bridge.feedbackRefused(request, kind, "unavailable"));
            return;
        }
        send({
            feedback: {
                request,
                signal: kind
            }
        });
    }

    // tag is the caller's; drafted follows with it.
    function draft(tag: int, text: string): void {
        if (!process.running) {
            console.warn(`ai-panel: draft ${tag} not sent, the bridge is not running`);
            Qt.callLater(() => bridge.drafted(tag, "", "unavailable"));
            return;
        }
        drafting = tag;
        send({
            draft: {
                tag,
                text
            }
        });
    }

    function endDraft(tag: int, patch: string, error: string): void {
        if (drafting === tag)
            drafting = -1;
        drafted(tag, patch, error);
    }

    function send(command: var): void {
        if (process.running)
            process.write(`${JSON.stringify(command)}\n`);
    }

    function read(line: string): void {
        const message = JSON.parse(line);
        if (message.started)
            started(message.started.tag, message.started.request);
        else if (message.refused)
            refused(message.refused.tag, message.refused.error);
        else if (message.delta)
            delta(message.delta.request, message.delta.text);
        else if (message.done)
            done(message.done.request, message.done.route);
        else if (message.failed)
            failed(message.failed.request, message.failed.error);
        else if (message.cancelRefused)
            cancelRefused(message.cancelRefused.request, message.cancelRefused.error);
        else if ("localOnly" in message)
            localOnly = message.localOnly;
        else if ("intent" in message) {
            intent = message.intent;
            intentTold();
        } else if (message.lost) {
            localOnly = null;
            intent = null;
            intentTold();
            lost();
        } else if (message.localOnlyRefused) {
            localOnly = message.localOnlyRefused.localOnly;
            localOnlyRefused(message.localOnlyRefused.error, localOnly);
        } else if (message.confirmRequested) {
            const asked = message.confirmRequested;
            confirmRequested(asked.request, asked.skill, asked.kind, asked.permissions, asked.seconds);
        } else if (message.answerRefused)
            answerRefused(message.answerRefused.request, message.answerRefused.error);
        else if (message.feedback)
            feedbackTaken(message.feedback.request, message.feedback.signal);
        else if (message.feedbackRefused)
            feedbackRefused(message.feedbackRefused.request, message.feedbackRefused.signal, message.feedbackRefused.error);
        else if (message.drafted)
            endDraft(message.drafted.tag, message.drafted.patch, "");
        else if (message.draftRefused)
            endDraft(message.draftRefused.tag, "", message.draftRefused.error);
        else
            console.error(`ai-panel: the bridge wrote a line of none of its kinds: ${Object.keys(message).join(",")}`);
    }

    Process {
        id: process

        command: [bridge.config.systemdRun, "--user", "--unit=ely-shell", "--pipe", "--quiet", "--collect", "--", bridge.config.bridge]
        running: bridge.config.providers.length > 0
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => bridge.read(line)
        }
        stderr: SplitParser {
            onRead: line => console.info(`ai-panel: ${line}`)
        }

        onExited: (exitCode, exitStatus) => console.error(`ai-panel: the bridge to elyd exited ${exitCode} (status ${exitStatus})`)
        // Quickshell reports a command that fails to start only by running turning false, without exited.
        onRunningChanged: {
            if (running)
                return;
            console.error("ai-panel: the bridge to elyd is not running");
            bridge.localOnly = null;
            bridge.intent = null;
            bridge.intentTold();
            bridge.lost();
            if (bridge.drafting !== -1)
                bridge.endDraft(bridge.drafting, "", "unavailable");
        }
    }
}
