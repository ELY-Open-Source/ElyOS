# Imports dir/<stage>/<name>.nix with args as "<stage>-<name>", dropping files that return null.
{
  dir,
  stages,
  args,
}:
let
  forStage =
    stage:
    let
      stageDir = dir + "/${stage}";
      entries = if builtins.pathExists stageDir then builtins.readDir stageDir else { };
      files = builtins.filter (
        name: entries.${name} == "regular" && builtins.match ".*\\.nix" name != null
      ) (builtins.attrNames entries);
    in
    map (file: {
      name = "${stage}-${builtins.substring 0 (builtins.stringLength file - 4) file}";
      value = import (stageDir + "/${file}") args;
    }) files;
in
builtins.listToAttrs (
  builtins.filter (check: check.value != null) (builtins.concatMap forStage stages)
)
