// Another module's view shown in the popout (the ai-panel's chat, the control center): it holds the view while the view is its child, and hands the view the popout's room, the pointer and whether the popout rests at the view's size.
import QtQuick

PopoutContent {
    id: root

    required property Item view
    required property real maxHeight
    required property point pointer
    required property bool settled
    readonly property bool holds: view !== null && view.parent === slot
    readonly property Item holder: slot

    Item {
        id: slot

        implicitWidth: root.holds ? root.view.implicitWidth : 0
        implicitHeight: root.holds ? root.view.implicitHeight : 0

        Binding {
            target: root.view
            property: "maxHeight"
            value: root.maxHeight
            when: root.holds
        }

        Binding {
            target: root.view
            property: "pointer"
            value: root.pointer
            when: root.holds
        }

        Binding {
            target: root.view
            property: "settled"
            value: root.settled
            when: root.holds
        }
    }
}
