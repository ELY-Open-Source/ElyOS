pragma Singleton

// Written only by ai-panel (docs/design.md section 2.1).
import Quickshell

Singleton {
    property string mode: "none"
    property bool busy: false
    property bool unseenError: false

    // What came of a PanelState.settingsDraftRequested: the patch as JSON, or the error's name with patch "".
    signal settingsDrafted(int tag, string patch, string error)
}
