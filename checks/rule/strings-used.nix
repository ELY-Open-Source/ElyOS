# Every key of shell/strings/zh_CN.json appears whole inside quotes in the source under shell/, greeter/ or lock/.
{ pkgs, lib, ... }:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../shell
      ../../greeter
      ../../lock
    ];
  };
  script = pkgs.writeText "strings-used.py" ''
    import json, os, re, sys

    root = sys.argv[1]
    keys = json.load(open(os.path.join(root, "shell/strings/zh_CN.json")))
    used = set()
    for top in ["shell", "greeter", "lock"]:
        for directory, _, files in os.walk(os.path.join(root, top)):
            for name in files:
                if name.endswith((".qml", ".js", ".mjs")):
                    used |= set(re.findall(r"[\"']([A-Za-z0-9_.]+)[\"']", open(os.path.join(directory, name)).read()))
    unused = [key for key in keys if key not in used]
    for key in unused:
        print(f"shell/strings/zh_CN.json: {key} is not used by the source under shell/, greeter/ or lock/")
    sys.exit(1 if unused else 0)
  '';
in
pkgs.runCommand "rule-strings-used" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 ${script} ${src}
  touch $out
''
