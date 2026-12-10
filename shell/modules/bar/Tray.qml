pragma ComponentBehavior: Bound

// The system tray of docs/design.md section 7: one StatusNotifierItem icon per program, top to bottom; nothing at all without programs.
import QtQuick
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import Ely.Generated

Column {
    id: tray

    readonly property list<SystemTrayItem> items: SystemTray.items.values

    // The pointer entered (on) or left an icon.
    signal pointed(Item icon, SystemTrayItem item, bool on)
    // An icon was right-clicked, for its menu.
    signal asked

    // Test reader: the programs' ids and their icons' places in screen-local logical pixels.
    function snapshot(): var {
        return items.map((item, index) => {
            const icon = icons.itemAt(index);
            const origin = icon.mapToItem(null, 0, 0);
            return {
                id: item.id,
                x: origin.x,
                y: origin.y,
                width: icon.width,
                height: icon.height
            };
        });
    }

    visible: items.length > 0
    spacing: Theme.space.sm

    Repeater {
        id: icons

        model: tray.items

        IconImage {
            id: icon

            required property SystemTrayItem modelData

            // A program's exit destroys its item before the Repeater removes this delegate (TASKS.md T27).
            source: modelData?.icon ?? ""
            implicitSize: Theme.size.icon.md

            HoverHandler {
                onHoveredChanged: tray.pointed(icon, icon.modelData, hovered)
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
                    tray.asked();
                }
            }
        }
    }
}
