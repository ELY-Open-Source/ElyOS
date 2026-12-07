pragma ComponentBehavior: Bound

// One entry of NotificationHistory: header with close button, title, and at most 2 lines of body (docs/design.md section 9).
import QtQuick
import QtQuick.Layouts
import Ely.Generated

Rectangle {
    id: root

    required property int index
    required property int key
    required property string appName
    required property string appIcon
    required property string summary
    required property string body
    required property real time
    // Set by NotificationHistory while clearing all: the entry fades out after this delay.
    property real fadeDelay: -1

    implicitHeight: layout.implicitHeight + 2 * Theme.space.sm
    radius: Theme.radius.lg
    color: Theme.color.overlay

    onFadeDelayChanged: {
        if (fadeDelay >= 0)
            fade.start();
    }

    SequentialAnimation {
        id: fade

        PauseAnimation {
            duration: root.fadeDelay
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

    ColumnLayout {
        id: layout

        x: Theme.space.sm
        y: Theme.space.sm
        width: root.width - 2 * Theme.space.sm
        spacing: Theme.space.xxs

        CardHeader {
            Layout.fillWidth: true
            appName: root.appName
            appIcon: root.appIcon
            time: root.time
            focusable: true
            onCloseClicked: NotificationStore.removeHistory(root.key)
        }

        Text {
            Layout.fillWidth: true
            visible: text !== ""
            text: root.summary
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.color.fg
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
            font.weight: Theme.font.weight.medium
            lineHeight: Theme.font.lineHeight.tight
        }

        Text {
            // History entries show at most 2 lines of body (docs/design.md section 9).
            readonly property int lines: 2

            Layout.fillWidth: true
            visible: text !== ""
            text: root.body
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            maximumLineCount: lines
            elide: Text.ElideRight
            color: Theme.color.fgMuted
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
            lineHeight: Theme.font.lineHeight.normal
        }
    }
}
