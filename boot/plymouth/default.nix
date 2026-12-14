# The `ely` Plymouth theme (docs/design.md section 3): the script and images with the design tokens filled in, under share/plymouth/themes/ely.
{
  pkgs,
  lib,
  tokens,
}:
let
  inherit (tokens)
    color
    size
    space
    opacity
    motion
    ;
  channel =
    hex: offset:
    toString (
      (lib.fromHexString (builtins.substring offset 2 (lib.removePrefix "#" hex)) + 0.5) / 255.0
    );
  curve = values: lib.concatMapStringsSep ", " toString values;
  # The script plugin refreshes 50 times a second (docs/design.md section 3).
  frames =
    ms:
    assert lib.mod ms 20 == 0;
    toString (ms / 20);
  handoffMessage = "ely-handoff";
  # Each image at its token size and twice that, for the scale S of section 2.6.
  images = {
    ring = {
      size = size.mark.boot;
      fill = {
        inherit (color) fg;
      };
    };
    dot = {
      size = size.boot.dot;
      fill = {
        color = color.ai.local;
      };
    };
    halo = {
      size = size.boot.halo;
      fill = {
        color = color.wallpaper.glowLocal;
      };
    };
    lock = {
      size = size.icon.lg;
      fill = {
        color = color.fgSubtle;
      };
    };
    bullet = {
      size = space.sm;
      fill = {
        color = color.fg;
      };
    };
  };
  substitutions =
    fill:
    lib.concatStringsSep " " (
      lib.mapAttrsToList (name: value: "--replace-fail @${name}@ '${value}'") fill
    );
in
pkgs.runCommand "ely-plymouth-theme"
  {
    nativeBuildInputs = [ pkgs.librsvg ];
    # What `plymouth display-message --text` sends to switch to the handoff frame of section 2.6.
    passthru = { inherit handoffMessage; };
  }
  ''
    theme=$out/share/plymouth/themes/ely
    mkdir -p $theme
    ${lib.concatStrings (
      lib.mapAttrsToList (name: image: ''
        for factor in 1 2; do
          suffix=$([ $factor = 1 ] || echo @2x)
          substitute ${./. + "/${name}.svg"} ${name}.svg --replace-fail @size@ $((${toString image.size} * factor)) ${substitutions image.fill}
          rsvg-convert ${name}.svg -o $theme/${name}$suffix.png
        done
      '') images
    )}
    substitute ${./ely.plymouth} $theme/ely.plymouth --replace-fail @themeDir@ $theme
    substitute ${./ely.script} $theme/ely.script \
      --replace-fail @bg_r@ ${channel color.wallpaper.base 0} \
      --replace-fail @bg_g@ ${channel color.wallpaper.base 2} \
      --replace-fail @bg_b@ ${channel color.wallpaper.base 4} \
      --replace-fail @ring_size@ ${toString size.mark.boot} \
      --replace-fail @dot_size@ ${toString size.boot.dot} \
      --replace-fail @halo_size@ ${toString size.boot.halo} \
      --replace-fail @lock_size@ ${toString size.icon.lg} \
      --replace-fail @bullet_size@ ${toString space.sm} \
      --replace-fail @row_gap@ ${toString space.xxxl} \
      --replace-fail @row_margin@ ${toString space.lg} \
      --replace-fail @lock_gap@ ${toString space.md} \
      --replace-fail @bullet_gap@ ${toString space.sm} \
      --replace-fail @halo_min@ ${toString opacity.boot.haloMin} \
      --replace-fail @halo_max@ ${toString opacity.boot.haloMax} \
      --replace-fail @entry_frames@ ${frames motion.duration.handoff} \
      --replace-fail @loop_frames@ ${frames motion.duration.bootLoop} \
      --replace-fail @shake_frames@ ${frames motion.duration.slow} \
      --replace-fail @shake_nudge@ ${toString motion.distance.nudge} \
      --replace-fail @decelerate@ '${curve motion.curve.decelerate}' \
      --replace-fail @standard@ '${curve motion.curve.standard}' \
      --replace-fail @handoff_message@ ${handoffMessage}
  ''
