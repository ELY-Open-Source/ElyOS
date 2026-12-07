pragma Singleton
pragma ComponentBehavior: Bound

// The org.freedesktop.Notifications daemon, the in-memory history and the bubble queue, shared by the bubbles and NotificationHistory (docs/design.md section 9).
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Notifications
import Ely.Generated
import qs
import qs.state

Singleton {
    id: root

    // Newest first: key, appName, appIcon, summary, body, critical, time (ms since the epoch).
    readonly property ListModel history: ListModel {}
    // Bubbles, newest first; only the first size.notification.maxVisible are shown: the history fields plus image, timeout (ms, 0 = never), actions, hasDefault and closing (the sender closed it).
    readonly property ListModel popups: ListModel {}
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
    // The NotificationAction objects whose textChanged is connected, by key.
    property var watchedActions: ({})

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

    // An app_icon as an image source: an absolute path or file URI, or an icon theme name (notification spec, icons and images); "" for none or anything else.
    function iconSource(icon: string): string {
        if (icon === "")
            return "";
        if (icon.startsWith("/"))
            return "file://" + icon;
        if (icon.startsWith("file:///"))
            return icon;
        if (icon.includes(":") || icon.includes("/")) {
            console.warn(`notifications: app icon "${icon}" is neither a file nor an icon name, not loaded`);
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

    function fields(notification: Notification): var {
        const critical = notification.urgency === NotificationUrgency.Critical;
        const timeout = notification.expireTimeout;
        const actions = Array.from(notification.actions);
        return {
            appName: notification.appName,
            appIcon: notification.appIcon,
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
        const data = root.fields(notification);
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

    function popupAllowed(data: var): bool {
        return !NotificationState.dnd || data.critical;
    }

    function showPopup(key: int, data: var): void {
        root.popups.insert(0, Object.assign({
            key: key,
            time: Date.now(),
            closing: false
        }, data));
    }

    // An action whose text alone changes emits only its own textChanged.
    function watchActions(key: int): void {
        const watched = root.watchedActions[key];
        for (const action of Array.from(root.live[key].actions)) {
            if (watched.includes(action))
                continue;
            watched.push(action);
            action.textChanged.connect(() => root.replaced(key));
        }
    }

    // The sender replaced the notification (replaces_id): its bubble, shown again if it had closed, and its history entry show the new content.
    function replaced(key: int): void {
        const notification = root.live[key];
        if (!notification)
            throw new Error(`notifications: #${key} changed after it was closed`);
        const data = root.fields(notification);
        const popup = root.indexOf(root.popups, key);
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
        const popup = root.indexOf(root.popups, key);
        if (popup >= 0)
            root.popups.setProperty(popup, "closing", true);
    }

    // Called by a bubble once its exit animation is over. reason "expire" or "dismiss" closes the notification on the bus; "none" leaves it as it is: closed by its sender or by an action, or kept open by a resident one.
    function removePopup(key: int, reason: string): void {
        const popup = root.indexOf(root.popups, key);
        if (popup < 0)
            throw new Error(`notifications: no bubble #${key} to remove`);
        if (reason === "expire")
            root.lastExpiredLifetime = Date.now() - root.popups.get(popup).time;
        root.popups.remove(popup);
        const notification = root.live[key];
        if (!notification)
            return;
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

    function invoke(key: int, identifier: string): void {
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

    function removeHistory(key: int): void {
        root.forget(key);
    }

    // The keys of the entries a clear-all removes: those in the history when it starts.
    function beginClear(): list<int> {
        NotificationState.unreadCount = 0;
        const keys = [];
        for (let i = 0; i < root.history.count; i++)
            keys.push(root.history.get(i).key);
        console.info(`notifications: clearing ${keys.length} history entries`);
        return keys;
    }

    function clear(keys: list<int>): void {
        for (const key of keys) {
            if (root.indexOf(root.history, key) >= 0)
                root.forget(key);
        }
    }

    function clearAll(): void {
        root.clear(root.beginClear());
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

        onNotification: notification => root.receive(notification)
        // Emitted once the server is live, after it has tried to take the bus name.
        onTrackedNotificationsChanged: root.checkOwner()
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
        // dbus-monitor flushes after every message (busctl monitor buffers into a pipe); dbus-broker's monitors match no bus signal on sender='org.freedesktop.DBus'.
        // setpriv ties the monitor to this process: it gets SIGTERM when the shell dies, however it dies.
        command: ["setpriv", "--pdeathsig", "TERM", "dbus-monitor", "--session", "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.freedesktop.Notifications'"]
        stdout: SplitParser {
            onRead: () => root.checkOwner()
        }
        onExited: exitCode => console.error(`notifications: dbus-monitor exited with ${exitCode}; owner changes of org.freedesktop.Notifications are no longer noticed`)
    }
}
