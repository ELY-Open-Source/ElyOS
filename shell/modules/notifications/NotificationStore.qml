pragma Singleton
pragma ComponentBehavior: Bound

// The org.freedesktop.Notifications daemon, the in-memory history and the bubble queue, shared by the bubbles and NotificationHistory (docs/design.md section 9).
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Notifications
import Ely.Generated
import qs
import qs.components
import qs.state

Singleton {
    id: root

    // Newest first: key, appName, appIcon, summary, body, critical, time (ms since the epoch).
    readonly property ListModel history: ListModel {}
    // Bubbles, newest first; only the first size.notification.maxVisible are shown: popup (the bubble's own number), the history fields plus image, timeout (ms, 0 = never), actions, hasDefault, closing (the sender closed it) and leaving (its exit has begun).
    readonly property ListModel popups: ListModel {}
    property int nextPopup: 1
    // A clear-all is fading out the entries it removes; the store removes them when the fade is over.
    property bool clearing: false
    // Clear-all fades the first 7 groups one motion.duration.stagger apart, the rest with the seventh.
    readonly property int clearStaggered: 7
    // Another process owns org.freedesktop.Notifications, so nothing reaches this shell.
    property bool serviceTaken: false
    // How long the last bubble that timed out was in the queue, in ms; -1 before any has.
    property real lastExpiredLifetime: -1
    readonly property date now: clock.date
    // The history keeps the newest 100 notifications (docs/design.md section 9).
    readonly property int historyLimit: 100
    property int nextKey: 1
    // The bus name changed owner while a check was running, so that check may be stale.
    property bool recheck: false
    // Notification objects still open on the bus, by key: a bubble's until it closes, a resident one's until it leaves the history.
    property var live: ({})
    // The current NotificationAction objects of each live notification, whose textChanged is connected, by key.
    property var watchedActions: ({})
    // Entries a close removes once their row has collapsed, as {key, due} in due order; removed whether or not the history is still shown.
    property var removing: []

    function appLabel(appName: string): string {
        return appName === "" ? Strings.text("notifications.app.unknown") : appName;
    }

    function ago(time: real): string {
        const then = new Date(time);
        const minutes = Math.floor((root.now.getTime() - time) / 60000);
        if (minutes < 1)
            return Strings.text("notifications.time.just_now");
        if (minutes < 60)
            return Strings.text("notifications.time.minutes_ago").replace("{minutes}", minutes);
        const today = new Date(root.now.getFullYear(), root.now.getMonth(), root.now.getDate());
        if (then >= today)
            return Strings.text("notifications.time.hours_ago").replace("{hours}", Math.floor(minutes / 60));
        const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1);
        if (then >= yesterday)
            return Strings.text("notifications.time.yesterday");
        return Strings.formatDate(then, "common.format.date_short");
    }

    // An app_icon as an image source: an absolute path or file URI, or an icon theme name (notification spec, icons and images); "" for none or anything else, whose value is not logged as it may carry credentials.
    function iconSource(key: int, icon: string): string {
        if (icon === "")
            return "";
        if (icon.startsWith("/"))
            return "file://" + icon;
        if (icon.startsWith("file:///"))
            return icon;
        if (icon.includes(":") || icon.includes("/")) {
            console.warn(`notifications: #${key} app icon is neither a file nor an icon name, not loaded`);
            return "";
        }
        return Quickshell.iconPath(icon, true);
    }

    function indexOf(model: ListModel, key: int): int {
        for (let i = 0; i < model.count; i++) {
            if (model.get(i).key === key)
                return i;
        }
        return -1;
    }

    function popupIndex(popup: int): int {
        for (let i = 0; i < root.popups.count; i++) {
            if (root.popups.get(i).popup === popup)
                return i;
        }
        return -1;
    }

    // The bubble of a notification that is not leaving, -1 if there is none.
    function stayingPopup(key: int): int {
        for (let i = 0; i < root.popups.count; i++) {
            const row = root.popups.get(i);
            if (row.key === key && !row.leaving)
                return i;
        }
        return -1;
    }

    // appIcon is the image source (iconSource), not the sender's value.
    function fields(key: int, notification: Notification): var {
        const critical = notification.urgency === NotificationUrgency.Critical;
        const timeout = notification.expireTimeout;
        const actions = Array.from(notification.actions);
        return {
            appName: notification.appName,
            appIcon: root.iconSource(key, notification.appIcon),
            summary: notification.summary,
            body: notification.body,
            critical: critical,
            image: notification.image,
            timeout: critical || timeout === 0 ? 0 : (timeout > 0 ? timeout : Theme.motion.duration.notificationTimeout),
            actions: actions.filter(action => action.identifier !== "default").map(action => ({
                        identifier: action.identifier,
                        text: action.text
                    })),
            hasDefault: actions.some(action => action.identifier === "default")
        };
    }

    function receive(notification: Notification): void {
        const key = root.nextKey++;
        const data = root.fields(key, notification);
        console.info(`notifications: #${key} from "${data.appName}", urgency ${NotificationUrgency.toString(notification.urgency)}`);
        root.history.insert(0, {
            key: key,
            appName: data.appName,
            appIcon: data.appIcon,
            summary: data.summary,
            body: data.body,
            critical: data.critical,
            time: Date.now()
        });
        while (root.history.count > root.historyLimit)
            root.forget(root.history.get(root.history.count - 1).key);
        NotificationState.unreadCount++;
        if (!root.popupAllowed(data)) {
            // No bubble: the server closes it as soon as this handler returns.
            notification.tracked = false;
            return;
        }
        notification.tracked = true;
        root.live[key] = notification;
        root.watchedActions[key] = [];
        root.watchActions(key);
        root.showPopup(key, data);
        notification.closed.connect(() => root.closedBySender(key));
        for (const signal of [notification.appNameChanged, notification.appIconChanged, notification.summaryChanged, notification.bodyChanged, notification.urgencyChanged, notification.imageChanged, notification.expireTimeoutChanged])
            signal.connect(() => root.replaced(key));
        notification.actionsChanged.connect(() => {
            root.watchActions(key);
            root.replaced(key);
        });
    }

    // The sender's sound hints come before the urgency's sound (notification spec, hints).
    function playSound(key: int): void {
        const notification = root.live[key];
        // Closed since its bubble was made.
        if (!notification)
            return;
        const hints = notification.hints;
        if (hints["suppress-sound"] === true)
            return;
        if (hints["sound-file"])
            sound.playFile(hints["sound-file"]);
        else
            sound.playEvent(hints["sound-name"] || (notification.urgency === NotificationUrgency.Critical ? "dialog-warning" : "message-new-instant"));
    }

    function popupAllowed(data: var): bool {
        return !NotificationState.dnd || data.critical;
    }

    function showPopup(key: int, data: var): void {
        root.popups.insert(0, Object.assign({
            popup: root.nextPopup++,
            key: key,
            time: Date.now(),
            closing: false,
            leaving: false
        }, data));
        // A replacement signals each property on its own, and QML reads hints as they were until their own signal, so the sound is chosen once all have changed.
        Qt.callLater(() => root.playSound(key));
    }

    // An action whose text alone changes emits only its own textChanged. Quickshell deletes the actions it replaced right after actionsChanged, which drops their connections, so only the current ones are kept.
    function watchActions(key: int): void {
        const watched = root.watchedActions[key];
        const current = Array.from(root.live[key].actions);
        for (const action of current) {
            if (!watched.includes(action))
                action.textChanged.connect(() => root.replaced(key));
        }
        root.watchedActions[key] = current;
    }

    // The sender replaced the notification (replaces_id): its bubble, a new one if it has none or its bubble is leaving, and its history entry show the new content.
    function replaced(key: int): void {
        const notification = root.live[key];
        if (!notification)
            throw new Error(`notifications: #${key} changed after it was closed`);
        const data = root.fields(key, notification);
        const popup = root.stayingPopup(key);
        if (popup >= 0)
            root.popups.set(popup, data);
        else if (root.popupAllowed(data))
            root.showPopup(key, data);
        const entry = root.indexOf(root.history, key);
        if (entry >= 0)
            root.history.set(entry, {
                appName: data.appName,
                appIcon: data.appIcon,
                summary: data.summary,
                body: data.body,
                critical: data.critical
            });
    }

    function closedBySender(key: int): void {
        delete root.live[key];
        delete root.watchedActions[key];
        const popup = root.stayingPopup(key);
        if (popup >= 0)
            root.popups.setProperty(popup, "closing", true);
    }

    // Called by a bubble as its exit begins: a replacement from now on gets a new bubble instead of this one.
    function leavePopup(popup: int): void {
        const index = root.popupIndex(popup);
        if (index < 0)
            throw new Error(`notifications: no bubble ${popup} to leave`);
        root.popups.setProperty(index, "leaving", true);
    }

    // Called by a bubble once its exit animation is over. reason "expire" or "dismiss" closes the notification on the bus; "none" leaves it as it is: closed by its sender or by an action, or kept open by a resident one. A notification shown again by a replacement meanwhile stays open.
    function removePopup(popup: int, reason: string): void {
        const index = root.popupIndex(popup);
        if (index < 0)
            throw new Error(`notifications: no bubble ${popup} to remove`);
        const row = root.popups.get(index);
        const key = row.key;
        if (reason === "expire")
            root.lastExpiredLifetime = Date.now() - row.time;
        root.popups.remove(index);
        const notification = root.live[key];
        if (!notification)
            return;
        if (root.indexOf(root.popups, key) >= 0) {
            console.info(`notifications: #${key} was shown again, its earlier bubble closes without closing it`);
            return;
        }
        if (reason === "expire")
            notification.expire();
        else if (reason === "dismiss")
            notification.dismiss();
        else if (root.indexOf(root.history, key) < 0)
            notification.dismiss();
    }

    // Removes a history entry; a notification still open on the bus without a bubble (a resident one) is dismissed with it.
    function forget(key: int): void {
        const entry = root.indexOf(root.history, key);
        if (entry < 0)
            throw new Error(`notifications: no history entry #${key}`);
        root.history.remove(entry);
        const notification = root.live[key];
        if (notification && root.indexOf(root.popups, key) < 0)
            notification.dismiss();
    }

    // An action from a bubble; a bubble that is gone or leaving no longer stands for the notification, which a replacement may have changed.
    function invoke(popup: int, identifier: string): void {
        const index = root.popupIndex(popup);
        if (index < 0 || root.popups.get(index).leaving) {
            console.info(`notifications: bubble ${popup} is gone or leaving, action "${identifier}" not sent`);
            return;
        }
        const key = root.popups.get(index).key;
        const notification = root.live[key];
        if (!notification) {
            console.warn(`notifications: #${key} is already closed, action "${identifier}" not sent`);
            return;
        }
        const action = Array.from(notification.actions).find(action => action.identifier === identifier);
        if (!action)
            throw new Error(`notifications: #${key} has no action "${identifier}"`);
        console.info(`notifications: #${key} action "${identifier}"`);
        action.invoke();
    }

    // Removes the entry after motion.duration.base, while its row collapses; unreadCount stays.
    function removeHistory(key: int): void {
        if (root.pending(key))
            return;
        root.removing = root.removing.concat([
            {
                key: key,
                due: Date.now() + Theme.motion.duration.base
            }
        ]);
        if (!removalTimer.running) {
            removalTimer.interval = Theme.motion.duration.base;
            removalTimer.start();
        }
    }

    function pending(key: int): bool {
        return root.removing.some(item => item.key === key);
    }

    // Starts a clear-all of the entries in the history now; they are removed once the history has faded out its steps (groups), whether or not it is still shown. Returns false while one is running.
    function beginClear(steps: int): bool {
        if (root.clearing)
            return false;
        NotificationState.unreadCount = 0;
        const keys = [];
        for (let i = 0; i < root.history.count; i++)
            keys.push(root.history.get(i).key);
        console.info(`notifications: clearing ${keys.length} history entries`);
        root.clearing = true;
        clearTimer.keys = keys;
        clearTimer.interval = Math.max(0, Math.min(steps - 1, root.clearStaggered)) * Theme.motion.duration.stagger + Theme.motion.duration.base;
        clearTimer.start();
        return true;
    }

    function clear(keys: list<int>): void {
        for (const key of keys) {
            if (root.indexOf(root.history, key) >= 0)
                root.forget(key);
        }
    }

    // Clears at once, without the fade.
    function clearAll(): void {
        NotificationState.unreadCount = 0;
        console.info(`notifications: clearing ${root.history.count} history entries at once`);
        while (root.history.count > 0)
            root.forget(root.history.get(0).key);
    }

    function checkOwner(): void {
        if (ownerCheck.running)
            root.recheck = true;
        else
            ownerCheck.running = true;
    }

    function ownerChecked(exitCode: int, stdout: string, stderr: string): void {
        if (root.recheck) {
            root.recheck = false;
            ownerCheck.running = true;
            return;
        }
        if (exitCode !== 0) {
            // Between two owners the name has none; the next NameOwnerChanged triggers another check.
            console.error(`notifications: org.freedesktop.Notifications has no owner: ${stderr.trim()}`);
            root.serviceTaken = false;
            return;
        }
        const owner = JSON.parse(stdout).data[0];
        root.serviceTaken = owner !== Quickshell.processId;
        if (root.serviceTaken)
            console.error(`notifications: org.freedesktop.Notifications is owned by process ${owner}, not this shell (${Quickshell.processId}); notifications will not arrive`);
        else
            console.info("notifications: this shell owns org.freedesktop.Notifications");
    }

    Timer {
        id: clearTimer

        property list<int> keys: []

        onTriggered: {
            root.clear(keys);
            root.clearing = false;
        }
    }

    Timer {
        id: removalTimer

        onTriggered: {
            const now = Date.now();
            for (const item of root.removing) {
                if (item.due <= now && root.indexOf(root.history, item.key) >= 0)
                    root.forget(item.key);
            }
            root.removing = root.removing.filter(item => item.due > now);
            if (root.removing.length === 0)
                return;
            interval = root.removing[0].due - now;
            start();
        }
    }

    SystemClock {
        id: clock

        precision: SystemClock.Minutes
    }

    Connections {
        target: PanelState

        function onControlCenterOpenChanged(): void {
            if (PanelState.controlCenterOpen)
                NotificationState.unreadCount = 0;
        }
    }

    NotificationServer {
        keepOnReload: false
        bodySupported: true
        bodyMarkupSupported: false
        bodyHyperlinksSupported: false
        bodyImagesSupported: false
        actionsSupported: true
        imageSupported: true
        persistenceSupported: true
        extraHints: ["sound"]

        onNotification: notification => root.receive(notification)
        // Emitted once the server is live, after it has tried to take the bus name.
        onTrackedNotificationsChanged: root.checkOwner()
    }

    Sound {
        id: sound

        player: "notifications"
    }

    Process {
        id: ownerCheck

        command: ["busctl", "--user", "--json=short", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s", "org.freedesktop.Notifications"]
        stdout: StdioCollector {
            id: ownerOut
        }
        stderr: StdioCollector {
            id: ownerErr
        }
        onExited: exitCode => root.ownerChecked(exitCode, ownerOut.text, ownerErr.text)
    }

    // Every change of the name's owner (another daemon starting or quitting) checks the owner again.
    Process {
        running: true
        // dbus-monitor flushes per message (busctl buffers; dbus-broker matches no sender='org.freedesktop.DBus'); setpriv sends it SIGTERM when the shell dies.
        command: ["setpriv", "--pdeathsig", "TERM", "dbus-monitor", "--session", "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.freedesktop.Notifications'"]
        stdout: SplitParser {
            onRead: () => root.checkOwner()
        }
        onExited: exitCode => console.error(`notifications: dbus-monitor exited with ${exitCode}; owner changes of org.freedesktop.Notifications are no longer noticed`)
    }
}
