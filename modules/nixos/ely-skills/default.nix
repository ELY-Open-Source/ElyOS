# ely.skills (PRD 2.4, T57, T59): system Skills built from skills/<name> into the Nix store, their files sealed with fs-verity at boot and on each switch, and /etc/ely/skills.json, from which elyd checks every file against the digest recorded at build time and takes each Skill's permissions; and the official keys that sign user Skills (docs/skills.md sections 3 to 5).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.skills;
  fsverity = lib.getExe pkgs.fsverity-utils;
  # docs/skills.md section 5: the kernel measures the same digest for this algorithm and block size, with no salt.
  parameters = "--hash-alg=sha256 --block-size=4096";
  skill =
    name:
    let
      path = builtins.path {
        path = cfg.directory + "/${name}";
        name = "ely-skill-${name}";
      };
    in
    pkgs.runCommand "ely-skill-${name}-digests"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.yq-go
        ];
      }
      ''
        cd ${path}
        # docs/skills.md section 2: a Skill without metadata.ely has an empty manifest.
        ely=$(yq --front-matter=extract '.metadata.ely // ""' SKILL.md)
        permissions=$(if [ -n "$ely" ]; then jq -ce '.permissions // {}' <<< "$ely"; else echo '{}'; fi)
        if [ -n "$(find . ! -type f ! -type d)" ]; then
          echo "skills/${name} holds something other than files and directories" >&2
          exit 1
        fi
        find . -type f -printf '%P\n' | sort | while read -r file; do
          digest=$(${fsverity} digest ${parameters} --compact "$file")
          jq -n --arg file "$file" --arg digest "$digest" '{($file): $digest}'
        done | jq -s --arg path ${path} --argjson permissions "$permissions" '{path: $path, files: add, permissions: $permissions}' > $out
      '';
  manifest = pkgs.runCommand "ely-skills.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
    jq -n '$ARGS.named | map_values(.[0])' ${
      lib.concatMapStringsSep " " (
        name: "--slurpfile ${lib.escapeShellArg name} ${skill name}"
      ) cfg.enable
    } > $out
  '';
in
{
  options.ely.skills = {
    enable = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
      default = [ ];
      example = [
        "git-workflow"
        "office-report"
      ];
      description = "The system Skills to enable, each a directory under ely.skills.directory.";
    };
    trustedKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      example = lib.literalExpression "{ elyos = ./keys/elyos.pub; }";
      description = "Official minisign public keys whose signatures install user Skills, each written to /etc/ely/skills/trusted/<name>.pub (docs/skills.md section 5).";
    };
    directory = lib.mkOption {
      type = lib.types.path;
      default = ../../../skills;
      internal = true;
      description = "Where the enabled system Skills come from: skills/ in the ElyOS flake; the VM tests point it at their own Skills (TASKS.md D61).";
    };
  };

  config = {
    environment.etc = {
      "ely/skills.json".source = manifest;
    }
    // lib.mapAttrs' (
      name: key: lib.nameValuePair "ely/skills/trusted/${name}.pub" { source = key; }
    ) cfg.trustedKeys;
    systemd.services.ely-skills-verity = lib.mkIf (cfg.enable != [ ]) {
      description = "fs-verity for the system Skills";
      wantedBy = [ "multi-user.target" ];
      before = [ "elyd.service" ];
      restartTriggers = [ manifest ];
      path = [
        pkgs.jq
        pkgs.util-linux
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        PrivateMounts = true;
      };
      # A sealed file measures; enabling needs a writable mount, so the store's read-only bind mount is remounted writable in this unit's namespace only.
      script = ''
        set -o pipefail
        jq -r 'to_entries[] | .value.path as $path | .value.files | keys[] | "\($path)/\(.)"' ${manifest} | while read -r file; do
          if ${fsverity} measure "$file" > /dev/null 2>&1; then
            continue
          fi
          mount -o remount,bind,rw "$(findmnt --first-only -n -o TARGET --target "$file")"
          ${fsverity} enable ${parameters} "$file"
          echo "ely-skills-verity: sealed $file"
        done
      '';
    };
  };
}
