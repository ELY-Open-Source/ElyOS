// Password checking for the lock screen (docs/design.md section 5): one PAM conversation per submit, and the caps lock state.
// The password lives only in the field and, between submit and PAM's prompt, in `pending`; it is never logged or put on a command line.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam

Scope {
    id: auth

    required property string pamService
    // "ready" (can submit), "verifying", or "unlocking" (accepted, fading out before the lock is released).
    property string phase: "ready"
    // A lock.* key shown on the hint line, or "" for none.
    property string messageKey: ""
    property string detail: ""
    property bool capsLock: false
    property var pending: null
    property string pamError: ""

    signal rejected
    signal accepted

    function submit(password: string): void {
        if (phase !== "ready" || password === "")
            return;
        phase = "verifying";
        messageKey = "";
        pamError = "";
        detail = "";
        if (pam.responseRequired) {
            pam.respond(password);
            return;
        }
        pending = password;
        if (!pam.active && !pam.start()) {
            pending = null;
            fail("lock.error.pam_unavailable", "PAM could not start");
        }
    }

    function fail(key: string, why: string): void {
        console.warn(`lock: authentication ended: ${key}${why !== "" ? `, ${why}` : ""}`);
        messageKey = key;
        detail = key === "lock.error.pam_unavailable" ? why : "";
        phase = "ready";
        rejected();
    }

    function dismiss(): void {
        messageKey = "";
        detail = "";
    }

    function reset(): void {
        if (pam.active)
            pam.abort();
        pending = null;
        phase = "ready";
        messageKey = "";
        detail = "";
    }

    function checkCapsLock(): void {
        if (!devices.running)
            devices.running = true;
    }

    PamContext {
        id: pam

        config: auth.pamService
        onResponseRequiredChanged: {
            if (responseRequired && auth.pending !== null) {
                const password = auth.pending;
                auth.pending = null;
                respond(password);
            }
        }
        onError: error => {
            auth.pamError = PamError.toString(error);
            console.error(`lock: PAM error: ${auth.pamError}`);
        }
        onCompleted: result => {
            auth.pending = null;
            if (result === PamResult.Success) {
                console.info("lock: authentication succeeded");
                auth.phase = "unlocking";
                auth.accepted();
            } else if (result === PamResult.Failed) {
                auth.fail("lock.error.auth_failed", "");
            } else if (result === PamResult.MaxTries) {
                auth.fail("lock.error.too_many", "");
            } else {
                auth.fail("lock.error.pam_unavailable", auth.pamError !== "" ? auth.pamError : pam.message);
            }
        }
    }

    // Hyprland reports each keyboard's caps lock; the main keyboard is the one typed on.
    Process {
        id: devices

        command: ["hyprctl", "-j", "devices"]
        stdout: StdioCollector {
            onStreamFinished: {
                const main = JSON.parse(text).keyboards.find(keyboard => keyboard.main);
                auth.capsLock = main?.capsLock ?? false;
            }
        }
        onExited: (code, status) => {
            if (code !== 0)
                console.error(`lock: hyprctl devices exited with ${code} (${status})`);
        }
    }
}
