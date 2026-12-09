pragma Singleton

// Written only by ai-panel (docs/design.md section 2.1).
import Quickshell

Singleton {
    property string mode: "none"
    property bool busy: false
    property bool unseenError: false
    // The selected provider's name and model, as the ai-panel title bar shows them (docs/design.md section 11).
    property string provider: ""
    property string model: ""
}
