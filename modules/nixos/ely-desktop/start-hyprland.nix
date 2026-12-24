# Starts Hyprland once its user may open the graphics cards of the session's seat. logind lets a session start before udev has given its user the seat's devices (systemd 262.2 login/logind-seat.c, seat_trigger_devices); without a GPU Mesa opens the card itself, and Hyprland aborts where it may not (TASKS.md T79i).
{
  lib,
  pkgs,
  config,
}:
let
  systemd = "${config.systemd.package}/bin";
  # As long as `udevadm settle` waits by default.
  seconds = 120;
in
pkgs.writeShellScript "ely-start-hyprland" ''
  log() {
    echo "$1" | ${systemd}/systemd-cat --identifier=ely-start-hyprland
  }
  # Prints the cards to wait for: there, of this seat as far as udev says, and not open to this user.
  closed() {
    for card in /dev/dri/card*; do
      if [ ! -e "$card" ] || [ -w "$card" ]; then
        continue
      elif of=$(${systemd}/udevadm info --query=property --property=ID_SEAT --value --name="$card" 2>&1); then
        # As logind has it, a device without the property is seat0's.
        [ "''${of:-seat0}" != "''${XDG_SEAT:-seat0}" ] || echo -n " $card"
      elif [ -e "$card" ]; then
        echo -n " $card (its seat is unknown: $of)"
      fi
    done
  }
  deadline=$((SECONDS + ${toString seconds}))
  before=
  while cards=$(closed); [ -n "$cards" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      log "Hyprland is not started, after ${toString seconds} s these are still not open to $USER:$cards"
      exit 1
    fi
    [ "$cards" = "$before" ] || log "waiting for udev to open to $USER:$cards"
    before=$cards
    ${pkgs.coreutils}/bin/sleep 0.1
  done
  [ -z "$before" ] || log "no graphics card is left to wait for"
  exec ${lib.getExe' config.programs.hyprland.package "start-hyprland"}
''
