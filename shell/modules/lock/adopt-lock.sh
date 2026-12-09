#!/bin/sh
# The lock screen of this Hyprland instance that runs from before this shell: exits 3 when there is none; else holds its unit's status file (modules/nixos/ely-desktop/lock.nix), prints its unit, waits for its process to end and exits 0 if the status it left there is the unlocked status $1, 1 if not.
set -u

units=$(systemctl --user list-units --state=active,activating --plain --no-legend -- "ely-lock-$HYPRLAND_INSTANCE_SIGNATURE-*.service") || exit
if [ -z "$units" ]; then
    exit 3
fi
unit=${units%% *}
file="$XDG_RUNTIME_DIR/${unit%.service}.status"
exec 8< "$file" || exit
flock -s 8 || exit
pid=$(systemctl --user show --property=MainPID --value -- "$unit") || exit
echo "$unit"
if [ "$pid" -ne 0 ]; then
    tail --pid="$pid" --follow /dev/null || exit
fi
status=$(cat -- "$file") || exit
flock -u 8
if flock -n -x 8; then
    rm -f -- "$file"
fi
if [ "$status" = "$1" ]; then
    exit 0
fi
echo "$unit ended with status '$status', not the unlocked status $1" >&2
exit 1
