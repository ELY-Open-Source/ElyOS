pragma Singleton

// The weather at ely.desktop.weather.location from Open-Meteo (docs/design.md section 7, weather): asked at start and every interval; with no location it asks nothing.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.state
import "weather.mjs" as Forecast

Singleton {
    id: root

    // Set anew by reread(): FileView tells no change that a blocking read finds.
    property var config: JSON.parse(configFile.text())
    readonly property var location: config.location
    // The last forecast read (weather.mjs parse), null before the first; it stays when a later request fails.
    property var forecast: null
    // When the forecast arrived.
    property date updated
    // The last request failed.
    property bool failed: false
    readonly property string status: location === null ? "unset" : forecast !== null ? "ready" : failed ? "error" : "loading"
    // The number of the last request sent.
    property int sent: 0
    // The request that waits for its answer, null when none does; an answer from any other is dropped.
    property var pending: null

    function fail(message: string): void {
        console.error(`weather: request ${sent} ${message}`);
        failed = true;
    }

    function drop(): void {
        const xhr = pending;
        pending = null;
        deadline.stop();
        xhr?.abort();
    }

    // Drops the waiting request as failed: a request with no answer by the deadline or by the next request.
    function abandon(reason: string): void {
        fail(reason);
        drop();
    }

    // The system may have switched to another location: what is known of the old one goes, and the new one is asked for at once.
    function reread(): void {
        const before = JSON.stringify(config);
        configFile.reload();
        const now = JSON.parse(configFile.text());
        if (JSON.stringify(now) === before)
            return;
        console.info("weather: the settings have changed");
        updates.stop();
        drop();
        forecast = null;
        failed = false;
        config = now;
        updates.running = location !== null;
    }

    function request(): void {
        if (pending !== null)
            abandon("had no answer before the next request");
        const id = ++sent;
        console.info(`weather: request ${id} sent`);
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return;
            if (xhr !== root.pending) {
                console.warn(`weather: request ${id} ended after it was dropped`);
                return;
            }
            root.pending = null;
            deadline.stop();
            if (xhr.status !== 200) {
                root.fail(`failed with HTTP status ${xhr.status}`);
                return;
            }
            let read;
            try {
                read = Forecast.parse(xhr.responseText);
            } catch (error) {
                root.fail(`has a reply that cannot be read: ${error.message}`);
                return;
            }
            root.forecast = read;
            root.updated = new Date();
            root.failed = false;
            console.info(`weather: request ${id} answered`);
        };
        pending = xhr;
        xhr.open("GET", Forecast.url(config.endpoint, location));
        xhr.send();
        deadline.restart();
    }

    Component.onCompleted: {
        if (location === null)
            console.info("weather: no location is set, nothing is asked");
        else
            updates.start();
    }

    Connections {
        target: SettingsState

        function onApplied(): void {
            root.reread();
        }
    }

    Timer {
        id: updates

        interval: root.config.interval * 1000
        repeat: true
        triggeredOnStart: true
        onTriggered: root.request()
    }

    Timer {
        id: deadline

        interval: 30000
        onTriggered: root.abandon(`had no answer in ${interval / 1000} s`)
    }

    FileView {
        id: configFile

        path: "/etc/ely/weather.json"
        // text() after reload() reads the file then and there; with blockLoading it would still be the old one.
        blockAllReads: true
    }
}
