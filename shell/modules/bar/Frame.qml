pragma ComponentBehavior: Bound

// The frame and its shadow.frame on the desktop in screen coordinates (docs/design.md section 2.8); the shadow is gradients along the inside of the rounded hole, strongest at the frame and gone shadow.blur px in.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: frame

    // The sidebar's right edge, where the hole starts.
    required property real edge
    readonly property real thickness: Theme.size.frame.thickness
    readonly property real radius: Theme.radius.frame
    readonly property rect hole: Qt.rect(edge, thickness, width - thickness - edge, height - 2 * thickness)
    readonly property real reach: Theme.shadow.frame[0].blur
    readonly property color dark: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity)
    readonly property color mid: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity * 0.35)

    // The sides between the corners, turned 0, 90, 180 and 270 degrees: shaded from the left, top, right and bottom edge.
    Repeater {
        model: [
            {
                x: frame.hole.x,
                y: frame.hole.y + frame.radius,
                along: frame.hole.height - 2 * frame.radius
            },
            {
                x: frame.hole.x + frame.hole.width - frame.radius,
                y: frame.hole.y,
                along: frame.hole.width - 2 * frame.radius
            },
            {
                x: frame.hole.x + frame.hole.width,
                y: frame.hole.y + frame.hole.height - frame.radius,
                along: frame.hole.height - 2 * frame.radius
            },
            {
                x: frame.hole.x + frame.radius,
                y: frame.hole.y + frame.hole.height,
                along: frame.hole.width - 2 * frame.radius
            }
        ]

        Rectangle {
            required property var modelData
            required property int index

            x: modelData.x
            y: modelData.y
            width: frame.reach
            height: modelData.along
            transformOrigin: Item.TopLeft
            rotation: index * 90
            gradient: Gradient {
                orientation: Gradient.Horizontal

                GradientStop {
                    position: 0
                    color: frame.dark
                }

                GradientStop {
                    position: 0.4
                    color: frame.mid
                }

                GradientStop {
                    position: 1
                    color: "transparent"
                }
            }
        }
    }

    // The corners: a quarter ring around each arc's centre, from the arc inward by frame.blur.
    Repeater {
        model: [
            {
                dx: -1,
                dy: -1
            },
            {
                dx: 1,
                dy: -1
            },
            {
                dx: 1,
                dy: 1
            },
            {
                dx: -1,
                dy: 1
            }
        ]

        Shape {
            id: corner

            required property var modelData
            readonly property real cx: modelData.dx < 0 ? frame.hole.x + frame.radius : frame.hole.x + frame.hole.width - frame.radius
            readonly property real cy: modelData.dy < 0 ? frame.hole.y + frame.radius : frame.hole.y + frame.hole.height - frame.radius

            x: modelData.dx < 0 ? cx - frame.radius : cx
            y: modelData.dy < 0 ? cy - frame.radius : cy
            width: frame.radius
            height: frame.radius
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                strokeWidth: -1
                fillGradient: RadialGradient {
                    centerX: corner.cx - corner.x
                    centerY: corner.cy - corner.y
                    centerRadius: frame.radius
                    focalX: centerX
                    focalY: centerY
                    focalRadius: Math.max(0, frame.radius - frame.reach)

                    GradientStop {
                        position: 0
                        color: "transparent"
                    }

                    GradientStop {
                        position: 0.6
                        color: frame.mid
                    }

                    GradientStop {
                        position: 1
                        color: frame.dark
                    }
                }

                PathRectangle {
                    width: frame.radius
                    height: frame.radius
                }
            }
        }
    }

    // The frame: four strips, and a concave corner where the hole rounds, turned 0, 90, 180 and 270 degrees; only positions and sizes change with edge.
    Rectangle {
        width: frame.edge
        height: frame.height
        color: Theme.color.bg
    }

    Rectangle {
        width: frame.width
        height: frame.thickness
        color: Theme.color.bg
    }

    Rectangle {
        x: frame.width - frame.thickness
        width: frame.thickness
        height: frame.height
        color: Theme.color.bg
    }

    Rectangle {
        y: frame.height - frame.thickness
        width: frame.width
        height: frame.thickness
        color: Theme.color.bg
    }

    Repeater {
        model: 4

        Shape {
            required property int index

            x: index === 1 || index === 2 ? frame.hole.x + frame.hole.width - frame.radius : frame.hole.x
            y: index >= 2 ? frame.hole.y + frame.hole.height - frame.radius : frame.hole.y
            width: frame.radius
            height: frame.radius
            rotation: index * 90
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                fillColor: Theme.color.bg
                strokeWidth: -1
                startX: 0
                startY: 0

                PathLine {
                    x: frame.radius
                    y: 0
                }

                PathArc {
                    x: 0
                    y: frame.radius
                    radiusX: frame.radius
                    radiusY: frame.radius
                    direction: PathArc.Counterclockwise
                }

                PathLine {
                    x: 0
                    y: 0
                }
            }
        }
    }
}
