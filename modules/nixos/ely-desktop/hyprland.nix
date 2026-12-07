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
  # Ely.Generated (Theme, compiled shaders) sits on the QML import path, so the shell runs the same from a store copy or a source checkout; LC_COLLATE gives only the shell the zh_CN (pinyin) order the launcher sorts by.
  elyShell = pkgs.writeShellScriptBin "ely-shell" ''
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
      bind "SUPER + A" (ipc "ai-panel" "toggle") ""
    }${bind "SUPER + N" (ipc "control-center" "toggle") ""}${
      bind "SUPER + SHIFT + N" (ipc "notifications" "toggleDnd") ""
    }${bind "SUPER + L" (ipc "lock" "lock") ""}${bind "SUPER + Escape" (ipc "session" "toggle") ""}${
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
