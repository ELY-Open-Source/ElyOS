# The Rust workspace in pkgs/ passes cargo clippy with every warning denied.
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  self.packages.${pkgs.stdenv.hostPlatform.system}.ely-gpui-probe.passthru.clippy
else
  null
