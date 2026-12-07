// A Material Symbols glyph by name (docs/design.md section 1.9).
import QtQuick
import Ely.Generated

Text {
    property string name
    property real size: Theme.size.icon.sm
    property bool filled: false

    text: name
    color: Theme.color.fg
    font.family: Theme.font.family.icon
    font.pixelSize: size
    font.variableAxes: {
        "FILL": filled ? 1 : 0,
        "wght": Theme.font.weight.regular
    }
    verticalAlignment: Text.AlignVCenter
    horizontalAlignment: Text.AlignHCenter
}
