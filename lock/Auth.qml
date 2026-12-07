// Password checking for the lock screen (docs/design.md section 5): one PAM conversation per submit answering one password prompt, and the caps lock state.
// The password lives only in the field and, between submit and PAM's prompt, in `pending`; it is never logged or put on a command line.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam

Scope {
    id: auth

    required property string pamService
    // An attempt without PAM's result after this long is abandoned.
    required property int timeoutSeconds
    // Ends what an abandoned attempt left running in the lock's cgroup (modules/nixos/ely-desktop/lock.nix).
    required property string reapCommand
    // Starts reapCommand only if it is executable, else exits 126 with the reason on stderr (modules/nixos/ely-desktop/lock.nix).
    required property string reapLauncher
    // reapCommand's exit code for "signalled what was left, not yet confirmed gone"; a run that failed or is not confirmed is retried after reapRetryFirstMs, doubled each time up to reapRetryMaxMs.
    required property int reapPendingCode
    required property int reapRetryFirstMs
    required property int reapRetryMaxMs
    // "ready" (can submit), "verifying", or "unlocking" (accepted, fading out before the lock is released).
    property string phase: "ready"
    // A lock.* key shown on the hint line, or "" for none.
    property string messageKey: ""
    property string detail: ""
    property bool capsLock: false
    property var pending: null
    property bool answered: false
    // PAM's own error message in this attempt, kept for {detail}: Quickshell clears pam.message before it reports the result.
    property string diagnostic: ""
    // Why the last attempt did not unlock (test reader): failed, max-tries, start-failed, second-prompt, timeout or pam-error.
    property string failure: ""
    // An abandoned attempt being cleaned up: the phase stays "verifying" until a cleanup run has confirmed nothing is left, so no new attempt starts beside it.
    property var ending: null
    property int reapRuns: 0
    property int reapFailures: 0
    property int reapDelay: 0
    // The last failure logged, so a failure that recurs unchanged is logged once.
    property string reapProblem: ""

    signal rejected
    signal accepted

    function submit(password: string): void {
        if (phase !== "ready" || password === "")
            return;
        phase = "verifying";
        messageKey = "";
        detail = "";
        diagnostic = "";
        failure = "";
        answered = false;
        reapRuns = 0;
        reapFailures = 0;
        pending = password;
        if (!pam.start()) {
            pending = null;
            fail("lock.error.pam_unavailable", "", "start-failed", `PAM service ${pamService} could not start`);
        }
    }

    // pamDetail is PAM's own diagnostic for the error bar; reason and why go only to the log.
    function fail(key: string, pamDetail: string, reason: string, why: string): void {
        console.warn(`lock: authentication ended: ${key}, ${reason}${why !== "" ? `: ${why}` : ""}`);
        failure = reason;
        messageKey = key;
        detail = pamDetail;
        phase = "ready";
        rejected();
    }

    function giveUp(reason: string, why: string): void {
        pending = null;
        ending = {
            reason: reason,
            why: why
        };
        if (pam.active)
            pam.abort();
        reapDelay = reapRetryFirstMs;
        reapProblem = "";
        startReap();
    }

    // Quickshell reports a process that cannot be started only by running turning false without started.
    function startReap(): void {
        reapRuns++;
        reap.began = false;
        reap.running = true;
    }

    // problem is "" for a run that signalled leftovers and only needs confirming.
    function retryReap(problem: string): void {
        if (problem !== "") {
            reapFailures++;
            if (problem !== reapProblem)
                console.error(`lock: cleaning up the abandoned attempt failed: ${problem}`);
            reapProblem = problem;
        }
        reapRetry.interval = reapDelay;
        reapRetry.restart();
        reapDelay = Math.min(reapDelay * 2, reapRetryMaxMs);
    }

    function dismiss(): void {
        messageKey = "";
        detail = "";
    }

    function checkCapsLock(): void {
        if (devices.running)
            return;
        devices.began = false;
        devices.running = true;
    }

    PamContext {
        id: pam

        config: auth.pamService
        // Every message of the conversation: the first required response gets the password, any later one ends the attempt.
        onPamMessage: {
            if (auth.ending !== null)
                return;
            // The text is for the card only.
            if (messageIsError) {
                auth.diagnostic = message;
                console.warn("lock: PAM sent an error message");
            }
            if (!responseRequired || auth.phase !== "verifying")
                return;
            if (auth.answered) {
                auth.giveUp("second-prompt", "PAM asked for a second response");
                return;
            }
            const password = auth.pending;
            auth.pending = null;
            auth.answered = true;
            respond(password);
        }
        onError: error => console.error(`lock: PAM error: ${PamError.toString(error)}`)
        onCompleted: result => {
            auth.pending = null;
            if (auth.phase !== "verifying" || auth.ending !== null)
                return;
            if (result === PamResult.Success) {
                console.info("lock: authentication succeeded");
                auth.phase = "unlocking";
                auth.accepted();
            } else if (result === PamResult.Failed) {
                auth.fail("lock.error.auth_failed", "", "failed", "");
            } else if (result === PamResult.MaxTries) {
                auth.fail("lock.error.too_many", "", "max-tries", "");
            } else {
                auth.fail("lock.error.pam_unavailable", auth.diagnostic, "pam-error", `PAM result ${result}`);
            }
        }
    }

    Timer {
        interval: auth.timeoutSeconds * 1000
        running: auth.phase === "verifying" && auth.ending === null
        onTriggered: auth.giveUp("timeout", `no result from PAM within ${auth.timeoutSeconds} s`)
    }

    Timer {
        id: reapRetry

        onTriggered: auth.startReap()
    }

    // pam_exec runs its program in a session of its own, which aborting the conversation leaves running.
    Process {
        id: reap

        property bool began: false

        command: [auth.reapLauncher, auth.reapCommand, String(Quickshell.processId)]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() !== "")
                    console.warn(`lock: ${text.trim()}`);
            }
        }
        stderr: StdioCollector {
            id: reapErrors
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                auth.retryReap(`cannot start ${auth.reapLauncher}`);
        }
        onExited: code => {
            const errors = reapErrors.text.trim().split("\n").join("; ");
            if (code === auth.reapPendingCode && errors === "") {
                auth.retryReap("");
                return;
            }
            if (code === 126) {
                auth.retryReap(errors);
                return;
            }
            if (code !== 0) {
                auth.retryReap(`${auth.reapCommand} exited with ${code}${errors !== "" ? `: ${errors}` : ""}`);
                return;
            }
            console.info(`lock: the abandoned attempt is cleaned up after ${auth.reapRuns} runs, ${auth.reapFailures} failed`);
            const ended = auth.ending;
            auth.ending = null;
            auth.fail("lock.error.pam_unavailable", "", ended.reason, ended.why);
        }
    }

    // Hyprland reports each keyboard's caps lock; the main keyboard is the one typed on.
    Process {
        id: devices

        property bool began: false

        command: ["hyprctl", "-j", "devices"]
        stdout: StdioCollector {
            onStreamFinished: {
                const main = JSON.parse(text).keyboards.find(keyboard => keyboard.main);
                auth.capsLock = main?.capsLock ?? false;
            }
        }
        onStarted: began = true
        onRunningChanged: {
            if (!running && !began)
                console.error("lock: cannot start hyprctl devices");
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl devices exited with ${code} (${status})`);
        }
    }
}
