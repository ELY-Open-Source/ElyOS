#!/bin/sh
# Confirms lock lock for the session menu (docs/design.md section 13): exits 0 once Hyprland reports the session locked; the menu bounds the whole wait with timeout.
# Usage: confirm-lock.sh QS INTERVAL, QS the shell's own qs (for lock state), INTERVAL the seconds between checks.
# Exits non-zero at once with the reason on stderr when the lock screen can no longer come: the shell no longer starts it and its unit is neither active nor activating.
set -eu

if [ $# -ne 2 ]; then
    echo "usage: confirm-lock.sh QS INTERVAL" >&2
    exit 2
fi
qs=$1
interval=$2
unit="ely-lock-$HYPRLAND_INSTANCE_SIGNATURE.service"

while :; do
    locked=$(hyprctl locked)
    if [ "$locked" = true ]; then
        exit 0
    fi
    state=$("$qs" ipc call -- lock state)
    case $state in
    *'"starting":true'*) ;;
    *)
        active=$(systemctl --user show --property=ActiveState --value -- "$unit")
        case $active in
        active | activating) ;;
        *)
            echo "the lock screen unit $unit is $active and the session is not locked" >&2
            exit 1
            ;;
        esac
        ;;
    esac
    sleep "$interval"
done
