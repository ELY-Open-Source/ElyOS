pragma ComponentBehavior: Bound

// The launcher of docs/design.md section 8 on the focused screen: a drawer grown from the middle of the bottom frame on the liquid spring, the search capsule at its bottom and the results going up from it, with the settings and the password a program asks for as layers of it; and the launcher IPC target.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Ely.Generated
import qs
import qs.state
import qs.modules.bar
import "../bar/motion.mjs" as Motion
import "search.mjs" as Search
import "unit.mjs" as Unit

Scope {
    id: root

    property bool shown: false
    property string query: ""
    property int selected: 0
    // Name of the app whose launch failed; the error line shows it while it is set.
    property string failedApp: ""
    // The text of the last ask-AI request.
    property string askedText: ""
    property ShellScreen targetScreen: null
    // Longest wait for a terminal to report that it executed the app's program; covers a cold terminal start on a loaded machine.
    readonly property int terminalDeadline: 30000
    // The last app launch: its name, and whether its systemd-run has finished.
    property string launchApp: ""
    property bool launchDone: true
    // Counts openings; a launch only acts on the launcher if it is still the opening it was started from.
    property int opening: 0
    // Last pointer position over the launcher window; the first one after opening is where the pointer already rests, and only recorded.
    property point lastPointer
    property bool pointerKnown: false
    // The window is mapped from an opening until its close motion ends, so a close runs on the surface it opened on.
    property bool engaged: false

    // What the drawer shows: "auth" a program's request for a password, "settings" or "apps".
    readonly property string layer: auth.asking ? "auth" : settingsOpen ? "settings" : "apps"
    property bool settingsOpen: false
    // Opened by a program's request for a password: it closes with it.
    property bool openedForAuth: false
    readonly property var parsed: Search.parse(query)
    readonly property bool aiAvailable: AiState.mode !== "none"
    readonly property string askText: parsed.text
    readonly property bool askEnabled: aiAvailable && askText.trim() !== ""
    readonly property list<QtObject> apps: DesktopEntries.applications.values
    readonly property list<QtObject> rows: {
        if (layer === "auth")
            return [];
        if (layer === "settings")
            return settings.rows();
        if (parsed.prefixed)
            return [askRow];
        const found = Search.matches([...apps, settingsRow], query);
        const notices = apps.length === 0 ? [noAppsRow] : found.length === 0 ? [emptyRow] : [];
        return [...found, ...notices, ...(query === "" ? [] : [askRow])];
    }
    readonly property string error: layer === "auth" ? auth.error : layer === "settings" ? settings.error : failedApp === "" ? "" : Strings.text("launcher.error.launch_failed").replace("{app}", () => failedApp)
    // How long a motion waits for the shown window's first frame before it starts without it, with an error.
    readonly property int surfaceWait: 1000
    // The drawer: as wide as size.launcher.width and no wider than the bottom frame between its corners, centred; it reaches at most to the bar's corners.
    readonly property int corner: Theme.size.frame.thickness + 2 * Theme.radius.frame
    readonly property int span: Math.min(Theme.size.launcher.width, window.width - 2 * corner)
    readonly property int left: Math.round((window.width - span) / 2)
    readonly property var bounds: ({
            left: 0,
            right: 0,
            reach: Math.max(0, window.height - Theme.size.bar.height - corner)
        })
    readonly property int targetReach: Math.min(bounds.reach, Math.round(column.implicitHeight + 2 * Theme.space.lg))
    // The drawn drawer: its depth from the frame and its neck, 0 closed and 1 open.
    property real reach: 0
    property real neck: 0
    readonly property var corners: Motion.neckAt({
        reach: reach,
        span: span,
        neck: neck
    }, Theme.radius.frame)

    signal opened

    // Test reader helper: the visible texts under item, icons left out.
    function texts(item: Item): list<string> {
        let found = [];
        for (const child of item.children) {
            if (!child.visible)
                continue;
            if (child instanceof Text && child.font.family !== Theme.font.family.icon && child.text !== "")
                found.push(String(child.text));
            found = found.concat(texts(child));
        }
        return found;
    }

    // Test reader helper: an item's rectangle in the launcher window's coordinates.
    function rect(item: Item): var {
        const origin = item.mapToItem(null, 0, 0);
        return {
            x: origin.x,
            y: origin.y,
            width: item.width,
            height: item.height
        };
    }

    function kindOf(row: QtObject): string {
        return (row as Entry)?.kind ?? "app";
    }

    function titleOf(row: QtObject): string {
        return (row as Entry)?.title ?? (row as DesktopEntry).name;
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
        settingsOpen = false;
        openedForAuth = false;
        selected = firstSelectable();
        pointerKnown = false;
        opening++;
        engaged = true;
        shown = true;
        console.info(`launcher: opened on ${targetScreen?.name}`);
        opened();
        run("open");
    }

    function close(): void {
        if (!shown)
            return;
        shown = false;
        console.info("launcher: closed");
        run("close");
        auth.cancel();
        settings.drop();
    }

    // Esc: a layer gives way to the one above it, the outermost closes.
    function back(): void {
        if (layer === "auth") {
            auth.cancel();
        } else if (layer === "settings") {
            if (!settings.back())
                settingsOpen = false;
        } else {
            close();
        }
    }

    // Another list is shown: nothing is typed yet, and its first row is selected.
    function enter(): void {
        console.info(`launcher: shows ${layer === "settings" ? settings.layer : layer}`);
        query = "";
        password.clear();
        selected = firstSelectable();
        list.positionViewAtBeginning();
        focusField();
    }

    function focusField(): void {
        (layer === "auth" ? password : input).forceActiveFocus();
    }

    // Moves the reach toward the content's height, or to 0 closed, and the neck with it, on the spring from where they are drawn at the running motion's velocity (docs/design.md 1.8).
    function run(kind: string): void {
        const waiting = motion.running && motion.startedAt === 0;
        if (motion.running && !waiting)
            motion.log("retargeted");
        const running = motion.running ? {
            paths: motion.paths,
            velocities: Motion.drawerAt(motion.paths, motion.drawnAt, bounds).velocities
        } : null;
        // A resize before the motion's first frame changes its target only.
        motion.kind = waiting && kind === "resize" ? motion.kind : kind;
        motion.paths = Motion.retarget({
            reach: reach,
            left: 0,
            right: 0,
            neck: neck
        }, running, {
            reach: shown ? targetReach : 0,
            neck: shown ? 1 : 0
        }, {
            stiffness: Theme.motion.spring.stiffness,
            dampingRatio: Theme.motion.spring.dampingRatio
        }, !shown);
        motion.frames = [];
        motion.startedAt = 0;
        motion.drawnAt = 0;
        if (!waiting)
            motion.requestedAt = Date.now();
        motion.restart();
    }

    function activate(index: int): void {
        if (!shown || !selectable(index))
            return;
        const row = rows[index];
        if (row instanceof Entry)
            row.activated();
        else
            launch(row as DesktopEntry);
    }

    // Enter, or CTRL + Enter.
    function confirm(control: bool): void {
        if (control && layer === "apps")
            ask(askText);
        else if (layer !== "settings" || !settings.search())
            activate(selected);
    }

    function ask(text: string): void {
        if (!shown)
            return;
        if (!aiAvailable || text.trim() === "") {
            console.info("launcher: ask AI ignored, AI is not set up or the text is empty");
            return;
        }
        askedText = text;
        console.info("launcher: asking ai-panel");
        close();
        PanelState.aiAskRequested(text);
    }

    // The app's unit name, from which elyd reads its application ID; "" when it is too long, and systemd names the unit.
    function appUnit(id: string): string {
        const unit = Unit.appUnit(id, Math.floor(Math.random() * 0x100000000));
        if (unit === "")
            console.warn(`launcher: ${id} is too long for an app unit name; elyd sees it as unknown`);
        return unit;
    }

    function launch(app: DesktopEntry): void {
        if (launchCall.running) {
            console.warn(`launcher: still launching ${launchCall.appName}, ${app.name} ignored`);
            return;
        }
        failedApp = "";
        launchCall.appName = app.name;
        launchCall.opening = opening;
        launchApp = app.name;
        launchDone = false;
        if (app.runInTerminal) {
            // Type=exec would only confirm the terminal: terminal.pl exits 0 once the app's own program was executed inside it.
            const perl = Quickshell.env("ELY_PERL");
            if (!perl) {
                root.launchDone = true;
                launchCall.fail("ELY_PERL is not set; ely-shell sets it");
                return;
            }
            launchCall.command = [perl, Quickshell.shellPath("modules/launcher/terminal.pl"), "launch", String(terminalDeadline), appUnit(app.id), app.workingDirectory, ...app.command];
        } else {
            // A transient user service of Type=exec: systemd-run exits non-zero when the program cannot be executed, and the app outlives the shell.
            const directory = app.workingDirectory === "" ? [] : [`--working-directory=${app.workingDirectory}`];
            const unit = appUnit(app.id);
            launchCall.command = ["systemd-run", "--user", "--collect", "--quiet", "--service-type=exec", "--expand-environment=no", ...(unit === "" ? [] : [`--unit=${unit}`]), ...directory, "--", ...app.command];
        }
        console.info(`launcher: launching ${app.id}: ${JSON.stringify(launchCall.command)}`);
        launchCall.exitSeen = false;
        launchCall.running = true;
    }

    // Hovering selects a row only when the pointer moves: rows changing under a resting pointer keep the selection.
    function pointerAt(position: point): void {
        const moved = pointerKnown && (position.x !== lastPointer.x || position.y !== lastPointer.y);
        lastPointer = position;
        pointerKnown = true;
        const inList = list.mapFromItem(surface, position);
        if (!shown || !moved || !list.contains(inList) || !reveal.contains(reveal.mapFromItem(surface, position)))
            return;
        const index = list.indexAt(inList.x + list.contentX, inList.y + list.contentY);
        if (selectable(index))
            selected = index;
    }

    onLayerChanged: enter()
    // A change's step or a longer list may leave the selection on no row or on a notice.
    onRowsChanged: {
        if (!selectable(selected))
            selected = firstSelectable();
    }
    onQueryChanged: {
        failedApp = "";
        selected = parsed.prefixed ? 0 : firstSelectable();
    }
    // The results' count or the error line changes the content's height: the open drawer follows it.
    onTargetReachChanged: {
        if (shown)
            run("resize");
    }

    Entry {
        id: askRow

        kind: "ask"
        aiMode: AiState.mode
        title: root.aiAvailable ? Strings.text("launcher.ask_ai").replace("{query}", () => root.askText) : Strings.text("launcher.ai_unavailable")
        onActivated: root.ask(root.askText)
    }

    Entry {
        id: emptyRow

        kind: "notice"
        title: Strings.text("launcher.empty")
    }

    Entry {
        id: noAppsRow

        kind: "notice"
        title: Strings.text("launcher.no_apps")
    }

    // Found and sorted among the apps (search.mjs).
    Entry {
        id: settingsRow

        readonly property string name: title
        readonly property string genericName: ""
        readonly property list<string> command: []
        readonly property list<string> keywords: ["settings"]

        kind: "settings"
        title: Strings.text("settings.title")
        glyph: "settings"
        onActivated: {
            settings.enter();
            root.settingsOpen = true;
        }
    }

    Settings {
        id: settings

        query: root.query
        watched: root.shown && root.layer === "settings" && layer === "change"
        onLayerChanged: {
            if (root.layer === "settings")
                root.enter();
        }
        onLeft: root.close()
    }

    Auth {
        id: auth

        onStarted: {
            if (root.shown)
                return;
            root.open();
            root.openedForAuth = true;
        }
        onWithdrawn: settings.withdraw()
        onAskingChanged: {
            if (!asking && root.openedForAuth)
                root.close();
        }
    }

    Process {
        id: launchCall

        property string appName: ""
        property int opening: 0
        // Quickshell reports a command that cannot start only by running going false, without exited.
        property bool exitSeen: false

        readonly property bool current: opening === root.opening && root.shown

        function fail(reason: string): void {
            console.error(`launcher: launching ${appName} failed: ${reason}`);
            if (!current)
                return;
            root.failedApp = appName;
            errorTimer.restart();
        }

        stderr: StdioCollector {
            id: launchStderr
        }
        onExited: (code, status) => {
            exitSeen = true;
            root.launchDone = true;
            if (code === 0 && status === 0) {
                console.info(`launcher: launched ${appName}`);
                if (current)
                    root.close();
            } else {
                fail(`${command[0]} exited with ${code}: ${launchStderr.text}`);
            }
        }
        onRunningChanged: {
            if (!running && !exitSeen) {
                root.launchDone = true;
                fail(`${command[0]} could not be started`);
            }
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

        // Test reader: the launcher as JSON: its layer, query, selected row index and the row the view highlights, whether the layer's field has the keyboard, rows (kind, title, enabled) from the capsule up, the password request's message and the capsule's placeholder, the error line, the drawer with the frame it grows from and its parts in the window's logical pixels, last ask-AI call.
        function state(): string {
            return JSON.stringify({
                shown: root.shown,
                visible: window.visible,
                layer: root.layer,
                query: root.query,
                selected: root.selected,
                current: list.currentIndex,
                focused: input.Window.active && (root.layer === "auth" ? password : input).activeFocus,
                message: messageLabel.visible ? messageLabel.text : "",
                placeholder: placeholder.visible ? placeholder.text : "",
                answerable: auth.ready,
                listed: list.count,
                rows: root.rows.map(row => ({
                            kind: root.kindOf(row),
                            title: root.titleOf(row),
                            enabled: row !== askRow || root.askEnabled
                        })),
                error: errorLabel.visible ? errorLabel.text : "",
                settled: root.shown && !motion.running && root.reach === root.targetReach,
                launch: {
                    app: root.launchApp,
                    done: root.launchDone
                },
                screen: {
                    width: window.width,
                    height: window.height
                },
                drawer: {
                    x: root.left,
                    y: window.height - Theme.size.frame.thickness - root.reach,
                    width: root.span,
                    height: root.reach + Theme.size.frame.thickness
                },
                capsule: root.rect(capsule),
                errorRect: root.rect(errorLabel),
                list: root.rect(list),
                rowRects: root.rows.map((_, index) => {
                    const item = list.itemAtIndex(index);
                    return item ? root.rect(item) : null;
                }),
                rowTexts: root.rows.map((_, index) => {
                    const item = list.itemAtIndex(index);
                    return item ? root.texts(item) : null;
                }),
                rowsWhole: root.rows.map((_, index) => (list.itemAtIndex(index) as ResultRow)?.whole ?? null),
                rowIcons: root.rows.map((_, index) => (list.itemAtIndex(index) as ResultRow)?.iconReady ?? false),
                plainText: {
                    titles: root.rows.map((_, index) => (list.itemAtIndex(index) as ResultRow)?.titlePlain ?? null),
                    error: errorLabel.textFormat === Text.PlainText
                },
                ask: {
                    text: root.askedText
                }
            });
        }
    }

    FrameAnimation {
        id: motion

        property string kind
        property var paths: ({})
        // Each drawn frame as [ms since the first, reach]: rule 6's timing for the liquid motion (docs/design.md 1.8).
        property var frames: []
        property double startedAt
        property double drawnAt
        property double requestedAt
        // The window presented a frame since it was shown: a surface shown is slow to present its first one, so the clock starts after it.
        property bool presented

        function log(how: string): void {
            console.info(`launcher: drawer ${kind} motion ${how} at reach ${root.reach}; frames ${JSON.stringify(frames)}`);
        }

        onTriggered: {
            const now = Date.now();
            if (startedAt === 0) {
                if (!presented && now - requestedAt <= root.surfaceWait)
                    return;
                if (!presented)
                    console.error(`launcher: drawer ${kind} motion starts without a presented frame after ${now - requestedAt} ms`);
                console.info(`launcher: drawer ${kind} motion starts ${now - requestedAt} ms after it was asked for, from reach ${paths.reach.from} at ${Math.round(paths.reach.velocity)} px/s`);
                startedAt = now;
            }
            drawnAt = now - startedAt;
            const at = Motion.drawerAt(paths, drawnAt, root.bounds);
            root.reach = Math.round(at.edges.reach);
            root.neck = at.edges.neck;
            frames.push([drawnAt, root.reach]);
            if (!at.done)
                return;
            log("ended");
            stop();
            if (!root.shown)
                root.engaged = false;
        }
    }

    PanelWindow {
        id: window

        screen: root.targetScreen
        visible: root.engaged
        onVisibleChanged: {
            if (!visible)
                motion.presented = false;
        }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "ely-launcher"
        WlrLayershell.keyboardFocus: root.shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        // While open the whole screen, so a click outside the drawer closes it; closing, nothing.
        mask: Region {
            item: root.shown ? surface : null
        }

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        Connections {
            target: surface.Window.window

            function onFrameSwapped(): void {
                motion.presented = true;
            }
        }

        Item {
            id: surface

            anchors.fill: parent

            HoverHandler {
                onPointChanged: root.pointerAt(point.position)
            }

            MouseArea {
                anchors.fill: parent
                onClicked: root.close()
            }

            // Everything above the bottom frame's inner edge; the drawer as the bar's popout draws it, flipped onto the bottom frame.
            Item {
                id: area

                width: parent.width
                height: parent.height - Theme.size.frame.thickness
                transform: Matrix4x4 {
                    matrix: Qt.matrix4x4(1, 0, 0, 0, 0, -1, 0, area.height, 0, 0, 1, 0, 0, 0, 0, 1)
                }

                Drawer {
                    offset: root.left
                    span: root.span
                    drawn: root.reach
                    inner: root.corners.inner
                    outer: root.corners.outer
                    engaged: window.visible
                }
            }

            // The drawn drawer: its contents at their final place, shown as it reveals them; clicks on it stay here.
            Item {
                id: reveal

                x: root.left
                y: area.height - root.reach
                width: root.span
                height: root.reach
                clip: true

                MouseArea {
                    anchors.fill: parent
                }

                Column {
                    id: column

                    x: Theme.space.lg
                    y: root.reach - Theme.space.lg - height
                    width: root.span - 2 * Theme.space.lg
                    spacing: Theme.space.sm

                    ListView {
                        id: list

                        width: parent.width
                        // Up to maxRows rows, and no taller than the room above the capsule leaves; by the rows and not by count, which changes while the height is set.
                        height: Math.max(0, Math.min(Math.min(root.rows.length, Theme.size.launcher.maxRows) * Theme.size.launcher.rowHeight, root.bounds.reach - 2 * Theme.space.lg - Theme.space.sm - Theme.size.launcher.inputHeight - [messageLabel, errorLabel].reduce((sum, label) => sum + (label.visible ? label.height + Theme.space.sm : 0), 0)))
                        // The first row sits on the capsule and the rows go up from it.
                        verticalLayoutDirection: ListView.BottomToTop
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        highlightFollowsCurrentItem: false
                        model: ScriptModel {
                            values: [...root.rows]
                        }
                        // The view moves its current index to follow a row when rows change; the selection decides it instead.
                        onCurrentIndexChanged: currentIndex = root.selected
                        Component.onCompleted: currentIndex = root.selected

                        highlight: Rectangle {
                            visible: root.selectable(list.currentIndex)
                            width: list.width
                            height: Theme.size.launcher.rowHeight
                            y: list.currentItem?.y ?? 0
                            radius: Theme.radius.xxl
                            color: Theme.color.active

                            Behavior on y {
                                NumberAnimation {
                                    duration: Theme.motion.duration.fast
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: [...Theme.motion.curve.standard, 1, 1]
                                }
                            }
                        }

                        delegate: ResultRow {
                            required property QtObject modelData
                            required property int index

                            width: list.width
                            kind: root.kindOf(modelData)
                            title: root.titleOf(modelData)
                            iconName: (modelData as DesktopEntry)?.icon ?? ""
                            glyph: (modelData as Entry)?.glyph ?? ""
                            value: (modelData as Entry)?.value ?? ""
                            checked: (modelData as Entry)?.checked ?? false
                            available: kind !== "ask" || root.askEnabled
                            aiMode: (modelData as Entry)?.aiMode ?? "none"
                            onClicked: root.activate(index)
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

                            function onSelectedChanged(): void {
                                list.currentIndex = root.selected;
                                list.positionViewAtIndex(root.selected, ListView.Contain);
                            }

                            function onOpened(): void {
                                list.positionViewAtBeginning();
                            }
                        }
                    }

                    // What the program that asks for a password wants it for.
                    Text {
                        id: messageLabel

                        textFormat: Text.PlainText
                        visible: root.layer === "auth" && text !== ""
                        width: parent.width
                        leftPadding: Theme.space.md
                        rightPadding: Theme.space.md
                        text: auth.message
                        wrapMode: Text.Wrap
                        color: Theme.color.fg
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.md
                        lineHeight: Theme.font.lineHeight.normal
                    }

                    // A failed launch, above the capsule until motion.duration.errorHold has passed; a failed change or a wrong password, as long as it stands.
                    Text {
                        id: errorLabel

                        textFormat: Text.PlainText
                        visible: root.error !== ""
                        width: parent.width
                        leftPadding: Theme.space.md
                        rightPadding: Theme.space.md
                        text: root.error
                        wrapMode: root.layer === "apps" ? Text.NoWrap : Text.Wrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                        color: Theme.color.danger
                        font.family: Theme.font.family.sans
                        font.pixelSize: Theme.font.size.sm
                    }

                    Rectangle {
                        id: capsule

                        width: parent.width
                        height: Theme.size.launcher.inputHeight
                        radius: Theme.radius.full
                        color: Theme.color.sunken

                        Text {
                            id: searchIcon

                            textFormat: Text.PlainText
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.space.md
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.layer === "auth" ? "lock" : "search"
                            color: Theme.color.fgSubtle
                            font.family: Theme.font.family.icon
                            font.pixelSize: Theme.size.icon.md
                        }

                        TextInput {
                            id: input

                            anchors.left: searchIcon.right
                            anchors.leftMargin: Theme.space.md
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.space.lg
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.layer !== "auth"
                            focus: true
                            text: root.query
                            color: Theme.color.fg
                            selectionColor: Qt.alpha(Theme.color.focus, Theme.opacity.selection)
                            font.family: Theme.font.family.sans
                            font.pixelSize: Theme.font.size.lg
                            clip: true
                            onTextEdited: root.query = text
                            // Up goes away from the capsule, toward later rows.
                            Keys.onPressed: event => {
                                const control = (event.modifiers & Qt.ControlModifier) !== 0;
                                if (event.key === Qt.Key_Escape) {
                                    root.back();
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    // Held down it would go on to rows the user has not seen.
                                    if (!event.isAutoRepeat)
                                        root.confirm(control);
                                } else if (event.key === Qt.Key_Up || (control && event.key === Qt.Key_P)) {
                                    root.move(1);
                                } else if (event.key === Qt.Key_Down || (control && event.key === Qt.Key_N)) {
                                    root.move(-1);
                                } else {
                                    return;
                                }
                                event.accepted = true;
                            }

                            Connections {
                                target: root

                                function onOpened(): void {
                                    root.focusField();
                                }
                            }
                        }

                        TextInput {
                            id: password

                            anchors.fill: input
                            visible: root.layer === "auth"
                            echoMode: auth.visibleAnswer ? TextInput.Normal : TextInput.Password
                            readOnly: !auth.ready
                            color: Theme.color.fg
                            selectionColor: input.selectionColor
                            font: input.font
                            clip: true
                            Accessible.name: auth.placeholder
                            Keys.onEscapePressed: root.back()
                            onAccepted: {
                                auth.submit(text);
                                clear();
                            }
                        }

                        Text {
                            id: placeholder

                            anchors.fill: input
                            verticalAlignment: Text.AlignVCenter
                            textFormat: Text.PlainText
                            visible: (root.layer === "auth" ? password : input).text === ""
                            text: root.layer === "auth" ? auth.placeholder : root.layer === "settings" ? settings.placeholder : Strings.text("launcher.search.placeholder")
                            elide: Text.ElideRight
                            color: Theme.color.fgSubtle
                            font: input.font
                        }
                    }
                }
            }
        }
    }
}
