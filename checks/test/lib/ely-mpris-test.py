import sys
import time

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

ROOT = "org.mpris.MediaPlayer2"
PLAYER = "org.mpris.MediaPlayer2.Player"
PATH = "/org/mpris/MediaPlayer2"
# Next moves from the first track to the second; the first's cover is a signed https address that must not reach the shell's log.
TRACKS = [
    (dbus.ObjectPath("/org/ely/test/track/1"), "Ely 测试曲", "https://ely.invalid/cover.png?signature=ely-secret"),
    (dbus.ObjectPath("/org/ely/test/track/2"), "Ely 测试曲二", ""),
]
NAME = sys.argv[1]
LENGTH = 180_000_000


class Player(dbus.service.Object):
    def __init__(self, bus):
        super().__init__(bus, PATH)
        self.playing = True
        self.since = time.monotonic()
        self.offset = 0
        self.track = 0

    def position(self):
        elapsed = int((time.monotonic() - self.since) * 1_000_000) if self.playing else 0
        return min(LENGTH, self.offset + elapsed)

    def properties(self, interface):
        if interface == ROOT:
            return {
                "Identity": "Ely 测试播放器" if NAME == "ElyTest" else f"Ely 测试播放器 {NAME}",
                "CanQuit": False,
                "CanRaise": False,
                "HasTrackList": False,
                "SupportedUriSchemes": dbus.Array([], signature="s"),
                "SupportedMimeTypes": dbus.Array([], signature="s"),
            }
        return {
            "PlaybackStatus": "Playing" if self.playing else "Paused",
            "Metadata": dbus.Dictionary(
                {
                    "mpris:trackid": TRACKS[self.track][0],
                    "mpris:length": dbus.Int64(LENGTH),
                    "mpris:artUrl": TRACKS[self.track][2],
                    "xesam:title": TRACKS[self.track][1],
                    "xesam:artist": dbus.Array(["Ely 乐队"], signature="s"),
                },
                signature="sv",
            ),
            "Position": dbus.Int64(self.position()),
            "Rate": 1.0,
            "MinimumRate": 1.0,
            "MaximumRate": 1.0,
            "CanGoNext": True,
            "CanGoPrevious": False,
            "CanPlay": True,
            "CanPause": True,
            "CanSeek": True,
            "CanControl": True,
        }

    def set_playing(self, playing):
        self.offset = self.position()
        self.since = time.monotonic()
        self.playing = playing
        print("playing" if playing else "paused", flush=True)
        self.PropertiesChanged(PLAYER, {"PlaybackStatus": self.properties(PLAYER)["PlaybackStatus"]}, [])

    def move(self, position):
        self.offset = max(0, min(LENGTH, position))
        self.since = time.monotonic()
        print(f"position {self.offset // 1_000_000}", flush=True)
        self.Seeked(dbus.Int64(self.offset))

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        return self.properties(interface)[name]

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return self.properties(interface)

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="ssv")
    def Set(self, interface, name, value):
        raise dbus.exceptions.DBusException(f"{name} is read-only", name="org.freedesktop.DBus.Error.PropertyReadOnly")

    @dbus.service.signal(dbus.PROPERTIES_IFACE, signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, invalidated):
        pass

    @dbus.service.signal(PLAYER, signature="x")
    def Seeked(self, position):
        pass

    @dbus.service.method(ROOT)
    def Raise(self):
        pass

    @dbus.service.method(ROOT)
    def Quit(self):
        pass

    @dbus.service.method(PLAYER)
    def PlayPause(self):
        self.set_playing(not self.playing)

    @dbus.service.method(PLAYER)
    def Play(self):
        self.set_playing(True)

    @dbus.service.method(PLAYER)
    def Pause(self):
        self.set_playing(False)

    @dbus.service.method(PLAYER)
    def Stop(self):
        self.set_playing(False)

    @dbus.service.method(PLAYER)
    def Next(self):
        self.track = min(len(TRACKS) - 1, self.track + 1)
        self.offset = 0
        self.since = time.monotonic()
        print("next", flush=True)
        self.PropertiesChanged(PLAYER, {"Metadata": self.properties(PLAYER)["Metadata"]}, [])

    @dbus.service.method(PLAYER)
    def Previous(self):
        print("previous", flush=True)

    @dbus.service.method(PLAYER, in_signature="x")
    def Seek(self, offset):
        self.move(self.position() + offset)

    @dbus.service.method(PLAYER, in_signature="ox")
    def SetPosition(self, track, position):
        if track == TRACKS[self.track][0]:
            self.move(position)

    @dbus.service.method(PLAYER, in_signature="s")
    def OpenUri(self, uri):
        pass


DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
player = Player(bus)
name = dbus.service.BusName(f"org.mpris.MediaPlayer2.{NAME}", bus)
print("ready", flush=True)
GLib.MainLoop().run()
