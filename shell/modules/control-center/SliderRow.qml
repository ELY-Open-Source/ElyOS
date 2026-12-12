pragma ComponentBehavior: Bound

// A slider row of docs/design.md sections 2.5 and 10: icon, slider, value text. Dragging or clicking the track sets the value as it moves; Left/Right and the wheel step it by 5%.
// The thumb follows the pointer while dragged and glides to a value that changes from outside.
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Ely.Generated
import qs
import qs.modules.notifications
import "slider.mjs" as Slider
import "../bar/wheel.mjs" as Wheel

RowLayout {
    id: root

    // "" for none (the media page's seek slider).
    required property string glyph
    // The screen reader name of the slider.
    required property string label
    required property bool available
    // The current value in percent, from the device.
    required property real value
    property bool muted: false
    // Replaces the percent in the value text, e.g. control.volume.muted.
    property string valueOverride: ""
    // The icon is a button (the volume row's mute toggle).
    property bool iconClickable: false
    // Every text the value position can show, so its width stays put.
    property list<string> valueTexts: []
    // Ends the drag of the press under way: the slider shows the value again and moves nothing until released (the media page's track changed).
    property bool stopped: false
    readonly property bool pressed: area.pressed
    readonly property bool dragging: area.pressed && !stopped
    readonly property real dragValue: area.dragValue
    readonly property real shown: !available ? 0 : dragging ? dragValue : value
    readonly property string valueText: valueOverride !== "" ? valueOverride : Strings.text("common.percent").replace("{value}", () => Math.round(shown))
    readonly property Item track: trackBar
    readonly property Item thumb: thumbItem
    readonly property Item fill: fillBar
    readonly property Item icon: iconText

    signal moved(real percent)
    signal iconClicked

    spacing: Theme.space.sm
    implicitHeight: Theme.size.control.height

    Text {
        id: iconText

        visible: root.glyph !== ""
        text: root.glyph
        color: Theme.color.fg
        opacity: root.available ? 1 : Theme.opacity.disabled
        font.family: Theme.font.family.icon
        font.pixelSize: Theme.size.icon.md

        MouseArea {
            anchors.fill: parent
            enabled: root.iconClickable && root.available
            onClicked: root.iconClicked()
        }
    }

    Item {
        id: slider

        objectName: root.objectName
        Layout.fillWidth: true
        Layout.fillHeight: true
        opacity: root.available ? 1 : Theme.opacity.disabled
        // Pointer, wheel, keys and Tab focus share one condition; losing the device also takes the focus away.
        enabled: root.available
        activeFocusOnTab: true
        Accessible.role: Accessible.Slider
        Accessible.name: root.label
        Keys.onLeftPressed: root.moved(Slider.step(root.value, -1))
        Keys.onRightPressed: root.moved(Slider.step(root.value, 1))

        FocusRing {
            shown: slider.activeFocus
        }

        Rectangle {
            id: trackBar

            anchors.verticalCenter: parent.verticalCenter
            x: Theme.size.control.sliderThumb / 2
            width: parent.width - Theme.size.control.sliderThumb
            height: Theme.size.control.sliderTrack
            radius: Theme.radius.full
            color: Theme.color.sunken

            Rectangle {
                id: fillBar

                height: parent.height
                width: thumbItem.x + thumbItem.width / 2 - trackBar.x
                radius: Theme.radius.full
                color: root.muted ? Theme.color.fgDisabled : Theme.color.focus
            }
        }

        Item {
            id: thumbItem

            // A volume above 100% keeps the thumb at the track's end.
            readonly property real target: trackBar.x + trackBar.width * Math.max(0, Math.min(100, root.shown)) / 100 - width / 2

            anchors.verticalCenter: parent.verticalCenter
            width: Theme.size.control.sliderThumb
            height: Theme.size.control.sliderThumb
            x: target
            visible: root.available

            Behavior on x {
                enabled: !root.dragging

                NumberAnimation {
                    duration: Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                }
            }

            Repeater {
                model: Theme.shadow.raised

                RectangularShadow {
                    required property var modelData

                    anchors.fill: knob
                    radius: Theme.radius.full
                    blur: modelData.blur
                    offset: Qt.vector2d(modelData.x, modelData.y)
                    color: Qt.rgba(Theme.color.shadow.r, Theme.color.shadow.g, Theme.color.shadow.b, modelData.opacity)
                }
            }

            Rectangle {
                id: knob

                anchors.fill: parent
                radius: Theme.radius.full
                color: Theme.color.fg
            }
        }

        MouseArea {
            id: area

            property real dragValue: 0

            function follow(x: real): void {
                if (root.stopped)
                    return;
                dragValue = Slider.percentAt(x - trackBar.x, trackBar.width);
                root.moved(dragValue);
            }

            anchors.fill: parent
            preventStealing: true
            onPressed: mouse => follow(mouse.x)
            onPositionChanged: mouse => follow(mouse.x)
        }

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                const direction = Wheel.wheelStep(event.angleDelta.y, event.pixelDelta.y);
                if (direction !== 0)
                    root.moved(Slider.step(root.value, direction));
            }
        }
    }

    Text {
        id: valueLabel

        Layout.preferredWidth: Math.max(0, ...root.valueTexts.map(text => metrics.advanceWidth(text)))
        horizontalAlignment: Text.AlignRight
        text: root.valueText
        color: Theme.color.fgMuted
        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.sm
        font.features: {
            "tnum": 1
        }

        FontMetrics {
            id: metrics

            font: valueLabel.font
        }
    }
}
