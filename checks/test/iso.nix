# The installation medium (hosts/iso, PRD 4.2, TASKS.md T82), with D32's small models in place of its own: UEFI starts it from a CD drive with no disk attached, it goes straight into the desktop, and the inference service answers from the models on the medium, exporting iso.png.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "nixos";
  };
  models = import ./lib/models.nix { inherit pkgs; };
  inherit
    (self.nixosConfigurations.iso.extendModules {
      modules = [
        "${self.inputs.nixpkgs}/nixos/modules/testing/test-instrumentation.nix"
        {
          ely.ai.models = lib.mapAttrs (_: lib.mapAttrs (_: lib.mkForce)) models;
          environment.systemPackages = [
            pkgs.curl
            pkgs.sqlite
          ];
          ely.ai.apps."org.example.Settings".scopes = [ "evolution.manage" ];
          # The renderer check that answers when the test writes to the pipe, about Mesa's other software renderer.
          environment.etc."ely-test-eglinfo".source = pkgs.writeShellScript "ely-test-eglinfo" ''
            read -r _ < /run/ely-test-eglinfo
            LIBGL_ALWAYS_SOFTWARE=true GALLIUM_DRIVER=softpipe exec ${pkgs.mesa-demos}/bin/eglinfo "$@"
          '';
          # The same content without the medium's slow compression.
          isoImage.squashfsCompression = "zstd -Xcompression-level 3";
        }
      ];
    })
    config
    ;
  qemu =
    (import "${self.inputs.nixpkgs}/nixos/lib/qemu-common.nix" { inherit (pkgs) lib stdenv; })
    .qemuBinary
      pkgs.qemu_test;
  start = lib.concatStringsSep " " [
    qemu
    "-m 4096"
    "-smp 4"
    "-vga none"
    "-device virtio-gpu-pci"
    "-drive if=pflash,format=raw,unit=0,readonly=on,file=${pkgs.OVMF.firmware}"
    "-drive if=pflash,format=raw,unit=1,readonly=on,file=${pkgs.OVMF.variables}"
    "-cdrom ${config.system.build.isoImage}/iso/${config.image.fileName}"
  ];
