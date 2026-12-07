// One launcher list row (docs/design.md section 8): an app, the "ask AI" row, or a centred notice for no match / no apps.
import QtQuick
import Quickshell
import Ely.Generated

Item {
    id: row

    // "app", "ask" or "notice".
    required property string kind
    required property string title
    property string detail: ""
    property string iconName: ""
    property bool available: true
    property string aiMode: "none"

    // Test readers: whether the title and the description are laid out as plain text.
    readonly property bool titlePlain: titleLabel.textFormat === Text.PlainText
    readonly property bool detailPlain: detailLabel.textFormat === Text.PlainText

    signal clicked

    // First appearance after opening: fades in from nudge above, delay set by the row's position.
    function enter(delay: int): void {
        entrance.stop();
        content.opacity = 0;
        content.y = -Theme.motion.distance.nudge;
        pause.duration = delay;
        entrance.start();
    }

    height: Theme.size.launcher.rowHeight

    Item {
        id: content

        width: row.width
        height: row.height
        opacity: 1

        Text {

            textFormat: Text.PlainText
            visible: row.kind === "notice"
            anchors.centerIn: parent
            text: row.title
            color: Theme.color.fgSubtle
            font.family: Theme.font.family.sans
            font.pixelSize: Theme.font.size.md
        }

        Row {
            visible: row.kind !== "notice"
            opacity: row.available ? 1 : Theme.opacity.disabled
            anchors.fill: parent
            anchors.leftMargin: Theme.space.md
            anchors.rightMargin: Theme.space.md
            spacing: Theme.space.md

            Item {
                width: Theme.size.icon.xl
                height: Theme.size.icon.xl
                anchors.verticalCenter: parent.verticalCenter

                Mark {
                    visible: row.kind === "ask"
                    anchors.fill: parent
                    dotColor: row.aiMode === "local" ? Theme.color.ai.local : row.aiMode === "cloud" ? Theme.color.ai.cloud : Theme.color.fgSubtle
                }

                Image {
                    id: icon

                    visible: row.kind === "app" && status === Image.Ready
                    anchors.fill: parent
                    source: row.kind === "app" && row.iconName !== "" ? Quickshell.iconPath(row.iconName, true) : ""
                    sourceSize.width: Theme.size.icon.xl
                    sourceSize.height: Theme.size.icon.xl
                    asynchronous: true
                }

                // No icon in the theme: an overlay square with the app's first character (docs/design.md section 1.9).
                Rectangle {
                    visible: row.kind === "app" && icon.status !== Image.Ready
                    anchors.fill: parent
                    radius: Theme.radius.lg
                    color: Theme.color.overlay

                    Text {

                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        text: row.title.slice(0, 1)
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.lg
                        font.weight: Theme.font.weight.medium
                    }
                }
            }

            Text {
                id: titleLabel

                textFormat: Text.PlainText

                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Theme.size.icon.xl - 2 * parent.spacing - trailing.width
                text: row.title
                elide: Text.ElideRight
                color: Theme.color.fg
                font.family: Theme.font.family.sans
                font.pixelSize: Theme.font.size.md
            }

            Item {
                id: trailing

                anchors.verticalCenter: parent.verticalCenter
                width: row.kind === "ask" ? badge.implicitWidth : Math.min(detailLabel.implicitWidth, row.width / 3)
                height: row.height

                Text {
                    id: detailLabel

                    textFormat: Text.PlainText

                    visible: row.kind === "app"
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    horizontalAlignment: Text.AlignRight
                    text: row.detail
                    elide: Text.ElideRight
                    color: Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.sm
                }

                ModeBadge {
                    id: badge

                    visible: row.kind === "ask"
                    anchors.verticalCenter: parent.verticalCenter
                    mode: row.aiMode
                }
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: row.kind !== "notice"
        onClicked: row.clicked()
    }

    SequentialAnimation {
        id: entrance

        PauseAnimation {
            id: pause
        }

        ParallelAnimation {
            NumberAnimation {
                target: content
                property: "opacity"
                to: 1
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }

            NumberAnimation {
                target: content
                property: "y"
                to: 0
                duration: Theme.motion.duration.base
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [...Theme.motion.curve.decelerate, 1, 1]
            }
        }
    }
}
