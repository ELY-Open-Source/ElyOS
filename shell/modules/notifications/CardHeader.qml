// The header row of a bubble or history entry: app icon (when there is one), app name, a dot, the time, and the close button.
import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import Ely.Generated
import qs

RowLayout {
    id: root

    required property string appName
    // An image source, already checked by NotificationStore.iconSource; "" for none.
    required property string appIcon
    required property real time
    // The close button's opacity; it takes clicks whenever the header is shown.
    property real closeOpacity: 1
    // The close button takes keyboard focus (history entries); bubbles never take it.
    property bool focusable: false
    readonly property string appText: app.text
    readonly property string iconUrl: root.appIcon
    readonly property string tooltipText: tooltip.showing ? tooltip.text : ""

    signal closeClicked

    spacing: Theme.space.xs

    IconImage {
        id: icon

        visible: root.appIcon !== ""
        source: root.appIcon
        implicitSize: Theme.size.icon.sm
    }

    Text {
        id: app

        Layout.maximumWidth: implicitWidth
        Layout.fillWidth: true
        text: NotificationStore.appLabel(root.appName)
        elide: Text.ElideRight
        textFormat: Text.PlainText
        color: Theme.color.fgSubtle
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.xs
    }

    Rectangle {
        implicitWidth: Theme.space.xxs
        implicitHeight: Theme.space.xxs
        radius: Theme.radius.full
        color: Theme.color.fgSubtle
    }

    Text {
        text: NotificationStore.ago(root.time)
        textFormat: Text.PlainText
        color: Theme.color.fgSubtle
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.xs
        font.features: {
            "tnum": 1
        }
    }

    Item {
        Layout.fillWidth: true
    }

    Item {
        id: close

        objectName: "close"
        implicitWidth: Theme.size.icon.md
        implicitHeight: Theme.size.icon.md
        opacity: root.closeOpacity
        activeFocusOnTab: root.focusable
        Accessible.role: Accessible.Button
        Accessible.name: Strings.text("notifications.close")
        Keys.onSpacePressed: root.closeClicked()
        Keys.onReturnPressed: root.closeClicked()
        Keys.onEnterPressed: root.closeClicked()

        FocusRing {
            shown: close.activeFocus
        }

        Rectangle {
            anchors.fill: parent
            radius: Theme.radius.md
            color: Theme.color.hover
            opacity: closeArea.containsMouse ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.motion.duration.fast
                }
            }
        }

        Text {
            anchors.centerIn: parent
            text: "close"
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.icon
            font.pixelSize: Theme.size.icon.sm
        }

        MouseArea {
            id: closeArea

            anchors.fill: parent
            hoverEnabled: true
            onClicked: root.closeClicked()
        }

        Tooltip {
            id: tooltip

            x: -width - Theme.space.xs
            anchors.verticalCenter: parent.verticalCenter
            z: 1
            text: Strings.text("notifications.close")
            hovered: closeArea.containsMouse
        }
    }
}
