# The reference VM: NixOS with Hyprland and the dots' hypr config, logged in once at boot; the dots' config starts the caelestia shell.
# tools/reference.mjs sets TMPDIR to the directory for the guest agent's and QMP's sockets.
{
  config,
  lib,
  modulesPath,
  pkgs,
  caelestia-shell,
  caelestia-dots,
  ...
}:
let
  user = "ely";
  home = "/home/${user}";
in
{
  imports = [ (modulesPath + "/virtualisation/qemu-vm.nix") ];

  nixpkgs.hostPlatform = "x86_64-linux";
  system.stateVersion = "26.11";

  users.users.${user} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
      "video"
    ];
    # Only for this local comparison VM.
    initialPassword = user;
  };

  programs.hyprland.enable = true;
  programs.fish.enable = true;

  # The shell's runtime dependencies from its README (Manual installation) and the dots manifest's default components.
  environment.systemPackages = with pkgs; [
    caelestia-shell.packages.x86_64-linux.with-cli
    # The `caelestia` command (its CLI README, Nix), from the CLI input the shell flake pins.
    caelestia-shell.inputs.caelestia-cli.packages.x86_64-linux.with-shell
    foot
    wl-clipboard
    cliphist
    jq
    brightnessctl
    ddcutil
    lm_sensors
    xdg-user-dirs
    # Stills and frame-by-frame recordings of the compositor's output for tools/reference.mjs --capture.
    grim
    wf-recorder
    ffmpeg-headless
    libnotify
    # A tray icon for the bar.
    networkmanagerapplet
  ];
  # The families its README's example configuration names: GoogleSansFlex, Rubik, CaskaydiaCove NF, Material Symbols Rounded.
  fonts.packages = with pkgs; [
    (google-fonts.override { fonts = [ "GoogleSansFlex" ]; })
    material-symbols
    rubik
    nerd-fonts.caskaydia-cove
    nerd-fonts.jetbrains-mono
    noto-fonts
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
  ];
  xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
  networking.networkmanager.enable = true;
  services = {
    greetd = {
      enable = true;
      settings = {
        default_session.command = "${lib.getExe' config.services.greetd.package "agreety"} --cmd start-hyprland";
        initial_session = {
          command = "start-hyprland";
          inherit user;
        };
      };
    };
    pipewire = {
      enable = true;
      pulse.enable = true;
      # The VM has no sound card; a null sink gives the volume OSD and audio icons something to show.
      extraConfig.pipewire."90-reference-sink"."context.objects" = [
        {
          factory = "adapter";
          args = {
            "factory.name" = "support.null-audio-sink";
            "node.name" = "reference-sink";
            "node.description" = "Reference sink";
            "media.class" = "Audio/Sink";
            "audio.position" = "FL,FR";
          };
        }
      ];
    };
    upower.enable = true;
    power-profiles-daemon.enable = true;
    gnome.gnome-keyring.enable = true;
    qemuGuest.enable = true;
  };
  security.polkit.enable = true;

  # Two wallpapers (nixos-artwork) in the shell's default wallpaper directory.
  systemd.tmpfiles.rules = [
    "d ${home}/.config 0755 ${user} users -"
    "d ${home}/.config/caelestia 0755 ${user} users -"
    "d ${home}/Pictures 0755 ${user} users -"
    "d ${home}/Pictures/Wallpapers 0755 ${user} users -"
    "L+ ${home}/Pictures/Wallpapers/nineish-dark-gray.png - - - - ${pkgs.nixos-artwork.wallpapers.nineish-dark-gray.gnomeFilePath}"
    "L+ ${home}/Pictures/Wallpapers/catppuccin-mocha.png - - - - ${pkgs.nixos-artwork.wallpapers.catppuccin-mocha.gnomeFilePath}"
  ];

  # The dots' hypr/ copied to ~/.config/hypr as their README's manual installation does (the CLI writes into it), and the manifest's post_install scheme, before the first login.
  systemd.services.reference-dots = {
    wantedBy = [ "multi-user.target" ];
    before = [ "greetd.service" ];
    path = [
      pkgs.coreutils
      caelestia-shell.inputs.caelestia-cli.packages.x86_64-linux.with-shell
    ];
    environment.HOME = home;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = user;
    };
    script = ''
      if [ ! -e ~/.config/hypr ]; then
        cp -rT ${caelestia-dots}/hypr ~/.config/hypr
        chmod -R u+w ~/.config/hypr
      fi
      test -f ~/.local/state/caelestia/scheme.json || caelestia scheme set -n caelestia
    '';
  };

  virtualisation = {
    memorySize = 4096;
    cores = 8;
    qemu.options = [
      "-vga none"
      "-device virtio-gpu-pci"
      # Quoted: the run script expands these unquoted, and $TMPDIR may hold spaces.
      "-chardev socket,id=qga0,path=\"$TMPDIR\"/qga.sock,server=on,wait=off"
      "-device virtio-serial-pci"
      "-device virtserialport,chardev=qga0,name=org.qemu.guest_agent.0"
      "-qmp unix:\"$TMPDIR\"/qmp.sock,server=on,wait=off"
    ];
  };
}
