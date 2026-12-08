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
  # Ely.Generated (Theme, compiled shaders) sits on the QML import path, so the shell runs the same from a store copy or a source checkout.
  elyShell = pkgs.writeShellScriptBin "ely-shell" ''
    export QML_IMPORT_PATH=${design.qmlModule}''${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}
    # Only the main shell's output goes to the journal as ely-shell; ipc callers read stdout.
    if [ $# -eq 0 ]; then exec > >(${config.systemd.package}/bin/systemd-cat --identifier=ely-shell) 2>&1; fi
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
