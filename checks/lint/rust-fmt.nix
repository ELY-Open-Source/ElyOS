# The Rust workspace in pkgs/ passes cargo fmt.
{ pkgs, self, ... }:
if pkgs.stdenv.hostPlatform.isLinux then
  self.packages.${pkgs.stdenv.hostPlatform.system}.ely-gpui-probe.passthru.fmt
else
  null
