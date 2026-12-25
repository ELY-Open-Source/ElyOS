pragma ComponentBehavior: Bound

// The launcher's settings (docs/design.md section 8, TASKS.md D95): rows that open panels, the options a user can change with their choices, and the one change under way through the system configuration channel (docs/elyd.md section 6), reached by ely-settings-bridge.
import QtQml
import Quickshell
import Quickshell.Io
import qs
import qs.state
import "../bar/format.mjs" as Format
import "settings.mjs" as Options

Scope {
    id: root

    // Whether the user sees the change's rows; its end is a notification otherwise.
    required property bool watched
    // "settings" for the list, an option's id for its choices, "change" for the change under way.
    property string layer: "settings"
    readonly property string placeholder: Strings.text(layer === "weather_place" ? "settings.weather.search.placeholder" : "settings.search.placeholder")
    // The option whose choices exist: it outlives the layer, as the launcher still lists them while the layer changes.
    property string option: Options.OPTIONS[0].id
    // The change under way or just ended (settings.mjs), null without one.
    property var change: null
    // Set anew by reread(): FileView tells no change that a blocking read finds.
    property var config: JSON.parse(configFile.text())
    // The channel takes changes from the system's owner only.
    readonly property string owner: config.owner ?? ""
    readonly property bool available: owner !== "" && owner === Quickshell.env("USER")
    readonly property string error: layer === "change" && change?.error ? fill(change.error.key, change.error.values) : ""
    readonly property string summary: change === null ? "" : fill("settings.change.summary", {
        setting: labelOf(change.option),
        from: textOf(change.option, change.from, change.to),
        to: textOf(change.option, change.to, change.from)
    })
    readonly property list<Entry> changeRows: change === null ? [] : ({
            preparing: [preparing, summaryNotice],
            ready: [applyRow, discardRow, ...(change.packages > 0 ? [packages] : []), summaryNotice],
            refused: [discardRow, summaryNotice],
            asking: [summaryNotice],
            severed: [summaryNotice],
            discarding: [summaryNotice],
            applying: [applying, summaryNotice],
            applied: [applied, ...(change.option === "font" ? [relogin] : []), summaryNotice],
            failed: [summaryNotice]
        })[change.stage]

    // A panel opened: the launcher closes.
    signal left

    function fill(key: string, values: var): string {
        return Format.fill(Strings.text(key), values);
    }

    function labelOf(id: string): string {
        return Strings.text(Options.OPTIONS.find(option => option.id === id).label);
    }

    // beside is the value it is shown with, null for none (settings.mjs).
    function textOf(id: string, value: var, beside: var): string {
        const text = Options.valueText(id, value, beside);
        return text.text ?? fill(text.key, text.values);
    }

    // The layer's rows from the capsule up, the ones whose title holds query.
    function rows(query: string): list<Entry> {
        if (layer === "change")
            return changeRows;
        if (layer === "weather_place")
            return placeRows(query.trim());
        const entries = [];
        if (layer === "settings") {
            for (let i = 0; i < optionRows.count && available; i++)
                entries.push(optionRows.objectAt(i));
            entries.push(controlCenter, aiPanel, weather, session);
        } else {
            for (let i = 0; i < choiceRows.count; i++)
                entries.push(choiceRows.objectAt(i));
        }
        const needle = query.trim().toLowerCase();
        const found = entries.filter(entry => entry.title.toLowerCase().includes(needle));
        if (found.length === 0)
            return [empty];
        if (layer === "font" && needle === "")
            return [...found, relogin];
        if (layer !== "settings" || needle !== "")
            return found;
        return [...(change === null ? [] : [changeRow]), ...found, ...(available ? [] : [unavailable])];
    }

    // The weather place's rows: the place it has and none, or what a search for name found.
    function placeRows(name: string): list<Entry> {
        if (name === "")
            return [...(config.values.weather_place === null ? [] : [placeRow]), noPlace, privacy];
        if (name !== places.asked)
            return [privacy];
        if (places.stage !== "found")
            return [places.stage === "failed" ? searchFailed : searching];
        const entries = [];
        for (let i = 0; i < foundRows.count; i++)
            entries.push(foundRows.objectAt(i));
        return entries.length === 0 ? [noneFound] : entries;
    }

    // Enter: whether it searches for the name typed instead of choosing a row.
    function search(query: string): bool {
        const name = query.trim();
        if (layer !== "weather_place" || name === "" || name === places.asked && places.stage !== "failed")
            return false;
        places.search(name);
        return true;
    }

    // Shown anew from the apps: its own list, without a change whose end the user has seen.
    function enter(): void {
        if (change?.seen)
            change = null;
        layer = "settings";
    }

    // Leaves the layer for the one above it; false at the settings' own list.
    function back(): bool {
        if (layer === "settings")
            return false;
        if (layer === "change" && Options.ended(change))
            change = null;
        layer = "settings";
        return true;
    }

    function choose(id: string, value: var): void {
        const from = config.values[id];
        if (Options.same(value, from)) {
            layer = "settings";
            return;
        }
        if (change !== null && !Options.ended(change)) {
            console.info(`launcher: ${id} not changed, another change is under way`);
            layer = "change";
            return;
        }
        // Without its values: where the user is stays out of the log.
        console.info(`launcher: changes ${id}`);
        change = Options.chosen(id, from, value);
        layer = "change";
        send({
            change: {
                path: Options.OPTIONS.find(option => option.id === id).path,
                value
            }
        });
    }

    // The user took back a request for a password: it explains that the channel denies the change.
    function withdraw(): void {
        if (change !== null)
            change = Options.next(change, {
                withdraw: true
            });
    }

    // The user's step with the change, which command asks the channel for; nothing when its stage has no such step.
    function act(action: string, command: var): void {
        const after = Options.next(change, {
            [action]: true
        });
        if (after === change)
            return;
        follow(after);
        send({
            [action === "discard" ? "reject" : action]: command
        });
    }

    // The change as settings.mjs says it goes on.
    function follow(after: var): void {
        const before = change;
        if (after === before)
            return;
        change = after;
        if (after === null) {
            console.info(`launcher: the change of ${before.option} is gone`);
            // Its end may have been missed.
            reload();
            if (layer === "change")
                layer = "settings";
            return;
        }
        // Without the error's values: the channel's words may quote the settings, and it logs them itself.
        if (after.error !== null)
            console.error(`launcher: the change of ${after.option} is ${after.stage}: ${after.error.key}`);
        else
            console.info(`launcher: the change of ${after.option} is ${after.stage}`);
        const news = Options.news(before, after);
        if (news !== null)
            tell(Strings.text(news));
    }

    // The options' values as the system has them now.
    function reread(): void {
        configFile.reload();
        config = JSON.parse(configFile.text());
    }

    // The shell follows the system, whose settings may have changed.
    function reload(): void {
        reread();
        SettingsState.applied();
    }

    // Notifies of the change's news while the user does not see it.
    function tell(text: string): void {
        if (watched)
            return;
        send({
            notify: {
                app: Strings.text("settings.title"),
                summary: Format.fill(text, {
                    setting: labelOf(change.option)
                })
            }
        });
    }

    function send(command: var): void {
        if (!bridge.running) {
            console.info("launcher: starts ely-settings-bridge again");
            bridge.running = true;
        }
        bridge.write(`${JSON.stringify(command)}\n`);
    }

    // The first of the settings' proposals the channel has open, left by a shell before this one, unless there is a change already.
    function adopt(proposals: var): void {
        for (const proposal of proposals) {
            if (change !== null)
                return;
            change = Options.adopted(proposal, config.values, owner);
            if (change === null)
                console.warn(`launcher: proposal ${proposal.id} is open and is no change the settings make`);
            else
                console.info(`launcher: proposal ${proposal.id} is open and changes ${change.option}`);
        }
    }

    function read(line: string): void {
        const message = JSON.parse(line);
        if (message.open) {
            adopt(message.open);
            return;
        }
        // The background upgrade's and other programs' changes too. A failed one may have left the system switched, or switched it back.
        if (message.applied || message.failed)
            reload();
        if (change === null)
            return;
        if (message.proposed) {
            // The proposal is based on what the system has now, which may not be what the user saw. Only read: another change may be on trial.
            reread();
            message.proposed.from = config.values[change.option];
        }
        follow(Options.next(change, message));
    }

    onWatchedChanged: {
        if (!watched && change !== null && Options.ended(change))
            change = Object.assign({}, change, {
                seen: true
            });
    }

    Entry {
        id: empty

        kind: "notice"
        title: Strings.text("settings.empty")
    }

    Entry {
        id: unavailable

        kind: "notice"
        title: Strings.text("settings.unavailable")
    }

    Entry {
        id: controlCenter

        kind: "panel"
        title: Strings.text("settings.panel.control_center")
        glyph: "tune"
        onActivated: {
            root.left();
            if (!PanelState.controlCenterOpen)
                PanelState.controlCenterToggleRequested();
        }
    }

    Entry {
        id: aiPanel

        kind: "panel"
        title: Strings.text("settings.panel.ai")
        glyph: "forum"
        onActivated: {
            root.left();
            if (!PanelState.aiPanelOpen)
                PanelState.aiPanelToggleRequested();
        }
    }

    Entry {
        id: weather

        kind: "panel"
        title: Strings.text("settings.panel.weather")
        glyph: "partly_cloudy_day"
        onActivated: {
            root.left();
            PanelState.weatherRequested();
        }
    }

    Entry {
        id: session

        kind: "panel"
        title: Strings.text("settings.panel.session")
        glyph: "power_settings_new"
        onActivated: {
            root.left();
            if (!PanelState.sessionOpen)
                PanelState.sessionToggleRequested();
        }
    }

    Instantiator {
        id: optionRows

        model: Options.OPTIONS

        delegate: Entry {
            required property var modelData

            kind: "option"
            title: Strings.text(modelData.label)
            glyph: modelData.glyph
            value: root.textOf(modelData.id, root.config.values[modelData.id], null)
            onActivated: {
                if (modelData.id === "weather_place")
                    places.reset();
                else
                    root.option = modelData.id;
                root.layer = modelData.id;
            }
        }
    }

    Instantiator {
        id: choiceRows

        model: Options.choices(root.option, root.owner)

        delegate: Entry {
            required property var modelData

            kind: "choice"
            title: root.textOf(root.option, modelData, null)
            checked: modelData === root.config.values[root.option]
            onActivated: root.choose(root.option, modelData)
        }
    }

    Entry {
        id: relogin

        kind: "notice"
        title: Strings.text("settings.font.relogin")
    }

    Places {
        id: places

        endpoint: root.config.places
    }

    Instantiator {
        id: foundRows

        model: places.found

        delegate: Entry {
            required property var modelData

            kind: "choice"
            title: modelData.value.name
            value: modelData.region
            checked: Options.same(modelData.value, root.config.values.weather_place)
            onActivated: root.choose("weather_place", modelData.value)
        }
    }

    Entry {
        id: placeRow

        kind: "choice"
        title: root.textOf("weather_place", root.config.values.weather_place, null)
        checked: true
        onActivated: root.choose("weather_place", root.config.values.weather_place)
    }

    Entry {
        id: noPlace

        kind: "choice"
        title: root.textOf("weather_place", null, null)
        checked: root.config.values.weather_place === null
        onActivated: root.choose("weather_place", null)
    }

    Entry {
        id: privacy

        kind: "notice"
        title: Strings.text("settings.weather.privacy")
    }

    Entry {
        id: searching

        kind: "notice"
        title: Strings.text("settings.weather.searching")
    }

    Entry {
        id: noneFound

        kind: "notice"
        title: Strings.text("settings.weather.empty")
    }

    Entry {
        id: searchFailed

        kind: "notice"
        title: Strings.text("settings.weather.error")
    }

    Entry {
        id: changeRow

        kind: "option"
        title: root.summary
        glyph: "pending_actions"
        onActivated: root.layer = "change"
    }

    Entry {
        id: summaryNotice

        kind: "notice"
        title: root.summary
    }

    Entry {
        id: preparing

        kind: "notice"
        title: Strings.text("settings.change.preparing")
    }

    Entry {
        id: packages

        kind: "notice"
        title: root.fill("settings.change.packages", {
            count: root.change?.packages ?? 0
        })
    }

    Entry {
        id: applyRow

        kind: "action"
        title: Strings.text("settings.change.apply")
        glyph: "check"
        onActivated: root.act("apply", {
            id: root.change.id,
            closure: root.change.closure
        })
    }

    Entry {
        id: discardRow

        kind: "action"
        title: Strings.text("settings.change.discard")
        glyph: "close"
        onActivated: root.act("discard", {
            id: root.change.id
        })
    }

    Entry {
        id: applying

        kind: "notice"
        title: Strings.text("settings.change.applying")
    }

    Entry {
        id: applied

        kind: "notice"
        title: Strings.text("settings.change.applied")
    }

    FileView {
        id: configFile

        path: "/etc/ely/settings.json"
        blockAllReads: true
        printErrors: true
    }

    Process {
        id: bridge

        command: [root.config.bridge]
        running: root.available
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.read(line)
        }
        stderr: SplitParser {
            onRead: line => console.info(`launcher: ${line}`)
        }
        // Quickshell reports a command that fails to start only by running turning false, without exited.
        onRunningChanged: {
            if (running)
                return;
            console.error("launcher: ely-settings-bridge is not running");
            if (root.change !== null)
                root.follow(Options.next(root.change, {
                    exited: true
                }));
        }
    }
}
