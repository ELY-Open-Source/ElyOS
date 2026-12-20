# The Rust SDK's proxies, one file per interface of ../org.elyos.Ely.xml, from zbus-xmlgen with elyd's bus name and object path; checks/rule/sdk-generated.nix keeps src/ equal to them.
{
  runCommand,
  zbus-xmlgen,
  rustfmt,
}:
runCommand "ely-sdk-rust-generated"
  {
    nativeBuildInputs = [
      zbus-xmlgen
      rustfmt
    ];
  }
  ''
    mkdir $out
    cd $out
    cp ${../org.elyos.Ely.xml} org.elyos.Ely.xml
    zbus-xmlgen file org.elyos.Ely.xml
    rm org.elyos.Ely.xml
    sed -i 's|assume_defaults = true|default_service = "org.elyos.Ely", default_path = "/org/elyos/Ely"|' *.rs
    rustfmt --edition 2024 *.rs
  ''
