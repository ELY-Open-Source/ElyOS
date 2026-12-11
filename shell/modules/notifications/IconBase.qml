// The round icon base of a bubble or history group (docs/design.md section 9): the image cropped to the circle, else the app icon, else the notifications glyph; critical is color.danger with the error glyph.
import QtQuick
import Quickshell.Widgets
import Ely.Generated

ClippingRectangle {
    id: root

    // An image source, already checked by NotificationStore.iconSource; "" for none.
    required property string appIcon
    required property string image
    required property bool critical
    readonly property bool imageShown: picture.visible && picture.status === Image.Ready

    implicitWidth: Theme.size.notification.image
    implicitHeight: Theme.size.notification.image
    radius: Theme.radius.full
    color: critical ? Theme.color.danger : Theme.color.focusSubtle

    Image {
        id: picture

        anchors.fill: parent
        visible: !root.critical && root.image !== ""
        source: visible ? root.image : ""
        fillMode: Image.PreserveAspectCrop
        sourceSize.width: root.width
        sourceSize.height: root.height
    }

    IconImage {
        anchors.centerIn: parent
        visible: !root.critical && root.image === "" && root.appIcon !== ""
        source: visible ? root.appIcon : ""
        implicitSize: Theme.size.icon.md
    }

    Text {
        anchors.centerIn: parent
        visible: root.critical || (root.image === "" && root.appIcon === "")
        text: root.critical ? "error" : "notifications"
        color: root.critical ? Theme.color.onAccent : Theme.color.focus
        font.family: Theme.font.family.icon
        font.pixelSize: Theme.size.icon.md
    }
}
