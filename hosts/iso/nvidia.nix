# NVIDIA's official driver on the medium (TASKS.md D90, T82a, D93): its open kernel modules, and its other files exactly as NVIDIA ships them, with their license, as that asks of whoever distributes them. nixpkgs writes store paths into some of them; here LD_LIBRARY_PATH leads to the libraries instead.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.boot.kernelPackages.nvidiaPackages) stable;
  # Only reads: nixpkgs' builder also calls it to change the files.
  patchelf = pkgs.writeShellScriptBin "patchelf" ''
    if [ "$1" = --print-soname ]; then
      exec ${pkgs.patchelf}/bin/patchelf "$@"
    fi
  '';
  package = stable.overrideAttrs (old: {
    nativeBuildInputs = [ patchelf ] ++ old.nativeBuildInputs;
    postUnpack = ''
      find "$sourceRoot" -type f -exec sha256sum {} + | cut -d ' ' -f 1 | sort -u > "$NIX_BUILD_TOP/shipped"
    '';
    postInstall = ''
      install -Dm644 LICENSE "$out/share/licenses/nvidia-x11/LICENSE"
      install -m644 10_nvidia.json "$out/share/glvnd/egl_vendor.d/"
      install -m644 nvidia_icd.json "$out/share/vulkan/icd.d/"
      install -m644 nvidia_layers.json "$out/share/vulkan/implicit_layer.d/"
      install -m644 nvidia.icd "$out/etc/OpenCL/vendors/"
      # nixpkgs' versions of scripts for suspending and for bug reports, which the medium does without.
      rm "$out/bin/nvidia-sleep.sh" "$out/lib/systemd/system-sleep/nvidia" "$bin/bin/nvidia-bug-report.sh"
    '';
    postFixup = ''
      find "$out" "$bin" "$firmware" -type f ! -path '*/nix-support/*' -exec sha256sum {} + | while read -r sum file; do
        if ! grep -qx "$sum" "$NIX_BUILD_TOP/shipped"; then
          echo "$file is not as NVIDIA ships it" >&2
          exit 1
        fi
      done
    '';
  });
in
{
  nixpkgs.config.allowUnfreePackages = [ "nvidia-x11" ];
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    inherit package;
    open = true;
    nvidiaSettings = false;
  };
  environment = {
    sessionVariables.LD_LIBRARY_PATH = [
      "/run/opengl-driver/lib"
    ]
    ++ lib.splitString ":" stable.libPath;
    # Without a card, loading this one on every boot fails; it is for CUDA, which nothing on the medium uses.
    etc."modules-load.d/nixos.conf".text = lib.mkForce (
      lib.concatLines (lib.remove "nvidia_uvm" config.boot.kernelModules)
    );
  };
  # It holds ely.nvidia.driver to the cards, which is for an installed system.
  systemd.services.ely-nvidia-check.enable = false;
}
