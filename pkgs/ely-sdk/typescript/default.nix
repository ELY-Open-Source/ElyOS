# The TypeScript SDK, the npm package @elyos/sdk: src/index.ts compiled with tsc, and ../org.elyos.Ely.xml, from which it builds dbus-next's proxy object.
{ buildNpmPackage, lib }:
buildNpmPackage {
  pname = "ely-sdk-typescript";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./package-lock.json
      ./tsconfig.json
      ./src
    ];
  };
  npmDepsHash = "sha256-UilyV/w0B1dRMg2aVZmnaJUuKw1G1+uPSX3tNovE3IY=";
  postPatch = ''
    cp ${../org.elyos.Ely.xml} org.elyos.Ely.xml
  '';
}
