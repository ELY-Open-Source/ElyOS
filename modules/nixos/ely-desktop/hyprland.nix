# ely.desktop's shell launcher (ely-shell) and its supervisor; the user's Hyprland config that starts it is modules/home/hyprland.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  design = import ../../../design {
    inherit pkgs lib;
    inherit (config.ely.desktop) tokens;
  };
  # The one program of mesa-demos the shell runs.
  eglinfo =
    pkgs.runCommand "eglinfo" { }
      "install -D ${pkgs.mesa-demos}/bin/eglinfo $out/bin/eglinfo";
  # Supervises the main shell of the caller's Hyprland instance from inside the caller's login session, where logind and polkit judge its session actions: a shell that fails starts again a second later while the instance's Hyprland (its parent) runs, at most five starts a minute, each from the current system so a switch reaches it. Its notes and the shell's output go to the journal as ely-shell (ely-shell below).
  supervise = pkgs.writeShellScript "ely-shell-supervise" ''
    note() {
      echo "ely-shell: $1"
    }
    if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || [ -z "''${QS_CONFIG_PATH:-}" ]; then
      note "HYPRLAND_INSTANCE_SIGNATURE or QS_CONFIG_PATH is not set, no Hyprland session to run the shell in"
      exit 1
    fi
    # The start time of process $1, so a pid reused after that process ended does not count as it.
    born() {
      local stat
      read -r stat < "/proc/$1/stat" || return
      stat=''${stat##*) }
      set -- $stat
      echo "''${20}"
    }
    # Hyprland's exec_cmd starts ely-shell as a child of the instance's Hyprland, and ely-shell and systemd-cat exec into this script.
    hyprland=$PPID
    if ! started=$(born "$hyprland"); then
      note "its parent $hyprland, the instance's Hyprland, has ended, not running the shell"
      exit 1
    fi
    starts=("$SECONDS")
    while :; do
      status=0
      /run/current-system/sw/bin/ely-shell --path "$QS_CONFIG_PATH" || status=$?
      case $status in
        0 | 129 | 130 | 143)
          note "the shell exited with $status"
          exit 0
          ;;
      esac
      ${lib.getExe' pkgs.coreutils "sleep"} 1
      if [ "$(born "$hyprland" 2> /dev/null)" != "$started" ]; then
        note "the shell exited with $status and its Hyprland instance is gone, not starting it again"
        exit 0
      fi
      recent=()
      for start in "''${starts[@]}"; do
        if [ $((SECONDS - start)) -lt 60 ]; then
          recent+=("$start")
        fi
      done
      if [ "''${#recent[@]}" -ge 5 ]; then
        note "the shell exited with $status and started 5 times within 60 s, not starting it again"
        exit 1
      fi
      note "the shell exited with $status, starting it again"
      starts=("''${recent[@]}" "$SECONDS")
    done
  '';
  # Without arguments it runs the supervisor with journald's stream socket as its output, which the shell inherits: Hyprland's exec_cmd gives its children /dev/null, and no process stands between the shell and journald. With arguments (ipc, --path, …) Quickshell runs itself, with Ely.Generated (Theme, compiled shaders) first on the QML import path and only the shell given the zh_CN (pinyin) collation the launcher sorts by.
  elyShell = pkgs.writeShellScriptBin "ely-shell" ''
    if [ "$#" -eq 0 ]; then
      exec ${lib.getExe' config.systemd.package "systemd-cat"} --identifier=ely-shell ${supervise}
    fi
    # LC_ALL would override LC_COLLATE: its value moves to every other category, so only collation changes.
    if [ -n "''${LC_ALL-}" ]; then
      for category in LANG LC_CTYPE LC_NUMERIC LC_TIME LC_MONETARY LC_MESSAGES LC_PAPER LC_NAME LC_ADDRESS LC_TELEPHONE LC_MEASUREMENT LC_IDENTIFICATION; do
        export "$category=$LC_ALL"
      done
      unset LC_ALL
    fi
    export LC_COLLATE=zh_CN.UTF-8
    # The launcher runs its terminal receipt helper (modules/launcher/terminal.pl) with this perl.
    export ELY_PERL=${lib.getExe pkgs.perl}
    # The wallpaper (modules/background/Background.qml) asks it whether a GPU renders; tests give the shell another program.
    export ELY_EGLINFO=''${ELY_EGLINFO-${eglinfo}/bin/eglinfo}
    export QML_IMPORT_PATH=${design.qmlModule}''${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}
    exec ${lib.getExe pkgs.quickshell} "$@"
  '';
in
{
  config = lib.mkIf config.ely.desktop.enable {
    i18n.extraLocales = [ "zh_CN.UTF-8/UTF-8" ];
    # ely-shell, the shell and its generated module are reached through paths that follow system switches, so restarting the shell picks up new tokens.
    environment = {
      etc."ely/shell".source = ../../../shell;
      systemPackages = [ elyShell ];
      # `qs ipc call` (shortcuts, tests) and the shell itself both find the shell config through this.
      sessionVariables.QS_CONFIG_PATH = "/etc/ely/shell";
    };
  };
}
