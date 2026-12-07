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
- 虚拟机启动后停在登录界面，用测试账号登录：用户名 `ely`，密码 `ely`。只用于本地虚拟机。

退出：关闭 QEMU 窗口，或在终端按 Ctrl+C。虚拟机的进程随之结束。

若虚拟机的进程在 SIGKILL 之后仍未退出，命令会报错退出，但锁会一直保留到这些进程退出为止；在此期间再启动同一模式，会报 `another <模式> of this worktree is running`。查看残留进程：在 WSL 里运行 `ps -o pid,stat,etime,args -g <进程组>`，进程组号见启动时输出的 `VM process group:` 一行。

自检：`node tools/preview.mjs --selftest` 在 `shell/` 的副本上无窗口启动虚拟机，检查桌面，测两次 QML 重载的耗时，然后关机。`node tools/verify.mjs` 的 run 阶段会运行它。

## 虚拟机文件的位置

- 预览：`<worktree>/.vm/preview/`，其中 `disk.qcow2` 是磁盘，`tmp/` 放套接字和临时文件。磁盘在两次预览之间保留。
- 自检：`<worktree>/.vm/selftest/`，每次自检重新创建。
- 输出：虚拟机和监管进程的 stdout/stderr 在日志文件 `<worktree>/.vm/<模式>.log` 里，不进终端；启动时打印其路径。下一次同模式运行取得锁后会清空它。失败时，命令在 stderr 写失败原因和这个路径。
- 这些文件都在 worktree 所在的盘上（例如 E:）；在 Windows 上由 WSL 经 `/mnt/e/...` 访问。
- 不占用 TCP 端口。宿主只通过 `.vm/<模式>/tmp/qga.sock` 与虚拟机通信。多个 worktree 可以同时运行预览和自检。

## 锁屏

锁屏是独立进程：`ely-lock` 把它作为用户单元 `ely-lock-<Hyprland 实例>.service` 启动（`modules/nixos/ely-desktop/lock.nix`，配置根 `lock/`），主 shell 崩溃、重启或热重载都不影响已持有的锁。

锁屏进程自身崩溃时会话保持锁定，不自动恢复，需从其他 TTY 处理：Hyprland 进入 lockdead 状态，输入不会到达桌面；从其他 TTY 登录后结束该会话（例如 `loginctl terminate-session <会话>`），再重新登录。

放弃的验证尝试（超时、PAM 再次要求回答或报错）若留下 PAM 模块派生的外部进程（例如 `pam_exec` 运行的程序），锁屏不逐个清理它们：它们留在锁屏单元的 cgroup 里，解锁时锁屏单元结束，由 systemd 一并清理。
