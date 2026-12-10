pragma ComponentBehavior: Bound

// The frame and top bar on every screen (docs/design.md sections 2.8 and 7), and the bar IPC target.
import Quickshell
import Quickshell.Io
import Ely.Generated
import qs.state

Scope {
    id: root

    property bool shown: true

    IpcHandler {
        target: "bar"

        function toggle(): void {
            root.shown = !root.shown;
        }

        // Test reader: a JSON list with one entry per screen, see BarWindow.snapshot.
        function state(): string {
            return JSON.stringify(bars.instances.map(bar => bar.snapshot()));
        }

        // Test reader: PanelState.aiPanelOpen.
        function aiPanelOpen(): bool {
            return PanelState.aiPanelOpen;
        }

        // Test reader: PanelState.controlCenterOpen.
        function controlCenterOpen(): bool {
            return PanelState.controlCenterOpen;
        }
    }

    Variants {
        id: bars

        model: Quickshell.screens

        Scope {
            id: screenBar

            required property ShellScreen modelData

            function snapshot(): var {
                return Object.assign(window.snapshot(), {
                    popout: popout.snapshot()
                });
            }

            BarWindow {
                id: window

                modelData: screenBar.modelData
                shown: root.shown
            }

            Popout {
                id: popout

                modelData: screenBar.modelData
                bar: window
            }

            FrameWindow {
                modelData: screenBar.modelData
                edge: "left"
            }

            FrameWindow {
                modelData: screenBar.modelData
                edge: "right"
            }

            FrameWindow {
                modelData: screenBar.modelData
                edge: "bottom"
            }

            FrameZone {
                modelData: screenBar.modelData
                edge: "top"
                size: root.shown ? Theme.size.bar.height : Theme.size.frame.thickness
            }

            FrameZone {
                modelData: screenBar.modelData
                edge: "left"
                size: Theme.size.frame.thickness
            }

            FrameZone {
                modelData: screenBar.modelData
                edge: "right"
                size: Theme.size.frame.thickness
            }

            FrameZone {
                modelData: screenBar.modelData
                edge: "bottom"
                size: Theme.size.frame.thickness
            }
        }
    }
}
