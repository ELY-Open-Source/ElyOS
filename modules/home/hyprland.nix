# The user's Hyprland config: look and feel from design/tokens.json, the global shortcuts, and starting the shell. The session (modules/nixos/ely-desktop/default.nix) starts Hyprland with it.
{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  design = import ../../design {
    inherit pkgs lib;
    inherit (osConfig.ely.desktop) tokens;
  };
  lua = builtins.toJSON;
  qs = lib.getExe' pkgs.quickshell "qs";
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  brightnessctl = lib.getExe pkgs.brightnessctl;
  bind =
    key: command: options:
    "hl.bind(${lua key}, hl.dsp.exec_cmd(${lua command})${
      lib.optionalString (options != "") ", ${options}"
    })\n";
  ipc = target: function: "${qs} ipc call ${target} ${function}";
  mediaKey = "{ locked = true, repeating = true }";
  plugin = pkgs.callPackage ../../pkgs/ely-hyprland {
    hyprland = osConfig.programs.hyprland.package;
  };
  hyprlandConfig = pkgs.writeText "hyprland.lua" ''
    ${design.hyprlandLua}
    -- Hyprland's own news window opens at a user's second login and after an update to a new major or minor version.
    hl.config({ ecosystem = { no_update_news = true } })
    hl.plugin.load(${lua "${plugin}/lib/ely-hyprland.so"})
    ${bind "SUPER + Space" (ipc "launcher" "toggle") ""}${
      bind "SUPER + Super_L" (ipc "launcher" "toggle") "{ release = true }"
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
    -- The plugin's functions exist only once it has loaded, after this file is first read (TASKS.md D59).
    hl.bind("SUPER + A", function() hl.plugin.ely.ai() end)
    hl.bind("SUPER + I", function() hl.plugin.ely.intent_focus() end)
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
  xdg.configFile."hypr/hyprland.lua".source = hyprlandConfig;
}
