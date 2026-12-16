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
    boot.kernelPackages = pkgs.linuxPackages_latest;
    services.scx-loader = {
      enable = true;
      config.default_sched = "scx_flash";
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
