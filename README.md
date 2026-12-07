# ElyOS

## 预览

在仓库根目录运行：

```
node tools/preview.mjs
```

- 这条命令启动虚拟机 `nixosConfigurations.preview`，打开一个 QEMU 窗口，进入 ElyOS 桌面。
- 在 Windows 上，虚拟机运行在 WSL 发行版 `elyos` 里，窗口经 WSLg 显示。在 Linux 上直接运行。
- 本 worktree 的 `shell/` 挂载进虚拟机，作为 Quickshell 的配置根。`Ely.Generated` 仍来自系统。
- 保存 `shell/` 下的 QML 后，改动自动生效，通常约几秒。每次启动后的第一次更慢：Quickshell 首次重载要为重载提示查找图标，虚拟机经共享目录读取 `/nix/store`，每次查找都较慢。
- 保存 `modules/`、`hosts/`、`design/` 下的文件后，命令把 `flake.nix`、`flake.lock`、`modules/`、`hosts/`、`design/`、`shell/` 复制到 `.vm/preview/flake/`，从这份副本重建系统，在同一台虚拟机里用 `switch-to-configuration test` 激活，再重载 Hyprland 的配置并重启 shell（shell 从启动时的系统读取 `Ely.Generated` 的 token）。构建期间又有改动时，这次构建作废，接着再建一次。
- 重建失败时，终端（stderr）打印 nix 输出的最后至多 60 行、16 KiB，虚拟机保持原来的配置。
- 以下改动在切换后不生效，要关掉预览再启动：
  - `virtualisation.*`（内存、CPU、QEMU 参数、共享目录、磁盘）：它们属于启动虚拟机的脚本，不属于运行中的系统。
  - 内核、initrd、内核参数和 `boot.*`：只在启动时加载。
  - greetd 和会话本身（会话命令、Hyprland 程序包）：NixOS 切换时不重启 greetd，以免结束正在使用的会话。Hyprland 的配置文件和 shell 会随切换更新。
  - `flake.nix`、`flake.lock`：不监视；下次因其他改动重建时会一并带上，但只有重启才确定用上。
- `switch-to-configuration test` 不改变启动项；再次启动预览时，命令按 worktree 当时的内容重新构建虚拟机。
- 测试账号：用户名 `ely`，密码 `ely`。只用于本地虚拟机。

退出：关闭 QEMU 窗口，或在终端按 Ctrl+C。虚拟机的进程随之结束。

若虚拟机的进程在 SIGKILL 之后仍未退出，命令会报错退出，但锁会一直保留到这些进程退出为止；在此期间再启动同一模式，会报 `another <模式> of this worktree is running`。查看残留进程：在 WSL 里运行 `ps -o pid,stat,etime,args -g <进程组>`，进程组号见启动时输出的 `VM process group:` 一行。

自检：`node tools/preview.mjs --selftest` 在 `shell/` 的副本上无窗口启动虚拟机，检查桌面，测两次 QML 重载的耗时；再在 `.vm/selftest/flake/`（flake 的副本，worktree 里的文件不改）里改 `design/tokens.json` 的 `radius.xl`，测重建并切换到 Hyprland 读到新圆角的耗时，然后写入语法错误，确认错误打印出来、虚拟机保持原配置；最后关机。`node tools/verify.mjs` 的 run 阶段会运行它。

## 虚拟机文件的位置

- 预览：`<worktree>/.vm/preview/`，其中 `disk.qcow2` 是磁盘，`tmp/` 放套接字和临时文件。磁盘在两次预览之间保留。
- 自检：`<worktree>/.vm/selftest/`，每次自检重新创建。
- 输出：虚拟机和监管进程的 stdout/stderr 在日志文件 `<worktree>/.vm/<模式>.log` 里，不进终端；启动时打印其路径。下一次同模式运行取得锁后会清空它。失败时，命令在 stderr 写失败原因和这个路径。
- 这些文件都在 worktree 所在的盘上（例如 E:）；在 Windows 上由 WSL 经 `/mnt/e/...` 访问。
- 不占用 TCP 端口。宿主只通过 `.vm/<模式>/tmp/qga.sock` 与虚拟机通信。多个 worktree 可以同时运行预览和自检。
