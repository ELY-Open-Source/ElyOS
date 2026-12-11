pragma ComponentBehavior: Bound

// The popout's drawer and its shadow.frame (docs/design.md 2.8, section 7), laid out as from a left edge (x the depth, y along the bar) and mirrored across the diagonal, which swaps x and y.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: drawer

    // Where the drawer starts and how wide it is along the bar, how far it reaches, and its corner radii (motion.mjs neckAt).
    required property real offset
    required property real span
    required property real drawn
    required property real inner
    required property real outer
    required property bool engaged
    readonly property real shade: Theme.shadow.frame[0].blur
    readonly property color dark: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity)
    readonly property color mid: Qt.rgba(0, 0, 0, Theme.shadow.frame[0].opacity * 0.35)

    width: parent.height
    height: parent.width
    transform: Matrix4x4 {
        matrix: Qt.matrix4x4(0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)
    }

    // shadow.frame around the drawer as gradients, as the frame draws it (Frame.qml), clipped away rather than hidden while closed so it is built before the first frame.
    Item {
        visible: drawer.engaged
        width: drawer.drawn > 0 ? parent.width : 0
        height: parent.height
        clip: true

        Rectangle {
            x: drawer.drawn
            y: drawer.offset + drawer.outer
            width: drawer.shade
            height: drawer.span - 2 * drawer.outer
            gradient: Gradient {
                orientation: Gradient.Horizontal

                GradientStop {
                    position: 0
                    color: drawer.dark
                }

                GradientStop {
                    position: 0.4
                    color: drawer.mid
                }

                GradientStop {
                    position: 1
                    color: "transparent"
                }
            }
        }

        Repeater {
            model: [-1, 1]

            Rectangle {
                id: side

                required property int modelData

                x: drawer.inner
                y: modelData < 0 ? drawer.offset - drawer.shade : drawer.offset + drawer.span
                width: drawer.drawn - drawer.inner - drawer.outer
                height: drawer.shade
                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: side.modelData < 0 ? "transparent" : drawer.dark
                    }

                    GradientStop {
                        position: side.modelData < 0 ? 0.6 : 0.4
                        color: drawer.mid
                    }

                    GradientStop {
                        position: 1
                        color: side.modelData < 0 ? drawer.dark : "transparent"
                    }
                }
            }
        }

        Repeater {
            model: [-1, 1]

            Shape {
                id: corner

                required property int modelData
                readonly property real cx: drawer.drawn - drawer.outer
                readonly property real cy: modelData < 0 ? drawer.offset + drawer.outer : drawer.offset + drawer.span - drawer.outer

                x: cx
                y: modelData < 0 ? cy - drawer.outer - drawer.shade : cy
                width: drawer.outer + drawer.shade
                height: drawer.outer + drawer.shade
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                    strokeWidth: -1
                    fillGradient: RadialGradient {
                        centerX: 0
                        centerY: corner.cy - corner.y
                        centerRadius: drawer.outer + drawer.shade
                        focalX: 0
                        focalY: centerY
                        focalRadius: drawer.outer

                        GradientStop {
                            position: 0
                            color: drawer.dark
                        }

                        GradientStop {
                            position: 0.4
                            color: drawer.mid
                        }

                        GradientStop {
                            position: 1
                            color: "transparent"
                        }
                    }

                    PathRectangle {
                        width: corner.width
                        height: corner.height
                    }
                }
            }
        }

        Repeater {
            model: [-1, 1]

            Shape {
                id: fillet

                required property int modelData
                readonly property real cy: modelData < 0 ? drawer.offset - drawer.inner : drawer.offset + drawer.span + drawer.inner

                y: modelData < 0 ? cy : drawer.offset + drawer.span
                width: drawer.inner
                height: drawer.inner
                preferredRendererType: Shape.CurveRenderer

                ShapePath {
                    strokeWidth: -1
                    fillGradient: RadialGradient {
                        centerX: drawer.inner
                        centerY: fillet.cy - fillet.y
                        centerRadius: drawer.inner
                        focalX: centerX
                        focalY: centerY
                        focalRadius: Math.max(0, drawer.inner - drawer.shade)

                        GradientStop {
                            position: 0
                            color: "transparent"
                        }

                        GradientStop {
                            position: 0.6
                            color: drawer.mid
                        }

                        GradientStop {
                            position: 1
                            color: drawer.dark
                        }
                    }

                    PathRectangle {
                        width: drawer.inner
                        height: drawer.inner
                    }
                }
            }
        }
    }

    // The drawer: from the bar's edge, concave corners where it meets it and rounded outer corners.
    Shape {
        visible: drawer.engaged
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            fillColor: Theme.color.bg
            strokeWidth: -1
            startX: 0
            startY: drawer.offset - drawer.inner

            PathArc {
                x: drawer.inner
                y: drawer.offset
                radiusX: drawer.inner
                radiusY: drawer.inner
                direction: PathArc.Counterclockwise
            }

            PathLine {
                x: drawer.drawn - drawer.outer
                y: drawer.offset
            }

            PathArc {
                x: drawer.drawn
                y: drawer.offset + drawer.outer
                radiusX: drawer.outer
                radiusY: drawer.outer
            }

            PathLine {
                x: drawer.drawn
                y: drawer.offset + drawer.span - drawer.outer
            }

            PathArc {
                x: drawer.drawn - drawer.outer
                y: drawer.offset + drawer.span
                radiusX: drawer.outer
                radiusY: drawer.outer
            }

            PathLine {
                x: drawer.inner
                y: drawer.offset + drawer.span
            }

            PathArc {
                x: 0
                y: drawer.offset + drawer.span + drawer.inner
                radiusX: drawer.inner
                radiusY: drawer.inner
                direction: PathArc.Counterclockwise
            }

            PathLine {
                x: 0
                y: drawer.offset - drawer.inner
            }
        }
    }
}
