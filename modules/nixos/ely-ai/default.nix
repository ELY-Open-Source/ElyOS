# ely.ai (PRD 1, 2.2, 4.4, T47, T48, T49, T54): elyd, the system service that alone writes /ely and serves org.elyos.Ely on the system bus, the llama.cpp inference service only elyd reaches, and the collection and indexing that feed it (docs/elyd.md); /ely's owners and modes come from ely.storage.
{
  config,
  lib,
  pkgs,
  elyPackages,
  ...
}:
let
  cfg = config.ely.ai;
  busName = "org.elyos.Ely";
  slice = "${config.ely.kernel.inferenceSlice}.slice";
  systemdBoot = config.boot.loader.systemd-boot;
  # elyd's boot::PUBLISHED, in its RuntimeDirectory.
  published = "/run/elyd/generations.json";
  # boot::publish leaves it.
  changed = "/run/elyd/generations.changed";
  secureBoot = config.boot.lanzaboote.enable;
  esp = config.boot.loader.efi.efiSysMountPoint;
  bootEntries = "${elyPackages.elyd}/bin/ely-boot-entries ${config.systemd.package}/bin/bootctl ${published} ${esp} ${
    if systemdBoot.xbootldrMountPoint == null then esp else systemdBoot.xbootldrMountPoint
  }";
  sha256 =
    model:
    builtins.convertHash {
      hash = model.file.outputHash;
      hashAlgo = "sha256";
      toHashFormat = "base16";
    };
  declared = model: {
    inherit (model) name license;
    file = "${model.file}";
    sha256 = sha256 model;
  };
  modelOptions = {
    name = lib.mkOption {
      type = lib.types.str;
      description = "The model's name, as models.sqlite records it.";
    };
    license = lib.mkOption {
      type = lib.types.str;
      description = "The model's license, as models.sqlite records it.";
    };
    file = lib.mkOption {
      type = lib.types.package;
      description = "A fixed-output GGUF file, such as pkgs.fetchurl gives; its hash names the file in /ely/models.";
    };
  };
