pragma ComponentBehavior: Bound

// The notification history for the control center to embed (docs/design.md sections 9 and 10): error bar when another daemon holds the bus name, title with "clear all", newest-first entries or the empty state.
// The list scrolls inside the component once it is taller than maxListHeight.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs

ColumnLayout {
    id: root

    // The tallest the entry list grows before it scrolls; the embedder sets it.
    property real maxListHeight: Infinity
    property bool clearing: false

    // The entries shown now fade out one after another, spaced by motion.duration.stagger for the first 7, then only they are removed: one arriving meanwhile stays.
    function clearAll(): void {
        if (clearing)
            return;
        clearing = true;
        cleared.keys = NotificationStore.beginClear();
        const staggered = 7;
        for (let i = 0; i < list.count; i++) {
            const entry = list.itemAtIndex(i) as HistoryEntry;
            if (entry)
                entry.fadeDelay = Math.min(i, staggered) * Theme.motion.duration.stagger;
        }
        cleared.interval = Math.min(cleared.keys.length - 1, staggered) * Theme.motion.duration.stagger + Theme.motion.duration.base;
        cleared.start();
    }

    spacing: Theme.space.sm

    Timer {
        id: cleared

        property list<int> keys: []

        onTriggered: {
            NotificationStore.clear(keys);
            root.clearing = false;
        }
    }

    Rectangle {
        Layout.fillWidth: true
        visible: NotificationStore.serviceTaken
        implicitHeight: errorLabel.implicitHeight + 2 * Theme.space.sm
        radius: Theme.radius.md
        color: Theme.color.dangerSubtle

        Text {
            id: errorLabel

            objectName: "errorText"
            x: Theme.space.md
            y: Theme.space.sm
            width: parent.width - 2 * Theme.space.md
            text: Strings.text("notifications.error.service_taken")
            wrapMode: Text.Wrap
            color: Theme.color.danger
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.sm
            lineHeight: Theme.font.lineHeight.normal
        }
    }

    RowLayout {
        Layout.fillWidth: true

        Text {
            Layout.fillWidth: true
            text: Strings.text("notifications.history.title")
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
            font.weight: Theme.font.weight.semibold
        }

        Item {
            id: clearButton

            objectName: "clearAll"
            visible: NotificationStore.history.count > 0
            implicitWidth: clearLabel.implicitWidth + 2 * Theme.space.sm
            implicitHeight: clearLabel.implicitHeight + 2 * Theme.space.xs
            activeFocusOnTab: true
            Accessible.role: Accessible.Button
            Accessible.name: clearLabel.text
            Keys.onSpacePressed: root.clearAll()
            Keys.onReturnPressed: root.clearAll()
            Keys.onEnterPressed: root.clearAll()

            FocusRing {
                shown: clearButton.activeFocus
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.radius.md
                color: Theme.color.hover
                opacity: clearArea.containsMouse ? 1 : 0

                Behavior on opacity {
                    NumberAnimation {
                        duration: Theme.motion.duration.fast
                    }
                }
            }

            Text {
                id: clearLabel

                anchors.centerIn: parent
                text: Strings.text("notifications.clear_all")
                color: Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
                font.weight: Theme.font.weight.medium
            }

            MouseArea {
                id: clearArea

                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.clearAll()
            }
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.topMargin: Theme.space.lg
        Layout.bottomMargin: Theme.space.lg
        visible: NotificationStore.history.count === 0
        spacing: Theme.space.sm

        Text {
            Layout.alignment: Qt.AlignHCenter
            text: "notifications_off"
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.lg
        }

        Text {
            Layout.alignment: Qt.AlignHCenter
            text: Strings.text("notifications.empty")
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
        }
    }

    ListView {
        id: list

        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(contentHeight, root.maxListHeight)
        visible: count > 0
        clip: true
        spacing: Theme.space.sm
        boundsBehavior: Flickable.StopAtBounds
        model: NotificationStore.history

        delegate: HistoryEntry {
            width: ListView.view.width
        }

        remove: Transition {
            NumberAnimation {
                property: "opacity"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }
        }

        displaced: Transition {
            NumberAnimation {
                property: "y"
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
            }
        }
    }
}
