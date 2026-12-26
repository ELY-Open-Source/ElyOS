pragma Singleton

// controlCenterOpen and controlView are written only by control-center, aiPanelOpen, aiView, confirmOpen and confirmView only by ai-panel, sessionOpen and sessionView only by session (docs/design.md section 2.1); the bar's popout shows the four views.
import QtQuick
import Quickshell

Singleton {
    property bool controlCenterOpen: false
    property bool aiPanelOpen: false
    property Item aiView: null
    property Item controlView: null
    property bool sessionOpen: false
    property Item sessionView: null
    property bool confirmOpen: false
    property Item confirmView: null

    // Requests from another module in this shell (the bar, the launcher); only the module that owns the state handles them.
    signal aiPanelToggleRequested
    signal aiPanelCloseRequested
    signal aiAskRequested(string text)
    // Asks elyd for the change of the settings text asks for; AiState.settingsDrafted answers with the tag.
    signal settingsDraftRequested(int tag, string text)
    signal controlCenterToggleRequested
    signal controlCenterCloseRequested
    signal sessionToggleRequested
    signal sessionCloseRequested
    // The weather item's popout on the focused screen, which the bar opens.
    signal weatherRequested
    // The popout left the confirmation popup: the request shown is denied (TASKS.md D63 (4)).
    signal confirmCloseRequested
}
