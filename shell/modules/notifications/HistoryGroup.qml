pragma ComponentBehavior: Bound

// One app's card in NotificationHistory (docs/design.md section 9): round icon, app name, newest time and the count badge that expands the group; at most size.notification.groupPreview rows of title and body, each with a close button; a drag past motion.distance.dismissRatio removes the group.
import QtQuick
import QtQuick.Layouts
import Ely.Generated
import qs
import "../bar/pointer.mjs" as Pointer
import qs.components

Item {
    id: root

    required property string app
    // This app's history entries, newest first: key, appIcon, summary, body, critical, time.
    required property var entries
    // The list is scrolling, so every row's close button shows (2.10).
    property bool scrolling: false
    // The pointer in the window's coordinates when hover handlers see none (NotificationHistory.pointer).
    property point pointer: Qt.point(-1, -1)
    // NotificationHistory.shifts, so the hit tests run again when the layout moves under a still pointer.
    property int shifts: 0
    // Set by NotificationHistory while clearing all: the group fades out after this delay.
    property real fadeDelay: -1
    property bool expanded: false
    readonly property int visibleRows: rowRepeater.count
    readonly property string appText: appLabel.text
    readonly property string badgeText: countLabel.text
    readonly property real offset: card.x
    readonly property real cardOpacity: card.opacity
    readonly property bool dragging: gesture.dragging
    // The entries not queued for removal in NotificationStore.
    readonly property var staying: entries.filter(entry => !NotificationStore.pending(entry.key))
    // Every entry is on its way out, so the group's height closes with its rows.
    readonly property bool going: entries.length > 0 && staying.length === 0
    property real collapse: going ? 0 : 1

    function under(item: Item): bool {
        return Pointer.under(item, pointer, shifts + root.y + card.x);
    }

    objectName: "group"
    implicitHeight: card.height * collapse
    clip: going

    Behavior on collapse {
        NumberAnimation {
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
        }
    }

    // A group with an entry that stays is in place: one arriving while the others slide out brings the card back.
    onGoingChanged: {
        if (going || card.x === 0)
            return;
        console.info(`notifications: group ${JSON.stringify(app)} back in place from x ${card.x}: ${staying.length} staying, ${entries.length - staying.length} queued for removal`);
        slideOut.stop();
        snapBack.start();
    }

    onFadeDelayChanged: {
        if (fadeDelay >= 0)
            fade.start();
    }

    // A clear-all keeps entries that arrived during it, so a group still here when it ends shows again.
    Connections {
        target: NotificationStore

        function onClearingChanged(): void {
            if (NotificationStore.clearing)
                return;
            fade.stop();
            root.fadeDelay = -1;
            root.opacity = 1;
        }
    }

    SequentialAnimation {
        id: fade

        PauseAnimation {
            duration: Math.max(0, root.fadeDelay)
        }

        NumberAnimation {
            target: root
            property: "opacity"
            to: 0
            duration: Theme.motion.duration.base
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
        }
    }

    NumberAnimation {
        id: slideOut

        target: card
        property: "x"
        to: root.width
        duration: Theme.motion.duration.base
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
    }

    NumberAnimation {
        id: snapBack

        target: card
        property: "x"
        to: 0
        duration: Theme.motion.duration.base
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
    }

    Rectangle {
        id: card

        width: root.width
        height: header.height + rows.height + 2 * Theme.space.md + (rowRepeater.count > 0 ? Theme.space.sm : 0)
        radius: Theme.radius.xxl
        color: Theme.color.surface
        opacity: 1 - Math.max(0, x) / root.width

        MouseArea {
            id: gesture

            property real pressX: 0
            property bool dragging: false

            anchors.fill: parent
            enabled: !slideOut.running
            onPressed: mouse => {
                pressX = mapToItem(root, mouse.x, mouse.y).x;
                dragging = false;
            }
            onPositionChanged: mouse => {
                const distance = Math.max(0, mapToItem(root, mouse.x, mouse.y).x - pressX);
                if (!dragging && distance < Application.styleHints.startDragDistance)
                    return;
                dragging = true;
                card.x = distance;
            }
            onReleased: {
                if (dragging && card.x > root.width * Theme.motion.distance.dismissRatio) {
                    for (const entry of root.entries)
                        NotificationStore.removeHistory(entry.key);
                    slideOut.start();
                } else if (dragging)
                    snapBack.start();
                dragging = false;
            }
            onCanceled: {
                if (dragging && !slideOut.running)
                    snapBack.start();
                dragging = false;
            }
        }

        // The rows come before the header in the item tree, so Tab reaches their close buttons before the badge (docs/design.md section 9).
        Column {
            id: rows

            x: Theme.space.md
            y: Theme.space.md + header.height + Theme.space.sm
            width: card.width - 2 * Theme.space.md
            leftPadding: Theme.size.notification.image + Theme.space.md

            Repeater {
                id: rowRepeater

                model: root.expanded ? root.entries : root.entries.slice(0, Theme.size.notification.groupPreview)

                Item {
                    id: row

                    required property var modelData
                    property real reveal: NotificationStore.pending(modelData.key) ? 0 : 1

                    width: rows.width - rows.leftPadding
                    height: rowLayout.implicitHeight * reveal
                    opacity: reveal
                    clip: true

                    HoverHandler {
                        id: rowHover
                    }

                    Behavior on reveal {
                        NumberAnimation {
                            duration: Theme.motion.duration.base
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
                        }
                    }

                    RowLayout {
                        id: rowLayout

                        width: parent.width
                        spacing: Theme.space.sm

                        Text {
                            Layout.maximumWidth: rowLayout.width * 0.6
                            visible: text !== ""
                            text: row.modelData.summary
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.color.fg
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.md
                            font.weight: Theme.font.weight.medium
                        }

                        Text {
                            Layout.fillWidth: true
                            text: row.modelData.body
                            textFormat: Text.PlainText
                            maximumLineCount: 1
                            elide: Text.ElideRight
                            color: Theme.color.fgMuted
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.md
                        }

                        IconButton {
                            objectName: "close"
                            glyph: "close"
                            implicitWidth: Theme.size.icon.md
                            implicitHeight: Theme.size.icon.md
                            glyphSize: Theme.size.icon.sm
                            glyphColor: Theme.color.fgSubtle
                            cornerRadius: Theme.radius.full
                            tipSide: "left"
                            label: Strings.text("notifications.close")
                            focusable: true
                            dimDisabled: false
                            shown: rowHover.hovered || root.under(row) || root.scrolling
                            enabled: row.reveal === 1
                            onClicked: NotificationStore.removeHistory(row.modelData.key)
                        }
                    }
                }
            }
        }

        RowLayout {
            id: header

            x: Theme.space.md
            y: Theme.space.md
            width: card.width - 2 * Theme.space.md
            spacing: Theme.space.md

            IconBase {
                appIcon: root.entries[0]?.appIcon ?? ""
                image: ""
                critical: root.entries.some(entry => entry.critical)
            }

            Text {
                id: appLabel

                Layout.fillWidth: true
                text: NotificationStore.appLabel(root.app)
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
            }

            Text {
                text: root.entries.length > 0 ? NotificationStore.ago(root.entries[0].time) : ""
                textFormat: Text.PlainText
                color: Theme.color.fgSubtle
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
                font.features: {
                    "tnum": 1
                }
            }

            Rectangle {
                id: badge

                objectName: "expand"
                implicitWidth: badgeRow.implicitWidth + 2 * Theme.space.sm
                implicitHeight: Theme.size.control.badgeHeight
                radius: Theme.radius.full
                color: Theme.color.danger
                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: tooltip.text
                Keys.onSpacePressed: root.expanded = !root.expanded
                Keys.onReturnPressed: root.expanded = !root.expanded
                Keys.onEnterPressed: root.expanded = !root.expanded

                FocusRing {
                    shown: badge.activeFocus
                    cornerRadius: Theme.radius.full
                }

                Row {
                    id: badgeRow

                    anchors.centerIn: parent
                    spacing: Theme.space.xxs

                    Text {
                        id: countLabel

                        anchors.verticalCenter: parent.verticalCenter
                        text: root.going ? root.entries.length : root.staying.length
                        color: Theme.color.onAccent
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.sm
                        font.weight: Theme.font.weight.medium
                        font.features: {
                            "tnum": 1
                        }
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "expand_more"
                        rotation: root.expanded ? 180 : 0
                        color: Theme.color.onAccent
                        font.family: Theme.font.family.icon
                        font.pixelSize: Theme.size.icon.sm

                        Behavior on rotation {
                            NumberAnimation {
                                duration: Theme.motion.duration.slow
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
                            }
                        }
                    }
                }

                MouseArea {
                    id: badgeArea

                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.expanded = !root.expanded
                }

                Tooltip {
                    id: tooltip

                    x: -width - Theme.space.xs
                    anchors.verticalCenter: parent.verticalCenter
                    z: 1
                    text: Strings.text(root.expanded ? "notifications.collapse" : "notifications.expand")
                    hovered: badgeArea.containsMouse || root.under(badgeArea)
                }
            }
        }
    }
}
