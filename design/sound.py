"""Writes every sound of config.json as a WAV file under its first event name, with links for the other names, and the theme's index."""

import json
import math
import struct
import sys
import wave
from pathlib import Path

RATE = 48000
# The decay ends 60 dB down.
DECAYS = math.log(1000)


def tone(frequency, token, count):
    attack, decay = token["attack"] * RATE / 1000, token["decay"] * RATE / 1000
    for index in range(count):
        level = index / attack if index < attack else math.exp((attack - index) / decay)
        phase = 2 * math.pi * frequency * index / RATE
        yield level * (math.sin(phase) + token["overtone"] * level * math.sin(2 * phase))


def render(notes, token):
    stagger = round(token["stagger"] * RATE / 1000)
    count = round((token["attack"] + token["decay"] * DECAYS) * RATE / 1000)
    samples = [0.0] * (stagger * (len(notes) - 1) + count)
    for position, frequency in enumerate(notes):
        for index, value in enumerate(tone(frequency, token, count)):
            samples[position * stagger + index] += value
    scale = token["level"] * 32767 / max(map(abs, samples))
    return struct.pack(f"<{len(samples)}h", *(round(value * scale) for value in samples))


def main(config, out):
    token, events = config["sound"], config["events"]
    if token["notes"].keys() != events.keys():
        sys.exit(f"sound.notes and the events differ: {sorted(token['notes'].keys() ^ events.keys())}")
    names = [name for group in events.values() for name in group]
    if len(names) != len(set(names)):
        sys.exit(f"an event has two sounds: {sorted(names)}")
    stereo = out / "stereo"
    stereo.mkdir(parents=True)
    for sound, (first, *others) in events.items():
        with wave.open(str(stereo / f"{first}.wav"), "wb") as file:
            file.setnchannels(1)
            file.setsampwidth(2)
            file.setframerate(RATE)
            file.writeframes(render(token["notes"][sound], token))
        for name in others:
            (stereo / f"{name}.wav").symlink_to(f"{first}.wav")
    (out / "index.theme").write_text(
        f"[Sound Theme]\nName={config['name']}\nInherits=freedesktop\nDirectories=stereo\n\n[stereo]\nOutputProfile=stereo\n"
    )


main(json.loads(Path(sys.argv[1]).read_text()), Path(sys.argv[2]))
