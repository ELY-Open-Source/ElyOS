pragma Singleton

// Written only by notifications (docs/design.md section 2.1); setDnd is the one cross-module write, used by the control center's DND tile.
import Quickshell

Singleton {
    property bool dnd: false
    property int unreadCount: 0

    function setDnd(on: bool): void {
        dnd = on;
    }
}
