pragma ComponentBehavior: Bound

// The month calendar of docs/design.md section 10: title with previous and next month buttons, "today" once another month is shown, both only on intent in the calendar (2.10), narrow weekday names from Monday and six weeks of days; flipping slides the days towards the flip.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs
import "../ai-panel" as AiPanel
import "../bar/format.mjs" as Format
import "../bar/pointer.mjs" as Pointer
import qs.components

FocusScope {
    id: root

    // The pointer in the window's coordinates, as for the tiles: hover handlers inside the bar's popout see no pointer.
    required property point pointer
    // Counts the moves of the layout under a still pointer (view.shifts), so the hit test runs again on them.
    required property int shifts
    // The page around it scrolls, which shows the buttons (2.10).
    required property bool scrolling
    readonly property bool pointed: under(root)
    // The control center's clock, to the minute.
    required property date now
    property int year: now.getFullYear()
    // 0–11, as Date counts months.
    property int month: now.getMonth()
    readonly property bool current: year === now.getFullYear() && month === now.getMonth()
    readonly property string title: Format.fill(Strings.text("control.calendar.title"), {
        year: year,
        month: month + 1
    })
    // The 42 days shown: from the Monday on or before the 1st.
    readonly property list<date> days: {
        const first = new Date(year, month, 1);
        const start = new Date(year, month, 1 - (first.getDay() + 6) % 7);
        return Array.from({
            length: 42
        }, (_, i) => new Date(start.getFullYear(), start.getMonth(), start.getDate() + i));
    }
    readonly property Item previousButton: previous
    readonly property Item nextButton: next
    readonly property Item todayButton: todayItem
    readonly property Item grid: dayGrid
    property int flipping: 0

    function flip(by: int): void {
        if (slide.running)
            slide.complete();
        flipping = by;
        slide.restart();
    }

    function show(year: int, month: int): void {
        const shown = new Date(year, month, 1);
        root.year = shown.getFullYear();
        root.month = shown.getMonth();
        console.info(`control-center: calendar shows ${root.year}-${root.month + 1}`);
    }

    function under(item: Item): bool {
        return item.enabled && Pointer.under(item, pointer, shifts);
    }

    // The day of a cell, as day.month.year; the test reader finds today by it.
    function key(day: date): string {
        return `${day.getDate()}.${day.getMonth() + 1}.${day.getFullYear()}`;
    }

    implicitWidth: 7 * Theme.size.controlCenter.calendarCell
    implicitHeight: column.implicitHeight
    Keys.onPressed: event => {
        if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
            flip(event.key === Qt.Key_PageUp ? -1 : 1);
            event.accepted = true;
        }
    }

    SequentialAnimation {
        id: slide

        ParallelAnimation {
            NumberAnimation {
                target: dayGrid
                property: "x"
                to: -root.flipping * Theme.motion.distance.slide
                duration: Theme.motion.duration.base / 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }

            NumberAnimation {
                target: dayGrid
                property: "opacity"
                to: 0
                duration: Theme.motion.duration.base / 2
            }
        }

        ScriptAction {
            script: root.show(root.year, root.month + root.flipping)
        }

        PropertyAction {
            target: dayGrid
            property: "x"
            value: root.flipping * Theme.motion.distance.slide
        }

        ParallelAnimation {
            NumberAnimation {
                target: dayGrid
                property: "x"
                to: 0
                duration: Theme.motion.duration.base / 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: dayGrid
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base / 2
            }
        }
    }

    ColumnLayout {
        id: column

        width: root.width
        spacing: Theme.space.xs

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.space.xs

            Text {
                Layout.leftMargin: Theme.space.xs
                text: root.title
                color: Theme.color.focus
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
                font.weight: Theme.font.weight.medium
                font.features: {
                    "tnum": 1
                }
            }

            AiPanel.Reveal {
                visible: !root.current
                area: root
                active: root.pointed || root.scrolling

                Text {
                    id: todayItem

                    objectName: "calendarToday"
                    text: Strings.text("control.calendar.today")
                    color: root.under(todayItem) || activeFocus ? Theme.color.fg : Theme.color.fgMuted
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: text
                    Keys.onSpacePressed: root.show(root.now.getFullYear(), root.now.getMonth())
                    Keys.onReturnPressed: root.show(root.now.getFullYear(), root.now.getMonth())

                    FocusRing {
                        shown: todayItem.activeFocus
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.show(root.now.getFullYear(), root.now.getMonth())
                    }
                }
            }

            Item {
                Layout.fillWidth: true
            }

            AiPanel.Reveal {
                area: root
                active: root.pointed || root.scrolling

                IconButton {
                    id: previous

                    objectName: "calendarPrevious"
                    implicitWidth: glyphSize + 2 * Theme.space.xs
                    implicitHeight: implicitWidth
                    cornerRadius: Theme.radius.full
                    tipSide: "center"
                    hovered: root.under(previous)
                    glyph: "chevron_left"
                    label: Strings.text("control.calendar.previous")
                    glyphColor: Theme.color.fgMuted
                    onClicked: root.flip(-1)
                }

                IconButton {
                    id: next

                    objectName: "calendarNext"
                    implicitWidth: glyphSize + 2 * Theme.space.xs
                    implicitHeight: implicitWidth
                    cornerRadius: Theme.radius.full
                    tipSide: "center"
                    hovered: root.under(next)
                    glyph: "chevron_right"
                    label: Strings.text("control.calendar.next")
                    glyphColor: Theme.color.fgMuted
                    onClicked: root.flip(1)
                }
            }
        }

        Row {
            Repeater {
                // Monday first; dayName counts from Sunday.
                model: [1, 2, 3, 4, 5, 6, 0]

                Text {
                    required property int modelData

                    width: Theme.size.controlCenter.calendarCell
                    horizontalAlignment: Text.AlignHCenter
                    text: Qt.locale("zh_CN").dayName(modelData, Locale.NarrowFormat)
                    color: Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }
            }
        }

        Item {
            Layout.fillWidth: true
            implicitHeight: dayGrid.height
            clip: true

            Grid {
                id: dayGrid

                columns: 7

                Repeater {
                    model: root.days

                    Item {
                        id: cell

                        required property date modelData
                        required property int index
                        readonly property bool inMonth: modelData.getMonth() === root.month
                        readonly property bool today: root.key(modelData) === root.key(root.now)
                        readonly property bool weekend: index % 7 >= 5

                        objectName: `day-${root.key(modelData)}`
                        width: Theme.size.controlCenter.calendarCell
                        height: Theme.size.controlCenter.calendarCell

                        Rectangle {
                            anchors.fill: parent
                            radius: Theme.radius.full
                            color: cell.today ? Theme.color.focus : Theme.color.hover
                            opacity: cell.today || root.under(cell) ? 1 : 0
                        }

                        Text {
                            anchors.centerIn: parent
                            text: cell.modelData.getDate()
                            color: cell.today ? Theme.color.onAccent : !cell.inMonth ? Theme.color.fgDisabled : cell.weekend ? Theme.color.fg : Theme.color.fgMuted
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.sm
                            font.weight: cell.weekend && cell.inMonth || cell.today ? Theme.font.weight.semibold : Theme.font.weight.regular
                            font.features: {
                                "tnum": 1
                            }
                        }
                    }
                }
            }
        }
    }
}
