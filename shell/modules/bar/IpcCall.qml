// Calls a function of another module's IPC target; its errors go to the log.
import QtQuick
import Quickshell.Io

Process {
    id: call

    required property string target
    required property string method

    function run(): void {
        if (running) {
            console.warn(`bar: ${target} ${method} is still running, click ignored`);
            return;
        }
        console.info(`bar: calling ${target} ${method}`);
        running = true;
    }

    // /proc/self/exe is this Quickshell binary, so the call reaches this shell through its own `ipc call`.
    command: ["/proc/self/exe", "ipc", "call", target, method]
    stderr: StdioCollector {
        onStreamFinished: {
            if (text !== "")
                console.error(`bar: ${call.target} ${call.method} failed: ${text}`);
        }
    }
    onExited: (code, status) => {
        if (code !== 0)
            console.error(`bar: ${call.target} ${call.method} exited with ${code}`);
    }
}
