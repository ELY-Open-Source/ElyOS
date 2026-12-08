// The greeter's config root: greetd's login Hyprland starts Quickshell on it (modules/nixos/ely-desktop/greeter.nix).
import Quickshell

ShellRoot {
    settings.watchFiles: false

    Greeter {}
}
