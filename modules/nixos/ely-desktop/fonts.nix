# The design's fonts as the system defaults, with their license texts under /run/current-system/sw/share/licenses/<package>/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit ((import ../../../design { inherit pkgs lib; }).tokens.font) family;
  # License file in each package's upstream source (docs/design.md, section 15); the font packages themselves ship none.
  licenses = {
    inter = "LICENSE.txt";
    noto-fonts-cjk-sans = "LICENSE";
    jetbrains-mono = "OFL.txt";
    material-symbols = "LICENSE";
  };
  licensePackage = pkgs.runCommand "ely-font-licenses" { } (
    lib.concatStrings (
      lib.mapAttrsToList (package: file: ''
        install -Dm444 ${pkgs.${package}.src}/${file} $out/share/licenses/${package}/${file}
      '') licenses
    )
  );
in
lib.mkIf config.ely.desktop.enable {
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
}