in
{
  options.ely.ai = {
    enable = lib.mkEnableOption "elyd, the AI service that owns /ely";
    owner = lib.mkOption {
      type = lib.types.str;
      example = "ely";
      description = "The user /ely belongs to; elyd denies calls from every other UID.";
    };
    apps = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.scopes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            description = "The scopes of docs/elyd.md section 2 this application ID is granted.";
          };
        }
      );
      default = { };
      description = "Application IDs and their scopes, handed to elyd as /etc/ely/apps.json.";
    };
    models = {
      link = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Link the models' files into /ely/models instead of copying them, for a system whose /ely is in memory.";
      };
      chat = lib.mkOption {
        type = lib.types.submodule {
          options = modelOptions // {
            base = lib.mkOption {
              type = lib.types.nullOr lib.types.package;
              default = null;
              description = "The Hugging Face directory (config, tokenizer and safetensors weights) the chat model was converted from; L4 trains its LoRA adapters on it, and without it trains none (TASKS.md D68 (4)).";
            };
          };
        };
        description = "The local chat model.";
      };
      embedding = lib.mkOption {
        type = lib.types.submodule {
          options = modelOptions // {
            dim = lib.mkOption {
              type = lib.types.ints.positive;
              description = "The length of the model's embedding vectors.";
            };
          };
        };
        description = "The local embedding model; the vector tables take its dimensions.";
      };
    };
    providers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            kind = lib.mkOption {
              type = lib.types.enum [
                "local"
                "cloud"
              ];
              description = ''
                Where this provider computes (docs/elyd.md section 5): "local" on this machine, "cloud" away from it.
                elyd sends to a cloud provider only a turn that names it and brings its credential, and none while "local only" is on.
              '';
            };
            endpoint = lib.mkOption {
              type = lib.types.strMatching "https?://.+";
              example = "https://api.example.com/v1";
              description = "Base URL of the OpenAI-compatible API; requests go to <endpoint>/chat/completions.";
            };
            model = lib.mkOption {
              type = lib.types.nonEmptyStr;
              description = "The model name sent with every request.";
            };
          };
        }
      );
      default = { };
      description = "Chat providers by name, handed to elyd as /etc/ely/providers.json; a turn naming none goes to the local inference service.";
    };
    finetune.minCases = lib.mkOption {
      type = lib.types.ints.positive;
      default = 50;
      description = "The evaluation cases L4 needs before it trains a LoRA adapter (TASKS.md D68 (4)).";
    };
    collect.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Send the owner's process starts and file opens to elyd (ely-collect) and index the owner's documents, mail and shell history (ely-agent --index); off, ely-collect does not run, ely-agent only runs Skills, and elyd takes no events and no index calls.";
    };
    socket = lib.mkOption {
      type = lib.types.str;
      default = "/run/ely-inference/llama.sock";
      readOnly = true;
      description = "The inference service's socket; only the group ely-inference, which holds elyd, may connect.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.ely.kernel.enable;
        message = "ely.ai runs the inference service in ely.kernel's slice; enable ely.kernel.";
      }
    ]
    ++
      map
        (model: {
          assertion = lib.hasSuffix ".gguf" model.file.name;
          message = "ely.ai.models: llama.cpp reads GGUF files only, ${model.file.name} is not one.";
        })
        [
          cfg.models.chat
          cfg.models.embedding
        ];
    boot.loader.systemd-boot.extraInstallCommands = lib.mkIf systemdBoot.enable bootEntries;
    # lanzaboote has no hook after its install.
    system.build.installBootLoader = lib.mkIf secureBoot (
      lib.mkForce (
        pkgs.writeShellScript "install-boot-loader" ''
          set -e
          ${config.boot.loader.external.installHook} "$@"
          ${bootEntries}
        ''
      )
    );
    ely.ai.apps = lib.mkMerge [
      (lib.mkIf cfg.collect.enable { ely-agent.scopes = [ "index.write" ]; })
      { ely-evolve.scopes = [ "evolution.manage" ]; }
    ];
    ely.mcp.servers.ely.command = "${elyPackages.elyd}/bin/ely-mcp";
    environment.etc = {
      "ely/apps.json".text = builtins.toJSON (lib.mapAttrs (_: app: app.scopes) cfg.apps);
      "ely/models.json".text = builtins.toJSON {
        chat = declared cfg.models.chat // {
          base = if cfg.models.chat.base == null then null else "${cfg.models.chat.base}";
        };
        embedding = declared cfg.models.embedding // {
          inherit (cfg.models.embedding) dim;
        };
        finetune = { inherit (cfg.finetune) minCases; };
        inherit (cfg.models) link;
      };
      "ely/providers.json".text = builtins.toJSON {
        inherit (cfg) socket providers;
      };
    };
    services = {
      llama-cpp = {
        enable = true;
        settings = {
          host = cfg.socket;
          # elyd writes it at start and after recording a LoRA adapter (TASKS.md D68 (1), models::PRESET).
          models-preset = "/ely/models/models.ini";
        };
      };
      dbus.packages = [
        (pkgs.writeTextDir "share/dbus-1/system.d/${busName}.conf" ''
          <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
          <busconfig>
            <policy user="elyd">
              <allow own="${busName}"/>
            </policy>
            <policy context="default">
              <allow send_destination="${busName}"/>
            </policy>
          </busconfig>
        '')
      ];
    };
    systemd = {
      services = {
        elyd = {
          description = "ElyOS AI service";
          wantedBy = [ "multi-user.target" ];
          restartTriggers = [
            config.environment.etc."ely/apps.json".source
            config.environment.etc."ely/models.json".source
            config.environment.etc."ely/providers.json".source
          ];
          unitConfig.RequiresMountsFor = "/ely";
          # elyd runs it by name (finetune::PROGRAM).
          path = lib.optional (cfg.models.chat.base != null) (
            elyPackages.ely-finetune.override { llama-cpp = config.services.llama-cpp.package; }
          );
          serviceConfig = {
            Type = "dbus";
            BusName = busName;
            ExecStart = "${lib.getExe elyPackages.elyd} ${cfg.owner}${lib.optionalString cfg.collect.enable " --collect"}";
            User = "elyd";
            Group = "elyd";
            UMask = "0077";
            ProtectSystem = "strict";
            ReadWritePaths = [ "/ely" ];
            ProtectHome = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
            # Holds the socket ely-collect connects to (docs/elyd.md section 1).
            RuntimeDirectory = "elyd";
            # Holds what elyd carried out in this boot (boot::CHOSEN).
            RuntimeDirectoryPreserve = true;
            RuntimeDirectoryMode = "0700";
          };
        };
        # The nightly evolution (docs/elyd.md section 3, TASKS.md D64); elyd knows the caller by this unit's name.
        ely-evolve = {
          description = "ElyOS nightly AI evolution";
          wants = [ "elyd.service" ];
          after = [ "elyd.service" ];
          serviceConfig = {
            Type = "oneshot";
            User = cfg.owner;
            ExecStart = "${config.systemd.package}/bin/busctl --system --timeout=infinity call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Evolve";
          };
        };
        ely-boot-entries = lib.mkIf (systemdBoot.enable || secureBoot) {
          description = "ElyOS AI generations in the boot menu";
          # It renames the image the entries name (TASKS.md D85).
          after = [ "systemd-bless-boot.service" ];
          serviceConfig = {
            Type = "oneshot";
            # Before the generations are read, so a publication from then on starts it again.
            ExecStartPre = "${pkgs.coreutils}/bin/rm -f ${changed}";
            ExecStart = bootEntries;
          };
        };
        ely-collect = lib.mkIf cfg.collect.enable {
          description = "ElyOS event collection for elyd";
          wantedBy = [ "multi-user.target" ];
          bindsTo = [ "elyd.service" ];
          after = [ "elyd.service" ];
          serviceConfig = {
            ExecStart = "${elyPackages.elyd}/bin/ely-collect ${cfg.owner}";
            # fanotify_init needs CAP_SYS_ADMIN; marking the owner's home and opening the files it reports need CAP_DAC_READ_SEARCH.
            CapabilityBoundingSet = [
              "CAP_SYS_ADMIN"
              "CAP_DAC_READ_SEARCH"
            ];
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = "read-only";
            PrivateNetwork = true;
            Restart = "on-failure";
          };
        };
        llama-cpp = {
          requires = [ "elyd.service" ];
          after = [ "elyd.service" ];
          unitConfig.RequiresMountsFor = "/ely";
          # How long its threads spin before they sleep while they wait for each other: libgomp's own 300000 rounds use up the slice's small share of the CPUs beside busy programs; far fewer slow it down on an idle machine (TASKS.md T82b).
          environment.GOMP_SPINCOUNT = "10000";
          serviceConfig = {
            DynamicUser = lib.mkForce false;
            User = "ely-inference";
            Group = "ely-inference";
            Slice = slice;
            PrivateNetwork = true;
            RuntimeDirectory = baseNameOf (dirOf cfg.socket);
            RuntimeDirectoryMode = "0750";
            UMask = "0007";
          };
        };
      };
      # The boot menu's AI generations follow what elyd publishes (TASKS.md D65).
      paths.ely-boot-entries = lib.mkIf (systemdBoot.enable || secureBoot) {
        wantedBy = [ "paths.target" ];
        # Checked again when the service ends; PathChanged loses what changes while it runs (TASKS.md D85).
        pathConfig.PathExists = changed;
      };
      timers.ely-evolve = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "*-*-* 03:00:00";
          Persistent = true;
        };
      };
      # Runs the Skills elyd hands it (TASKS.md D61) and, with collect, indexes the owner's files.
      user.services.ely-agent = {
        description = "ElyOS Skill runs and file indexing for elyd";
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = cfg.owner;
        path = [
          pkgs.bubblewrap
          pkgs.xdg-dbus-proxy
          config.nix.package
          config.systemd.package
        ];
        serviceConfig = {
          ExecStart = "${elyPackages.elyd}/bin/ely-agent${lib.optionalString cfg.collect.enable " --index"}";
          # It ends when elyd is not on the bus yet; a user unit cannot wait for a system one.
          Restart = "on-failure";
          RestartSec = "5s";
        };
      };
      # systemd-oomd kills the inference service, and with it the loaded models, while the slice stays under memory pressure.
      slices.${config.ely.kernel.inferenceSlice}.sliceConfig.ManagedOOMMemoryPressure = "kill";
    };
  };
}
