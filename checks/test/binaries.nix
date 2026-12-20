# Non-Nix binaries (PRD 4.3, TASKS.md T70): with ely.desktop on, a program with the distribution loader path and no run path runs through nix-ld, the system Flatpak installation has the Flathub remote with its key, and Distrobox lists containers through Podman for a normal user.
{ pkgs, self, ... }:
let
  # The loader path a binary built for another distribution carries, e.g. /lib64/ld-linux-x86-64.so.2.
  loader = "/${pkgs.stdenv.hostPlatform.libDir}/${baseNameOf pkgs.stdenv.cc.bintools.dynamicLinker}";
  foreign = pkgs.runCommand "ely-test-foreign-hello" { nativeBuildInputs = [ pkgs.patchelf ]; } ''
    install -Dm755 ${pkgs.hello}/bin/hello $out/bin/foreign-hello
    patchelf --set-interpreter ${loader} --remove-rpath $out/bin/foreign-hello
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "binaries";
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, ... }:
      {
        imports = [ self.nixosModules.default ];
        system.stateVersion = "26.11";
        users.users.alice.isNormalUser = true;
        ely.desktop.enable = true;
        virtualisation.memorySize = 2048;
        environment.systemPackages = [
          foreign
          pkgs.binutils
        ];
      };
    testScript = ''
      machine.wait_for_unit("multi-user.target")

      with subtest("A program with another distribution's loader path and no run path runs through nix-ld"):
          program = machine.succeed("readlink -f $(command -v foreign-hello)").strip()
          headers = machine.succeed(f"readelf -l -d {program}")
          assert "[Requesting program interpreter: ${loader}]" in headers, headers
          assert "RUNPATH" not in headers and "RPATH" not in headers, headers
          assert machine.succeed("su - alice -c foreign-hello").strip() == "Hello, world!"

      with subtest("The system Flatpak installation has the Flathub remote and its signing key"):
          machine.wait_for_unit("ely-flathub.service")
          remotes = machine.succeed("flatpak remotes --system --columns=name,url").split("\n")
          assert "flathub\thttps://dl.flathub.org/repo/" in remotes, remotes
          machine.succeed("test -s /var/lib/flatpak/repo/flathub.trustedkeys.gpg")

      with subtest("Distrobox lists a normal user's containers through Podman"):
          machine.succeed("su - alice -c 'distrobox list'")
          assert machine.succeed("su - alice -c 'podman info --format {{.Host.Security.Rootless}}'").strip() == "true"
    '';
  }
else
  null
