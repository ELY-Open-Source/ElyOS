#!/bin/sh
# Sets the backlight in use to a percent of its maximum through logind, for the control center's brightness row (docs/design.md section 10).
# Usage: set-brightness.sh PERCENT, a whole number from 0 to 100.
# The backlight is found when this runs: the first directory in /sys/class/backlight in byte order, as Brightness.qml shows it, at its max_brightness now.
# No backlight, an unreadable maximum or a refused logind call exits non-zero with the reason on stderr.
set -eu
export LC_ALL=C

if [ $# -ne 1 ]; then
    echo "usage: set-brightness.sh PERCENT" >&2
    exit 2
fi
percent=$1
case $percent in
'' | *[!0-9]*)
    echo "percent '$percent' is not a whole number" >&2
    exit 2
    ;;
esac
if [ "$percent" -gt 100 ]; then
    echo "percent $percent is over 100" >&2
    exit 2
fi

device=
for path in /sys/class/backlight/*; do
    if [ -d "$path" ]; then
        device=${path##*/}
        break
    fi
done
if [ -z "$device" ]; then
    echo "no backlight in /sys/class/backlight" >&2
    exit 1
fi

if ! maximum=$(cat "/sys/class/backlight/$device/max_brightness"); then
    echo "cannot read the maximum of backlight $device" >&2
    exit 1
fi
case $maximum in
'' | *[!0-9]* | 0)
    echo "backlight $device has no positive maximum: '$maximum'" >&2
    exit 1
    ;;
esac

# Rounded half up, as Math.round; at most the maximum since percent is at most 100.
level=$(((percent * maximum + 50) / 100))
exec busctl call -- org.freedesktop.login1 /org/freedesktop/login1/session/auto org.freedesktop.login1.Session SetBrightness ssu backlight "$device" "$level"
