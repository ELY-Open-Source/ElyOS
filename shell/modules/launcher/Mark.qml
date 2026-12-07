// The ElyOS mark (docs/design.md section 1.10) at the size of an app icon, for the "ask AI" row.
import QtQuick
import QtQuick.Shapes
import Ely.Generated

Item {
    id: mark

    required property color dotColor
    // Geometry from docs/design.md section 1.10, on a 96 × 96 canvas.
    readonly property real unit: width / 96

    implicitWidth: Theme.size.icon.xl
    implicitHeight: Theme.size.icon.xl

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: Theme.color.fg
            strokeWidth: 6 * mark.unit
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathAngleArc {
                centerX: 48 * mark.unit
                centerY: 48 * mark.unit
                radiusX: 40 * mark.unit
                radiusY: 40 * mark.unit
                startAngle: 340
                sweepAngle: 310
            }
        }
    }

    Rectangle {
        x: (76.28 - 6) * mark.unit
        y: (19.72 - 6) * mark.unit
        width: 12 * mark.unit
        height: width
        radius: width / 2
        color: mark.dotColor
    }
}