in
if pkgs.stdenv.hostPlatform.isx86_64 then
  pkgs.testers.runNixOSTest {
    name = "iso";
    nodes = { };
    testScript = ''
      from statistics import median

      machine = create_machine("${start}")
      # The driver ends the machines it knows of when a check fails.
      machines_qemu.append(machine)
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.greeterHelpers}

      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))

      machine.start()
      machine.wait_for_unit("multi-user.target", timeout=600)

      with subtest("The system runs from the medium, with / in memory"):
          assert machine.succeed("findmnt -n -o FSTYPE /iso").strip() == "iso9660"
          assert machine.succeed("findmnt -n -o FSTYPE /").strip() == "tmpfs"

      with subtest("It goes straight into the desktop, without the login screen"):
          wait_for_shell(machine)
          assert machine.succeed("journalctl -b -o cat -t ely-greeter --no-pager") == ""
          machine.screenshot("iso")
          # This machine has no GPU, whose work the drift would leave to the CPUs.
          wait_ipc(lambda paused: paused != "", "background", "pausedScreens")
          assert json.loads(machine.succeed("cat /etc/ely/lock.json"))["idleSeconds"] is None

      with subtest("NVIDIA's libraries find theirs in the session, though no card has loaded its modules"):
          assert "nvidia" not in machine.succeed("lsmod")
          assert "No such device" in machine.fail("modprobe nvidia_uvm 2>&1")
          found = machine.succeed(user_shell("find $(dirname $(readlink -f /run/opengl-driver/lib/libEGL_nvidia.so.0)) -type f -name '*.so*' -exec ldd {} +"))
          assert "libcuda.so" in found and "libnvidia-eglcore.so" in found and "not found" not in found, found
          assert "/run/opengl-driver/lib" in machine.succeed(f"tr '\\0' '\\n' < /proc/$({HYPRLAND})/environ | sed -n s/^LD_LIBRARY_PATH=//p")
          machine.succeed("test -s /run/opengl-driver/share/licenses/nvidia-x11/LICENSE")

      with subtest("What `background toggle` chose stands when the renderer is only known later"):
          assert_shell_kept(machine)
          machine.succeed("mkfifo -m 666 /run/ely-test-eglinfo")
          machine.succeed(f"kill $({QUICKSHELL})")
          since = shell_ended(machine)
          dispatch('hl.dsp.exec_cmd("env ELY_EGLINFO=/etc/ely-test-eglinfo /run/current-system/sw/bin/ely-shell")')
          wait_for_shell(machine)
          for _ in range(2):
              ipc_void("background", "toggle")
          assert ipc("background", "pausedScreens") == ""
          machine.succeed("echo > /run/ely-test-eglinfo")
          wait_for_output(machine, f"journalctl --no-pager -o cat -t ely-shell --after-cursor={shlex.quote(since)}", lambda output: "background: no GPU renders" in output)
          assert ipc("background", "pausedScreens") == ""
          ipc_void("background", "toggle")
          wait_ipc(lambda paused: paused != "", "background", "pausedScreens")

      with subtest("elyd takes both models where they are on the medium, also after a wipe"):
          machine.wait_for_unit("elyd.service")
          declared = json.loads(machine.succeed("cat /etc/ely/models.json"))

          def assert_linked():
              for role in ["chat", "embedding"]:
                  model = declared[role]
                  assert machine.succeed(f"readlink /ely/models/{model['sha256']}.gguf").strip() == model["file"]
              recorded = machine.succeed("runuser -u elyd -- sqlite3 /ely/models/models.sqlite 'SELECT sha256 FROM active ORDER BY role'").split()
              assert recorded == [declared["chat"]["sha256"], declared["embedding"]["sha256"]], recorded

          assert_linked()
          machine.succeed(user_shell("systemd-run --user --wait --pipe --quiet --collect --unit=app-ely-org.example.Settings-00000001 busctl --system call org.elyos.Ely /org/elyos/Ely org.elyos.Ely.Evolution Wipe"))
          assert_linked()

      with subtest("The inference service answers from the chat model"):
          machine.wait_until_succeeds("test -S ${config.ely.ai.socket}", timeout=120)
          request = json.dumps({"model": declared["chat"]["sha256"], "max_tokens": 16, "messages": [{"role": "user", "content": "Hi"}]})

          def ask():
              reply = json.loads(machine.succeed(f"curl -sS --fail-with-body --max-time 300 --unix-socket ${config.ely.ai.socket} -H 'Content-Type: application/json' -d {shlex.quote(request)} http://localhost/v1/chat/completions"))
              machine.log(f"reply: {reply}")
              assert reply["choices"][0]["message"]["content"].strip() != "", reply
              return reply["timings"]["predicted_per_second"]

          ask()

      with subtest("Programs that keep half of the CPUs busy do not stall its answers (TASKS.md T82b)"):
          alone, beside = [], []
          for _ in range(5):
              alone.append(ask())
              machine.succeed("systemd-run --quiet --unit=ely-test-busy sh -c 'while :; do :; done & while :; do :; done'")
              beside.append(ask())
              machine.succeed("systemctl stop ely-test-busy.service")
          machine.log(f"tokens a second: {alone} alone, {beside} beside two busy programs")
          # Inference runs on the half of the CPUs that is free, so it should keep its speed; a third allows for the host's own load.
          assert median(beside) > median(alone) / 3, (alone, beside)

      with subtest("No unit failed"):
          assert machine.succeed("systemctl --failed --plain --no-legend").strip() == ""
          machine.log(machine.succeed("free -m; df -m /"))

      with subtest("Its user, who has an empty password, gets past the lock and the login screen with any text"):
          ipc_void("lock", "lock")
          locked = user_shell("hyprctl -i 0 locked")
          wait_for_output(machine, locked, lambda output: output == "true\n")
          card = user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state"))
          shown = json.loads(wait_for_output(machine, card, lambda output: output.startswith("{") and (json.loads(output)["card"] or {}).get("focused", False)))
          assert shown["card"]["placeholder"] == STRINGS["lock.password.any_text"], shown
          machine.send_chars("any\n")
          wait_for_output(machine, locked, lambda output: output == "false\n")
          assert_shell_kept(machine, since=since)
          machine.succeed(user_shell("hyprctl -i 0 dispatch 'hl.dsp.exit()'"))
          since = shell_ended(machine)
          wait_for_output(machine, "tr '\\0' '\\n' < /proc/$(pgrep -u greeter -f '^([^ ]*/)?Hyprland( |$)')/environ", lambda output: "LD_LIBRARY_PATH=/run/opengl-driver/lib:" in output)
          shown = greeter_state(machine, ready, timeout=300)
          assert shown["card"]["placeholder"] == STRINGS["greeter.password.any_text"], shown
          greeter_login(machine, "any")
          wait_for_shell(machine)

      assert_shell_kept(machine, since=since)
      machine.shutdown()
    '';
  }
else
  null
