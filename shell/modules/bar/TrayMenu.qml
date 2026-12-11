pragma ComponentBehavior: Bound

// A tray program's DBusMenu (docs/design.md section 7 and 2.10): entries in a column; an entry with children opens them beside the menu after menuOpenDelay, or at once on a click or a key, and the safe triangle keeps them open.
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Widgets
import Ely.Generated
import "menu.mjs" as Menu

Item {
    id: menu

    required property QsMenuHandle handle
    // The popout's surface, where child menus are drawn; `mask` takes their input regions.
    required property Item sheet
    required property Region mask
    // The hover over the popout's whole surface, for the pointer's place in it.
    required property HoverHandler tracker
    // This menu's outline: the drawer for the first level, its card for the others.
    required property Item outline
    required property size screen
    // The scrolled view a child menu sits in; its entries outside it take no pointer.
    property Flickable view: null
    // Marks the first entry once the entries arrive, for a menu opened by a key.
    property bool pick: false
    // The side this menu's child menus go to first: the one this menu went to, so a deeper menu keeps going the same way.
    property bool toRight: true
    // The entry whose children are open, the one marked by the pointer or the keys, and the one waiting for menuOpenDelay.
    property int opened: -1
    property int selected: -1
    property int armed: -1
    // The entry whose child menu a key closed: the pointer resting on it does not open it again until it leaves.
    property int dismissed: -1
    // The open entry's text, for the log after the program changed its entries.
    property string openedText: ""
    // The safe triangle's apex: the pointer's place before its last move, while it may still be on its way to the child menu.
    property point apex
    property bool safe: false
    // The open child menu's most width and height, beside this menu without covering it (menu.mjs).
    property var room: ({
            width: 0,
            height: 0
        })
    property var spot: ({
            x: 0,
            y: 0,
            right: true
        })
    // When the waiting entry was reached and when the pointer left the open entry, the child menu and the triangle; and how long the last opening and closing took.
    property double armedAt: 0
    property double leftAt: 0
    // Whether the pointer was on the open entry, its child menus or the triangle when last settled: only leaving them starts the close delay.
    property bool within: false
    property double openedAfter: -1
    property double closedAfter: -1
    readonly property var entries: opener.children.values
    readonly property point pointer: tracker.hovered ? tracker.point.position : Qt.point(-1, -1)
    readonly property TrayMenu child: opened < 0 ? null : childLoader.item as TrayMenu
    // The lowest screen row an open child menu at any depth reaches, for the popout's surface.
    readonly property real lowest: opened < 0 ? 0 : Math.max(card.y + card.height, child?.lowest ?? 0)
    // The right end of the open child menus, for the surface's width.

    // An entry without children was run.
    signal chosen
    // An entry here or in a child menu was clicked.
    signal tapped
    // A card of this menu's open child menus moved or changed size, which may take it from under or bring it under a still pointer.
    signal reshaped

    // Test reader: the entries and the open child menus, in the popout surface's pixels.
    function snapshot(): var {
        return {
            entries: entries.map((entry, index) => {
                const row = rows.itemAt(index);
                const at = row.mapToItem(null, 0, 0);
                return {
                    text: entry.text,
                    separator: entry.isSeparator,
                    enabled: entry.enabled,
                    children: entry.hasChildren,
                    x: at.x,
                    y: at.y,
                    width: row.width,
                    height: row.height
                };
            }),
            opened: opened,
            selected: selected,
            openedAfter: openedAfter,
            closedAfter: closedAfter,
            card: {
                x: card.x,
                y: card.y,
                width: card.width,
                height: card.height
            },
            child: child === null ? null : child.snapshot()
        };
    }

    function usable(index: int): bool {
        return index >= 0 && index < entries.length && !entries[index].isSeparator && entries[index].enabled;
    }

    // The waiting entry is still under the pointer and still opens children: the pointer, a scroll or the program may have changed that since it was reached.
    function ready(): bool {
        return armed >= 0 && entryAt(pointer) === armed && usable(armed) && entries[armed].hasChildren;
    }

    function entryAt(point: point): int {
        if (view !== null && !view.contains(view.mapFromItem(null, point.x, point.y)))
            return -1;
        for (let index = 0; index < entries.length; index++) {
            const row = rows.itemAt(index);
            if (row !== null && row.contains(row.mapFromItem(null, point.x, point.y)))
                return index;
        }
        return -1;
    }

    // Whether the point is on this menu's open child menus.
    function holds(point: point): bool {
        return opened >= 0 && (card.contains(card.mapFromItem(null, point.x, point.y)) || (child !== null && child.holds(point)));
    }

    // Whether ms have passed since `since`; if not, the timer waits the rest, as a coarse Qt timer can fire up to 5% early.
    function due(timer: Timer, since: double, ms: int): bool {
        const rest = ms - (Date.now() - since);
        if (rest <= 0)
            return true;
        timer.interval = rest;
        timer.restart();
        return false;
    }

    // The only test of where the pointer is for the close delay: on the open entry, its child menus or the safe triangle.
    function inside(): bool {
        return tracker.hovered && (entryAt(pointer) === opened || holds(pointer) || (safe && Menu.inSafeTriangle(pointer, apex, Menu.nearSide(card, spot.right))));
    }

    // The only place the close delay starts or stops (menu.mjs leftSince); every change that can move the pointer, the open entry or a child menu's card calls it.
    function settle(): void {
        if (opened < 0)
            return;
        const now = inside();
        if (now && leftAt > 0)
            console.info(`bar: tray menu keeping ${openedText} open, the pointer is back on it ${Date.now() - leftAt} ms after it left`);
        leftAt = Menu.leftSince(leftAt, within, now, Date.now());
        within = now;
        if (leftAt === 0)
            closing.stop();
        else if (!closing.running)
            due(closing, leftAt, Theme.motion.duration.menuCloseDelay);
    }

    function track(): void {
        const over = entryAt(pointer);
        if (over !== dismissed)
            dismissed = -1;
        if (opened >= 0) {
            // The triangle belongs to the pointer's moves: only here do apex and safe change.
            let held = false;
            if (over === opened) {
                apex = pointer;
                safe = true;
            } else if (holds(pointer)) {
                safe = false;
                held = true;
            } else if (safe && Menu.inSafeTriangle(pointer, apex, Menu.nearSide(card, spot.right))) {
                apex = pointer;
                held = true;
            } else
                safe = false;
            settle();
            if (held) {
                waiting.stop();
                armed = -1;
                return;
            }
        }
        if (usable(over))
            selected = over;
        else if (over < 0)
            selected = opened;
        if (usable(over) && entries[over].hasChildren && over !== opened && over !== dismissed) {
            if (armed !== over) {
                armed = over;
                armedAt = Date.now();
                due(waiting, armedAt, Theme.motion.duration.menuOpenDelay);
            }
        } else {
            armed = -1;
            waiting.stop();
        }
    }

    function open(index: int, how: string): void {
        armed = -1;
        waiting.stop();
        if (opened === index)
            return;
        shut(0);
        openedAfter = how === "hover" ? Date.now() - armedAt : 0;
        console.info(`bar: tray menu opening ${entries[index].text} ${how === "hover" ? `${openedAfter} ms after the pointer reached it` : `on a ${how}`}`);
        opened = index;
        openedText = entries[index].text;
        selected = index;
        apex = pointer;
        safe = true;
        within = inside();
        // The card is reused: a new child menu starts at its top, not at the last one's scroll.
        scroller.contentY = 0;
        childLoader.setSource("TrayMenu.qml", {
            handle: entries[index],
            sheet: sheet,
            mask: mask,
            tracker: tracker,
            outline: card,
            screen: screen,
            view: scroller,
            pick: how === "key"
        });
        Qt.callLater(place);
    }

    // after: ms since the pointer left, for a close by menuCloseDelay; 0 for any other close.
    function shut(after: real): void {
        closing.stop();
        if (opened < 0)
            return;
        closedAfter = after;
        console.info(`bar: tray menu closing ${openedText}${after > 0 ? ` ${after} ms after the pointer left it` : ""}`);
        opened = -1;
        leftAt = 0;
        within = false;
        safe = false;
        childLoader.source = "";
    }

    function reset(): void {
        shut(0);
        armed = -1;
        dismissed = -1;
        waiting.stop();
        selected = -1;
    }

    function run(index: int, how: string): void {
        const entry = entries[index];
        if (entry.hasChildren) {
            open(index, how);
            return;
        }
        console.info(`bar: tray menu running ${entry.text}`);
        entry.triggered();
        chosen();
    }

    function step(by: int): void {
        let index = selected < 0 ? (by > 0 ? -1 : entries.length) : selected;
        for (let n = 0; n < entries.length; n++) {
            index = ((index + by) % entries.length + entries.length) % entries.length;
            if (usable(index)) {
                selected = index;
                return;
            }
        }
    }

    // ↑ and ↓ move, → and Enter open the marked entry's children or run it, ← and Esc close the deepest child menu; true when the key was used.
    function press(key: int): bool {
        if (opened >= 0) {
            if (child !== null && child.press(key))
                return true;
            if (key !== Qt.Key_Left && key !== Qt.Key_Escape)
                return false;
            const back = opened;
            shut(0);
            selected = back;
            dismissed = entryAt(pointer) === back ? back : -1;
            return true;
        }
        if (key === Qt.Key_Up || key === Qt.Key_Down) {
            step(key === Qt.Key_Down ? 1 : -1);
            return true;
        }
        if (key === Qt.Key_Right || key === Qt.Key_Return || key === Qt.Key_Enter) {
            if (usable(selected) && (key !== Qt.Key_Right || entries[selected].hasChildren))
                run(selected, "key");
            return true;
        }
        return false;
    }

    // Beside this menu with its top level with the open entry's (menu.mjs).
    function place(): void {
        if (opened < 0)
            return;
        const at = outline.mapToItem(null, 0, 0);
        const parent = {
            x: at.x,
            y: at.y,
            width: outline.width,
            height: outline.height
        };
        room = Menu.room(parent, {
            width: screen.width,
            height: screen.height
        });
        const row = rows.itemAt(opened);
        spot = Menu.flyout(parent, row.mapToItem(null, 0, 0).y - card.pad, {
            width: card.width,
            height: card.height
        }, {
            width: screen.width,
            height: screen.height
        }, toRight);
    }

    function cardMoved(): void {
        Qt.callLater(settle);
        reshaped();
    }

    onToRightChanged: Qt.callLater(place)
    onScreenChanged: {
        Qt.callLater(place);
        Qt.callLater(settle);
    }
    onPointerChanged: track()
    onHandleChanged: reset()
    // The program changed its entries: indexes may point at others now, so the open child menu goes unless its entry is still there, and the hover starts over.
    onEntriesChanged: {
        console.info(`bar: tray menu entries changed, ${entries.length} now`);
        if (opened >= 0 && entries[opened] !== child?.handle)
            shut(0);
        armed = -1;
        dismissed = -1;
        waiting.stop();
        if (!usable(selected))
            selected = -1;
        if (pick && selected < 0)
            step(1);
        if (tracker.hovered)
            track();
    }
    function reveal(): void {
        const row = rows.itemAt(selected);
        if (view === null || row === null || view.height <= 0)
            return;
        view.contentY = Math.max(Math.min(view.contentY, row.y), row.y + row.height - view.height);
    }

    // Keeps the marked entry in the scrolled view; a menu opened by a key marks its first entry before its rows and card have a size, so each row's placing and the view's sizing try again.
    onSelectedChanged: reveal()
    // Entries the opener already holds arrive before this, without a change.
    Component.onCompleted: {
        mask.regions.push(region);
        if (pick && selected < 0)
            step(1);
    }
    // An input region left at its last place would keep taking the pointer until the next change.
    Component.onDestruction: region.item = null
    implicitWidth: column.implicitWidth
    implicitHeight: column.implicitHeight

    QsMenuOpener {
        id: opener

        menu: menu.handle
    }

    Timer {
        id: waiting

        // Another entry's children wait for the open ones to close.
        onTriggered: {
            if (!menu.due(waiting, menu.armedAt, Theme.motion.duration.menuOpenDelay) || closing.running)
                return;
            if (menu.ready()) {
                menu.open(menu.armed, "hover");
                return;
            }
            console.info(`bar: tray menu not opening entry ${menu.armed}, it is no longer under the pointer or usable`);
            menu.armed = -1;
        }
    }

    Timer {
        id: closing

        onTriggered: {
            menu.settle();
            if (!Menu.closes(menu.leftAt, Date.now(), Theme.motion.duration.menuCloseDelay))
                return;
            menu.shut(Date.now() - menu.leftAt);
            if (!waiting.running && menu.ready())
                menu.open(menu.armed, "hover");
        }
    }

    Connections {
        target: menu.outline

        function onXChanged(): void {
            Qt.callLater(menu.place);
        }

        function onYChanged(): void {
            Qt.callLater(menu.place);
        }

        function onWidthChanged(): void {
            Qt.callLater(menu.place);
        }
    }

    Connections {
        target: menu.view

        function onHeightChanged(): void {
            menu.reveal();
        }

        // A scroll by the wheel or a drag moves the entries under a still pointer, which is no move toward the child menu; one from reveal() leaves the keys' mark.
        function onContentYChanged(): void {
            Qt.callLater(menu.place);
            Qt.callLater(menu.settle);
            if (!menu.view.moving || !menu.tracker.hovered)
                return;
            menu.safe = false;
            menu.track();
        }
    }

    Connections {
        target: menu.child

        function onChosen(): void {
            menu.chosen();
        }

        function onTapped(): void {
            menu.tapped();
        }

        function onReshaped(): void {
            Qt.callLater(menu.settle);
            menu.reshaped();
        }
    }

    ColumnLayout {
        id: column

        width: menu.width
        spacing: 0

        Repeater {
            id: rows

            model: opener.children
            // The first row is placed when it is made, with no later move to try reveal() again.
            onItemAdded: index => {
                if (index === menu.selected)
                    menu.reveal();
            }

            Item {
                id: row

                required property QsMenuEntry modelData
                required property int index

                Layout.fillWidth: true
                implicitWidth: modelData.isSeparator ? 0 : line.implicitWidth + 2 * Theme.space.sm
                implicitHeight: modelData.isSeparator ? Theme.border.width.hairline + 2 * Theme.space.xs : line.implicitHeight + 2 * Theme.space.sm
                opacity: modelData.enabled ? 1 : Theme.opacity.disabled
                onYChanged: {
                    if (row.index === menu.selected)
                        menu.reveal();
                    if (row.index === menu.opened)
                        Qt.callLater(menu.settle);
                }
                onHeightChanged: {
                    if (row.index === menu.selected)
                        menu.reveal();
                    if (row.index === menu.opened)
                        Qt.callLater(menu.settle);
                }

                Rectangle {
                    visible: row.modelData.isSeparator
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: Theme.border.width.hairline
                    color: Theme.color.border
                }

                Rectangle {
                    anchors.fill: parent
                    visible: !row.modelData.isSeparator && (menu.selected === row.index || menu.opened === row.index)
                    radius: Theme.radius.lg
                    color: Theme.color.hover
                }

                RowLayout {
                    id: line

                    visible: !row.modelData.isSeparator
                    x: Theme.space.sm
                    width: parent.width - 2 * Theme.space.sm
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.space.sm

                    Icon {
                        visible: row.modelData.buttonType !== QsMenuButtonType.None
                        glyph: row.modelData.buttonType === QsMenuButtonType.RadioButton ? (row.modelData.checkState === Qt.Checked ? "radio_button_checked" : "radio_button_unchecked") : (row.modelData.checkState === Qt.Checked ? "check_box" : "check_box_outline_blank")
                    }

                    IconImage {
                        visible: row.modelData.icon !== ""
                        source: row.modelData.icon
                        implicitSize: Theme.size.icon.md
                    }

                    Text {
                        Layout.fillWidth: true
                        text: row.modelData.text
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                    }

                    Icon {
                        visible: row.modelData.hasChildren
                        glyph: "chevron_right"
                        color: Theme.color.fgMuted
                    }
                }

                TapHandler {
                    enabled: !row.modelData.isSeparator && row.modelData.enabled
                    acceptedButtons: Qt.LeftButton
                    onTapped: {
                        menu.tapped();
                        menu.run(row.index, "click");
                    }
                }
            }
        }
    }

    // The open child menu: a small drawer (color.bg, radius.xxl) with shadow.floating, on the popout's surface; no larger than its room, it scrolls and elides past that.
    Item {
        id: card

        readonly property real pad: Theme.space.sm

        parent: menu.sheet
        x: menu.spot.x
        y: menu.spot.y
        width: childLoader.item === null ? 0 : Math.min(childLoader.item.implicitWidth + 2 * pad, menu.room.width)
        height: childLoader.item === null ? 0 : Math.min(childLoader.item.implicitHeight + 2 * pad, menu.room.height)
        visible: menu.opened >= 0
        onXChanged: menu.cardMoved()
        onYChanged: menu.cardMoved()
        onWidthChanged: {
            Qt.callLater(menu.place);
            menu.cardMoved();
        }
        onHeightChanged: {
            Qt.callLater(menu.place);
            menu.cardMoved();
        }

        Repeater {
            model: Theme.shadow.floating

            RectangularShadow {
                required property var modelData

                anchors.fill: parent
                radius: Theme.radius.xxl
                offset.x: modelData.x
                offset.y: modelData.y
                blur: modelData.blur
                color: Qt.alpha(Theme.color.shadow, modelData.opacity)
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: Theme.radius.xxl
            color: Theme.color.bg
        }

        Flickable {
            id: scroller

            x: card.pad
            y: card.pad
            width: card.width - 2 * card.pad
            height: card.height - 2 * card.pad
            contentWidth: width
            contentHeight: childLoader.item?.implicitHeight ?? 0
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            Loader {
                id: childLoader

                width: scroller.width
                // Bound, not copied: the side is known only once place() has run for this child menu, and the screen may change while it is open.
                onLoaded: {
                    const child = item as TrayMenu;
                    child.toRight = Qt.binding(() => menu.spot.right);
                    child.screen = Qt.binding(() => menu.screen);
                }
            }
        }
    }

    Region {
        id: region

        item: card
    }
}
