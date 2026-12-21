# ely-icons: OmaPixIcon rendered by its engine/render.py in the palette of an Omarchy colors.toml, falling back to Adwaita; check.py checks its names and sizes (TASKS.md D33, D42, D80).
{
  runCommand,
  python3,
  src,
  colors,
}:
runCommand "ely-icons"
  {
    nativeBuildInputs = [ python3 ];
    passthru.themeName = "ely-icons";
  }
  ''
    theme=$out/share/icons/ely-icons
    python3 ${src}/engine/render.py --out $theme --colors ${colors} --inherits Adwaita,hicolor
    python3 ${./check.py} $theme
    install -Dm444 ${src}/LICENSE $out/share/licenses/ely-icons/LICENSE
  ''
