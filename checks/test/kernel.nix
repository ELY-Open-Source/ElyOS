# ely.kernel (TASKS.md T44): the machine boots the latest kernel with the NPU accel modules, Landlock, seccomp, fs-verity and PSI, runs scx_flash under sched_ext, gives CPU burners in the inference slice their weight's share against system.slice, has transparent huge pages on madvise, zram swap and the slice's memory limits.
{
  pkgs,
  self,
  ...
}:
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "kernel";
    # CI's ARM machines have no KVM (TASKS.md D44); there this test runs emulated.
    requiredFeatures.kvm = pkgs.stdenv.hostPlatform.isx86_64;
    node.specialArgs = { inherit self; };
    nodes.machine =
      { self, ... }:
      {
        imports = [ self.nixosModules.default ];
        ely.kernel.enable = true;
        virtualisation.cores = 2;
        environment.systemPackages = [
          pkgs.fsverity-utils
          pkgs.e2fsprogs
        ];
      };
    testScript =
      { nodes, ... }:
      ''
        import time
        ${builtins.readFile ./lib/elapse.py}
        machine.wait_for_unit("multi-user.target")

        with subtest("The machine runs the latest kernel of nixpkgs"):
            release = machine.succeed("uname -r").strip()
            assert release == "${nodes.machine.boot.kernelPackages.kernel.modDirVersion}", release
            assert "${nodes.machine.boot.kernelPackages.kernel.version}" == "${pkgs.linuxPackages_latest.kernel.version}"

        # Both drivers depend on X86_64 in Linux 7.3 (drivers/accel/amdxdna/Kconfig, drivers/accel/ivpu/Kconfig).
        with subtest("On x86_64 the AMD and Intel NPU accel drivers are there as modules"):
            for module in (${if pkgs.stdenv.hostPlatform.isx86_64 then ''"amdxdna", "intel_vpu"'' else ""}):
                machine.succeed(f"modinfo {module}")

        with subtest("Landlock is an active LSM and seccomp filters can kill a process"):
            assert "landlock" in machine.succeed("cat /sys/kernel/security/lsm").split(","), "landlock is not active"
            assert "kill_process" in machine.succeed("cat /proc/sys/kernel/seccomp/actions_avail").split()

        with subtest("fs-verity seals a file on an ext4 image with the verity feature"):
            machine.succeed(
                "truncate -s 64M /tmp/verity.img",
                "mkfs.ext4 -q -b 4096 -O verity /tmp/verity.img",
                "mkdir -p /mnt/verity && mount -o loop /tmp/verity.img /mnt/verity",
                "echo sealed > /mnt/verity/file && fsverity enable /mnt/verity/file 2>&1",
            )
            assert machine.succeed("fsverity measure /mnt/verity/file").startswith("sha256:")
            machine.fail("echo changed >> /mnt/verity/file")

        with subtest("PSI reports memory pressure"):
            assert machine.succeed("cat /proc/pressure/memory").startswith("some avg10=")

        with subtest("sched_ext runs scx_flash"):
            machine.wait_for_unit("scx_loader.service")
            machine.wait_until_succeeds("grep -qx enabled /sys/kernel/sched_ext/state")
            ops = machine.succeed("cat /sys/kernel/sched_ext/root/ops").strip()
            assert ops.startswith("flash_"), ops

        with subtest("Transparent huge pages are on madvise and swap is zram"):
            assert "[madvise]" in machine.succeed("cat /sys/kernel/mm/transparent_hugepage/enabled")
            machine.wait_for_unit("systemd-zram-setup@zram0.service")
            assert "/dev/zram0" in machine.succeed("swapon --show=NAME --noheadings")

        SLICE = "${nodes.machine.ely.kernel.inferenceSlice}.slice"

        with subtest(f"{SLICE} sits at the top level with its CPU, IO and memory limits"):
            machine.succeed(f"systemctl start {SLICE}")
            values = dict(line.split("=", 1) for line in machine.succeed(f"systemctl show {SLICE} -p ControlGroup -p CPUWeight -p IOWeight -p MemoryHigh -p MemoryMax").split())
            assert values["ControlGroup"] == f"/{SLICE}", values
            assert values["CPUWeight"] == "20" and values["IOWeight"] == "20", values
            total = int(machine.succeed("awk '/MemTotal/ {print $2 * 1024}' /proc/meminfo"))
            for key, share in (("MemoryHigh", 0.60), ("MemoryMax", 0.75)):
                assert abs(int(values[key]) - total * share) < 4096 * 1024, (key, values[key], total)

        with subtest(f"Under scx_flash, burners in {SLICE} get about 20/120 of the CPUs against system.slice"):
            cpus = int(machine.succeed("nproc --all"))
            burn = f"sh -c 'for i in $(seq {cpus}); do (while :; do :; done) & done; wait'"
            machine.succeed(f"systemd-run -E PATH --slice={SLICE} --unit=burn-inference {burn}")
            machine.succeed(f"systemd-run -E PATH --unit=burn-system {burn}")
            cgroups = (f"{SLICE}/burn-inference.service", "system.slice/burn-system.service")
            for cgroup in cgroups:
                machine.wait_until_succeeds(f"test $(grep -c . /sys/fs/cgroup/{cgroup}/cgroup.procs) -gt {cpus}")
            usage = lambda cgroup: int(machine.succeed(f"awk '/^usage_usec/ {{print $2}}' /sys/fs/cgroup/{cgroup}/cpu.stat"))
            elapse(2)
            before = [usage(c) for c in cgroups]
            elapse(10)
            inference, system = (usage(c) - b for c, b in zip(cgroups, before))
            machine.succeed("systemctl stop burn-inference.service burn-system.service")
            share = inference / (inference + system)
            assert 0.05 < share < 0.30, f"{SLICE} got {share:.2f} of the burners' CPU time, its weight gives 0.17"
      '';
  }
else
  null
