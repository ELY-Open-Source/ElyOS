// An application's icon by its app id (docs/design.md section 1.9); with a tint it is drawn in that one colour.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Widgets

Item {
    id: icon

    required property string appId
    property color tint: "transparent"
    property real implicitSize: 0

    implicitWidth: implicitSize
    implicitHeight: implicitSize

    IconImage {
        id: image

        anchors.fill: parent
        visible: icon.tint.a === 0
        source: Quickshell.iconPath(DesktopEntries.heuristicLookup(icon.appId)?.icon ?? icon.appId, "application-x-executable")
    }

    MultiEffect {
        anchors.fill: parent
        visible: icon.tint.a > 0
        source: image
        brightness: 1
        colorization: 1
        colorizationColor: icon.tint
    }
}
