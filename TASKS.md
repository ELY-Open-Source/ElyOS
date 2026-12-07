# TASKS

## 目标

按 PRD.md 完成 ElyOS 桌面 Shell：最新稳定版 NixOS + flake，合成器 Hyprland，Shell 用 Quickshell，作为 NixOS module 提供，开机直接进入。含开机动画、登录界面、锁屏、顶栏、启动器、通知、控制中心、AI 面板、OSD、会话菜单。一条命令启动虚拟机实时预览。代码 MIT，视觉交互参考 caelestia-dots/shell（GPL-3.0），不抄其代码。

## 度量

- 基线（2026-12-07）：仓库无 flake，verify 不存在，VM 检查 0 项。
- 目标值：
  1. 主分支 verify 退出码 0。
  2. `nix flake check` 里的 VM 检查全部通过：session、preview、bar、launcher、notifications、control-center、ai-panel、osd-session、lock、greeter、boot、theme、apps-theme、e2e，共 14 项。
  3. 预览命令一条启动虚拟机；改 QML 后 2 秒内虚拟机里生效（preview 检查断言）。
  4. `docs/screenshots/` 下每个界面一张虚拟机截图。
  5. WSL 发行版、Nix store、虚拟机磁盘都在 E 盘（`wsl -l -v` 加注册表 BasePath 为证）。

## lead 的决定（取推荐选项）

- D1 PRD 4.2 写 nixos-unstable、4.5 写 GPUI 自研外壳；用户本次要求最新稳定版 NixOS 和 Quickshell。以用户要求为准。稳定版版本号由 T1 查官方频道确定，不猜。
- D2 现有 WSL Ubuntu 在 C 盘，不用。新建专用 WSL 发行版 `elyos`，放 `E:\ElyOS-env\wsl`；Nix store 在其内。属工具链，按 AGENTS 规则 6 的例外放项目目录外。仓库仍在 `E:\ELYOS`，WSL 内经 `/mnt/e/ELYOS` 访问。
- D3 verify 和预览入口用 Node 写（Windows 已装 node 26）：Windows 上转进 WSL `elyos` 调 nix，Linux/macOS 上直接调 nix。检查本体全部是 flake checks，`checks/` 与 `tests/` 目录按文件自动收集，新增检查不改入口文件。
- D4 界面语言只做简体中文。文案由 writer 一次按 key 写齐，T4 落到 `shell/strings/zh_CN.json`，后续任务只读；缺 key 回报 BLOCKED。
- D5 AI 面板对接 OpenAI 兼容接口，地址由模块选项给出，默认指向本机；界面标明本地或云端。elyd 不在本次范围。VM 测试用本地桩服务。
- D6 T4 一次建好 `shell/shell.qml`、各模块的空壳文件、IPC 约定和 Hyprland 快捷键；后续组件任务只改自己目录，可并行。
- D7 远端：用户 2026-12-07 指定在 ELY-Open-Source 组织下建私有仓库，已建 `ELY-Open-Source/ElyOS`（PRIVATE）并 push main。合并后 push；CI 由 T15 建立后生效。
- D8 每条组件任务把虚拟机截图存 `docs/screenshots/<名字>.png` 并提交，算阶段截图。

## 需要你本人提供

- 无。远端已由用户授权建立。

## 开工时对 AGENTS.md 的改动

- 无重复或冲突内容，未删改。「门禁」命令由 T1 填入。

## 提案（只记不做）

- 暂无。

## 任务

状态：[ ] 待做，[>] 进行中，[x] 完成，[!] 未过，[~] 因依赖未过而跳过。

