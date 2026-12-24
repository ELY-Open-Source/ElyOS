pragma ComponentBehavior: Bound

// The wallpaper layer on every screen, and the background IPC target.
import QtQml
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs

Scope {
    id: root

    // What `background toggle` chose last; until then the drift runs only with a GPU (renderer below).
    property var chosen: null
    property bool software: false
    // A screen whose active workspace has a fullscreen window pauses on its own as well, and every screen while a lock screen runs.
    readonly property bool paused: chosen ?? software
    required property bool locked
    // The screens whose wallpaper has appeared (docs/design.md 2.6, item 5): the bar on each grows after it.
    property list<string> appearedScreens: []

    // Without a GPU the CPUs draw the drift and slow every program down: it stops once Mesa says that it renders in software (docs/design.md section 6).
    Process {
        id: renderer

        property bool launched: false

        running: true
        command: [Quickshell.env("ELY_EGLINFO"), "-B", "-p", "wayland"]
        stdout: StdioCollector {
            id: rendererOut
        }
        onStarted: launched = true
        // Quickshell reports a command that could not start only through running.
        onRunningChanged: {
            if (!running && !launched)
                console.error("background: eglinfo did not start, the wallpaper drifts whatever renders it");
        }
        onExited: exitCode => {
            if (exitCode !== 0) {
                console.error(`background: eglinfo exited with ${exitCode}, the wallpaper drifts whatever renders it`);
            } else if (/renderer: .*(llvmpipe|softpipe)/.test(rendererOut.text)) {
                console.info("background: no GPU renders, the wallpaper only drifts when asked to");
                root.software = true;
            }
        }
    }

    IpcHandler {
        target: "background"

        function toggle(): void {
            root.chosen = !root.paused;
        }

        // Test reader: the text of a strings/zh_CN.json key.
        function text(key: string): string {
            return Strings.text(key);
        }

        // Test reader: an ISO 8601 time formatted with a common.format.* key.
        function formatDate(iso: string, formatKey: string): string {
            return Strings.formatDate(new Date(iso), formatKey);
        }

        // Test reader: the names of the screens whose drift is paused, comma separated.
        function pausedScreens(): string {
            return screens.instances.filter(window => !window.drifting).map(window => window.screen.name).join(",");
        }

        // Test reader: the names of the screens whose wallpaper has not appeared yet, comma separated.
        function appearing(): string {
            return Quickshell.screens.map(screen => screen.name).filter(name => !root.appearedScreens.includes(name)).join(",");
        }

        // Test reader: a Theme value by dotted path, e.g. radius.xl.
        function token(path: string): string {
            return String(path.split(".").reduce((group, name) => group[name], Theme));
        }
    }

    Variants {
        id: screens

        model: Quickshell.screens

        PanelWindow {
            id: window

            required property ShellScreen modelData
            // The screen's name, kept for the destruction, when modelData is already null.
            property string screenName
            readonly property bool drifting: !root.paused && !root.locked && !(Hyprland.monitorFor(modelData)?.activeWorkspace?.hasFullscreen ?? false)

            screen: modelData
            WlrLayershell.layer: WlrLayer.Background
            WlrLayershell.namespace: "ely-background"
            exclusionMode: ExclusionMode.Ignore
            color: Theme.color.wallpaper.base
            // An empty mask passes every click through; keyboard focus stays at the default, None.
            mask: Region {}

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Wallpaper {
                anchors.fill: parent
                paused: !window.drifting
                onAppeared: {
                    console.info(`background: the wallpaper on ${window.modelData.name} has appeared`);
                    root.appearedScreens = [...root.appearedScreens, window.modelData.name];
                }
            }

            Component.onCompleted: screenName = modelData.name
            Component.onDestruction: root.appearedScreens = root.appearedScreens.filter(name => name !== screenName)
        }
    }
}
