pragma ComponentBehavior: Bound

// One screen's lock surface (docs/design.md section 5): wallpaper and scrim, the clock and date above, the password card below on the focused screen only, and the unread count at the lower left.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Ely.Generated
import qs
import "modules/background"
import "modules/bar"
import "modules/bar/format.mjs" as Format

WlSessionLockSurface {
    id: surface

    required property Auth auth
    // The shell's unread notification count when it started the lock.
    required property int unread
    // The name of the screen Hyprland has focused.
    required property string focusedScreen
    // A new process gets Hyprland's monitor list after its surfaces exist; going through the list makes this follow it.
    readonly property string monitorName: Hyprland.monitors.values.find(monitor => monitor === Hyprland.monitorFor(screen))?.name ?? ""
    readonly property bool focused: focusedScreen !== "" && monitorName === focusedScreen
    readonly property AuthCard authCard: card
    readonly property bool leaving: auth.phase === "unlocking"
    // False until the first frame, so the scrim, clock and card play their entrance.
    property bool entered: false
    readonly property list<real> decelerate: [...Theme.motion.curve.decelerate, 1, 1]

    color: Theme.color.wallpaper.base
    Component.onCompleted: entered = true

    Wallpaper {
        anchors.fill: parent
    }

    Item {
        id: content

        anchors.fill: parent
        opacity: surface.leaving ? 0 : 1

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.motion.duration.handoff
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.accelerate, 1, 1]
            }
        }

        Rectangle {
            anchors.fill: parent
            color: Theme.color.scrim
            opacity: surface.entered ? Theme.opacity.layer.lockScrim : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: surface.decelerate
                }
            }
        }

        Column {
            id: clock

            readonly property date date: systemClock.date

            anchors.horizontalCenter: parent.horizontalCenter
            y: parent.height / 6 - (surface.entered ? 0 : Theme.motion.distance.slide)
            opacity: surface.entered ? 1 : 0
            spacing: Theme.space.xs

            Behavior on y {
                NumberAnimation {
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: surface.decelerate
                }
            }

            Behavior on opacity {
                NumberAnimation {
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: surface.decelerate
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Strings.formatDate(clock.date, "common.format.time")
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.hero
                font.weight: Theme.font.weight.light
                font.features: {
                    "tnum": 1
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Strings.formatDate(clock.date, "common.format.date_long")
                color: Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.lg
            }
        }

        AuthCard {
            id: card

            auth: surface.auth
            visible: surface.focused
            anchors.horizontalCenter: parent.horizontalCenter
            y: parent.height - 2 * Theme.space.xxxl - height + (surface.entered ? 0 : Theme.motion.distance.slide)
            entered: surface.entered

            Behavior on y {
                NumberAnimation {
                    duration: Theme.motion.duration.slow
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: surface.decelerate
                }
            }
        }

        Row {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: Theme.space.xl
            spacing: Theme.space.xs
            visible: surface.unread > 0
            Accessible.role: Accessible.StaticText
            Accessible.name: Format.fill(Strings.text("lock.notifications.count"), {
                count: surface.unread
            })

            Icon {
                anchors.verticalCenter: parent.verticalCenter
                glyph: "notifications"
                color: Theme.color.fgMuted
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: surface.unread
                color: Theme.color.fgMuted
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.sm
            }
        }
    }

    // Any pointer movement brings the card back.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        onPositionChanged: card.wake()
    }

    SystemClock {
        id: systemClock

        precision: SystemClock.Minutes
    }
}