- [ ] T1 环境、flake 骨架、最小 verify
  - 内容：在 E 盘建 WSL 发行版 `elyos`（装好 Nix、开 flakes、能用 KVM）；安装步骤写成 `tools/` 下可重跑的 Node 脚本；`flake.nix` 锁最新稳定版 nixpkgs；`tools/verify.mjs` 跑 `nix flake check`；自动收集 `checks/*.nix` 和 `tests/*.nix`；首个检查为 nix 格式检查；加 MIT `LICENSE`；把 verify 命令填进 AGENTS.md「门禁」。
  - 完成标准：`node tools/verify.mjs` 退出码 0；`wsl -l -v` 有 `elyos`，其注册表 BasePath 以 `E:\` 开头；`wsl -d elyos -- nix flake metadata /mnt/e/ELYOS` 显示的 nixpkgs 分支是官方当前稳定版。
  - 依赖：无
  - 文件：flake.nix, flake.lock, tools/verify.mjs, tools/setup-env.mjs, tools/lib/*, checks/format.nix, LICENSE, AGENTS.md, .gitignore, .worktreeinclude
- [ ] T2 NixOS module 与虚拟机主机，开机直进 Hyprland + Quickshell
  - 内容：`modules/nixos/ely-desktop`，选项 `ely.desktop.enable`；启用后开机经 greetd 自动进入 Hyprland 会话并拉起 Quickshell（占位 `shell/shell.qml`，只画一个带 objectName 的层）；`hosts/vm`；`nixosModules.default` 导出；VM 测试 `tests/session.nix`。
  - 完成标准：`nix build .#checks.x86_64-linux.session` 通过，测试断言 Hyprland 与 quickshell 进程存活、`hyprctl layers` 含 Shell 的层，并产出截图；verify 退出码 0。
  - 依赖：T1
  - 文件：modules/nixos/ely-desktop/default.nix, hosts/vm/default.nix, shell/shell.qml, tests/session.nix, tests/lib/*, flake.nix
- [ ] T3 一条命令的虚拟机实时预览
  - 内容：`node tools/preview.mjs` 启动图形窗口的 NixOS 虚拟机；`shell/` 以共享目录挂进虚拟机，Quickshell 热重载；改 Nix 配置后自动重建并在虚拟机里切换；虚拟机磁盘放 `E:\ELYOS\.vm/`（各 worktree 各自一份，端口不写死）；`README.md` 写预览命令和目录结构。
  - 完成标准：`nix build .#checks.x86_64-linux.preview` 通过，测试在共享目录里改一处 QML，2 秒内经 IPC 读到新值；`node tools/preview.mjs --headless --screenshot docs/screenshots/preview.png --exit` 退出码 0 且截图非空；verify 退出码 0。
  - 依赖：T2
  - 文件：tools/preview.mjs, hosts/vm/preview.nix, tests/preview.nix, README.md, docs/screenshots/preview.png
- [ ] T4 设计令牌、Shell 骨架、文案、快捷键
  - 内容：`design/tokens.json`（颜色、字体、圆角、间距、动效时长与曲线）；Nix 在构建时生成 QML 单例 `Theme` 和 Hyprland 的边框、圆角、动画配置；字体打包；`shell/strings/zh_CN.json` 放入随任务下发的全部文案和读取它的单例；`shell/shell.qml` 实例化全部模块；每个模块目录放空壳组件并登记 IpcHandler 目标名；Hyprland 快捷键调 `qs ipc call <模块> toggle`；桌面壁纸用 QML 绘制，不放外部图片。
  - 完成标准：`nix build .#checks.x86_64-linux.theme` 通过，测试断言 `hyprctl getoption` 的圆角和边框色等于令牌值、`qs ipc show` 列出全部模块目标名、截图里壁纸非纯黑；verify 退出码 0。
  - 依赖：T2
  - 文件：design/tokens.json, design/default.nix, shell/shell.qml, shell/Theme.qml, shell/Strings.qml, shell/strings/zh_CN.json, shell/modules/*/（空壳）, shell/modules/background/*, modules/nixos/ely-desktop/hyprland.nix, modules/nixos/ely-desktop/default.nix, tests/theme.nix, docs/screenshots/theme.png
- [ ] T5 verify 补全：lint、类型检查、机械规则
  - 内容：新增 flake checks：statix、deadnix（未使用的 Nix 代码）、qmlformat、qmllint（类型与未使用项）、JS 工具脚本的 lint；手写源码单文件不超过 3000 行，用现成工具查，不自己写解析器；检查不扫 `.cindy-worktrees/`。
  - 完成标准：verify 退出码 0；回报里对每项检查各给一次“故意违规时该检查失败”的命令输出（违规不入库）。
  - 依赖：T1
  - 文件：checks/lint-nix.nix, checks/lint-qml.nix, checks/lint-js.nix, checks/file-size.nix, 配置文件（.qmllint.ini 等）
- [ ] T6 顶栏
  - 内容：工作区指示、当前窗口标题、时钟、状态区（网络、音量、电量）、AI 入口按钮（调 ai-panel 的 IPC）、控制中心入口。
  - 完成标准：`nix build .#checks.x86_64-linux.bar` 通过，测试断言顶栏层存在、切换工作区后经 IPC 读到的当前工作区变化，并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/bar/*, tests/bar.nix, docs/screenshots/bar.png
- [ ] T7 启动器
  - 内容：快捷键唤起；搜索已安装应用（desktop entries）并启动；输入以约定前缀开头时转给 AI 面板。
  - 完成标准：`nix build .#checks.x86_64-linux.launcher` 通过，测试经 IPC 打开、输入应用名、回车后断言该应用进程出现，并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/launcher/*, tests/launcher.nix, docs/screenshots/launcher.png
- [ ] T8 通知
  - 内容：实现 freedesktop 通知服务；弹出气泡；通知历史列表（供控制中心嵌入的组件放本目录）；清除与勿扰。
  - 完成标准：`nix build .#checks.x86_64-linux.notifications` 通过，测试用 `notify-send` 发通知，经 IPC 读到条数为 1，清除后为 0，并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/notifications/*, tests/notifications.nix, docs/screenshots/notifications.png
- [ ] T9 控制中心
  - 内容：快捷开关（Wi-Fi、蓝牙、勿扰）、音量与亮度滑块、媒体控制、日历、嵌入通知历史。
  - 完成标准：`nix build .#checks.x86_64-linux.control-center` 通过，测试经 IPC 打开、调音量后 `wpctl get-volume` 的值随之变化，并截图；verify 退出码 0。
  - 依赖：T4, T8
  - 文件：shell/modules/control-center/*, tests/control-center.nix, docs/screenshots/control-center.png
- [ ] T10 AI 面板
  - 内容：侧边对话面板；流式显示回复；对接 OpenAI 兼容接口，模块选项 `ely.desktop.ai.endpoint`、`ely.desktop.ai.model`；按地址是否本机标明本地或云端；请求失败时显示错误，不吞。
  - 完成标准：`nix build .#checks.x86_64-linux.ai-panel` 通过，测试在虚拟机里起桩服务，经 IPC 发一条消息，读回的回复等于桩的输出；桩关掉时读到错误状态；并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/ai-panel/*, modules/nixos/ely-desktop/ai.nix, tests/ai-panel.nix, docs/screenshots/ai-panel.png
- [ ] T11 OSD 与会话菜单
  - 内容：音量、亮度变化时的浮层；会话菜单（锁定、注销、重启、关机）。
  - 完成标准：`nix build .#checks.x86_64-linux.osd-session` 通过，测试改音量后 OSD 层出现；经 IPC 触发关机后虚拟机关机；并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/osd/*, shell/modules/session/*, tests/osd-session.nix, docs/screenshots/osd.png, docs/screenshots/session.png
- [ ] T12 锁屏与空闲
  - 内容：用 Wayland session-lock 协议的锁屏，PAM 验证；空闲超时自动锁屏；解锁失败有提示。
  - 完成标准：`nix build .#checks.x86_64-linux.lock` 通过，测试经 IPC 锁屏后断言会话已锁，输错密码仍锁，输对后解锁，并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：shell/modules/lock/*, modules/nixos/ely-desktop/lock.nix, tests/lock.nix, docs/screenshots/lock.png
- [ ] T13 登录界面
  - 内容：greetd + Quickshell 写的登录界面，复用 Theme 和 Strings；选项 `ely.desktop.greeter.enable`，启用后取代 T2 的自动登录（虚拟机预览主机保留自动登录的开关）。
  - 完成标准：`nix build .#checks.x86_64-linux.greeter` 通过，测试断言开机停在登录界面，输错密码不进会话，输对后 Hyprland 以该用户运行，并截图；verify 退出码 0。
  - 依赖：T4
  - 文件：greeter/*, modules/nixos/ely-desktop/greeter.nix, tests/greeter.nix, docs/screenshots/greeter.png
- [ ] T14 开机动画
  - 内容：自制 Plymouth 主题（颜色取令牌，图形为原创）；安静启动（无内核滚屏）；到登录界面的过渡不闪黑；选项 `ely.desktop.boot.enable`。
  - 完成标准：`nix build .#checks.x86_64-linux.boot` 通过，测试断言 `plymouth --ping` 在启动早期成功、主题名为 ely、启动期截图非纯黑，并保存截图；verify 退出码 0。
  - 依赖：T4
  - 文件：boot/plymouth/*, modules/nixos/ely-desktop/boot.nix, tests/boot.nix, docs/screenshots/boot.png
- [ ] T15 CI 配置
  - 内容：GitHub Actions 在 Windows、macOS、Linux 各跑一遍 verify；runner 上跑不了的环节（如无 KVM 的 VM 测试）按“不适用”跳过，并在日志里写明跳过了什么。
  - 完成标准：`nix run nixpkgs#actionlint -- .github/workflows/verify.yml` 退出码 0；verify 退出码 0。
  - 依赖：T5
  - 文件：.github/workflows/verify.yml, tools/verify.mjs
- [ ] T16 GTK/Qt 配色、光标、图标主题跟随令牌
  - 内容：从令牌生成 GTK3/GTK4 配色和 Qt 配色；设定光标主题和图标主题（用 nixpkgs 现成开源主题，许可证与 MIT 分发相容）。
  - 完成标准：`nix build .#checks.x86_64-linux.apps-theme` 通过，测试断言会话内 `gsettings get org.gnome.desktop.interface color-scheme`、光标主题、图标主题等于模块设定值，并截图一个 GTK 应用；verify 退出码 0。
  - 依赖：T4
  - 文件：modules/nixos/ely-desktop/apps-theme.nix, design/gtk.nix, tests/apps-theme.nix, docs/screenshots/apps-theme.png
- [ ] T17 全流程测试与交付文档
  - 内容：一条 VM 测试走完：开机动画 → 登录 → 桌面 → 依次打开顶栏各入口、启动器、通知、控制中心、AI 面板、会话菜单 → 锁屏 → 解锁，每步截图；README 补全“做了什么、没做什么”。
  - 完成标准：`nix build .#checks.x86_64-linux.e2e` 通过；verify 退出码 0；`docs/screenshots/e2e-*.png` 每步一张。
  - 依赖：T3, T6, T7, T8, T9, T10, T11, T12, T13, T14, T16
  - 文件：tests/e2e.nix, README.md, docs/screenshots/e2e-*.png
