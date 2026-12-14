pragma Singleton

// controlCenterOpen and controlView are written only by control-center, aiPanelOpen and aiView only by ai-panel, sessionOpen and sessionView only by session (docs/design.md section 2.1); the bar's popout shows the three views.
import QtQuick
import Quickshell

Singleton {
    property bool controlCenterOpen: false
    property bool aiPanelOpen: false
    property Item aiView: null
    property Item controlView: null
    property bool sessionOpen: false
    property Item sessionView: null

    // Requests from another module in this shell (the bar, the launcher); only the module that owns the state handles them.
    signal aiPanelToggleRequested
    signal aiPanelCloseRequested
    signal aiAskRequested(string text)
    signal controlCenterToggleRequested
    signal controlCenterCloseRequested
    signal sessionToggleRequested
    signal sessionCloseRequested
}
