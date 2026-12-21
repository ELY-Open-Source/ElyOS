// Plays event sounds of the system's sound theme (docs/design.md section 1.11), one at a time: a request while one plays is dropped.
import Quickshell.Io

Process {
    id: root

    // Who plays, for the log.
    required property string player
    // Quickshell reports a process that cannot be started only by running turning false without started.
    property bool began: false

    function playEvent(name: string): void {
        start(`--id=${name}`);
    }

    function playFile(path: string): void {
        start(`--file=${path}`);
    }

    function start(source: string): void {
        if (running) {
            console.info(`${player}: a sound is playing, ${source} dropped`);
            return;
        }
        began = false;
        command = ["canberra-gtk-play", source];
        running = true;
    }

    stderr: StdioCollector {
        id: errors
    }
    onStarted: began = true
    onRunningChanged: {
        if (!running && !began)
            console.error(`${player}: cannot start ${command[0]}`);
    }
    onExited: code => {
        if (code === 0)
            console.info(`${player}: played ${command[1]}`);
        else
            console.error(`${player}: ${command.join(" ")} exited with ${code}: ${errors.text.trim()}`);
    }
}
