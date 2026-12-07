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

  # user_shell runs a command in the user's Wayland session; owners lists who runs an executable; login types one agreety login on tty1.
  pythonHelpers = ''
    import os
    import shlex

    USER = "${user}"
    PASSWORD = "ely-test"
    HYPRLAND = "pgrep -f '^([^ ]*/)?Hyprland( |$)'"
    QUICKSHELL = "pgrep -f '^[^ ]*/bin/quickshell( |$)'"

    def user_shell(command):
        env = "export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; "
        return f"su - {USER} -c {shlex.quote(env + command)}"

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
