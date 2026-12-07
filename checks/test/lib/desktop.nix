# Shared by desktop VM tests: a node module that cold-boots ely.desktop for `user`, and Python helpers.
{ self, user }:
{
  node = {
    imports = [ self.nixosModules.default ];
    system.stateVersion = "26.11";
    users.users.${user} = {
      isNormalUser = true;
      password = "ely-test";
    };
    ely.desktop = {
      enable = true;
      autoLogin.user = user;
    };
    virtualisation = {
      memorySize = 4096;
      cores = 4;
      qemu.options = [
        "-vga none"
        "-device virtio-gpu-pci"
      ];
    };
  };

  # For tests that read agreety's prompt on tty1: kernel messages go to tty12 instead, the serial console still gets them.
  promptNode =
    { pkgs, ... }:
    {
      systemd.services.ely-test-kmsg-console = {
        requiredBy = [ "greetd.service" ];
        before = [ "greetd.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.busybox}/bin/setlogcons 12";
        };
      };
    };

  # user_shell runs a command in the user's Wayland session; wait_for_output waits for a command's output to satisfy a Python check; owners lists who runs an executable; login types one agreety login on tty1.
  pythonHelpers = ''
    import datetime as dt
    import os
    import shlex

    USER = "${user}"
    PASSWORD = "ely-test"
    HYPRLAND = "pgrep -f '^([^ ]*/)?Hyprland( |$)'"
    QUICKSHELL = "pgrep -f '^[^ ]*/bin/quickshell( |$)'"

    def user_shell(command):
        env = "export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; "
        return f"su - {USER} -c {shlex.quote(env + command)}"

    def wait_for_output(machine, command, predicate, timeout=60):
        """Run command until it exits 0 and predicate(output) holds, then return that output.

        A failing command never matches, whatever it printed. Comparisons belong in predicate, in Python:
        parse JSON with json.loads and compare values exactly; compare text as whole strings or fields.
        On timeout the error carries the command's last exit status and output.
        """
        status, output = None, ""

        def check(last_try):
            nonlocal status, output
            status, output = machine.execute(command)
            matched = status == 0 and predicate(output)
            if last_try and not matched:
                raise AssertionError(f"timed out after {timeout}s waiting on {command!r}: last exit status {status}, output {output!r}")
            return matched

        with machine.nested(f"waiting for output: {command}"):
            retry(check, timeout=dt.timedelta(seconds=timeout))
        return output

    def owners(machine, executable):
        found = set()
        for line in machine.succeed("ps -eo user=,args=").splitlines():
            owner, args = line.split(maxsplit=1)
            if os.path.basename(args.split()[0]) == executable:
                found.add(owner)
        return sorted(found)

    def wait_for_prompt(machine, prompt):
        machine.wait_until_tty_matches("1", rf"{prompt}\s*$", timeout=60)

    def login(machine, password, then):
        wait_for_prompt(machine, "login: ")
        machine.send_chars(f"{USER}\n")
        wait_for_prompt(machine, "Password: ")
        machine.send_chars(f"{password}\n")
        if then:
            wait_for_prompt(machine, then)

    def greetd_restarts(machine):
        return int(machine.succeed("systemctl show -p NRestarts --value greetd.service"))

    def fail_logins_until_greetd_restarts(machine, failures):
        restarts = greetd_restarts(machine)
        for attempt in range(1, failures + 1):
            login(machine, "wrong", "login: " if attempt < failures else None)
        machine.wait_until_succeeds(f"test $(systemctl show -p NRestarts --value greetd.service) -gt {restarts}", timeout=60)
        machine.wait_for_unit("greetd.service")
        wait_for_prompt(machine, "login: ")
        assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
        machine.fail(HYPRLAND)

    def wait_for_shell(machine):
        machine.wait_until_succeeds(HYPRLAND, timeout=300)
        machine.wait_until_succeeds(QUICKSHELL, timeout=300)
        machine.wait_until_succeeds(user_shell("hyprctl -i 0 version"), timeout=60)
        for executable in ["Hyprland", "quickshell"]:
            found = owners(machine, executable)
            machine.log(f"{executable} runs as {found}")
            assert found == [USER], f"{executable} runs as {found}, expected [{USER!r}]"
        machine.wait_until_succeeds(user_shell("hyprctl -i 0 layers") + " | grep -q 'namespace: ely-background'", timeout=120)
  '';
}
