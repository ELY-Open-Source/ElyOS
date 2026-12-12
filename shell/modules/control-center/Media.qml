pragma ComponentBehavior: Bound

// The MPRIS player the control center shows (docs/design.md section 10): the one that last changed its playback state, else the first playing, else the first, kept while the seek slider is held, whose drag a track change ends; only a local file is shown as its cover; its position is read again every second while it plays and polling is on.
import QtQuick
import Quickshell.Services.Mpris
import qs
import "../bar/format.mjs" as Format

Item {
    id: root

    property bool polling: false
    // The player whose playback state changed last.
    property MprisPlayer changed: null
    // Mpris.players's type is not exposed to QML tooling with its values, so it is read through var.
    readonly property var model: Mpris.players
    readonly property list<MprisPlayer> players: model.values
    readonly property MprisPlayer chosen: changed !== null && players.includes(changed) ? changed : players.find(found => found.isPlaying) ?? players[0] ?? null
    // Set while the seek slider is held: the drag stays on the player it began on, and ends when that player goes.
    property bool held: false
    property MprisPlayer kept: null
    // The held player changed its track: the drag ends, so no later move seeks the new track.
    property bool lost: false
    readonly property MprisPlayer player: held ? kept : chosen
    readonly property string artUrl: player?.trackArtUrl ?? ""
    // Other schemes are not fetched: no request goes out unasked, and no signed address reaches the log through Qt's load errors (D24).
    readonly property string cover: artUrl.startsWith("file://") ? artUrl : ""
    readonly property string title: player === null ? "" : player.trackTitle !== "" ? player.trackTitle : Strings.text("control.media.unknown_title")
    readonly property string artist: player === null ? "" : player.trackArtist !== "" ? player.trackArtist : Strings.text("control.media.unknown_artist")
    readonly property bool timed: player !== null && player.positionSupported && player.lengthSupported && player.length > 0
    // Played share in percent.
    readonly property real progress: timed ? Math.max(0, Math.min(100, player.position / player.length * 100)) : 0
    readonly property string position: Format.fill(Strings.text("control.media.position"), {
        position: clock(timed ? player.position : 0),
        length: clock(timed ? player.length : 0)
    })

    // Seconds as m:ss, or h:mm:ss from an hour.
    function clock(seconds: real): string {
        const whole = Math.floor(seconds);
        const pad = value => String(value).padStart(2, "0");
        const minutes = Math.floor(whole / 60);
        return minutes >= 60 ? `${Math.floor(minutes / 60)}:${pad(minutes % 60)}:${pad(whole % 60)}` : `${minutes}:${pad(whole % 60)}`;
    }

    function seek(percent: real): void {
        if (!timed || !player.canSeek)
            throw new Error(`control-center: player ${player?.identity ?? "none"} cannot seek`);
        console.info(`control-center: seeking ${player.identity} to ${Math.round(percent)}%`);
        player.position = player.length * percent / 100;
    }

    onPlayerChanged: console.info(`control-center: media player ${player === null ? "none" : player.identity}`)
    onArtUrlChanged: {
        if (artUrl !== "" && !artUrl.startsWith("file://"))
            console.info(`control-center: cover of ${player.identity} not shown: ${artUrl.split(":")[0]} is not a local file`);
    }
    onHeldChanged: lost = false

    Connections {
        target: root.held ? root.kept : null

        function onTrackChanged(): void {
            console.info(`control-center: ${root.kept.identity} changed its track while seeking, the drag ends`);
            root.lost = true;
        }
    }

    Binding {
        target: root
        property: "kept"
        value: root.chosen
        when: !root.held
        restoreMode: Binding.RestoreNone
    }

    Instantiator {
        model: Mpris.players

        Connections {
            required property MprisPlayer modelData

            target: modelData

            function onPlaybackStateChanged(): void {
                root.changed = modelData;
            }
        }
    }

    Timer {
        // The position text shows whole seconds.
        interval: 1000
        repeat: true
        running: root.polling && root.player !== null && root.player.isPlaying
        onTriggered: root.player.positionChanged()
    }
}
