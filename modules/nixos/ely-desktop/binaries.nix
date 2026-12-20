# Non-Nix binaries (PRD 4.3): nix-ld for programs built for other distributions, Flatpak with the Flathub remote, Distrobox on Podman as the fallback.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  flathub = pkgs.fetchurl {
    url = "https://dl.flathub.org/repo/flathub.flatpakrepo";
    hash = "sha256-M3HdJQ5h2eFjNjAHP+/aFTzUQm9y9K+gwzc64uj+oDo=";
  };
in
lib.mkIf config.ely.desktop.enable {
  programs.nix-ld.enable = true;
  services.flatpak.enable = true;
  # The repo file carries Flathub's URL and signing key, so adding it needs no network.
  systemd.services.ely-flathub = {
    description = "Add the Flathub remote to the system Flatpak installation";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${lib.getExe config.services.flatpak.package} remote-add --system --if-not-exists flathub ${flathub}";
    };
  };
  virtualisation.podman.enable = true;
  environment.systemPackages = [ pkgs.distrobox ];
}
