# ElyOS

## 锁屏

锁屏是独立进程：`ely-lock` 把它作为用户单元 `ely-lock-<Hyprland 实例>.service` 启动（`modules/nixos/ely-desktop/lock.nix`，配置根 `lock/`），主 shell 崩溃、重启或热重载都不影响已持有的锁。

锁屏进程自身崩溃时会话保持锁定，不自动恢复，需从其他 TTY 处理：Hyprland 进入 lockdead 状态，输入不会到达桌面；从其他 TTY 登录后结束该会话（例如 `loginctl terminate-session <会话>`），再重新登录。
