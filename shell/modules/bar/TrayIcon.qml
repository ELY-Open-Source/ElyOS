// One tray program's icon (docs/design.md section 7): left click activates it, right click asks for its menu, hover reports it for the popout.
import QtQuick
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import Ely.Generated

IconImage {
    id: icon

    required property SystemTrayItem modelData

    signal pointed(Item icon, SystemTrayItem item, bool on)
    signal asked

    // A program's exit destroys its item before the Repeater removes this delegate (TASKS.md T27).
    source: icon.modelData === null ? "" : icon.modelData.icon
    implicitSize: Theme.size.icon.md

    HoverHandler {
        onHoveredChanged: icon.pointed(icon, icon.modelData, hovered)
    }

    TapHandler {
        acceptedButtons: Qt.LeftButton
        onTapped: {
            console.info(`bar: activating tray item ${icon.modelData.id}`);
            icon.modelData.activate();
        }
    }

    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: {
            console.info(`bar: tray item ${icon.modelData.id} asks for its menu`);
            icon.asked();
        }
    }
}
