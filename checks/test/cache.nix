# ely.cache (PRD 4.2, T83): Nix downloads a path from the configured cache when the key given with it signed the path, and refuses one only a key it does not trust signed. The cache is a directory served on this machine.
{ pkgs, self, ... }:
let
  # Built paths: Nix asks no signature of one that is named by its content, as `nix-store --add` makes.
  signed = pkgs.runCommand "cache-signed" { } "echo signed > $out";
  foreign = pkgs.runCommand "cache-foreign" { } "echo foreign > $out";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "cache";
    nodes.machine = {
      imports = [ self.nixosModules.default ];
      ely.cache = {
        url = "http://127.0.0.1:8000";
        publicKey = "ely-test-cache-1:xz2RBNvcTynGdOug0/qyR5TomSAFSXNOkr/8+0Fs/0A=";
      };
      nix.settings.experimental-features = [ "nix-command" ];
      services.static-web-server = {
        enable = true;
        listen = "127.0.0.1:8000";
        root = "/srv/cache";
      };
      systemd.tmpfiles.rules = [ "d /srv/cache" ];
      virtualisation.additionalPaths = [
        signed
        foreign
      ];
    };
    testScript = ''
      def move_to_cache(path, key):
          machine.succeed(f"nix copy --to 'file:///srv/cache?secret-key={key}' {path}")
          machine.succeed(f"nix-store --delete {path}")

      # A key made for this test alone.
      machine.succeed("echo -n 'ely-test-cache-1:kNfnccqZq8lIuQGLs9rTnO521SkKk3xh7bZ/BbURna7HPZEE29xPKcZ066DT+rJHlOiZIAVJc06Sv/z7QWz/QA==' > /tmp/key")
      machine.succeed("nix key generate-secret --key-name ely-test-other-1 > /tmp/other")
      machine.wait_for_open_port(8000)

      with subtest("A path the cache's key signed is downloaded"):
          move_to_cache("${signed}", "/tmp/key")
          machine.succeed("nix-store --realise ${signed}")
          assert machine.succeed("cat ${signed}") == "signed\n"

      with subtest("A path another key signed is refused"):
          move_to_cache("${foreign}", "/tmp/other")
          output = machine.fail("nix-store --realise ${foreign} 2>&1")
          assert "not signed by any of the keys" in output, output
          machine.fail("test -e ${foreign}")
    '';
  }
else
  null
