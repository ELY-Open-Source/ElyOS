# Quickshell config roots (directories with a shell.qml, as `quickshell --path` loads them), relative to the repository root.
lib:
map (file: lib.path.removePrefix ../.. (dirOf file)) (
  lib.fileset.toList (lib.fileset.fileFilter (file: file.name == "shell.qml") ../..)
)
