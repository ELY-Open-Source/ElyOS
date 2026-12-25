# ely.desktop.font and the design's fonts as the system defaults, with their license texts under /run/current-system/sw/share/licenses/<package>/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop;
  inherit (cfg.tokens.font) family;
  # License file in each package's upstream source (docs/design.md, section 15); the font packages themselves ship none.
  licenses = {
    inter = "LICENSE.txt";
    noto-fonts-cjk-sans = "LICENSE";
    jetbrains-mono = "OFL.txt";
    material-symbols = "LICENSE";
  }
  // lib.optionalAttrs (cfg.font == "LXGW WenKai") { lxgw-wenkai = "OFL.txt"; };
  licensePackage = pkgs.runCommand "ely-font-licenses" { } (
    lib.concatStrings (
      lib.mapAttrsToList (package: file: ''
        mkdir -p $out/share/licenses/${package}
        # A font's source is a directory or an archive with one.
        if [ -d ${pkgs.${package}.src} ]; then
          cat ${pkgs.${package}.src}/${file} > $out/share/licenses/${package}/${file}
        else
          tar -xzOf ${pkgs.${package}.src} --wildcards '*/${file}' > $out/share/licenses/${package}/${file}
        fi
      '') licenses
    )
  );
in
{
  options.ely.desktop.font = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.enum [
        "Noto Sans CJK SC"
        "LXGW WenKai"
      ]
    );
    default = null;
    description = "Font of the desktop and the apps, which a program takes when it starts; null is the design's own (font.family.sans of the tokens).";
  };

  config = lib.mkIf cfg.enable {
    fonts.packages = map (package: pkgs.${package}) (lib.attrNames licenses);
    fonts.fontconfig.defaultFonts = {
      sansSerif = [
        family.sans
        family.cjk
      ];
      monospace = [ family.mono ];
    };
    environment.systemPackages = [ licensePackage ];
    environment.pathsToLink = [ "/share/licenses" ];
  };
}
