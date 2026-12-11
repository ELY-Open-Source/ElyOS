pragma Singleton

// controlCenterOpen is written only by control-center, aiPanelOpen and aiView only by ai-panel (docs/design.md section 2.1); the bar's popout shows aiView.
import QtQuick
import Quickshell

Singleton {
    property bool controlCenterOpen: false
    property bool aiPanelOpen: false
    property Item aiView: null
}
