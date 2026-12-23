# ely.kernel (PRD 1): the latest kernel, whose default config already has DRM accel (amdxdna, ivpu), sched_ext, Landlock, seccomp, fs-verity and PSI (TASKS.md T44); scx_flash favours tasks that yield early and applies cpu.weight, the inference slice (ely.kernel.inferenceSlice) caps the inference services, zram swap.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.ely.kernel = {
    enable = lib.mkEnableOption "the ElyOS kernel and its scheduling and memory settings";
    inferenceSlice = lib.mkOption {
      type = lib.types.str;
      default = "ely_inference";
      readOnly = true;
      description = "The slice that caps the inference services, without its .slice suffix.";
    };
  };

  config = lib.mkIf config.ely.kernel.enable {
    boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
    services.scx-loader = {
      enable = true;
      config.default_sched = "scx_flash";
      # Its libbpf lacks the 128-bit types Linux 7.3's arm64 headers use; nixpkgs has the fix in scx 1.1.5, not in 26.11.
      schedsPackages = lib.mkIf pkgs.stdenv.hostPlatform.isAarch64 [
        (pkgs.scx.rustscheds.overrideAttrs (old: {
          postPatch = (old.postPatch or "") + ''
            patch -d "$cargoDepsCopy/source-registry-0/libbpf-sys-1.7.0+v1.7.0/libbpf" -p1 < ${
              pkgs.fetchpatch {
                url = "https://github.com/libbpf/libbpf/commit/f90a9c487d7542d91fa584b83b6a624a4fbeb341.patch";
                hash = "sha256-dAJqJ4Yf17ZbC4ZzkX9gUaQuhygjDphm0T5KJdCKn34=";
              }
            }
          '';
        }))
      ];
    };
    # A hyphen would nest it under ely.slice, and weights only count among siblings of user.slice and system.slice.
    systemd.slices.${config.ely.kernel.inferenceSlice}.sliceConfig = {
      CPUWeight = 20;
      IOWeight = 20;
      MemoryHigh = "60%";
      MemoryMax = "75%";
    };
    zramSwap.enable = true;
  };
}
