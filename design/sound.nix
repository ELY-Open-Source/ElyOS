# The freedesktop sound theme "ely-sounds", synthesised from the sound tokens; events it lacks come from the freedesktop theme.
{
  pkgs,
  tokens,
}:
let
  themeName = "ely-sounds";
  # The event names of each sound in sound.notes.
  events = {
    message = [
      "message-new-instant"
      "message"
    ];
    information = [ "dialog-information" ];
    question = [
      "dialog-question"
      "window-question"
    ];
    warning = [ "dialog-warning" ];
    error = [
      "dialog-error"
      "suspend-error"
    ];
    complete = [ "complete" ];
    volume = [ "audio-volume-change" ];
    connect = [
      "device-added"
      "power-plug"
      "network-connectivity-established"
    ];
    disconnect = [
      "device-removed"
      "power-unplug"
      "network-connectivity-lost"
    ];
    bell = [
      "bell"
      "window-attention"
    ];
  };
  config = pkgs.writeText "sounds.json" (
    builtins.toJSON {
      inherit events;
      inherit (tokens) sound;
      name = themeName;
    }
  );
in
pkgs.runCommand themeName
  {
    nativeBuildInputs = [ pkgs.python3 ];
    passthru = { inherit themeName; };
  }
  ''
    python3 ${./sound.py} ${config} $out/share/sounds/${themeName}
  ''
