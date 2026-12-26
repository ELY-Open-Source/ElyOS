// A row of the launcher's list that is no app: the "ask AI" row, a notice, or a row of the settings (docs/design.md section 8).
import QtQml

QtObject {
    // "ask", "notice", "settings", "panel", "option", "choice" or "action".
    required property string kind
    required property string title
    property string glyph: ""
    // What the row's right end shows: an option's value.
    property string value: ""
    property bool checked: false
    // Where the AI of an "ask" row computes (docs/design.md section 2.4).
    property string aiMode: "none"

    signal activated
}
