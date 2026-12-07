pragma Singleton

// controlCenterOpen is written only by control-center, aiPanelOpen only by ai-panel (docs/design.md section 2.1).
import Quickshell

Singleton {
    property bool controlCenterOpen: false
    property bool aiPanelOpen: false
}
