pragma ComponentBehavior: Bound

// The system tray of docs/design.md section 7: one StatusNotifierItem icon per program, left to right, the first `shown` of them and a more item for the rest; nothing at all without programs.
import QtQuick
import Quickshell.Services.SystemTray
import Ely.Generated

Row {
    id: tray

    readonly property list<SystemTrayItem> items: SystemTray.items.values
    // How many icons the bar has room for; the rest go into the more item's popout.
    property int shown: items.length
    readonly property bool folding: shown < items.length
    readonly property Item moreItem: more

    // The pointer entered (on) or left an icon.
    signal pointed(Item icon, SystemTrayItem item, bool on)
    // The pointer entered (on) or left the more item.
    signal pointedMore(Item icon, bool on)
    // An icon was right-clicked, for its menu, or the more item clicked, for its list.
    signal asked

    // Test reader: the programs' ids, whether each is folded into the more item, and their icons' places (the more item's for the folded) in screen-local logical pixels.
    function snapshot(): var {
        return items.map((item, index) => {
            const folded = index >= shown;
            const icon = folded ? more : icons.itemAt(index);
            const origin = icon.mapToItem(null, 0, 0);
            return {
                id: item.id,
                folded: folded,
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

        TrayIcon {
            required property int index

            visible: index < tray.shown
            onPointed: (icon, item, on) => tray.pointed(icon, item, on)
            onAsked: tray.asked()
        }
    }

    Icon {
        id: more

        visible: tray.folding
        glyph: "more_horiz"

        HoverHandler {
            onHoveredChanged: tray.pointedMore(more, hovered)
        }

        TapHandler {
            acceptedButtons: Qt.LeftButton
            onTapped: tray.asked()
        }
    }
}
