// The lock screen (docs/design.md section 5) as a process of its own: the user unit ely-lock.service runs it to hold the session lock until PAM accepts a password, then it exits.
// Its config root is built from lock/ and the shell files in lock/shared.nix (modules/nixos/ely-desktop/lock.nix); it is never reloaded.
import Quickshell

ShellRoot {
    settings.watchFiles: false

    Lock {}
}
