# Shared by desktop VM tests: a node module that cold-boots ely.desktop for `user`, and Python helpers.
{ self, user }:
{
  node =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.default ];
      environment.systemPackages = [ pkgs.grim ];
      system.stateVersion = "26.11";
      users.users.${user}.isNormalUser = true;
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

  # user_shell runs a command in the user's Wayland session; pixel_hex prints an output pixel as rrggbb; owners lists who runs an executable.
  pythonHelpers = ''
    import os
    import shlex

    USER = "${user}"

    def user_shell(command):
        env = "export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-1; "
        return f"su - {USER} -c {shlex.quote(env + command)}"

    def pixel_hex(x, y):
        return user_shell(f"grim -g '{x},{y} 1x1' -t ppm - | tail -c 3 | od -An -tx1 | tr -d ' \n'")

    def owners(machine, executable):
        found = set()
        for line in machine.succeed("ps -eo user=,args=").splitlines():
            owner, args = line.split(maxsplit=1)
            if os.path.basename(args.split()[0]) == executable:
                found.add(owner)
        return sorted(found)
  '';
}
