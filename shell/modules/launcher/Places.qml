// The places Open-Meteo knows by a name (docs/design.md section 8, TASKS.md D96), asked only by search(); neither the name nor what is found is logged.
import QtQml
import Quickshell
import "places.mjs" as Search

Scope {
    id: root

    required property string endpoint
    // The name asked for last.
    property string asked: ""
    // "" before a search, then "searching", then "found" or "failed".
    property string stage: ""
    // The places found (places.mjs parse).
    property var found: []
    property int sent: 0
    // The request that waits for its answer; an answer from any other is dropped.
    property var pending: null

    // The rows of what was found are listed until the stage leaves "found": it changes first.
    function reset(): void {
        drop();
        stage = "";
        asked = "";
        found = [];
    }

    function drop(): void {
        const xhr = pending;
        pending = null;
        deadline.stop();
        xhr?.abort();
    }

    function fail(message: string): void {
        console.error(`launcher: place search ${sent} ${message}`);
        stage = "failed";
    }

    function search(name: string): void {
        drop();
        const id = ++sent;
        console.info(`launcher: place search ${id} sent`);
        stage = "searching";
        asked = name;
        found = [];
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || xhr !== root.pending)
                return;
            root.pending = null;
            deadline.stop();
            if (xhr.status !== 200) {
                root.fail(`failed with HTTP status ${xhr.status}`);
                return;
            }
            let places;
            try {
                places = Search.parse(xhr.responseText);
            } catch (error) {
                root.fail(`has a reply that cannot be read: ${error.message}`);
                return;
            }
            console.info(`launcher: place search ${id} found ${places.length}`);
            root.found = places;
            root.stage = "found";
        };
        pending = xhr;
        xhr.open("GET", Search.url(endpoint, name));
        xhr.send();
        deadline.restart();
    }

    Timer {
        id: deadline

        interval: 10000
        onTriggered: {
            root.drop();
            root.fail(`had no answer in ${interval / 1000} s`);
        }
    }
}
