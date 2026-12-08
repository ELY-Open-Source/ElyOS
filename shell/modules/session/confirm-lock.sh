#!/bin/sh
# Confirms lock lock for the session menu (docs/design.md section 13): exits 0 once Hyprland reports the session locked; the menu ends the whole wait with SIGKILL at its deadline.
# Usage: confirm-lock.sh QS INTERVAL QUERY_SECONDS, QS the shell's own qs (for lock state), INTERVAL the seconds between checks, QUERY_SECONDS the time one query gets.
# Each query runs under timeout --signal=KILL, so nothing it starts outlives QUERY_SECONDS; a query that runs out counts as not answered this time.
# Exits non-zero at once with the reason on stderr when Hyprland says the session is not locked and the lock screen can no longer come: the shell no longer runs ely-lock and no lock unit of this Hyprland instance (ely-lock-<instance>-<id>.service) is active or activating.
set -eu

if [ $# -ne 3 ]; then
    echo "usage: confirm-lock.sh QS INTERVAL QUERY_SECONDS" >&2
    exit 2
fi
qs=$1
interval=$2
query_seconds=$3
units="ely-lock-$HYPRLAND_INSTANCE_SIGNATURE-*.service"
# timeout's status once it has ended a query with SIGKILL, which ends timeout itself too.
ran_out=137

# Runs one query; sets answer and returns 0 when it answered, returns 1 when it ran out of time, and exits with its status when it failed.
ask() {
    status=0
    answer=$(timeout --signal=KILL "$query_seconds" "$@") || status=$?
    case $status in
    0) return 0 ;;
    "$ran_out") return 1 ;;
    *) exit "$status" ;;
    esac
}

while :; do
    if ask hyprctl locked; then
        if [ "$answer" = true ]; then
            exit 0
        fi
        if ask "$qs" ipc call -- lock state; then
            case $answer in
            *'"running":true'*) ;;
            *)
                if ask systemctl --user list-units --state=active,activating --plain --no-legend -- "$units"; then
                    if [ -z "$answer" ]; then
                        echo "no lock screen unit $units is active or activating and the session is not locked" >&2
                        exit 1
                    fi
                fi
                ;;
            esac
        fi
    fi
    sleep "$interval"
done
