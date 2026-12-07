pragma ComponentBehavior: Bound

// The launcher of docs/design.md section 8 on the focused screen, and the launcher IPC target.
import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import "search.mjs" as Search

Scope {
    id: root

    property bool shown: false
    property string query: ""
    property int selected: 0
    // Name of the app whose launch failed; the hint line shows the error while it is set.
    property string failedApp: ""
    // The last ask-AI call: the text sent, then the result of `ipc call ai-panel ask`.
    property string askedText: ""
    property int askExitCode: -1
    property string askError: ""
    property ShellScreen targetScreen: null
    // Last pointer position over the list; unknown until the first hover after opening, which only records it.
    property point lastPointer
    property bool pointerKnown: false

    readonly property var parsed: Search.parse(query)
    readonly property bool aiAvailable: AiState.mode !== "none"
    readonly property string askText: parsed.text
    readonly property bool askEnabled: aiAvailable && askText.trim() !== ""
    readonly property list<QtObject> apps: DesktopEntries.applications.values
    readonly property list<QtObject> rows: {
        if (parsed.prefixed)
            return [askRow];
        if (query === "")
            return apps.length === 0 ? [noAppsRow] : Search.matches([...apps], "");
        if (apps.length === 0)
            return [noAppsRow, askRow];
        const found = Search.matches([...apps], query);
        return found.length === 0 ? [emptyRow, askRow] : [...found, askRow];
    }
    readonly property string hint: {
        if (failedApp !== "")
            return Strings.text("launcher.error.launch_failed").replace("{app}", failedApp);
        const keys = parsed.prefixed ? ["launcher.hint.ask_ai_prefix_mode", "launcher.hint.close"] : ["launcher.hint.open", "launcher.hint.ask_ai", "launcher.hint.prefix", "launcher.hint.close"];
        return keys.map(key => Strings.text(key)).join(" · ");
    }

    signal opened

    function kindOf(row: QtObject): string {
        if (row === askRow)
            return "ask";
        if (row === emptyRow || row === noAppsRow)
            return "notice";
        return "app";
    }

    function titleOf(row: QtObject): string {
        if (row === askRow)
            return aiAvailable ? Strings.text("launcher.ask_ai").replace("{query}", askText) : Strings.text("launcher.ai_unavailable");
        if (row === emptyRow)
            return Strings.text("launcher.empty");
        if (row === noAppsRow)
            return Strings.text("launcher.no_apps");
        return (row as DesktopEntry).name;
    }

    function selectable(index: int): bool {
        return index >= 0 && index < rows.length && kindOf(rows[index]) !== "notice";
    }

    function firstSelectable(): int {
        for (let i = 0; i < rows.length; i++) {
            if (selectable(i))
                return i;
        }
        return -1;
    }

    // Moves the selection by step to the next selectable row; stops at either end.
    function move(step: int): void {
        for (let i = selected + step; i >= 0 && i < rows.length; i += step) {
            if (selectable(i)) {
                selected = i;
                return;
            }
        }
    }

    function open(): void {
        if (shown)
            return;
        const monitor = Hyprland.focusedMonitor;
        targetScreen = Quickshell.screens.find(screen => screen.name === monitor?.name) ?? Quickshell.screens[0] ?? null;
        query = "";
        failedApp = "";
        selected = firstSelectable();
        pointerKnown = false;
        shown = true;
        console.info(`launcher: opened on ${targetScreen?.name}`);
        opened();
    }

    function close(): void {
        if (!shown)
            return;
        shown = false;
        console.info("launcher: closed");
    }

    function activate(index: int): void {
        if (!selectable(index))
            return;
        const row = rows[index];
        if (row === askRow)
            ask(askText);
        else
            launch(row as DesktopEntry);
    }

    function ask(text: string): void {
        if (!aiAvailable || text.trim() === "") {
            console.info("launcher: ask AI ignored, AI is not set up or the text is empty");
            return;
        }
        if (askCall.running) {
            console.warn("launcher: an ask-AI call is still running, ignored");
            return;
        }
        askedText = text;
        askExitCode = -1;
        askError = "";
        console.info("launcher: asking ai-panel");
        askCall.command = ["/proc/self/exe", "ipc", "call", "ai-panel", "ask", text];
        askCall.exitSeen = false;
        askCall.running = true;
        close();
    }

    function launch(app: DesktopEntry): void {
        if (launchCall.running) {
            console.warn(`launcher: still launching ${launchCall.appName}, ${app.name} ignored`);
            return;
        }
        failedApp = "";
        launchCall.appName = app.name;
        // A transient user service of Type=exec: systemd-run exits non-zero when the program cannot be executed, and the app outlives the shell.
        const directory = app.workingDirectory === "" ? [] : [`--working-directory=${app.workingDirectory}`];
        launchCall.command = ["systemd-run", "--user", "--collect", "--quiet", "--service-type=exec", ...directory, "--", ...app.command];
        console.info(`launcher: launching ${app.id}: ${JSON.stringify(launchCall.command)}`);
        launchCall.exitSeen = false;
        launchCall.running = true;
    }

    // Hovering selects a row only when the pointer moves: rows changing under a resting pointer keep the selection.
    function pointerAt(position: point, index: int): void {
        const moved = pointerKnown && (position.x !== lastPointer.x || position.y !== lastPointer.y);
        lastPointer = position;
        pointerKnown = true;
        if (moved && selectable(index))
            selected = index;
    }

    onQueryChanged: {
        failedApp = "";
        selected = parsed.prefixed ? 0 : firstSelectable();
    }

    QtObject {
        id: askRow
    }

    QtObject {
        id: emptyRow
    }

    QtObject {
        id: noAppsRow
    }

    Process {
        id: launchCall

        property string appName: ""
        // Quickshell reports a command that cannot start only by running going false, without exited.
        property bool exitSeen: false

        function fail(reason: string): void {
            console.error(`launcher: launching ${appName} failed: ${reason}`);
            root.failedApp = appName;
            errorTimer.restart();
        }

        stderr: StdioCollector {
            id: launchStderr
        }
        onExited: (code, status) => {
            exitSeen = true;
            if (code === 0 && status === 0) {
                console.info(`launcher: launched ${appName}`);
                root.close();
            } else {
                fail(`systemd-run exited with ${code}: ${launchStderr.text}`);
            }
        }
        onRunningChanged: {
            if (!running && !exitSeen)
                fail("systemd-run could not be started");
        }
    }

    Process {
        id: askCall

        property bool exitSeen: false

        stderr: StdioCollector {
            onStreamFinished: {
                root.askError = text;
                if (text !== "")
                    console.error(`launcher: ai-panel ask failed: ${text}`);
            }
        }
        onExited: (code, status) => {
            exitSeen = true;
            root.askExitCode = code;
            if (code !== 0)
                console.error(`launcher: ai-panel ask exited with ${code}, status ${status}`);
        }
        onRunningChanged: {
            if (!running && !exitSeen)
                console.error("launcher: the ai-panel ask call could not be started");
        }
    }

    Timer {
        id: errorTimer

        interval: Theme.motion.duration.errorHold
        onTriggered: root.failedApp = ""
    }

    IpcHandler {
        target: "launcher"

        // Test reader: `qs ipc prop get launcher shown`.
        readonly property bool shown: root.shown

        function toggle(): void {
            if (root.shown)
                root.close();
            else
                root.open();
        }

        function open(): void {
            root.open();
        }

        function close(): void {
            root.close();
        }

        // Test reader: the launcher as JSON: query, selected row index, rows (kind, title, enabled), hint line and whether it shows an error, last ask-AI call.
        function state(): string {
            return JSON.stringify({
                shown: root.shown,
                visible: window.visible,
                query: root.query,
                selected: root.selected,
                listed: list.count,
                rows: root.rows.map(row => ({
                            kind: root.kindOf(row),
                            title: root.titleOf(row),
                            enabled: row !== askRow || root.askEnabled
                        })),
                hint: root.hint,
                error: root.failedApp !== "",
                ask: {
                    text: root.askedText,
                    exitCode: root.askExitCode,
                    error: root.askError
                }
            });
        }
    }

    PanelWindow {
        id: window

        screen: root.targetScreen
        visible: root.shown || card.opacity > 0
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-launcher"
        WlrLayershell.keyboardFocus: root.shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        Rectangle {
            id: scrim

            anchors.fill: parent
            color: Theme.color.scrim
            opacity: root.shown ? Theme.opacity.layer.dim : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: root.shown ? Theme.motion.duration.slow : Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...(root.shown ? Theme.motion.curve.decelerate : Theme.motion.curve.accelerate), 1, 1]
                }
            }

            MouseArea {
                anchors.fill: parent
                onClicked: root.close()
            }
        }

        Item {
            id: card

            x: (parent.width - width) / 2
            y: parent.height * Theme.size.launcher.topRatio
            width: Theme.size.launcher.width
            height: column.implicitHeight + 2 * Theme.space.sm
            transformOrigin: Item.Top
            opacity: root.shown ? 1 : 0
            scale: root.shown ? 1 : Theme.motion.scale.enter

            Behavior on opacity {
                NumberAnimation {
                    duration: root.shown ? Theme.motion.duration.slow : Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...(root.shown ? Theme.motion.curve.decelerate : Theme.motion.curve.accelerate), 1, 1]
                }
            }

            Behavior on scale {
                NumberAnimation {
                    duration: root.shown ? Theme.motion.duration.slow : Theme.motion.duration.base
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [...(root.shown ? Theme.motion.curve.decelerate : Theme.motion.curve.accelerate), 1, 1]
                }
            }

            Repeater {
                model: Theme.shadow.modal

                RectangularShadow {
                    required property var modelData

                    anchors.fill: parent
                    offset.x: modelData.x
                    offset.y: modelData.y
                    blur: modelData.blur
                    radius: Theme.radius.xxl
                    color: Qt.alpha(Theme.color.shadow, modelData.opacity)
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.radius.xxl
                color: Qt.alpha(Theme.color.surface, Theme.opacity.layer.panel)
                border.width: Theme.border.width.hairline
                border.color: Theme.color.border
            }

            // Swallows clicks on the card so they do not reach the scrim.
            MouseArea {
                anchors.fill: parent
            }

            Column {
                id: column

                x: Theme.space.sm
                y: Theme.space.sm
                width: parent.width - 2 * Theme.space.sm

                Item {
                    width: parent.width
                    height: Theme.size.launcher.inputHeight

                    Text {
                        id: searchIcon

                        anchors.left: parent.left
                        anchors.leftMargin: Theme.space.md
                        anchors.verticalCenter: parent.verticalCenter
                        text: "search"
                        color: Theme.color.fgSubtle
                        font.family: Theme.font.family.icon
                        font.pixelSize: Theme.size.icon.md
                    }

                    TextInput {
                        id: input

                        anchors.left: searchIcon.right
                        anchors.leftMargin: Theme.space.md
                        anchors.right: parent.right
                        anchors.rightMargin: Theme.space.md
                        anchors.verticalCenter: parent.verticalCenter
                        focus: true
                        text: root.query
                        color: Theme.color.fg
                        selectionColor: Qt.alpha(Theme.color.focus, Theme.opacity.selection)
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.lg
                        clip: true
                        onTextEdited: root.query = text
                        Keys.onPressed: event => {
                            const control = (event.modifiers & Qt.ControlModifier) !== 0;
                            if (event.key === Qt.Key_Escape) {
                                root.close();
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (control)
                                    root.ask(root.askText);
                                else
                                    root.activate(root.selected);
                            } else if (event.key === Qt.Key_Up || (control && event.key === Qt.Key_P)) {
                                root.move(-1);
                            } else if (event.key === Qt.Key_Down || (control && event.key === Qt.Key_N)) {
                                root.move(1);
                            } else {
                                return;
                            }
                            event.accepted = true;
                        }

                        Text {
                            visible: input.text === ""
                            anchors.verticalCenter: parent.verticalCenter
                            text: Strings.text("launcher.search.placeholder")
                            color: Theme.color.fgSubtle
                            font: input.font
                        }

                        Connections {
                            target: root

                            function onOpened(): void {
                                input.forceActiveFocus();
                            }
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: Theme.border.width.hairline
                    color: Theme.color.border
                }

                ListView {
                    id: list

                    // docs/design.md section 8 draws the selection bar 3 px wide; there is no token for it.
                    readonly property int barWidth: 3

                    width: parent.width
                    height: Math.min(count, Theme.size.launcher.maxRows) * Theme.size.launcher.rowHeight + 2 * Theme.space.sm
                    topMargin: Theme.space.sm
                    bottomMargin: Theme.space.sm
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    currentIndex: root.selected
                    highlightFollowsCurrentItem: false
                    highlightRangeMode: ListView.ApplyRange
                    preferredHighlightBegin: 0
                    preferredHighlightEnd: height - topMargin - bottomMargin
                    model: ScriptModel {
                        values: [...root.rows]
                    }

                    highlight: Rectangle {
                        visible: root.selectable(list.currentIndex)
                        width: list.width
                        height: Theme.size.launcher.rowHeight
                        y: list.currentItem?.y ?? 0
                        radius: Theme.radius.md
                        color: Theme.color.active

                        Behavior on y {
                            NumberAnimation {
                                duration: Theme.motion.duration.fast
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                            }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            width: list.barWidth
                            height: parent.height - 2 * Theme.space.md
                            radius: Theme.radius.full
                            color: Theme.color.focus
                        }
                    }

                    delegate: ResultRow {
                        required property QtObject modelData
                        required property int index

                        width: list.width
                        kind: root.kindOf(modelData)
                        title: root.titleOf(modelData)
                        detail: kind === "app" ? ((modelData as DesktopEntry).genericName || (modelData as DesktopEntry).comment) : ""
                        iconName: kind === "app" ? (modelData as DesktopEntry).icon : ""
                        available: kind !== "ask" || root.askEnabled
                        aiMode: AiState.mode
                        onClicked: root.activate(index)
                    }

                    HoverHandler {
                        onPointChanged: root.pointerAt(point.position, list.indexAt(point.position.x + list.contentX, point.position.y + list.contentY))
                    }

                    remove: Transition {
                        NumberAnimation {
                            property: "opacity"
                            to: 0
                            duration: Theme.motion.duration.fast
                        }
                    }

                    displaced: Transition {
                        NumberAnimation {
                            property: "y"
                            duration: Theme.motion.duration.fast
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                        }
                    }

                    Connections {
                        target: root

                        // The first seven rows come in one after another on every opening; later changes replace rows directly.
                        function onOpened(): void {
                            list.positionViewAtBeginning();
                            for (let i = 0; i < Math.min(list.count, Theme.size.launcher.maxRows); i++)
                                (list.itemAtIndex(i) as ResultRow)?.enter(i * Theme.motion.duration.stagger);
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: Theme.border.width.hairline
                    color: Theme.color.border
                }

                Text {
                    width: parent.width
                    topPadding: Theme.space.sm
                    leftPadding: Theme.space.md
                    rightPadding: Theme.space.md
                    text: root.hint
                    elide: Text.ElideRight
                    color: root.failedApp !== "" ? Theme.color.danger : Theme.color.fgSubtle
                    font.family: Theme.font.family.sans
                    font.pixelSize: Theme.font.size.xs
                }
            }
        }
    }
}
