# User Skills (PRD 2.4, T59, TASKS.md D62): Skills.Install puts a Skill whose NAR is signed by a key of ely.skills.trustedKeys under /ely/skills/user and audits its signer and manifest; a signature by an untrusted key, a NAR changed after signing and a trusted comment that disagrees with SKILL.md are denied and audited, and install nothing; a third-party key under /ely/skills/keys/trusted is trusted; the files take elyd's modes; Skills.List checks every user Skill again and leaves out, logs and audits as denied one whose files changed.
{ pkgs, self, ... }:
let
  hold = "/run/ely-inference/hold";
  keys = pkgs.runCommand "skill-install-keys" { nativeBuildInputs = [ pkgs.minisign ]; } ''
    mkdir $out
    minisign -G -W -p $out/trusted.pub -s $out/trusted.key
    minisign -G -W -p $out/other.pub -s $out/other.key
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "skill-install";
    node.specialArgs = { inherit self; };
    nodes.machine =
      {
        self,
        lib,
        config,
        ...
      }:
      {
        imports = [ self.nixosModules.default ];
        ely = {
          kernel.enable = true;
          ai = {
            enable = true;
            owner = "alice";
            models = import ./lib/models.nix { inherit pkgs; };
            apps = {
              "org.example.Store".scopes = [
                "skills.manage"
                "skills.run"
              ];
              "org.example.Viewer".scopes = [ "audit.read" ];
            };
          };
          skills.trustedKeys.elyos = "${keys}/trusted.pub";
        };
        virtualisation.memorySize = 2048;
        systemd.services.llama-cpp.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.python3.interpreter} ${./lib/inference-stub.py} ${config.ely.ai.socket} ${hold}";
        environment.systemPackages = [ pkgs.minisign ];
        users.users.alice = {
          isNormalUser = true;
          linger = true;
        };
      };
    testScript = ''
      import base64
      import hashlib
      import json
      import shlex
      import struct

      machine.wait_for_unit("elyd.service")
      machine.wait_for_unit("user@1000.service")
      KEYS = "${keys}"
      SKILLS = "${./skills}"
      FOREVER = 2**63 - 1
      units = iter(f"{n:08x}" for n in range(1, 1000))

      def as_app(app, command):
          return f"runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.{app}-{next(units)} {command}"

      def busctl(app, call):
          return as_app(app, f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely {call}")

      def listed():
          return json.loads(machine.succeed(busctl("Store", "org.elyos.Ely.Skills List")))["data"][0]

      def audited(action="Skills.Install"):
          output = machine.succeed(busctl("Viewer", f"org.elyos.Ely.Audit Query xxssu 0 {FOREVER} \"\" {action} 1000"))
          return [tuple(row[3:6]) for row in json.loads(output)["data"][0]]

      def key_id(key):
          line = open(f"{KEYS}/{key}.pub").read().splitlines()[1]
          return "%016X" % struct.unpack("<Q", base64.b64decode(line)[2:10])

      def manifest(skill):
          text = open(f"{SKILLS}/{skill}/SKILL.md").read()
          ely = json.loads(next(line.split("ely: ", 1)[1].strip("'") for line in text.splitlines() if line.strip().startswith("ely: ")))
          permissions = json.dumps(ely.get("permissions", {}), sort_keys=True, separators=(",", ":"))
          return ely["version"], hashlib.sha256(permissions.encode()).hexdigest()

      # The NAR of a copy of a test Skill, and a signature by `key` whose trusted comment vouches for `permissions`.
      def signed(skill, key, permissions=None):
          version, sha256 = manifest(skill)
          comment = f"name={skill} version={version} permissions={permissions or sha256}"
          machine.succeed(
              f"rm -rf /srv/{skill} && cp -r {SKILLS}/{skill} /srv/{skill} && chmod -R u+w /srv/{skill}",
              # Only scripts are executable, whatever the checkout's modes were.
              f"find /srv/{skill} -type f -exec chmod 644 {{}} + && find /srv/{skill} -path '*/scripts/*' -type f -exec chmod 755 {{}} +",
              f"nix-store --dump /srv/{skill} > /srv/{skill}.nar",
              f"minisign -S -s {KEYS}/{key}.key -m /srv/{skill}.nar -x /srv/{skill}.minisig -t {shlex.quote(comment)}",
              f"chmod 644 /srv/{skill}.nar /srv/{skill}.minisig",
          )
          return f"/srv/{skill}.nar", f"/srv/{skill}.minisig"

      def install(nar, signature):
          call = f"busctl --system --json=short call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Skills Install hh 3 4 3<{nar} 4<{signature} 2>&1"
          return machine.execute(as_app("Store", f"sh -c {shlex.quote(call)}"))

      def denied(nar, signature, reason):
          status, output = install(nar, signature)
          assert status != 0 and output.startswith("Call failed: ") and reason in output, output

      machine.succeed("mkdir -p /srv")
      NET = ["net-probe", "user", "active", False, False]
      PROBE = ["sandbox-probe", "user", "active", False, False]

      with subtest("A Skill signed by a key of ely.skills.trustedKeys installs under /ely/skills/user, is audited with its signer and manifest, and is listed"):
          status, output = install(*signed("net-probe", "trusted"))
          assert status == 0 and json.loads(output)["data"] == ["net-probe"], output
          machine.succeed("test -f /ely/skills/user/net-probe/SKILL.md", "test -f /ely/skills/user/net-probe.minisig")
          assert listed() == [NET]
          detail = {"signer": key_id("trusted"), "permissions": manifest("net-probe")[1]}
          assert [(target, decision, json.loads(row)) for target, decision, row in audited()] == [("net-probe", "allowed", detail)], audited()

      with subtest("An untrusted key, a NAR changed after signing and a trusted comment that disagrees with SKILL.md are denied, audited and install nothing"):
          denied(*signed("sandbox-probe", "other"), "no trusted key signed it")
          nar, signature = signed("sandbox-probe", "trusted")
          machine.succeed("echo changed >> /srv/sandbox-probe/SKILL.md", f"nix-store --dump /srv/sandbox-probe > {nar}")
          denied(nar, signature, "does not verify")
          denied(*signed("sandbox-probe", "trusted", permissions=hashlib.sha256(b"{}").hexdigest()), "its SKILL.md declares")
          decisions = [(target, decision) for target, decision, _ in audited()[1:]]
          assert decisions == [("", "denied"), ("", "denied"), ("sandbox-probe", "denied")], audited()
          machine.fail("test -e /ely/skills/user/sandbox-probe")
          assert listed() == [NET]

      with subtest("A third-party key under /ely/skills/keys/trusted is trusted"):
          machine.succeed(f"install -D -m 644 {KEYS}/other.pub /ely/skills/keys/trusted/friend.pub")
          status, output = install(*signed("sandbox-probe", "other"))
          assert status == 0, output
          assert listed() == [NET, PROBE]

      with subtest("A user Skill whose files changed after it was installed is not listed, and the refusal is audited"):
          modes = machine.succeed("stat -c %a /ely/skills/user/net-probe /ely/skills/user/net-probe/SKILL.md /ely/skills/user/sandbox-probe/scripts/notes /ely/skills/user/net-probe.minisig").split()
          assert modes == ["700", "600", "700", "600"], modes
          machine.succeed("echo changed >> /ely/skills/user/net-probe/SKILL.md")
          assert listed() == [PROBE]
          machine.succeed("journalctl --no-pager -o cat -u elyd.service --grep 'the user Skill net-probe does not load'")
          refusals = [(target, decision) for target, decision, _ in audited("Skills.List") if target]
          assert refusals == [("net-probe", "denied")], audited("Skills.List")
    '';
  }
else
  null
