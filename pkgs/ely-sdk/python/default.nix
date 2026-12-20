# The Python SDK: the module ely_sdk, jeepney's bindgen message generators for every interface of ../org.elyos.Ely.xml with elyd's bus name and object path.
{ python3Packages }:
python3Packages.buildPythonPackage {
  pname = "ely-sdk";
  version = "0.1.0";
  pyproject = false;
  dontUnpack = true;
  nativeBuildInputs = [ python3Packages.jeepney ];
  dependencies = [ python3Packages.jeepney ];
  buildPhase = ''
    runHook preBuild
    python -m jeepney.bindgen -f ${../org.elyos.Ely.xml} -n org.elyos.Ely -p /org/elyos/Ely -o ely_sdk.py
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm644 ely_sdk.py $out/${python3Packages.python.sitePackages}/ely_sdk.py
    runHook postInstall
  '';
  pythonImportsCheck = [ "ely_sdk" ];
}
