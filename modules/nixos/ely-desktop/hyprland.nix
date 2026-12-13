# ely.desktop's Hyprland config: look and feel from design/tokens.json, the global shortcuts, and starting the shell; default.nix's session runs it.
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
  lua = builtins.toJSON;
  qs = lib.getExe' pkgs.quickshell "qs";
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  brightnessctl = lib.getExe pkgs.brightnessctl;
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
    export QML_IMPORT_PATH=${design.qmlModule}''${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}
    exec ${lib.getExe pkgs.quickshell} "$@"
  '';
  bind =
    key: command: options:
    "hl.bind(${lua key}, hl.dsp.exec_cmd(${lua command})${
      lib.optionalString (options != "") ", ${options}"
    })\n";
  ipc = target: function: "${qs} ipc call ${target} ${function}";
  configEtc = "ely/hyprland.lua";
  mediaKey = "{ locked = true, repeating = true }";
  hyprlandConfig = pkgs.writeText "hyprland.lua" ''
    ${design.hyprlandLua}
    ${bind "SUPER + Space" (ipc "launcher" "toggle") ""}${
      bind "SUPER + Super_L" (ipc "launcher" "toggle") "{ release = true }"
    }${bind "SUPER + A" (ipc "ai-panel" "toggle") ""}${
      bind "SUPER + N" (ipc "control-center" "toggle") ""
    }${bind "SUPER + SHIFT + N" (ipc "notifications" "toggleDnd") ""}${
      bind "SUPER + L" (ipc "lock" "lock") ""
    }${bind "SUPER + Escape" (ipc "session" "toggle") ""}${
      bind "CTRL + ALT + Delete" (ipc "session" "open") ""
    }${bind "XF86AudioRaiseVolume" "${wpctl} set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+" mediaKey}${
      bind "XF86AudioLowerVolume" "${wpctl} set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%-" mediaKey
    }${bind "XF86AudioMute" "${wpctl} set-mute @DEFAULT_AUDIO_SINK@ toggle" mediaKey}${
      bind "XF86MonBrightnessUp" "${brightnessctl} set 5%+ && ${ipc "osd" "showBrightness"}" mediaKey
    }${
      bind "XF86MonBrightnessDown" "${brightnessctl} set 5%- && ${ipc "osd" "showBrightness"}" mediaKey
    }
    hl.bind("SUPER + Q", hl.dsp.window.close())
    hl.bind("SUPER + V", hl.dsp.window.float({ action = "toggle" }))
    for _, direction in ipairs({ "left", "right", "up", "down" }) do
      hl.bind("SUPER + " .. direction, hl.dsp.focus({ direction = direction }))
    end
    for i = 1, 10 do
      hl.bind("SUPER + " .. (i % 10), hl.dsp.focus({ workspace = i }))
      hl.bind("SUPER + SHIFT + " .. (i % 10), hl.dsp.window.move({ workspace = i }))
    end
    hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
    hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })
    hl.on("hyprland.start", function()
      hl.exec_cmd(${lua "/run/current-system/sw/bin/ely-shell"})
    end)
  '';
in
{
  options.ely.desktop.hyprland.configFile = lib.mkOption {
    type = lib.types.str;
    internal = true;
    readOnly = true;
    default = "/etc/${configEtc}";
    description = "The hyprland.lua the ElyOS session starts Hyprland with; under /etc so it follows system switches.";
  };

  config = lib.mkIf config.ely.desktop.enable {
    i18n.extraLocales = [ "zh_CN.UTF-8/UTF-8" ];
    # ely-shell, the shell and its generated module are reached through paths that follow system switches, so restarting the shell picks up new tokens.
    environment = {
      etc.${configEtc}.source = hyprlandConfig;
      etc."ely/shell".source = ../../../shell;
      systemPackages = [ elyShell ];
      # `qs ipc call` (shortcuts, tests) and the shell itself both find the shell config through this.
      sessionVariables.QS_CONFIG_PATH = "/etc/ely/shell";
    };
  };
}
