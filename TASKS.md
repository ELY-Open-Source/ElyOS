# TASKS

## 目标

按 PRD.md 完成 ElyOS 桌面 Shell：最新稳定版 NixOS + flake，合成器 Hyprland，Shell 用 Quickshell，作为 NixOS module 提供，开机直接进入。含开机动画、登录界面、锁屏、顶栏、启动器、通知、控制中心、AI 面板、OSD、会话菜单。一条命令启动虚拟机实时预览。代码 MIT，视觉交互参考 caelestia-dots/shell（GPL-3.0），不抄其代码。

## 度量

- 基线（2026-12-07）：仓库无 flake，verify 不存在，VM 检查 0 项。
- 目标值：
  1. 主分支 verify 退出码 0，且同一提交在 CI 的 Windows、macOS、Linux 三个任务都成功。
  2. 13 项 VM 检查全部通过：test-session、test-theme、test-bar、test-launcher、test-notifications、test-control-center、test-ai-panel、test-lock、test-osd-session、test-greeter、test-boot、test-apps-theme、test-e2e。
  3. `node tools/preview.mjs` 一条命令启动虚拟机；`--selftest` 量得改 QML 后生效时间小于 2000 ms，改 Nix 配置后虚拟机切到新 generation。
  4. `docs/screenshots/` 下每个界面有本次运行导出的虚拟机截图。
  5. WSL 发行版、Nix store、交换文件、虚拟机磁盘、下载和临时文件都在 E 盘（T0 的核对命令输出为证）。

## lead 的决定（取推荐选项）

- D1 PRD 4.2 写 nixos-unstable、4.5 写 GPUI 自研外壳；用户本次要求最新稳定版 NixOS 和 Quickshell。以用户要求为准。稳定版版本号由 T1 查官方频道确定，不猜。
- D2 现有 WSL Ubuntu 在 C 盘，不用。新建专用 WSL 发行版 `elyos`，根盘放项目目录内 `E:\ELYOS\.env\wsl`（已忽略，不入库）；Nix store 在其内。WSL 交换文件默认落在 C 盘临时目录，T0 在 `%USERPROFILE%\.wslconfig` 只写 `swapFile` 一项指到 `E:\ELYOS\.env\swap.vhdx`，保留其余内容。这是项目目录外唯一的改动，原因是用户要求不写 C 盘；该文件本身只有几十字节。Node 脚本的下载和临时文件放所在 worktree 的 `.cache/`。
- D3 verify 入口是 `node tools/verify.mjs`：Windows 上转进 WSL `elyos`，Linux/macOS 上直接调 nix；工作目录从调用者当前路径换算。它按序跑各环节，前一环节失败就退出非 0：lint → type → build → test → 真实运行 → rule。前五类和 rule 是 flake checks，名字以环节为前缀（`lint-*`、`type-*`、`build-*`、`test-*`、`rule-*`），按 `checks/<环节>/*.nix` 自动收集，新增检查不改入口。真实运行是 `node tools/preview.mjs --selftest`（T6 接入）：每次真的启动交付的虚拟机、走主流程、关机，不走 Nix 缓存。环节跑不了时打印 `SKIP(不适用)` 和原因；设了 `ELY_VERIFY_NO_SKIP=1` 时任何跳过都算失败。
- D4 界面语言只做简体中文。文案由 writer 按 key 写（任务 W1），含错误和空状态，随 T5 落到 `shell/strings/zh_CN.json`。后续任务发现缺 key 就回报 BLOCKED，由 lead 找 writer 补写后随任务说明下发，dev 把新 key 加进该文件。
- D5 AI 面板对接 OpenAI 兼容接口。本地或云端由模块选项 `ely.desktop.ai.providers.<名>.kind = "local" | "cloud"` 明确给出，不按地址猜。云端密钥运行时从系统密钥环读，不进 Nix store 和日志。界面始终标明本次用的是本地还是云端；提供“只用本地”开关，打开后不向 cloud 发请求。elyd 不在本次范围。VM 测试用本地桩服务。
- D6 共享入口一次建好，组件任务只改自己的文件：T2 在 `modules/nixos/ely-desktop/default.nix` 里 import 全部同级文件（ai、lock、greeter、boot、apps-theme、hyprland），各文件先只声明选项；T5 在 `shell/shell.qml` 里实例化全部模块空壳、定 IPC 目标名和快捷键。层命名约定：layer-shell namespace 为 `ely-<模块名>`，IPC 目标名等于模块名。
- D7 远端：用户 2026-12-07 指定在 ELY-Open-Source 组织下建私有仓库，已建 `ELY-Open-Source/ElyOS`（PRIVATE）并 push main。每次合并后 push。CI 由 T19 建立。
- D8 阶段与截图。阶段：A 基座（T0–T3），B 设计与骨架（T4–T7），C 桌面组件（T8–T13），D 锁屏、会话、登录、开机、应用主题（T14–T18），E 集成（T19–T20）。从 T2 起每条有界面的任务：用 `node tools/screenshots.mjs <检查名>` 从本次运行导出截图到 `docs/screenshots/`，dev 打开图片看过并在回报里写看到了什么，再在自己的 worktree 提交。每阶段最后一条合并后，lead 在主分支导出一次截图核对。
- D9 本次范围对照 PRD 4.5。纳入：开机动画、登录、锁屏、顶栏、启动器、通知中心、AI 面板、控制中心（快捷设置）、窗口动效、GTK/Qt 配色、光标、字体。延期，不做：完整设置中心（`ely.*` 选项映射）、自研图标主题 ely-icons（先用开源主题）、声音主题、引导菜单主题、安装器、首次开机向导、elyd 及其后端。
- D10 登录默认值：T16 合并后模块默认启用登录界面；`ely.desktop.autoLogin.user` 默认空。交付主机 `hosts/vm` 和预览都走登录界面，测试账号写在 README。只测某个组件的 VM 检查设自动登录。
- D11 虚拟机没有背光和蓝牙设备。亮度、蓝牙在 VM 里只验“无设备时的呈现”，实机行为列入交付核对表的“未验证”。
- D12 用户决定（2026-12-08）：CI 只在 Linux 上跑 verify，不要 Windows 和 macOS 的 CI。目标值 1 改为“主分支 verify 退出码 0，且同一提交在 CI 的 Linux 任务成功”。
- D13 用户要求（2026-12-08，原话）：“Our UI must based on https://github.com/caelestia-dots/shell. All the animation, UI, must be follow that.” 现有设计稿只看过它的 README 并刻意做了多处“不借鉴”的取舍，与此不符。lead 的决定（取推荐选项）：(1) 界面的布局、组件形态、交互和全部动效以 caelestia 的实际表现为基准，偏离处逐条写理由；caelestia 没有的界面（AI 面板、登录界面、开机动画）用同一套视觉与动效语言做。(2) 用户更早的要求“不抄代码（它 GPL-3.0，我们 MIT）”未被撤回，仍然有效：用自己的代码重新实现，不复制其源码和素材。基准的取得方式：在一台只用于对照的虚拟机里运行 caelestia，导出截图与逐帧序列，加上它公开的 README 与配置说明；对照素材放 `.cache/`，不入库。(3) 颜色与字体沿用 ElyOS 令牌（只做深色），映射到 caelestia 所用的角色。(4) 已合入和在途的组件逻辑（进程启动、认证、协议、队列等）保留，在途任务照常收尾；视觉与动效的返工由 T23 给出差距清单后逐模块另开任务。用户同日确认：不抄它的代码，许可证继续用 MIT，外观和动画做到一致，用自己的实现。
- D14 用户决定（2026-12-08）：开发者从 5 个降为 3 个，同时进行的任务最多 3 条。保留 dev-1（T23）、dev-3（T9b）、dev-5（T16b）；dev-2（T15b）、dev-4（T14d）提交现状后停止并归档，这两条任务回到待做，由空出来的 dev 在其最后提交之上接手。

## 需要你本人提供

- 无。远端已由用户授权建立。

## 开工时对 AGENTS.md 的改动

- 无重复或冲突内容，未删改。「门禁」命令已由 T1 填为 `node tools/verify.mjs`。

## 计划审查

- reviewer 2026-12-07 提出 28 条，全部采纳并改入本版：环境放进项目目录并核对实际落盘位置；verify 按序分环节并加真实运行；文案设为前置任务；AI 的本地/云端和密钥契约；共享入口接线归属；CI 要三平台实跑；截图与阶段衔接；T1、T3、T4、T9 拆分；各组件完成标准补上行为断言和缺失的依赖。

## 提案（只记不做）

- 暂无。

## 任务

状态：[ ] 待做，[>] 进行中，[x] 完成，[!] 未过，[~] 因依赖未过而跳过。
下文“验收命令”都从 Windows PowerShell 在所在 worktree 根目录执行。`ely-nix <参数>` 是 `node tools/nix.mjs <参数>` 的简写：在 `elyos` 里、对应当前目录执行 `nix <参数>`。

### 阶段 A 基座

- [!] T0 开发环境（dev-1，3 轮未过，最后提交存为分支 `failed/T0` = cdf4d67；由 T0b 接替）
  - 内容：`tools/setup-env.mjs` 可重跑：建 WSL2 发行版 `elyos`（根盘 `E:\ELYOS\.env\wsl`）、普通开发用户、Nix（开 flakes）、KVM 可用；按 D2 写 `.wslconfig` 的 `swapFile`；`tools/nix.mjs` 把当前 Windows 路径换算成 WSL 路径后调 nix；`tools/check-env.mjs` 打印并断言各项落盘位置。
  - 完成标准：`node tools/setup-env.mjs` 连跑两次都退出 0；`node tools/check-env.mjs` 退出 0，输出含：发行版 BasePath、交换文件路径、Nix store 所在盘、脚本缓存目录，全部以 `E:\` 开头；`ely-nix build nixpkgs#nixosTests.simple`（或等价的一个最小 NixOS VM 测试）以开发用户通过，证明 KVM 和 QEMU 可用。
  - 依赖：无
  - 文件：tools/setup-env.mjs, tools/check-env.mjs, tools/nix.mjs, tools/lib/*, .gitignore
  - 第 1 轮 FAIL（c71b320）：4 阻断 1 待修，已发回 dev-1。类别：重跑覆盖配置不可恢复；非原子写全局 `.wslconfig`；擅自 `wsl --shutdown`；交换盘核对不看实际在用；并发初始化争用。
  - 第 2 轮 FAIL（e6fa2e7）：4 阻断 1 待修。lead 读 diff 的根因：脚本自动操作全机共享的 WSL 状态。改法已定并发回：脚本不再 `wsl --shutdown`；脚本专有配置与用户配置分文件；`.wslconfig` 备份在 E 盘后就地写；交换盘核对加默认位置未被占用。
  - 第 3 轮 FAIL（cdf4d67）：4 阻断。暂存目录固定路径被 `rm -rf`；暂存构建改变用户配置里的相对路径；`wsl --import` 后写入口前中断则无法重跑；`.wslconfig` 备份写到一半会卡住后续运行。
  - 登记：交换盘检查漏掉“此前已激活的非默认自定义交换盘”加“E 盘文件被无关进程占用”的组合。
  - 登记：WSL 里的 Nix 读不了 Windows git 建的 worktree（`.git` 里是 `E:/` 绝对路径），本地 flake 在 worktree 里不可用。归 T1 解决。
- [x] T0b 开发环境（重拆，接替 T0；dev-1；合并 b7b5a77）
  - 重拆理由（lead）：T0 三轮的阻断都出在“保留用户在 `elyos` 里手改的配置”和“写到一半怎么恢复”上，而条目没写明这个发行版归谁。这里写明契约，去掉暂存和迁移逻辑。
  - 契约：`elyos` 发行版由 `tools/setup-env.mjs` 专有，可随时 `wsl --unregister elyos` 后重建；不支持在其内手改系统配置，README 级说明写在脚本文件头。脚本每次运行都把 `/etc/nixos/configuration.nix` 整份写成脚本内的固定内容再 `nixos-rebuild boot`（收敛到同一状态，不暂存、不合并、不探测旧内容）；rebuild 失败时报错退出，正在运行的系统代不变，修好后重跑即可。脚本不执行 `wsl --shutdown`。
  - 内容：在 `failed/T0` 的代码上按契约简化。`.wslconfig`：先在 `E:\ELYOS\.env\` 下写备份的临时文件再同盘 rename 成备份（存在的备份一定完整），然后就地写、读回比对、失败用备份恢复并报错、成功删备份；启动时有残留备份先恢复；C 盘不产生别的文件；只改 `swapFile` 一项。其余同 T0：`tools/nix.mjs`、`tools/check-env.mjs`、并发初始化加锁、`/dev/kvm` 对 dev 和 nixbld 可读写、交换盘核对（恰好一个交换设备、E 盘文件存在且被占用、默认位置无被占用的 `swap.vhdx`）。
  - 完成标准：`node --test tools/lib/` 退出 0，用例含：任意中断点后重跑都能完成（导入后未写配置、配置已写未 rebuild、rebuild 失败后重跑）；备份写到一半中断后重跑能继续且 `.wslconfig` 完好；写 `.wslconfig` 全程 C 盘用户目录无新增文件；任何输入下不调用 shutdown；零发行版主机能走到导入；并发第二个被拒。`node tools/setup-env.mjs` 连跑两次都退出 0；`node tools/check-env.mjs` 退出 0，四项位置全部以 `E:\` 开头；`node tools/nix.mjs build nixpkgs#nixosTests.simple-vm --rebuild -L` 以开发用户通过且日志含 KVM。
  - 依赖：无
  - 文件：tools/setup-env.mjs, tools/check-env.mjs, tools/nix.mjs, tools/lib/*
  - 第 1 轮 FAIL（356a377）：1 阻断（`.wslconfig` 读了两次，可能把期间别处的改动写回旧值）、1 待修（临时目录在 E 盘时把目标交换盘误判成默认交换盘）。已发回。
  - 第 2 轮 FAIL（f648c0d）：同一条阻断未消除，测试断言了错误的结果。lead 根因：上轮“只读一次”的提示有偏差，应是写前比对、发现冲突就不写并报错。已发回。
  - 第 3 轮 PASS（b7b5a77）。登记：配置比对与就地写入之间仍有极短并发窗口，代码已注明。
  - 自进化：同一类问题（`.wslconfig` 丢失更新）两次导致 FAIL。对应检查就是修正后的 `node --test tools/lib/` 用例；把它接进 verify 的 test 环节，并入 T1，不另开条目。
- [x] T1 flake 骨架与最小 verify（dev-1；合并 ff9fbd9，主分支 verify 退出 0）
  - 内容：让 `tools/nix.mjs` 在 Windows git 建的 worktree 里也能把当前目录当本地 flake 用（T0 登记的问题），并发两个 worktree 互不影响；`flake.nix` 锁官方当前稳定版 nixpkgs；按 D3 收集 `checks/<环节>/*.nix`；首个检查 `lint-format`（nix 格式）；把 `tools/lib/` 的 node:test 用例接进 verify 的 test 环节（纯逻辑测试，三个系统都跑）；`tools/verify.mjs` 按 D3 顺序跑各环节；MIT `LICENSE`；把 verify 命令填进 AGENTS.md「门禁」。
  - 完成标准：`node tools/verify.mjs` 退出 0，输出按序列出各环节及其检查或 `SKIP(不适用)`；故意弄乱一个 nix 文件格式时它退出非 0（输出附回报，违规不入库）；回报附官方稳定频道页面的版本号和 `ely-nix flake metadata` 里锁定的分支与 revision，两者一致。
  - 依赖：T0b
  - 文件：flake.nix, flake.lock, tools/verify.mjs, checks/lint/format.nix, LICENSE, AGENTS.md
  - 第 1 轮 FAIL（b5d84cf）：1 阻断（verify 不能按单项检查区分跑不了和失败）、2 待修（未防禁入目录被 git 跟踪后进 store；verify 可能改写锁文件）。已发回。
  - 第 2 轮 FAIL（3856f03）：1 阻断（收集无法表达某检查只适用于 Linux，且 verify 求值了所有平台的派生）、1 待修（禁入目录守卫只在 verify，`tools/nix.mjs` 入口没有）。lead 根因与改法已发回：检查文件不适用时返回 null 并被收集滤掉；别的平台只取检查名；守卫移到两个入口共用的一层。
  - 约定（供后续任务）：`checks/<环节>/*.nix` 在不适用的平台返回 `null`。
  - 第 3 轮 FAIL（ff9fbd9）：只剩 1 待修，无阻断。按收口规则照常合并，待修合成 T1b。
  - 登记：禁入目录守卫漏掉 Windows 上目录名大小写不同的索引条目（如 `.ENV/`）。
- [x] T1b T1 的后续：收集测试支持含空格或中文的路径（dev-3；第 1 轮 PASS，合并 a47a013，主分支 verify 退出 0）
  - 登记：Git Bash 里 `node tools/verify.mjs | tail` 曾一次输出 `verify: ok` 后退出码为 139，原因未确认；不接管道时退出 0（dev-1、dev-3 各见过一次）。
  - 内容：`tools/lib/nix.test.mjs` 的 collect 测试把 checkout 的绝对路径直接拼进 Nix 表达式的 `import`，路径含空格或非 ASCII 字符时 Nix 读不成一个路径值，verify 在这种 worktree 里失败。改成不把路径拼进表达式源码的传法。
  - 完成标准：把仓库检出到一个名字含空格和中文的目录里跑 `node --test tools/lib/nix.test.mjs` 退出 0（修复前同一命令失败，输出附回报）；verify 退出 0。
  - 依赖：T1
  - 文件：tools/lib/nix.test.mjs
- [!] T2 NixOS module、虚拟机主机、会话检查、截图导出（dev-1，3 轮未过，最后提交存为分支 `failed/T2` = a8b3488；由 T2b 接替）
  - 内容：`nixosModules.default` = `modules/nixos/ely-desktop`，选项 `ely.desktop.enable`、`ely.desktop.autoLogin.user`；按 D6 import 全部同级文件并声明其选项；启用后开机经 greetd 进入 Hyprland 会话并拉起 Quickshell；占位 `shell/shell.qml` 画一个 namespace 为 `ely-background` 的层（此名长期保留）；`nixosConfigurations.vm`（交付主机）和 `nixosConfigurations.preview`（预览入口，先等于 vm）；`checks/test/session.nix`；`tools/screenshots.mjs <检查名>` 构建该检查并把它的截图拷到 `docs/screenshots/`。
  - 完成标准：`ely-nix build .#checks.x86_64-linux.test-session` 通过，测试只经 `nixosModules.default` 冷启动，断言 Hyprland 与 quickshell 以目标用户运行、`hyprctl layers` 含 `ely-background`；`node tools/screenshots.mjs test-session` 产出 `docs/screenshots/session.png`；verify 退出 0。
  - 依赖：T1
  - 文件：modules/nixos/ely-desktop/*.nix, hosts/vm/default.nix, shell/shell.qml, checks/test/session.nix, checks/test/lib/*, tools/screenshots.mjs, flake.nix, docs/screenshots/session.png
  - 第 1 轮 FAIL（d0ec2d2）：1 阻断（用户自己的 Hyprland 配置优先时 Shell 不启动）、3 待修（会话退出后 greetd 再次免密进桌面；`autoLogin.user = ""` 绕过断言；test-session 的就绪条件写死了占位色）。已发回。
  - 第 2 轮 FAIL（877b106）：上轮四项通过；新 1 阻断（agreety 连续五次失败后退出，greetd 服务随之结束且不重启，登录入口消失）。lead 根因：登录入口的存活依赖 greeter 进程不退出。改法已发回：greetd 退出后重新拉起，且重启后不再执行免密的 `initial_session`；VM 里验证超过失败上限后仍能登录。
  - lead 决定：T16 之前，退出后的登录入口用 greetd 自带的文本登录 agreety，开机免密走 `initial_session`；`autoLogin.user` 为空时开机停在 agreety。ElyOS 会话显式加载模块的 Hyprland 配置，用户自己的 Hyprland 配置在该会话里不生效。
  - 第 3 轮 FAIL（a8b3488）：上轮问题已修复；剩 1 阻断：`autoLogin.user = null` 的节点只验了登录提示恢复，没有验超过失败上限后输对密码能进会话。
- [x] T2b NixOS module、虚拟机主机、会话检查、截图导出（重拆，接替 T2；dev-1；第 1 轮 PASS，合并 47cc901，主分支 verify 退出 0）
  - 重拆理由（lead）：T2 的实现三轮后 reviewer 已全部核对通过，剩下的阻断只是一处缺失的验收步骤；lead 上轮发回时对该节点只写了“登录提示仍会回来”，没写要登录成功。这里补上。
  - 内容：在 `failed/T2` 上，`checks/test/session.nix` 的 `nouser` 节点在超过失败上限、登录提示恢复之后，再输对用户名和密码，断言 Hyprland 与 quickshell 以该用户运行、`ely-background` 层出现。模块代码不改。
  - 完成标准：同 T2；另 test-session 日志里 `nouser` 节点有登录成功后的进程用户和图层断言输出；`git diff failed/T2 --stat` 只有 checks/test/ 下的文件。
  - 依赖：T1
  - 文件：checks/test/session.nix, checks/test/lib/desktop.nix
- [x] T3 verify 补全：lint、类型检查、机械规则（dev-1；第 3 轮 PASS，合并 43e47b8，主分支 verify 退出 0）
  - 内容：新增检查：`lint-statix`、`lint-qmlformat`、`lint-js`、`type-qmllint`（带 Quickshell 类型路径，未使用的 import 等设为报错）、`rule-deadnix`（未使用的 Nix 代码）、`rule-file-size`（手写源码单文件不超过 3000 行，用现成工具，不自己写解析器）；都不扫 `.cindy-worktrees/` 和 `.env/`。
  - 完成标准：verify 退出 0；回报里每项检查各给两段输出：合规的 Quickshell 样例通过、故意违规时该检查失败（违规不入库）。
  - 依赖：T2b
  - 文件：checks/lint/*.nix, checks/type/*.nix, checks/rule/*.nix, 工具配置文件, 被新检查指出问题的既有文件
  - 第 1 轮 FAIL（bfc67fc）：2 阻断（qmllint 的输入丢掉了本地 qmldir 等，后续的本地单例过不了类型门禁；lint-js 只覆盖 tools 下的 .mjs）、1 待修（行数规则把文档也算成源码）、1 登记（末行无换行时少算一行，要求顺手修）。已发回。
  - lead 决定：同意关掉 qmllint 的 compiler 类别（查 AOT 可编译性，Quickshell 上游类型会让所有文件报错），其余类别全为 error；“手写源码”按扩展名取：.nix .qml .js .mjs .cjs .lua .frag .vert .glsl .py .sh .script，文档和数据不计。
  - 第 2 轮 FAIL（b6edc49）：行数规则两项通过；2 阻断（qmllint 的输入仍裁掉根外的本地依赖；QML 根目录下的普通 .js 被整目录排除出 biome）。lead 根因：检查输入靠相关性过滤裁出来，每条过滤都有漏的边。改法已发回：qmllint 用整个 flake 源码；lint-js 不排除任何文件，约定给 QML 用的脚本一律写成标准 ES 模块 .mjs（先验证可行）。
  - 登记：配置根之外的相对 import 能过 qmllint，但 Quickshell 0.3.2 运行时拒绝（qsintercept.cpp）。约定：一个 Quickshell 配置用到的代码都放在它自己的配置根之内；shell 与 greeter 的共享由 T16 用 Nix 在构建时放进各自的根。
  - 阶段 A 核对（lead，主分支 43e47b8 合入后）：verify 退出 0；`docs/screenshots/session.png` 为 T2b 从 test-session 导出并入库的图（1280×800，整屏占位底色，中央是指针）。
  - 约定（供后续任务）：QML 本地单例不手写 qmldir，用大写开头的 .qml 加 `pragma Singleton`，跨目录 `import qs.<子目录>`；给 QML 用的脚本写成 .mjs。

### 阶段 B 设计与骨架

- [!] T4 设计稿与设计令牌（dev-2，3 轮未过，最后提交存为分支 `failed/T4` = 728c396；由 T4b 接替）
  - 内容：`docs/design.md`：ElyOS 设计语言；逐界面（开机动画、登录、锁屏、壁纸、顶栏、启动器、通知、控制中心、AI 面板、OSD、会话菜单）写布局、状态、动效、键盘与鼠标操作；每个界面注明借鉴了 caelestia 的哪种交互思路、ElyOS 自己的布局和动效是什么；列出全部要用的字体和素材及其许可证；列出各界面需要的文案 key 清单（只列 key 和用途，不写文案）。`design/tokens.json`：颜色、字体、圆角、间距、动效时长与曲线。只读 caelestia 的 README 和演示，不读其源码。
  - 完成标准：`ely-nix eval --impure --expr 'builtins.fromJSON (builtins.readFile ./design/tokens.json)'` 成功；`docs/design.md` 对上述 11 个界面各有一节，每节含布局、状态、动效、操作、借鉴与原创说明五项；素材清单里每项的许可证可与 MIT 项目一同分发；verify 退出 0。
  - 依赖：T1
  - 文件：docs/design.md, design/tokens.json
  - 第 1 轮 FAIL（a12a0af）：4 阻断（Hyprland 配置语法不是锁定的 0.57.2；开机动画保留帧与登录首帧不一致；流式期间云端回复可能被标成本地；启动器 Esc 与 T9 冲突）、7 待修（跨模块状态约定、登录淡出与 greetd 的先后、Wi-Fi 字形名、日期区域、“未设置”对比度、许可证说明、OSD 参考说明）。已发回。
  - lead 决定：文案 key 和文案不变；启动器 Esc 一律关闭；日期一律按 zh_CN 区域格式化；每条 AI 回复从请求发出起就带自己的去向标识。
  - 第 2 轮 FAIL（99978a3）：4 阻断（图层正则是整串匹配，`^ely-` 匹配不到；`plymouth quit --retain-splash` 时交接帧来不及上屏；开机与登录缩放仍可能不一致；登录顺序在可恢复错误下会卡住）、1 待修（`/share/licenses` 未加进 pathsToLink）。lead 根因：设计稿把设计阶段无法运行验证的底层机制写成了事实。改法已发回：设计稿只定结果和约束，未确证的机制写成“要求 + 由 T16/T17 验证”。
  - 登记：dev-2 查证时在 `%TEMP%`（C 盘）写过临时脚本，已删；违反规则 6，已知会。
  - 对后续任务的影响（lead 已改入对应条目）：锁定的 Hyprland 0.57.2 用 Lua 配置；T5 增加三个状态单例；T16 设显示器缩放；T17 调整 plymouth 退出与 greetd 的先后。
  - 第 3 轮 FAIL（728c396）：1 阻断（登录流程把“连接失败或断开会让 `Greetd.available` 变假、状态回到 Inactive”当成事实，实际锁定的 Quickshell 0.3.2 不会，界面可能卡在验证中或淡出后的空白页）、1 待修（把每次进入 Inactive 当成认证结束，会误判 Quickshell 自动重建会话的中间状态）。其余上轮问题已核对通过。
- [x] T4b 设计稿与设计令牌（重拆，接替 T4；dev-2；第 3 轮 PASS，合并 592f17b，主分支 verify 退出 0；文案 key 仍是 W1 的 133 个）
  - 重拆理由（lead）：T4 三轮里其余部分都已核对通过，剩下的阻断只在“登录流程”一段，根因仍是设计稿逐信号复述 Quickshell Greetd 的内部行为并据此定恢复条件。这里把该段改成只定结果要求，信号级的做法归 T16。
  - 内容：在 `failed/T4` 上只改“登录流程”一段及引用它的状态表：删去全部从源码推出的 Greetd 行为结论和按 `Greetd.state`/`Greetd.available` 定的恢复规则；改为结果要求：(1) 界面状态表（可提交、验证中、要求回应、淡出中、启动会话、连不上）及各状态下密码框是否只读、能否提交、显示哪个现有文案 key；(2) 任何等待状态都必须有出口：认证失败、会话启动失败、与 greetd 的连接失败或中途断开、长时间无响应，都要退出等待并回到可提交或“连不上”状态，用现有错误 key；(3) 界面显示的状态必须与实际认证状态一致，后台仍在认证时不得开放提交；(4) 淡出必须在启动会话之前完成。怎么用 Quickshell 的 Greetd 接口做到，由 T16 实现并以测试验证，稿中列出 T16 必须覆盖的场景（输错密码、连接失败、中途断开、启动会话失败后再次登录成功、自动重建会话）。其余章节不动。
  - 完成标准：同 T4（tokens.json 的 nix 求值成功；11 个界面各一节且各含五项；素材许可证可与 MIT 项目一同分发；verify 退出 0）；另：文案 key 集合与 `failed/T4` 相同；`git diff failed/T4 -- docs/design.md` 只涉及登录界面一节和 2.x 中引用登录流程的行。
  - 依赖：T1
  - 文件：docs/design.md
  - 第 1 轮 FAIL（c8cffcc）：1 阻断（长时间无响应且取消得不到确认时仍没有出口）、1 待修（“给 T16 的线索”一段仍是源码推导的信号级结论；这是 lead 上次允许保留造成的，已收回）。已发回。
  - 第 2 轮 FAIL（26b9bad）：1 阻断（超时后凭取消答复开放提交仍可能过早）。lead 根因：“超时 → 取消 → 重新开放提交”这条恢复路径是 lead 上轮定的，它引入了设计阶段回答不了的竞态。改法已发回：不靠取消恢复；超时进入“连不上”，只有该次尝试的最终结果（或断线重连且无旧尝试）才改变状态。
- [x] W1 文案（writer，按 d7579e2 的 key 清单；133 个 key 齐，JSON 可解析，key 集合与清单一致；定稿存 `E:\ELYOS\.cache\w1-zh_CN.json`，随 T5 下发。T4 审查若改了 key 清单再补写）
  - 内容：按 `docs/design.md` 的 key 清单写简体中文文案，含错误和空状态。writer 只读，交回 key 到文案的 JSON 文本，由 lead 随 T5 下发。
  - 完成标准：交回的 JSON 能被 `node -e "JSON.parse(...)"` 解析，key 集合等于设计稿清单。
  - 依赖：T4
  - 文件：无（文本交付）
- [x] T5 Shell 骨架与主题接线（dev-1；第 3 轮 PASS，合并 5b58673，主分支 verify 退出 0）
  - 内容：Nix 在构建时从令牌生成 QML 单例 `Theme` 和 Hyprland 的边框、圆角、动画配置；字体打包；`shell/strings/zh_CN.json` 放入 W1 的文案和读取它的单例；按 D6 在 `shell/shell.qml` 实例化全部模块，每个模块目录放空壳并登记 IpcHandler；Hyprland 快捷键调 `qs ipc call <模块> toggle`（配置语法以锁定的 Hyprland 版本为准，设计稿称 0.57.2 用 Lua 配置）；按设计稿 2.1 建跨模块状态单例 `AiState`、`NotificationState`、`PanelState`；按设计稿素材一节把字体许可证文本装到 `share/licenses/<包名>/`；按设计稿用 QML 绘制壁纸，层名保持 `ely-background`。
  - 完成标准：`ely-nix build .#checks.x86_64-linux.test-theme` 通过，测试断言 `hyprctl getoption` 的圆角和边框色等于令牌值、`qs ipc show` 列出全部模块目标名、`ely-background` 层仍在、截图里壁纸非纯色；test-session 仍通过；导出 `docs/screenshots/theme.png`；verify 退出 0。
  - 依赖：T2b, T3, T4b, W1
  - 文件：design/default.nix, shell/shell.qml, shell/Theme.qml, shell/Strings.qml, shell/strings/zh_CN.json, shell/state/*.qml, shell/modules/*/（空壳）, shell/modules/background/*, modules/nixos/ely-desktop/hyprland.nix, checks/test/theme.nix, docs/screenshots/theme.png
  - 第 1 轮 FAIL（4259392）：2 阻断（全屏窗口覆盖时壁纸没有暂停；状态单例缺 `setDnd`）、3 待修（Hyprland 的 --config 指向开机那一代的 store 路径，切换系统代后重载不到新令牌；测试没有经真实快捷键；字体验收漏了图标字体）。已发回。lead 补充：quickshell 的启动路径同样要经随系统代切换的稳定路径。
  - lead 决定：接受设计稿 2.2 之外的基本窗口管理键（关窗、浮动、移焦点、切换工作区、鼠标拖动缩放）；接受 background 上只读的 `text`、`formatDate` 测试入口；接受新文件 fonts.nix；改令牌需重建系统并重启 quickshell。
  - 登记：令牌名形如 `onXxx` 且同组有 `xxx` 时，生成的 QML 会被当成信号处理器（已在生成器里修）；qmllint 查不出，test-theme 能抓到。dev 提案在构建时加载一次生成的 Theme 作为检查，暂不做。
  - 第 2 轮 FAIL（1156a91）：实现部分通过；3 待修，都是 test-theme 的断言不严（IPC 失败被当成空结果；音量连发断言依赖中间读数；圆角只匹配数字前缀）。lead 根因：断言写成 shell 一行，命令失败与输出不符混在一个退出码里。改法已发回：等待与比较分开，比较放进测试脚本的 Python，做成公共辅助，theme.nix 里同类断言全部替换。
  - 登记：Quickshell 0.3.2 的 `qs ipc` 出错时也退出 0，错误只在 stderr。测试一律经 checks/test/lib/desktop.nix 的 ipc 辅助调用；后续复用时应区分 stdout 和 stderr。
  - lead 看过 docs/screenshots/theme.png：深色底，左上青绿光团，右侧雪青光团，右下细环，与设计稿第 6 节相符；指针仍是 Hyprland 默认（T18 处理）。
- [x] T5b（dev-3，a199baf，第 1 轮 PASS，已合并；完成标准 3 的 `--rebuild` 是 lead 写错：产物含截图每次不同，必报不确定；改以“删产物后重建 5 次均退出 0”验收，reviewer 接受）修 test-session 的不稳定：等登录提示时按行尾匹配 tty，内核消息插进来就匹配不上
  - 内容：T5 第 2 轮 dev 报告 test-session 在 verify 里失败过一次：nouser 节点等 `login: ` 出现在 tty1 行尾时，提示符后紧跟了一条内核消息。让登录提示的等待不受内核消息打到控制台的影响（从根因解决，例如不让内核消息写到该 tty，或换一种不依赖屏幕末尾的就绪信号），不加 sleep，不加重试，不放宽断言。
  - 完成标准：给出修复前能复现失败的办法（例如测试里主动往控制台打一条内核消息）和输出；修复后同一办法下 test-session 通过；连续构建 test-session 5 次（`--rebuild`）全部通过；verify 退出 0。
  - 依赖：T5（改同一批测试辅助文件）
  - 文件：checks/test/lib/desktop.nix, checks/test/session.nix
- [!] T6 预览（dev-1，3 轮未过，最后提交存为 failed/T6 = 6e2822c；由 T6b 接替）
  - 内容：`node tools/preview.mjs` 从 PowerShell 启动带图形窗口的虚拟机（经 WSLg）；所在 worktree 的 `shell/` 挂进虚拟机，Quickshell 热重载；虚拟机磁盘、套接字、临时文件都在所在 worktree 的 `.vm/` 下，端口取空闲端口；`--selftest`：无窗口启动同一虚拟机，在一份 `shell/` 副本里改一处 QML，量出经 IPC 读到新值的毫秒数，再关机；把 `--selftest` 接进 verify 的真实运行环节；给 `hosts/vm` 的测试用户 `ely` 设初始密码 `ely`（仅用于本机虚拟机，T2 时该用户没有密码，注销后登录不进去）；`README.md` 写预览命令和测试账号。
  - 完成标准：`node tools/preview.mjs --selftest` 退出 0，输出的重载耗时小于 2000 ms；在两个 worktree 同时跑 `--selftest` 都退出 0，输出的磁盘路径和端口互不相同；`node tools/preview.mjs` 启动后宿主上出现 QEMU 窗口进程（回报附进程列表和一张窗口截图）；verify 退出 0 且输出含真实运行环节。
  - 依赖：T5
  - 文件：tools/preview.mjs, tools/verify.mjs, hosts/vm/preview.nix, hosts/vm/default.nix, flake.nix, README.md, docs/screenshots/preview.png
  - 记录：dev-1 回报 BLOCKED（重载耗时 < 2000 ms 达不到：非首次 1.7–2.1 s，主机有负载时 6–10 s，首次 5–8 s；原因是 Quickshell 重建全部 QML 且 VM 内软件渲染、/nix/store 经 virtiofs）。lead 决定：该上限是 lead 自己写的完成标准，改为 selftest 热身一次后再测一次、两次耗时都打印、只判定“在轮询超时内读到新值”，不设硬上限；README 如实写生效时间。实测结论：guest 的 inotify 看不到宿主写入，改为宿主监视 + 经 guest agent 同步到 guest 的 tmpfs 副本。
  - 第 1 轮 FAIL（f4e93ef）：4 阻断（同一秒内等长修改不同步；含空格路径的 worktree 启动不了；同一 worktree 重复启动会删掉运行中实例的文件；启动阶段退出残留 virtiofsd）、2 待修（同步通道失效后仍报成功；pollUntil 接受截止后才读到的值）。已发回。
  - 登记：首次重载时 Quickshell 主线程约 3 万次 access()（Qt 为重载提示框探测 hicolor 图标，VM 内 /nix/store 经 virtiofs），所以每次启动后的第一次重载要 5–20 s；之后约 2 s。
  - 第 2 轮 FAIL（541c0e2）：上轮 6 条已落实；新 1 阻断（启动阶段预览进程被强杀时残留 virtiofsd 且锁被释放）、1 待修（启动命令无法执行时清理再抛一个错误）。lead 定改法发回：加独立监督进程持锁，控制端管道关闭即清理整个 VM 进程组，确认无残留再释放锁。
  - 第 3 轮 FAIL（6e2822c）：上轮 2 条已落实；新 3 阻断，都在监督进程的失败路径（发出 start 前出错时不关 stdin，一直等并占锁；写停止日志失败会跳过进程组清理；清理超时后进程仍在就释放锁）。
  - 重拆理由：预览、自检、热同步、并发、路径、重复启动、强杀清理都已成立并有证据；剩余是新加的监督进程的三条失败路径，拆成 T6b 在 6e2822c 之上收尾。
- [!] T6b 预览收尾（dev-1，3 轮未过，最后提交存为 failed/T6b = b73efd2；由 T6c 接替）
  - 内容：主入口任何在 start 之前的失败都先让监督方停止再等它退出；监督方的清理不受日志写入失败影响；清理超时后继续持锁并继续轮询，直到确认进程组清空。
  - 完成标准：三条各有先失败后通过的用例（启动前失败不挂住且锁被释放；日志写失败时组仍被清空并报错；SIGKILL 后仍存活的组期间同模式启动被拒，组清空后可启动）；原有单测与 selftest 不减且通过；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：tools/preview.mjs, tools/lib/*, tools/verify.mjs, hosts/vm/*, flake.nix, README.md
  - 第 1 轮 FAIL（c728cc7）：三条主体已核对；新 1 阻断（清理超时后监督方和 VM 仍持有调用方的输出描述符，管道式调用一直等不到 EOF）、1 待修（关闭日志失败时主进程收不到具体原因）。已发回。
  - 第 2 轮 FAIL（6ba49d0）：上轮两条已落实；dev 另修了开机拷贝与首次同步并发写的竞态（两处取同一把 flock）；新 1 阻断（管道转发在主进程退出时截断未写完的 VM 输出，退出码仍为 0）、1 待修（关闭占位描述符失败时已启动的进程组失去追踪）。lead 读 diff 后定改法发回：完成条件改为来源结束且目的流写完；spawn 与关闭占位描述符分开处理，后者失败只记错误不跳过清理。
  - 第 3 轮 FAIL（b73efd2）：上轮两条已落实（慢读不截断、关闭占位描述符失败仍清理）；新 1 阻断（运行中输出转发写失败后预览继续运行并占锁，直到外部停止才报错）、1 待修（一条流写失败时不等另一条健康流写完）。
  - 重拆理由：T6b 原定三条与前两轮问题全部消除；剩余两条都在第 2 轮新加的输出转发里，范围限于 vm-supervisor.mjs 的 forward 与 outcome，拆成 T6c 在 b73efd2 之上收尾。
- [!] T6c 预览输出转发收尾（dev-1，3 轮未过，最后提交存为 failed/T6c = d11dea0；由 T6d 接替）
  - 内容：收到首个转发写入错误时立即让监督方停止并清理进程组，随后以该错误结束；两条流各自收集错误，健康流的在途写入等完再返回。
  - 完成标准：两条各有先失败后通过的用例（注入写错误且子进程持续运行时，无需外部停止即报错、组清空、锁可再取；一条失败另一条慢写时慢写的内容完整）；原有单测与 selftest 不减且通过；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：tools/lib/vm-supervisor.mjs, tools/lib/vm-supervisor.test.mjs, tools/lib/preview*.mjs, tools/preview.mjs
  - 第 1 轮 FAIL（7f96d10）：监督方层面两条已修复并经 reviewer 独立复现；新 1 阻断（主入口把失败详情写到 stdout，stdout 是坏流时原始转发错误丢失，只剩通用 EPIPE）。已发回。
  - 第 2 轮 FAIL（d08ac7c）：上轮一条已修复；新 1 阻断（启动前失败时先等诊断写出才停监督方，诊断流被卡住时锁不释放）。lead 读 diff 后定改法发回：清理不依赖本进程任何输出流的进度，先停监督方并等它结束再写诊断，其余路径按同一原则过一遍。
  - 第 3 轮 FAIL（d11dea0）：上轮一条已修复；新 1 阻断（监督方的日志与 VM 共用被转发的 stderr，背压下监督方卡在放锁之前，复现 3/6）。
  - 重拆理由与 lead 的误判：T6b 第 1 轮后 lead 定的“输出改走管道由主进程转发”把监督方的清理和主进程的输出进度绑在一起，此后四轮的阻断都出在这条转发上。改结构：监督方与 VM 的输出一律写日志文件，不经管道，主进程不转发；由此删掉 forward 和相关等待。拆成 T6d 在 d11dea0 之上做。
- [x] T6d 预览输出改写日志文件（dev-1，接替 T6c；合并 1f049b2，主分支 verify 通过，run 环节 preview-selftest 已接入）
  - 内容：监督方日志与 VM 输出在两种模式下都写到该 worktree 的 .vm/ 下的日志文件，不继承也不经管道连到调用方；主进程启动时打印日志路径，失败时把日志末尾若干行写到 stderr；删除转发及其等待；监督方在清理和持锁路径上的写入只落到文件和状态流。README 相应更新。
  - 完成标准：用例覆盖：调用方的输出读端被卡住或关闭时，stop 后进程组清空且锁释放（含 VM 持续小块写出的情形）；清理超时（stuck）时管道式调用立即读到 EOF、锁仍被持有；失败时 stderr 含原因与日志末尾；监督方与 VM 不持有调用方描述符（沿用已有的描述符核对）；被删转发的用例随之删除并在回报里逐条列出，其余原有单测与 selftest 不减且通过；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：tools/lib/vm-supervisor.mjs, tools/lib/preview*.mjs, tools/lib/*.test.mjs, tools/preview.mjs, README.md
  - 第 1 轮 FAIL（159c1eb）：新结构成立（控制者暂停、stuck EOF、读端卡住或关闭的回归已核对）；3 阻断（图形预览的 VM 非零退出时没有失败诊断；失败报告可能读到下一次运行的日志；启动后关闭日志 fd 失败时监督方继续持锁）、1 待修（未持有调用方描述符的判据应加到运行中的 VM 上）。已发回。
  - 第 2 轮 FAIL（3717f77）：上轮 3 阻断已落实；新 2 阻断（日志尾部经状态流同步发回，缓冲小时监督方卡在放锁之前；读尾部后关闭 fd 失败会中止 stuck 清理）、2 待修（fd 耗尽时 spawn 失败路径有未捕获的 TypeError；4 KiB 保证不了 20 行）。lead 的决定：撤回“失败时打印日志末尾”这一要求（lead 自己在 T6d 里加的，不是必须），删掉整套尾部机制，失败只报原因和日志路径；fd 耗尽路径照修。
  - 第 3 轮 PASS（1f049b2）：无阻断、待修或新增登记。完成标准里“失败时 stderr 含日志末尾”按 lead 的决定改为“含原因与日志路径”。
  - [!] 环境事故（2026-12-07 约 13:40）：dev-1 回报 BLOCKED，WSL 的全部发行版注册消失（elyos 与用户原有的 Ubuntu），E:ELYOS.envwsl 的磁盘文件被删，~/.wslconfig 不存在；原因未定位。lead 已让各 dev 停止 nix/VM 操作并只读自查，在主仓库用 tools/setup-env.mjs 重建 elyos；Ubuntu 不由本项目重建，已报告用户。
  - 事故后续：elyos 已重建（check-env 全 ok，nix store 为空），各 dev 已恢复。五个 dev 自查均无动 WSL 注册的操作。系统事件日志：13:44:49 WSL 虚拟机被拆除；13:45:06 应用部署服务对商店版 Ubuntu 26.04 包执行了 Remove（卸载）；同一时间窗有本团队之外的 PowerShell 会话在跑（另一套代理工具 herdr 的 Claude 集成钩子，13:45:00 与 13:45:41）。结论：由本团队之外的操作引起，具体发起者未确认。
  - 事故结案：用户说明 Ubuntu 是其本人删除的，并让 lead 重装。已装 Ubuntu-26.04 到 E:WSLUbuntu（未启动，默认发行版仍是 elyos）。elyos 当时一并消失的机制未再追查。
- [!] T7 预览：Nix 配置改动后自动切换（dev-1，3 轮未过，最后提交存为 failed/T7 = 4b77081；由 T7b 接替）
  - 内容：预览运行时监视 `modules/`、`hosts/`、`design/`；有改动就重建并在同一虚拟机里激活新配置；重建失败把错误打在预览终端，虚拟机保持旧配置；README 写清哪些配置要重启虚拟机才生效。
  - 完成标准：`node tools/preview.mjs --selftest` 增加一步：改一个可热切换的选项（如令牌里的圆角），断言虚拟机里 `hyprctl getoption` 变成新值且当前系统路径变了；再写入一处语法错误，断言预览打印错误且虚拟机里的值不变；退出 0；verify 退出 0。
  - 依赖：T6d
  - 文件：tools/preview.mjs, hosts/vm/preview.nix, README.md
  - 第 1 轮 FAIL（b66a869）：圆角热切换与语法错误保留旧配置已核对（实测从保存到生效约 12–23 s）；4 阻断（停止后重建子进程可继续运行且放锁不等它；重启主 shell 时按可执行文件名杀进程会连带结束锁屏等其他实例；部分激活失败后同一路径不再重试剩余步骤；固定的源码清单会漏掉合法的 Nix 依赖）、1 待修（Windows 侧停止时仍向已结束的 stdin 写事件）。已发回，lead 补充：重建进程纳入同一把锁的所有权并按进程组收尾；快照复制整个 worktree 并复用已有排除清单；激活做成按目标状态核对。
  - 第 2 轮 FAIL（9807d44）：上轮的主 shell 识别、快照、Windows 停止已核对；3 阻断（控制进程被 SIGKILL 后重建组还在锁就放了；激活部分失败后重试同一版本会跳过激活；Linux 下目录被替换后监视失效）。lead 读 diff 后的判断：第 1 条是 lead 上轮的方向没说到位（清理仍依赖控制进程），改为由持锁的监督方派生并收尾重建，输出写 `.vm/` 下的文件；第 2 条以“switch-to-configuration 以 0 退出”为激活判据；第 3 条按目录身份重挂 watcher。已发回。
  - 第 3 轮 FAIL（4b77081）：上轮 3 阻断已修复并核对；1 阻断（VM 已正常退出后，重建组清理超时被报告成预览成功：控制进程退出 0、stderr 为空，而重建进程仍在、锁仍持有）。
  - lead 的决定：真实事件的监视用例在 9p 上经 unshare 挂 tmpfs 跑；嵌套目录被整体替换后收不到事件是 Node recursive fs.watch 在 Linux 上的行为，用例以 todo 保留、README 写明。登记：原生 Linux 上第二层及更深目录被整体替换后其中的改动可能不触发重建；Windows 主机经 stdin 转发的路径实测不受影响。
  - 重拆理由：热切换、重建归监督方、激活判据、监视重挂、主 shell 识别、快照都已核对通过；剩余只在“预览的退出结论”。根因：监督方的终态分成 exited、stuck 等多条消息由不同等待方各自消费，退出码取自先到的那条，后到的失败被丢弃。改结构：退出结论只在一处、在 stop() 完成之后，由监督方报告过的全部失败一起决定。拆成 T7b 在 4b77081 之上做。
- [x] T7b 预览：退出结论收口（dev-1，接替 T7，基于 failed/T7；合并 935d5b7）
  - 内容：预览入口的退出码和终端诊断只在一处决定：stop() 结束后汇总监督方报告过的全部失败（VM 组或重建组清不掉、监督方自身错误、重建清理失败），有任何一条就非零退出并写 `[preview] <mode>: FAIL: <原因>; see <log>`；提前返回与继续持锁的行为不变。Rebuilds.close() 与 finished() 不再丢弃失败。
  - 完成标准：入口级用例：退出码 0 的替身 VM 先正常退出，重建进程在 SIGKILL 后仍存活（门控）→ 控制进程非零退出、stderr 有 FAIL 行、锁仍持有；放开门控后锁空闲。属性式用例：监督方消息（exited、stuck、rebuilt、错误）以任意顺序到达时，只要其中有失败，结论就是失败。T7 原有用例与 selftest 不减；verify 退出 0；flake check 通过。
  - 依赖：T6d
  - 文件：tools/preview.mjs, tools/lib/preview-run.mjs, tools/lib/vm-supervisor.mjs, tools/lib/*.test.mjs, README.md
  - 第 1 轮 FAIL（d465ef6）：原阻断（VM 先退出、重建组超时）已修复并核对；1 阻断（监督方自身的重建启动或 I/O 错误只发 rebuilt.error，结论仍忽略它）、1 待修（放锁后最后一次日志写失败的原因没有上报）。已发回。
  - 第 2 轮 PASS（935d5b7）。已合并，主分支 verify 退出 0。
  - 登记：监督方已发 released 且带具体错误后再被异常终止时，FAIL 行可能少报异常终止这一条原因（退出码仍为非 0）。

### 阶段 C 桌面组件

- [x] T8 顶栏（dev-2，8d28ea5，第 3 轮 PASS，已合并）
  - 内容：工作区指示、当前窗口标题、时钟、状态区（网络、音量、电量）、AI 入口、控制中心入口（两个入口调对应模块的 IPC）。
  - 完成标准：`test-bar` 通过，断言：`ely-bar` 层存在；切工作区后经 IPC 读到的当前工作区变化；开一个窗口后读到的标题等于该窗口标题；时钟文本等于虚拟机当前时间的格式化结果；改音量、断开网络后状态区读数随之变化；无电池时电量项不显示。导出 `docs/screenshots/bar.png`；verify 退出 0。
  - 依赖：T5
  - 文件：shell/modules/bar/*, checks/test/bar.nix, docs/screenshots/bar.png
  - 记录：dev-2 回报 BLOCKED（test-theme 断言“只有 ely-background 一层”与顶栏冲突）。lead 决定：批准 dev-2 把期望改为 {ely-background, ely-bar}；由 T8 在模块里新增 services.nix 开启 NetworkManager 和 UPower（default.nix 加一行 import）。
  - 第 1 轮 FAIL（0a2eb6b）：2 阻断（长标题盖到居中时钟；标题和 tooltip 按 AutoText 解释应用文本）、6 待修（零位移滚轮事件被当作向下；test-theme 的壁纸比较混入顶栏；活动胶囊缺宽度过渡；时钟按钮缺打开态底色；Logo 最小描边写死 2 px；bar 与 theme 重复 IPC 辅助）。已发回，允许把共用 IPC 辅助移进 desktop.nix。
  - 第 2 轮 FAIL（edee73e）：上轮 7 条已落实；剩 2 待修（工作区胶囊两轮各只做了位置或宽度的一半；共用 IPC 辅助用空格拼命令，不保持参数边界）。lead 读 diff 后定改法发回：唯一活动胶囊按中心移动并在同一时长内收放宽度，点恒定；辅助逐参数引用。
  - 登记：三个入口经 `/proc/self/exe ipc call` 调其他模块，待 ai-panel、control-center、session 落地后改为同进程接口；会话按钮的 active 底色待 T15 后补；Logo 的点在 18 px 下约 2.25 px 看不清；PopupAnchor 在 qmltypes 里是 opaque 类型，qmllint 报 missing-property，tooltip 改画在顶栏自己的层里。
- [!] T9 启动器（dev-3，3 轮未过，最后提交存为 failed/T9 = 28d3e8d；由 T9b 接替）
  - 内容：快捷键唤起；搜索已安装应用并启动；输入以设计稿约定的前缀开头时，把文本交给 ai-panel 的 IPC。
  - 完成标准：`test-launcher` 通过，断言：真实按键唤起后 `ely-launcher` 层出现；键入应用名回车后该应用进程出现、启动器关闭；无匹配时显示空状态文案；Esc 关闭。导出 `docs/screenshots/launcher.png`；verify 退出 0。
  - 依赖：T5
  - 文件：shell/modules/launcher/*, checks/test/launcher.nix, docs/screenshots/launcher.png
  - 第 1 轮 FAIL（e9213fd）：4 阻断（Terminal=true 的应用不开终端；systemd-run 二次展开实参；AI 文本可被 qs 当成选项；用户输入按富文本解释）、5 待修（排序不是 zh_CN；短屏结果落到屏外；旧启动回调影响新一次打开；首次移入不选中；两处像素未用令牌）。已发回。lead 允许：改 ely-shell 启动环境固定排序区域；tokens.json 加两个尺寸。
  - 自进化：“外部文本按 AutoText 解释”在 T8、T9 各出现一次，机器查不了，已加进 REVIEW.md「项目专属」第 1 条；独占区与命令行传参加为第 2 条。
  - 第 2 轮 FAIL（d447526）：上轮 9 条已落实；新 1 阻断（Terminal=true 的应用启动失败时仍按成功关闭）、1 待修（会话有 LC_ALL 时排序不保证 zh_CN）。lead 定改法发回：终端路径先在同一环境里预检程序与终端可解析；包装脚本处理 LC_ALL。另：lead 让 T9 在 services.nix 开启 xdg.terminal-exec、默认终端 foot 并装进系统（交付系统原本没有终端）。
  - 第 3 轮 FAIL（28d3e8d）：LC_ALL 已修好；剩 1 阻断（终端应用的实际执行失败仍判为成功：预检只确认路径可查找和终端可选出，解释器不存在等情况 exec 仍会失败）。lead 第 2 轮定的“预检”改法不够，这是 lead 的误判。
  - 重拆理由：功能主体和其余断言已成立，只剩终端启动回执一项，拆成 T9b 在 28d3e8d 之上收尾。
- [>] T9b 启动器收尾（dev-3，接替 T9，基于 failed/T9）
  - 内容：Terminal=true 的应用以目标程序的实际 exec 结果为回执（终端里最后一步的 exec 成功或失败传回启动器），据此关闭或显示 launch_failed；终端本身没起来也算失败。
  - 完成标准：Terminal=true 且 Exec 为“有执行权限但解释器不存在”的夹具 → launch_failed、启动器仍打开（先在 28d3e8d 上失败）；程序不存在、选不出终端、成功三种用例照常通过；test-launcher 原有断言不减；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：shell/modules/launcher/*, modules/nixos/ely-desktop/*, checks/test/launcher.nix
  - 第 1 轮 FAIL（1bee968）：3 阻断（代理式终端客户端先退出会被报成失败；S 在 exec 之前写出，不能证明 exec 成功；终端卡住时启动器永久占用）、1 待修（.pl 未纳入行数门禁）。已发回，lead 定方向：helper 先 fork，确认 exec 成功后才发成功回执；unit 正常结束不算失败；加具名的等待上限。
  - 第 2 轮 FAIL（97b1e41）：代理单元正常退出后继续等回执、.pl 进行数门禁已核对；新 3 阻断（只杀 fork 出的子进程时仍收到成功回执；systemd-run 阻塞时越过启动上限；超时已报失败的应用仍可被迟到的终端启动）。lead 读 diff 后定改法发回：EOF 后以子进程 comm 是否已变作为 exec 成功的证据；一个单调时钟截止时刻管发起单元和等回执；截止时刻传给 helper，exec 前检查读者与时刻，超时即作废。
- [!] T10 通知（dev-4，3 轮未过，最后提交存为 failed/T10 = 449f11f；由 T10b 接替）
  - 内容：freedesktop 通知服务；气泡；通知历史组件（供控制中心嵌入）；清除；勿扰。
  - 完成标准：`test-notifications` 通过，断言：`notify-send` 后气泡层出现且经 IPC 读到的标题正文等于所发内容，超时后气泡消失而历史仍有该条；开勿扰后再发一条，气泡层不出现、历史为 2 条；清除后为 0。导出 `docs/screenshots/notifications.png`；verify 退出 0。
  - 依赖：T5
  - 文件：shell/modules/notifications/*, checks/test/notifications.nix, docs/screenshots/notifications.png
  - 第 1 轮 FAIL（c764c30）：4 阻断（清除全部会清掉动画期间新到的通知；拖动关闭的位移取自移动中的 MouseArea；app_icon 可让 Shell 请求远程 URL；resident 通知的动作后本地记录与服务端不一致）、5 待修（动作文案更新未订阅；unreadCount 不合 2.1 定义；错误条与历史组件未在运行时验收；缺关闭 tooltip 和键盘操作；Shell 被杀后残留 dbus-monitor）。已发回。
  - 第 2 轮 FAIL（0ccce2a）：上轮 9 条已落实；新 1 阻断（resident 通知在气泡退场期间被更新，新气泡被旧动画删掉）、3 待修（清除的提交依赖视图存活；拒绝远程图标时把 URL 写进日志；动作记录只增不减）。lead 读 diff 后定改法发回：气泡行用独立编号与通知 key 分开；清除由存储层提交。
  - 第 3 轮 FAIL（449f11f）：上轮 4 条已落实；新 1 阻断（退场中的旧气泡仍可点击，按通知 key 触发到替换后的动作）、1 待修（为两个竞态用例把动画令牌拉长到 10 s/20 s，整套测试约 15 分钟）。
  - 重拆理由：功能主体和 19 个子测试已成立；剩余是退场窗口内的输入与测试耗时，范围明确，拆成 T10b 在 449f11f 之上收尾。
- [x] T10b 通知收尾（dev-4，接替 T10；bd0bf2f，第 2 轮 PASS，已合并）
  - 内容：气泡开始退场即不再接收输入；动作与默认动作按气泡编号校验，过期的拒绝；长动画的令牌覆盖只用于两个竞态用例（专用节点或特化），其余用例用交付令牌。
  - 完成标准：退场窗口内点击旧气泡的动作按钮和正文，总线上没有新的 ActionInvoked、无异常日志（先在 449f11f 上失败）；test-notifications 原有断言不减且通过，给出耗时（目标与改长动画前同量级）；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：shell/modules/notifications/*, checks/test/notifications.nix, docs/screenshots/notifications.png
  - 第 1 轮 FAIL（b86883c）：实现已核对；1 阻断在测试——夹具没有 default 动作，点正文的反证没有命中默认动作路径。已发回。
- [!] T11 控制中心：开关与滑块（dev-4，3 轮未过，最后提交存为 failed/T11 = 67ebe91；由 T11b 接替）
  - 内容：面板本体；音量滑块；Wi-Fi 开关；勿扰开关；蓝牙和亮度在无设备时按设计稿呈现不可用。
  - 完成标准：`test-control-center` 通过（VM 条件：PipeWire 虚拟声卡、`mac80211_hwsim` 虚拟无线网卡），断言：经 IPC 打开后层出现；拖动音量后 `wpctl get-volume` 变化；点 Wi-Fi 开关后 `nmcli radio wifi` 变化；点勿扰后通知模块的勿扰状态变化；蓝牙和亮度读到不可用状态。导出 `docs/screenshots/control-center.png`；verify 退出 0。
  - 依赖：T5, T10b
  - 文件：shell/modules/control-center/*, checks/test/control-center.nix, docs/screenshots/control-center.png
  - lead 决定：有线网络在控制中心里不做（dev 回报设计稿 §10 无此元素、无文案 key；顶栏已有有线状态）。
  - 第 1 轮 FAIL（02d4164）：15 个子测试通过；2 阻断（busctl 无法启动时亮度写入不收尾；拖动中换背光设备把旧值写到新设备）、3 待修（设备消失后已有焦点的控件仍接受键盘；外部音量超过 100% 时滑块伸出轨道；抽屉退场时全屏层仍截获点击）、1 登记（与 AI 面板互斥的反向断言等 T13b 合入后补）。已发回。
  - 第 2 轮 FAIL（efa30d1）：上轮其余四项已核对；1 阻断（背光设备同名替换、或新设备上限尚未读到时，仍会把按旧设备算的亮度发给新设备）。lead 读 diff 后定改法发回：当前背光做成带代次的整体，读到上限后才成立；写入绑定代次，绝对值在发起调用时换算；设备变化即丢弃排队写入。
  - 第 3 轮 FAIL（67ebe91）：检测到换代与上限未读到两条路径已核对；1 阻断（换代只靠目录事件，真实 sysfs 增删设备不发 inotify 事件，同名替换未被发现时仍把按旧上限算的亮度发给新设备）。
  - 重拆理由：面板、音量、Wi-Fi、勿扰、不可用呈现和上轮各项都已通过；剩余只在亮度写入。lead 改结构（“在 QML 里记住设备与上限再换算”是 lead 定的方向，它依赖发现设备变化）：写入只传百分比，由一次调用在发起的那一刻自己读当前设备和上限并换算，不再需要代次。拆成 T11b 在 67ebe91 之上做。
- [x] T11b 控制中心：亮度写入收尾（dev-4，接替 T11，基于 failed/T11；合并 3f6bea2）
  - 内容：亮度写入改为“把当前背光设到 P%”的单次调用：调用自身在执行时取 /sys/class/backlight 的第一个设备、读它的 max_brightness、换算并经 logind 设置；QML 只排队百分比（一次只跑一个，只留最新一条），不再保存设备名、上限或代次用于写入。显示用的读取保留。
  - 完成标准：用例：调用执行前把替身背光换成同名、上限不同的设备（不产生目录事件的方式），写出的值按新上限换算且不超过它；无设备时调用以非零退出并报错、界面保持不可用；无法启动路径与排队语义的原有断言保留；test-control-center 与 test-control-center-race 其余子测试不减；verify 退出 0；flake check 通过。
  - 依赖：T5, T10b
  - 文件：shell/modules/control-center/*, modules/nixos/ely-desktop/*, checks/test/control-center*.nix, checks/test/lib/control-center.nix, tools/lib/control-center-*.test.mjs, docs/screenshots/control-center.png
  - 第 1 轮 FAIL（8763469）：脚本可执行位、/bin/sh、busctl 路径已核对；1 阻断（队列只按百分比去重，背光静默更换后相同百分比的最新请求被丢掉）。已发回。
  - 第 2 轮 PASS（3f6bea2）。已合并。合并后主分支第一次 verify 在 test-lock 的“解锁后再次空闲锁定”子测试超时：那次解锁耗时约 7.7 s，超过测试的 5 s 空闲阈值，空闲事件在仍锁定时到达被忽略，之后不再锁定；单独重跑 test-lock 通过，完整重跑 verify 退出 0。lead 判断：这是 T14c 合入的锁屏空闲逻辑的缺口，与 T11b 无关，合并保留，另开 T14d 修。
  - 登记：控制中心与 AI 面板互斥的反向断言尚缺，并入 T12 的完成标准。
- [ ] T12 控制中心：媒体、日历、通知历史
  - 内容：MPRIS 媒体控制；月历；嵌入 T10 的通知历史组件。
  - 完成标准：`test-control-center` 增加断言：打开 AI 面板时控制中心关闭、打开控制中心时 AI 面板关闭（两个方向都断言）；起一个 MPRIS 测试播放器后面板读到曲名，点暂停后 `playerctl status` 为 Paused；月历标题等于虚拟机当前年月；发一条通知后面板历史里读到它。更新截图；verify 退出 0。
  - 依赖：T11b, T23c
  - 文件：shell/modules/control-center/*, checks/test/control-center.nix, docs/screenshots/control-center.png
- [!] T13 AI 面板（dev-5，3 轮未过，最后提交存为 failed/T13 = f38d282；由 T13b 接替）
  - 内容：侧边对话面板，流式显示；按 D5 实现 `modules/nixos/ely-desktop/ai.nix` 的选项、密钥环取密钥、本地/云端标识、“只用本地”开关；请求失败显示错误文案。
  - 完成标准：`test-ai-panel` 通过（VM 内起两个桩：local 和要求 Bearer 的 cloud），断言：发消息后桩只送出首段时，经 IPC 已读到首段；送完后全文等于桩输出；选 cloud 时桩收到的 Authorization 等于存进密钥环的值，界面标识读到“云端”对应 key 的文案；打开“只用本地”后 cloud 桩收不到请求；桩中途断开时界面读到错误文案；`journalctl` 里搜不到密钥。导出 `docs/screenshots/ai-panel.png`；verify 退出 0。
  - 依赖：T5
  - 文件：shell/modules/ai-panel/*, modules/nixos/ely-desktop/ai.nix, checks/test/ai-panel.nix, docs/screenshots/ai-panel.png
  - 第 1 轮 FAIL（4f01d24）：5 阻断（curl 会读用户 curlrc；上游错误原样进日志可带出密钥或对话；云端连接未确认关闭就切到只用本地；密钥环查找无超时；抽屉占独占区）、7 待修（[DONE] 后依赖 curl 退出；多行 SSE data；流式时把上滚的用户拉回底部；切本地时选了默认而非第一个本地；Markdown 代码块样式；阴影与进场动效；只用本地的验收只驱动了 ask）。已发回。
  - 第 2 轮 FAIL（9dfd2bb）：上轮各条多已落实；新 4 阻断（CRLF 的 SSE 不能实时分帧；结束标记可绕过 HTTP 错误分类；进程未退出就丢掉请求追踪；待发的 ask 先于本地切换执行）、3 待修（残缺的 [DONE] 当成功；非法事件形状抛异常；自动跟随缺能区分新旧的用例）。lead 读 diff 后定改法发回：分帧做成纯状态机并加单测；先得 HTTP 状态再收正文；收尾只留一条路，进程确认退出后才发唯一的结束信号；结束后先切模式再处理待发输入。
  - 登记：Markdown 代码块的底色、圆角、内边距 Qt 6.12 原生渲染做不到（qtextmarkdownimporter 只设等宽字体），不自写解析器，设计稿此处未实现。
  - 第 3 轮 FAIL（f38d282）：上轮 4 阻断已落实；新 2 阻断（收尾时先排队 ask 再点新对话，留下无消息行的在途请求；SSE 正文开头的 BOM 使首段丢失）、2 待修（StdioCollector 无上限累积原始输出；自动跟随缺可区分新旧的用例）、1 登记（Markdown 代码块）。
  - 重拆理由：三轮的阻断各不相同，都出在请求生命周期与流解析的边界情况；功能主体和 20 余项 VM 断言已成立。剩余问题范围明确，拆成 T13b 在 f38d282 之上收尾。
- [!] T13b AI 面板收尾（dev-5，3 轮未过，最后提交存为 failed/T13b = 9b2f8df；由 T13c 接替）
  - 内容：排队操作改为显式的有序队列，“新对话”丢弃此前排队的发送并保证清空后没有在途请求；进入 SSE 正文时移除一个开头 BOM；原始接收缓冲有上限，只保留未完成的行和事件；自动跟随补一条能区分新旧实现的用例（做不成确定的就在回报里写明并保留登记）。
  - 完成标准：curlGated 夹具下“ask 后新对话”“新对话后 ask”两种顺序的断言通过（无孤立请求、对话行与在途请求一致）；带 BOM 的整段与分段 node 用例和 VM 用例通过；持续保活注释的桩下读到的缓冲长度有界；test-ai-panel 原有断言不减且通过；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：shell/modules/ai-panel/*, modules/nixos/ely-desktop/ai.nix, checks/test/ai-panel.nix, tools/lib/ai-chat.test.mjs, docs/screenshots/ai-panel.png
  - 第 1 轮 FAIL（2ff7aed）：上轮 2 阻断已落实；新 3 阻断（连续两次 ask 丢掉第一条；合规的两条事件因读取分段被判超限；4 MiB 上限按 UTF-16 码元而非原始字节计）、2 登记（自动跟随缺可区分新旧的确定性用例，VM 输入驱动命不中拖动窗口；Markdown 代码块）。已发回。
  - 第 2 轮 FAIL（de3c62f）：上轮 3 阻断已落实；新 2 阻断（事件上限对完整行与未完成行的计数口径不一，同一事件因换行到达时机被判超限；排队的两条发送同时被拒时后一条覆盖前一条的回填）。lead 读 diff 后定改法发回：事件上限只算 data 值的 UTF-8 字节，完整与未完成行同一函数，并用属性式用例保证结果与分段无关；被拒的排队发送一次性按顺序合并写回输入框。
  - 第 3 轮 FAIL（9b2f8df）：上轮两条已落实（合法 UTF-8 的分段计数、批量回填已核对）；新 1 阻断（偏移从解码后的文本重算，响应头或正文里的非 UTF-8 字节使未完成行少算，超长事件不触发上限而一直 busy）、1 待修（队首的空白 ask 挡住其后可发送的 ask）、2 登记（自动跟随用例；Markdown 代码块）。
  - 重拆理由：队列语义与界面行为已成立；三轮的阻断都出在“对解码后的文本做分帧、却按字节计数”这一处。改结构：分帧与计数全部在原始字节上做，文本只从完整行的字节解出。拆成 T13c 在 9b2f8df 之上做。
- [x] T13c AI 流解析改为按字节（dev-5，接替 T13b，基于 failed/T13b；合并 58db16c）
  - 内容：readStream 直接在收到的原始字节上找行尾、算偏移和两个上限；只把完整行的字节解码成文本，data 行里出现非法 UTF-8 时按中断结束；状态机不再持有任何由解码文本推算的字节数。空白 ask 在入队前忽略。
  - 完成标准：属性式用例覆盖：任意字节序列（含非法 UTF-8，出现在响应头、注释、data 值各处）下，整段、逐字节与固定种子随机切分得到的事件序列完全相同；非 UTF-8 响应头后接超长未完成 data 值时触发上限；队首空白 ask 不挡住其后的 ask，提供方不可用时的批量回填不变；test-ai-panel 原有断言不减；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：shell/modules/ai-panel/*, checks/test/ai-panel.nix, tools/lib/ai-chat.test.mjs
  - 第 1 轮 FAIL（c2bef36）：按字节解析与空白 ask 已核对；2 阻断（超过总接收上限时结果仍取决于切分；完整的非法 UTF-8 data 行要等空行才报中断，流挂起时一直 busy）。已发回，并要求属性用例用一条总则覆盖所有终止原因：输出只由字节前缀决定，逐批累计输出是整段输出的前缀。
  - 第 2 轮 FAIL（99659f9）：上轮 2 阻断已修复；1 待修（属性用例未覆盖 error、malformed、finished 三种由请求层结束的终止原因）。已发回，只改测试。
  - 第 3 轮 PASS（58db16c）。已合并，主分支 verify 退出 0（含 test-ai-panel）。
  - 登记：自动跟随缺确定性用例；Markdown 代码块样式；控制中心与 AI 面板互斥的反向断言待 T11b 合入后另开后续。

### 阶段 D 锁屏、会话、登录、开机、应用主题

- [!] T14 锁屏与空闲（dev-2，3 轮未过，最后提交存为 failed/T14 = b935ae1；由 T14b 接替）
  - 内容：session-lock 协议锁屏，PAM 验证；选项 `ely.desktop.lock.idleSeconds`，空闲超时自动锁；解锁失败显示文案。
  - 完成标准：`test-lock` 通过，断言：经 IPC 锁屏后会话已锁；输错密码后读到失败文案、仍锁、此时发给桌面的按键没有启动任何应用；输对后解锁；把超时设为数秒并停止输入后会话自动锁上。导出 `docs/screenshots/lock.png`；verify 退出 0。
  - 依赖：T5
  - 文件：shell/modules/lock/*, modules/nixos/ely-desktop/lock.nix, checks/test/lock.nix, docs/screenshots/lock.png
  - 第 1 轮 FAIL（83289c5）：4 阻断（常开 allow_session_lock_restore 让其他客户端可接管锁；QML 热重载会释放锁；交付 VM 默认会自动锁而 ely 尚无密码；PAM 第二个提示或无响应时卡在验证中）、1 待修（PAM 启动失败时界面出现自写英文）。已发回。lead 的方向：恢复选项默认关，仅崩溃恢复时由 shell 临时打开再关回；锁定状态跨重载保留；T6 先于 T14 合并。lead 先前接受常开该选项是误判。
  - 第 2 轮 FAIL（32705c4）：热重载持锁、交付 VM 密码已修好；新 3 阻断（恢复窗口内任一客户端可接管锁；恢复开关可能永久留在开启；hyprctl -i 0 在多实例下指向别的会话）、3 待修（连续第二个提示不立即拒绝；PAM 诊断被清空前未保存；超时后遗留 pam_exec 的外部进程）。
  - lead 改方向（上一轮“临时打开恢复开关”是 lead 的误判）：锁屏改由独立进程（自己的 Quickshell 配置根 lock/，用户级 systemd 单元）持有，主 shell 只负责触发；任何时候都不打开 allow_session_lock_restore；锁屏进程自身崩溃时会话保持锁定、不自动恢复（登记，写进 README）。
  - 第 3 轮 FAIL（b935ae1）：上轮 3 阻断、3 待修已落实，独立锁屏进程成立，15 个子测试通过；新 2 阻断（同一用户第二个 Hyprland 会话因固定单元名无法上锁；旧 PAM 尝试的异步清理会杀掉下一次尝试的进程）、3 待修（锁定期间新通知不更新计数；解锁确认遇持续的 hyprctl 错误无界重试；PAM 原始诊断写进日志）、1 登记（锁屏进程崩溃后保持 lockdead，按已定边界保留）。
  - 重拆理由：结构已按独立进程定型，前两轮的阻断全部消除；剩余问题范围明确且互不牵连，拆成 T14b 在 b935ae1 之上收尾。
- [!] T14b 锁屏收尾（dev-2，3 轮未过，最后提交存为 failed/T14b = 2fe7215；由 T14c 接替）
  - 内容：锁屏单元按合成器实例区分并保留每实例的启动互斥；旧 PAM 尝试停止且清理完成后才开放再次提交；锁屏计数与当前未读数同步（只传数字）；解锁确认区分查询失败与尚未解锁，持续失败有明确出口；PAM 原始诊断只给界面不进日志；README 写明锁屏进程崩溃后保持锁定。先 merge origin/main（含 T10b 通知）。
  - 完成标准：test-lock 新增并通过：同一用户两个 Hyprland 实例分别上锁、互不阻塞；门控清理下紧接着再次提交不被误杀；锁前未读非零与锁中新增通知后读到的计数正确；hyprctl 持续失败时锁屏进程按定义的出口结束且可再次上锁；界面诊断文本不出现在 journal 与 qslog；原有 15 个子测试不减；verify 退出 0；flake check 通过。
  - 依赖：T5, T10b
  - 文件：lock/*, shell/modules/lock/*, modules/nixos/ely-desktop/lock.nix, checks/test/lock.nix, checks/type/qmllint.nix, README.md, docs/screenshots/lock.png
  - 第 1 轮 FAIL（f172ecc）：上轮 5 条主体已落实（每实例单元、未读同步、README、非零退出出口已核对，22 个子测试通过）；新 3 阻断（PAM 清理失败也开放提交、清理无法启动时停在验证中；解锁查询无法启动时单元不退出；开启 PAM 调试日志规则后诊断仍进 journal）。lead 决定：清理失败不开放提交，保持锁定并再次清理直到成功。已发回。Process 无法启动这一类第二次导致 FAIL，查不了，加进 REVIEW.md 项目专属第 3 条。
  - 第 2 轮 FAIL（61b9916）：上轮 3 阻断已落实（25 个子测试通过）；新 1 阻断（清理脚本读取失败或未确认进程退出时仍返回 0，随即开放提交）、1 待修（清理持续失败时无间隔重跑，日志与进程数无界）。lead 读 diff 后定改法发回：脚本只在一次完整无错的扫描确认无遗留时返回 0；重跑改为退避并合并相同日志。上一轮“事件驱动、不加间隔”是 lead 的误判。
  - 第 3 轮 FAIL（2fe7215）：上轮两条已落实（读取失败不再返回 0、发信号后再确认、退避，26 个子测试通过）；新 1 阻断（一次扫描里名单中的进程派生子进程后退出，脚本跳过已消失的 PID 而漏掉新子进程，返回 0 并开放提交）、1 待修（清理程序无法启动时 Quickshell 自身的警告仍重复，测试按这些警告计数）。
  - 重拆理由：T14b 原定五条与前两轮问题全部消除；剩余都在“放弃的 PAM 尝试的清理”这一处，范围限于清理脚本与 Auth 的调用，拆成 T14c 在 2fe7215 之上收尾。
- [x] T14c 锁屏：放弃尝试的清理收尾（dev-2，接替 T14b；合并 b38b2c6，主分支 verify 通过）
  - 内容：清理脚本只在一次“稳定”的扫描后返回 0：名单读取成功、没有遗留进程、扫描期间没有候选进程消失、旧 PAM 辅助进程（锁屏主进程的直接子进程中与主进程同一可执行文件者）已不存在；其余情况一律返回待确认并重扫。清理程序无法启动的诊断只走已去重的路径，测试按实际尝试次数计数。
  - 完成标准：用真实父子进程的用例通过：名单读取后父进程派生子进程并退出时脚本不返回 0，直到子进程确认消失；旧 PAM 辅助进程仍在时不返回 0；无法启动时同一故障的日志行数有界且断言确切行数；原有 26 个子测试不减；verify 退出 0；flake check 通过。
  - 依赖：T5, T10b
  - 文件：lock/*, modules/nixos/ely-desktop/lock.nix, checks/test/lock.nix, docs/screenshots/lock.png
  - 第 1 轮 FAIL（bc3c77b）：2 阻断（同可执行文件的直接子进程在扫描中退出时被跳过；名单打开后读取失败时 mapfile 返回 0 得到空名单）、1 待修（清理启动失败仍有漏记和绕过去重的路径）。
  - lead 改方向（“用扫描 cgroup 的脚本清理遗留进程、清理成功才开放提交”是 lead 的误判，用户态扫描进程名单本身有竞态，四轮阻断都出在这里）：删除整套清理机制。依据是 dev 查到的两点：Quickshell 的 abort() 同步结束并回收 PAM 辅助进程；锁屏单元结束时 systemd 清理整个 cgroup。放弃尝试后直接回到可提交；PAM 模块派生的外部程序留到解锁时随单元清理（登记，写进 README）。内容与完成标准相应改为：回到可提交时无旧辅助进程；遗留外部进程不影响再次提交，解锁后随单元消失。
  - 第 2 轮 PASS（b38b2c6）：22 个子测试通过。lead 接受的时序：abort 后旧 PAM 辅助进程在同一事件循环的延迟删除里才被结束，可能与新尝试的辅助进程短暂并存；旧会话已断开信号，reviewer 核对后接受。
  - 登记：锁屏进程自身崩溃后会话保持锁定、不自动恢复（README 已写）；放弃的验证尝试留下的外部进程到解锁时才清理（README 已写）。
- [!] T15 OSD 与会话菜单（dev-2，3 轮未过，最后提交存为 failed/T15 = 61901ee；由 T15b 接替）
  - 内容：音量变化的浮层（亮度在有背光设备时同样触发）；会话菜单：锁定、注销、重启、关机。
  - 完成标准：`test-osd-session` 通过，以普通会话用户操作，断言：改音量后 `ely-osd` 层出现并读到新音量，随后消失；菜单点锁定后会话已锁；点注销后回到登录或 greetd；点重启后虚拟机重新启动到会话；点关机后虚拟机关机。导出 `docs/screenshots/osd.png`、`session-menu.png`；verify 退出 0。
  - 依赖：T5, T14c
  - 文件：shell/modules/osd/*, shell/modules/session/*, checks/test/osd-session.nix, docs/screenshots/osd.png, docs/screenshots/session-menu.png
  - 第 1 轮 FAIL（5bf3aac）：14 个子测试与截图已核对；4 阻断（菜单关闭再打开丢失在途操作；锁定未确认已锁就关菜单；带修饰键的字母也触发电源动作；背光读数进行中丢最后一次亮度事件）、2 待修（关闭动画期间遮罩仍拦鼠标；单次音量用例没在可见阶段核对层和数值）。已发回。
  - 第 2 轮 FAIL（d04fbe8）：上轮各项已核对；1 阻断（锁屏确认无间隔重试且没有截止时间，查询挂住也没有出口）、1 待修（确认失败时界面丢弃 stderr）。lead 读 diff 后的判断：根因是把确认做成状态机里反复派生查询的循环；改为一次调用（`timeout` 包着的确认脚本，总时限 15 s），状态机只看这一个结果。已发回，并批准本条新增 tools/lib/session-menu.test.mjs、osd-backlight.test.mjs。
  - 第 3 轮 FAIL（61901ee）：上轮待修已修复，确认成功、inactive 诊断、单元持续 active 的超时都已核对；1 阻断（总时限到时确认脚本被 TERM 结束，timeout 随即返回，忽略 TERM 而挂住的那条查询进程留了下来，每次重试可能再留一个）。
  - 登记：docs/design.md 第 13 节注销命令仍写 hyprctl，实际按派发用 logind，设计稿待同步。
  - 重拆理由：OSD、会话菜单四个动作、在途操作、修饰键、背光读取、确认结果的状态机都已核对通过；剩余只在“确认脚本里挂住的查询怎么收尾”。lead 上轮定的结构只给整个脚本设了时限，没有管它派生的查询。改法：脚本里每条外部查询各自带不可忽略的时限（`timeout --signal=KILL`），外层时限也用 KILL；留下的进程至多活到单条查询的时限。拆成 T15b 在 61901ee 之上做。
- [>] T15b 会话菜单：锁定确认里的查询收尾（接替 T15，基于 failed/T15；原 dev-2，按 D14 暂停，待接手）（dev-5 接手）
  - 内容：confirm-lock.sh 里每条外部查询（hyprctl、qs ipc、systemctl）各自经 `timeout --signal=KILL <单条时限>` 运行；外层总时限同样以 KILL 结束；单条查询超时按“这次没查到”继续循环，直到总时限。主 shell `lock state` 的字段若已随 T14d 改名，按主分支当时的名字读取。
  - 完成标准：用例：hyprctl 替身忽略 TERM 并挂住时，菜单在总时限内读到 action_failed(锁定)、busy 清空；总时限加单条时限过后，没有任何由这次确认派生的进程存活；连续两次重试后同样没有。原有用例不减；verify 退出 0；flake check 通过。
  - 依赖：T5, T14c
  - 文件：shell/modules/session/*, checks/test/osd-session.nix, tools/lib/session-menu.test.mjs, docs/screenshots/osd.png, docs/screenshots/session-menu.png
  - 交接（原 dev-2，最后提交 437d5fb，在 61901ee 之上，本地分支 wip/T15b）：代码已按改法写完——confirm-lock.sh 每条查询经 `timeout --signal=KILL 2`，外层 `timeout --signal=KILL 15`；menu.mjs 以“被信号 9 结束”为时限到（atDeadline）；node 测试 72 个通过；lint 已过；verify 与 flake check 未跑。实测：GNU timeout 用 KILL 超时时连自己一起杀，shell 里看到 137；内层 timeout 自成进程组，外层结束后查询至多再活单条时限。
  - 待接手者做：(1) VM 里证实外层被 KILL 时 Quickshell 的 Process 看到的退出形态（代码按 CrashExit + 9 写，未证实）；(2) 新子测试“hyprctl 挂住且忽略 TERM”目前失败在测试自己的时间预算（轮询经 su 每次约 1.3 s，预算被吃完），改为读到 error 之后再给“单条时限 + 1 s”的窗口，并在 61901ee 上取得干净的修前失败；(3) 跑完整 verify 与 flake check，把 WIP 整理成正式提交；(4) T14d 若先合并，confirm-lock.sh 里读的 starting 改为 running。
  - 登记（T14d 第 2 轮审查）：T14d 之后锁单元名是每次不同的 ely-lock-<实例>-<UUID>，confirm-lock.sh 与测试夹具里按固定单元名查状态、做 mask 的地方要随之改。
  - 第 1 轮 FAIL（20ed0f3，dev-5）。T14d 的适配、退出形态（CrashExit + 9）已核对通过。阻断 1 条：挂住查询的用例没有断言 15 s 的上界，把总时限改成 20 s 仍能通过。已原样发回，并要求新断言先在该对照下失败。
  - 第 2 轮 FAIL（f5eaaf1）。进程侧的时限已用客体时钟断言并通过对照。阻断 1 条：菜单变为失败的时刻仍没有上界（把结果交给菜单延后 5 s 仍能通过）。lead 读后的判断：缺的是菜单状态应用为失败那一刻的客体时间；改为在状态应用之后记日志、取其客体时间戳与进程启动时刻比较。已发回 dev-5。
  - dev-5 回报 BLOCKED：主 shell 的输出没接到 journal（由 Hyprland exec_cmd 启动，fd 指向 /dev/null），qs log 的时间戳只有 1 秒分辨率，取不到够细的客体时间。lead 决定：批准把 modules/nixos/ely-desktop/hyprland.nix 加入文件范围，只做一处——ely-shell 启动脚本把输出接到 journal（照 greeter.nix 的做法），用 journal 的单调时间断言；不放宽上界。
- [!] T16 登录界面（dev-5，3 轮未过，最后提交存为 failed/T16 = fd05959；由 T16b 接替）
  - 内容：greetd 启动一个只跑登录界面的 Hyprland，登录界面用 Quickshell 写，复用 Theme 和 Strings（Quickshell 运行时拒绝配置根之外的 import，共享文件用 Nix 在构建时放进 greeter 自己的配置根，源文件只留一份）；登录用 Hyprland 按设计稿 2.6 设显示器缩放，登录流程按设计稿“登录流程”一段的结果要求实现，并用测试覆盖其中列出的场景（输错密码、连接失败、中途断开、启动会话失败后再次登录成功、自动重建会话）；按 D10 把 `ely.desktop.greeter.enable` 默认改为开；已有只测组件的检查显式设自动登录。
  - 完成标准：`test-greeter` 通过，用交付主机配置冷启动，断言：停在登录界面（`ely-greeter` 层存在、无用户会话）；输错密码读到失败文案、仍无会话；输对后 Hyprland 以该用户运行、`ely-background` 层出现。另一节点设 `autoLogin.user`，断言不经登录界面直接进会话。导出 `docs/screenshots/greeter.png`；verify 退出 0。
  - 依赖：T5
  - 文件：greeter/*, modules/nixos/ely-desktop/greeter.nix, checks/test/greeter.nix, 需要显式自动登录的既有 checks/test/*.nix, docs/screenshots/greeter.png
  - 第 1 轮 FAIL（efaafcc）：冷启动、正确密码进桌面、自动登录旁路已有 VM 证据；2 阻断（自动重建认证后正确密码进不了桌面——Quickshell 0.3.2 把取消旧会话的 Success 当成认证成功；断线判据来自另一条连接，认证连接单独断开时无法可靠退出或恢复）、4 待修（淡回未完成就可再次提交；启动成功前就写上次登录用户；交接首帧就画了电源按钮；删掉了 agreety 认证失败后恢复的 VM 回归）。已发回；lead 补充：两条阻断出在 Quickshell 的 Greetd 对象本身，需要自己实现 greetd 协议或给 quickshell 打补丁时先报方案。
  - lead 的决定：Quickshell 0.3.2 的 Greetd 对象不区分 cancel 与认证的 Success、也不暴露连接断开，greeter 改为用 Quickshell 的 Socket 自己按 greetd IPC 协议说话（四种请求、三种回复）；长度前缀靠在 JSON 末尾补空格使各字节 < 0x80。开机先显示可提交、同时做连接检查。
  - 第 2 轮 FAIL（76871f9）：上轮 6 项均已修复并核对；5 阻断（丢失 start_session 回执后重连仍开放提交；提前提交时连接检查超时后无恢复路径；超长密码编码失败后永久连不上；一条连接的累计缓冲无上限；QV4 接受非法 UTF-8 的编码代理）、1 待修（超时触发的淡回期间收到失败回执会过早开放提交）。lead 读 diff 后的判断：状态机逐分支写、缺全局规则；改为六条规则各配不变式（一次一个在途请求且都有截止；开放提交只经淡回完成；启动结果未知时按 greetd 源码能区分的方式判定；编码失败即本次尝试终点并限制输入长度；累计接收上限；UTF-8 校验复用 T13c 的按字节实现）。已发回。
  - 第 3 轮 FAIL（fd05959）：上轮的逐条发请求与连接检查截止、淡回后开放、编码失败恢复、累计接收上限、严格 UTF-8 均已核对；2 阻断（重连后用 create_session 探测，会把仍在处理中的 start_session 误判为未排定而开放提交；第二次截止会丢弃同一连接上的迟到结果并经重连取消旧认证，违反设计稿“超时只改变界面、该尝试仍在进行”）、1 待修（测试的 logged_in 在提交后才找 greeter 的 PID，可能跟错进程）。其间一次偶发失败已定位为测试辅助函数把 pgrep 的两行输出拼进命令，greeter 并未退出。
  - lead 的误判：第 2 轮定的规则 A 写了“每个在途请求到截止就断开连接”，对认证阶段的请求与设计稿冲突，第二条阻断由此而来；规则 C 让 dev 用现有请求去探测，greetd 在处理 start_session 的途中没有任何请求能探到。
  - 重拆理由：协议实现与其余规则都已核对通过，剩余只在“结果未知时怎么办”这一处。改法是删机制：不探测；start_session 发出后未收到回执就断线，本进程此后一直保持连不上、不再开放提交；认证阶段请求的截止只改变界面，不断开、不取消，迟到的结果照常处理。拆成 T16b 在 fd05959 之上做。
  - 登记：tools/lib/preview-run.test.mjs:101 的 WSL 用例对并行 VM 负载敏感（等替身 VM 开始写入 20 s 超时，重跑通过）。
- [x] T16b 登录界面：结果未知时的收口（dev-5，接替 T16，基于 failed/T16；合并 a724828）
  - 内容：(1) 删除重连后的 probe/unprobe：start_session 已发出而回执未到就断线时，本 greeter 进程此后保持连不上，不重连后开放提交，原因写日志。(2) create_session、post_auth_message_response、start_session 这三类请求的截止只把界面切到连不上，连接与请求都保留，不设第二次截止；迟到的失败经淡回重新开放提交，迟到的成功照常继续。只有新连接上的连接检查（cancel_session）到截止才断开重连。属性测试的不变式相应改为：界面不是可提交时，要么有计时器在走，要么有一个在途请求挂在打开的连接上。(3) 测试的 logged_in 在提交前从就绪的 greeter 取得进程身份，之后只等该实例退出。
  - 完成标准：用例（先在 fd05959 上失败）：start_session 处理途中断线（桩在收到后不排定、不回执、断开，之后再排定）→ 重连后界面保持连不上、不出现 submit；连接一直正常而结果晚于截止很久才到 → 迟到成功进桌面、迟到失败回到可提交，期间没有 cancel_session 发出；T16 原有用例与不变式不减；`test-greeter` 通过；verify 退出 0；flake check 通过。
  - 依赖：T5
  - 文件：greeter/*, checks/test/greeter.nix, tools/lib/greeter-login.test.mjs, docs/screenshots/greeter.png
  - 第 1 轮 FAIL（2d6237c）：无探测、迟到的 create/应答/启动保留连接、测试按实例等待均已核对；1 阻断（已建立连接上 rebuild 与 cleanup 的 cancel_session 到截止仍会断开并丢掉这次认证）、1 待修（迟到认证的 VM 用例用了固定 15 s 的 sleep，应改为门控）。已发回。
  - 第 2 轮 PASS（a724828）。已合并，主分支 verify 退出 0（含 test-greeter）。
  - 登记：桩的 start-in-flight 场景仍用 15 s 定时模拟后端稍后排定，VM 未单独断言两个后端事件的严格顺序，确定的顺序由 Node 模型覆盖。登录界面的视觉与动效按 D13 待返工；截图里鼠标指针压在用户名上。
  - 登记：start_session 的回执恰好在断线时丢失，登录界面会停在“暂时无法登录”，需重启才能恢复（即使会话其实已排定）。
- [ ] T17 开机动画
  - 内容：按设计稿自制 Plymouth 主题（颜色取令牌，图形原创）；安静启动；交接到登录界面不闪黑、不露控制台文字（按设计稿 2.6 的交接帧；`plymouth quit --retain-splash` 排在 greetd 启动登录用 Hyprland 之前）；选项 `ely.desktop.boot.enable`。
  - 完成标准：`test-boot` 通过，同时启用开机动画和登录界面冷启动，断言：启动早期 `plymouth --ping` 成功、主题名为 ely、`/proc/cmdline` 含 quiet；从加电到登录界面出现按固定间隔截不少于 8 帧并带时间戳，其中动画帧至少两帧互不相同、没有一帧是纯黑。导出这些帧到 `docs/screenshots/boot-*.png`，dev 逐帧看过并在回报里逐帧写明内容（有无控制台文字）；verify 退出 0。
  - 依赖：T5, T16b
  - 文件：boot/plymouth/*, modules/nixos/ely-desktop/boot.nix, checks/test/boot.nix, docs/screenshots/boot-*.png
- [ ] T18 GTK/Qt 配色、光标、图标主题
  - 内容：从令牌生成 GTK3、GTK4、Qt 配色；光标和图标用 nixpkgs 里许可证可随 MIT 项目分发的开源主题。
  - 完成标准：`test-apps-theme` 通过，会话里各开一个 GTK3、GTK4、Qt 测试窗口，断言三张窗口截图的背景取样色等于令牌背景色（给定容差）；光标主题和图标主题的生效值等于模块设定值。导出 `docs/screenshots/apps-gtk3.png`、`apps-gtk4.png`、`apps-qt.png`；verify 退出 0。
  - 依赖：T5
  - 文件：modules/nixos/ely-desktop/apps-theme.nix, design/gtk.nix, checks/test/apps-theme.nix, docs/screenshots/apps-*.png

### 阶段 E 集成

- [x] T19 CI：Linux 上跑 verify（dev-1；合并 1ca3781）
  - 内容：GitHub Actions 在 Windows、macOS、Linux 各跑 `node tools/verify.mjs`。Linux 任务有 KVM，设 `ELY_VERIFY_NO_SKIP=1`，一项都不许跳。Windows 任务用同一个 `tools/setup-env.mjs` 建 `elyos`。macOS 上 x86_64-linux 的构建和 VM 检查属不适用，日志逐项列出。Windows runner 若没有嵌套虚拟化，VM 环节同样逐项列出并注明是资源缺失。
  - 完成标准：`ely-nix run nixpkgs#actionlint -- .github/workflows/verify.yml` 退出 0；`gh run list --branch <分支> --limit 1 --json conclusion,headSha` 显示被审哈希的运行成功，`gh run view` 里三个系统的任务都成功，Linux 任务日志无 `SKIP`；verify 退出 0。
  - 依赖：T3, T6d
  - 文件：.github/workflows/verify.yml, tools/verify.mjs, tools/setup-env.mjs
  - 第 1 轮 PASS（1ca3781）：Actions 运行 47976511186 成功，只有 linux 一个 job（58 分 34 秒），KVM 已启用，SKIP 结论 0。已合并，主分支 verify 退出 0。
  - 进展：Linux job 成功（约 43.5 分钟，全部环节 ok，无 SKIP 结论）；macOS job 成功（14 项不适用）；Windows runner 有嵌套 KVM，但 7 项 VM 测试因虚拟机太慢超时。
  - 用户决定（2026-12-08）：ElyOS 只面向自己的系统，不要 Windows 和 macOS 的 CI。范围改为只在 Linux 上跑：工作流只留 linux job；完成标准改为该 job 成功且没有任何一项结论是 SKIP；为 Windows CI 加的参数撤回。AGENTS.md「门禁」一句同步改为“CI 只在 Linux 上跑 verify”。上面的“内容”“完成标准”中关于 Windows、macOS 的部分作废。
- [ ] T21 共用控件与同进程接口（自进化：同类重复出现两次以上）
  - 内容：把各模块各自带的 Mark/Logo、ModeBadge、Icon、Tooltip、IconButton 等合成 `shell/components/` 的一份（设计稿 2.5）；各测试文件里重复的 IPC、点击辅助并入 `checks/test/lib/desktop.nix`；顶栏、启动器经 `/proc/self/exe ipc call` 调其他模块处改为同进程接口；补会话按钮的打开态底色。行为不变。
  - 完成标准：各模块目录里不再有上述控件的副本（给出查的命令和结果）；现有 VM 测试全部通过且断言不减；verify 退出 0。
  - 依赖：T8, T9b, T10b, T12, T13c, T15b
  - 文件：shell/components/*, shell/modules/*, checks/test/*
- [x] T14d 锁屏：空闲到点时正在锁定或解锁，解锁后仍应锁定（dev-5 接手；原 dev-4）
  - 内容：空闲超时在会话已锁（或锁屏正在启动、正在解锁）时到达，目前被忽略；解锁完成后若此后一直没有输入，会话不会再锁。改为：解锁完成时若仍处于空闲，就再次锁定。来源：T11b 合并后主分支 verify 的一次失败。
  - 完成标准：`test-lock` 新增确定性用例（先在现有代码上失败）：让一次解锁的耗时超过 idleSeconds（用现有的 PAM 替身拖住验证），期间不再输入，断言解锁完成后会话再次锁定；现有“解锁后再次空闲锁定”子测试保留；其余子测试不减；verify 退出 0。
  - 依赖：T14c
  - 文件：shell/modules/lock/*, lock/*, checks/test/lock.nix, tools/lib/*.test.mjs, modules/nixos/ely-desktop/lock.nix（lead 已批准）
  - 交接（原 dev-4，最后提交 dfe004b，基于 303b83c，本地分支 wip/T14d）：修复与测试已写完，一次完整 verify 通过，flake check 未跑。做法（lead 已批准）：ely-lock 的 systemd-run 加 --wait，主 shell 的 starter 以 0 退出且仍空闲时再次锁定（纯逻辑在 shell/modules/lock/relock.mjs，属性测试在 tools/lib/lock-relock.test.mjs），非 0 退出不重锁；主 shell `lock state` 的 starting 改名 running（三处断言随之调整，已批准）；idle 节点 authTimeoutSeconds 5→60；另两处同步调用 ely-lock 的测试改为后台启动；新增用 pam_exec 读 FIFO 拖住验证的子测试，修前失败。
  - 待接手者先查的疑点：有一次完整 verify 里新子测试第 3 步超时——输入密码后 60 s 内主 shell 的 isIdle 一直为 true（两次重跑通过，当时未转储日志，之后已加诊断）。可能是负载下事件未送达，也可能是 IdleMonitor 卡在 true；若是后者，修复会让每次解锁后立刻重锁。要求：跑 flake check；多次跑 test-lock 取证；补断言“解锁后空闲到时之前 isIdle 为 false 且没有立即重锁”（lead 批准新增）。
  - 登记：主 shell 热重载或重启后不知道旧锁的存在，此时到达的空闲事件仍会丢。
  - 疑点结论（dev-5）：IdleMonitor 没有卡住；旧测试经 su+qs ipc 轮询 isIdle，负载下错过 idleSeconds 的窗口。测试改为按主 shell 日志顺序断言。
  - 第 1 轮 FAIL（4adbc7d）。阻断：(1) systemd-run --wait 以 0 退出不等于已解锁（主进程被 SIGTERM 也算成功），会误记解锁并重锁；(2) 单元仍被引用时同名瞬态单元不能立即再建，唯一一次重锁会丢；(3) “正常解锁不立刻重锁”断言把 5 s 内解锁完当成前提，负载下会误判。已原样发回 dev-5。
  - 第 2 轮 FAIL（a2498ed）。上轮 3 条已解决（确认文件 + 每次新单元名 + flock；测试按日志先后分支）。阻断 2 条：锁定期间主 shell 热重载后，正常解锁会留下 .unlocked 文件（等待者已死没人清）；交付 VM 子测试只剩日志断言，没证明随后确实重锁。lead 读 diff 后的判断：根因是回执放在要靠等待者清理的文件里；改为回执走退出码（锁进程确认解锁后以专用非 0 码退出，包装脚本把该码映射为 0、把 0 判为未确认），去掉文件；已知代价是每次解锁单元记为 failed 一行日志。已附改法发回 dev-5。
  - 第 3 轮 PASS（6846b46）。已合并，主分支 verify 退出 0。登记：解锁回执用退出码 42，每次正常解锁该单元在 systemd 里短暂记为 failed（日志多两行；单元被引用期间用户管理器显示 degraded，释放后恢复）；锁单元名改为每次不同的 ely-lock-<实例>-<UUID>。
- [ ] T22 Shell 受监督运行
  - 内容：ely-shell 异常退出后自动重新启动（做法查证后定，例如用户级 systemd 服务绑定图形会话）。来源：T14 回报。锁屏已改由独立进程持有（T14c），主 shell 重启不涉及接回锁。
  - 完成标准：VM 测试断言：杀掉 quickshell 后它自动回来、9 个 IPC 目标齐全；锁定时杀掉主 shell 后它自动回来、会话仍锁并能解锁；注销时不残留。verify 退出 0。
  - 依赖：T14c
  - 文件：modules/nixos/ely-desktop/hyprland.nix, checks/test/*
- [!] T23 对照 caelestia 重定设计稿并列出差距（来源：D13；dev-1）
  - 内容：新增一台只用于对照的虚拟机配置（不进交付模块、不进 verify 的默认环节），按 caelestia 官方说明运行它的 shell；逐界面（顶栏、各弹出面板与仪表盘、启动器、通知、OSD、会话菜单、锁屏、壁纸层、窗口与工作区动效）导出静态截图和开合过程的逐帧序列到 `.cache/reference/`。据此修订 `docs/design.md`：每个界面写明 caelestia 的布局、尺寸比例、形状、层级、交互和动效（时长、曲线形态、先后次序），以及 ElyOS 的对应做法；AI 面板、登录界面、开机动画写明沿用哪一套形态与动效。只观察运行表现和公开文档，不复制其源码与素材。末尾给出“差距清单”：逐模块列出现有实现与修订后设计稿的每一处不同，供 lead 拆返工任务。
  - 完成标准：对照虚拟机一条命令能起并进入 caelestia 桌面（回报里给命令与截图说明）；`docs/design.md` 每个界面一节含“caelestia 的表现（附 `.cache/reference/` 里的帧文件名）”与“ElyOS 的做法”；差距清单按模块分条、每条可独立验收；verify 退出 0。
  - 依赖：T5
  - 文件：docs/design.md, reference/*（独立的 flake，自带 lock，不进主 flake 的输入）, tools/reference.mjs, README.md 一处说明
  - 第 1 轮 FAIL（f4b8b79）。阻断 6 条：会话菜单规格与 T15 的锁定确认、注销命令不符；锁屏媒体卡新增了数据与控制（超出视觉范围）；通知历史去掉了逐条删除；锁屏入场有两套互斥规格；§17 部分判据不可执行（C5、G1、G3、A3）；清除历史的序列没录到变化，采集与就绪探测在无变化、非零退出时仍报成功。许可证边界、独立 flake、不进 verify 已核对无误。已原样发回 dev-1，并要求先合并主分支。
  - 第 2 轮 FAIL（ca5ba99）。第 1 轮 6 条中 5 条已解决。阻断 2 条：A3 的判据分不出 8 px 与 16 px 圆角；文档引用的帧文件名含帧序号与时间戳，别的工作树重采后对不上。lead 读 diff 后的判断：都是判据与证据命名的局部问题，不涉及设计取舍；给出改法（取两条圆弧之间的像素并写出算式；采集时按固定规则把观测帧另存为固定文件名，文档只引用固定名）后发回 dev-1。
  - 第 3 轮 FAIL（c2b859b）。上轮 2 条的原问题已解决（A3 能分出 8 与 16；文档不再引用带时间戳的帧）。阻断 2 条：通用的圆角取样判据没算反走样的部分覆盖，G1、C4 会放过错误半径；OSD 的观测帧取“最后一个变化帧”，录到自动收回时会存下已消失的画面仍报成功。登记：一次主机侧复制得到 ENOENT 的根因未定位，现改为客体内复制，出错会抛。三轮未过，标 [!]，最后提交存为 failed/T23（c2b859b）。
  - lead 的误判：第 2 轮给的圆角改法只按像素中心算内外，没算部分覆盖，dev-1 把它推广到 G1、C4 后出错；给的选帧规则示例里含“最后一个变化帧”，没要求验证所选帧的状态。
  - 重拆理由：设计稿主体、许可证边界、对照虚拟机、61 条差距清单都已审过，剩下的是两处判据与选帧规则，范围小而确定；由 T23b 在同一分支上接着改，不重做。
- [!] T23b 设计稿收尾：圆角判据与观测帧规则（接替 T23；dev-1，在 c2b859b 之上继续）
  - 内容：(1) §17 的圆角判据改为只用整像素覆盖为 0% 或 100% 的取样点：对旧半径与新半径都算覆盖率，取“旧半径下 100%、新半径下 0%”的点和“新半径下 100%”的点；没有这样整数点的条目（如 C4 的 25 与 28），改为核对 state() 报告的圆角半径等于令牌值。文档里“某半径不通过”的说法逐条按覆盖率复核。(2) 观测帧规则去掉“最后一个变化帧”，改为“首次变化之后第一段持续不少于给定时长的无变化区间的起始帧”，找不到这样的区间就抛错让采集失败；osd/volume-in 的 shown 用它。
  - 完成标准：T23 的完成标准全部仍满足；node 测试覆盖新选帧规则（含 volume-change 那样先展开后收回的帧序列，选中的是展开后的帧）与覆盖率算式；`node tools/reference.mjs --capture` 完整重跑退出 0；design.md 引用的证据文件无缺失；verify 退出 0。
  - 依赖：T5
  - 文件：docs/design.md, tools/lib/reference*.mjs, tools/reference.mjs
  - 第 1 轮 FAIL（88623aa）。圆角判据通过。阻断 1 条：选帧按全屏静止判断，区域外有别的东西在动时会选到 OSD 收回后的画面仍报成功。这是同一类问题第三次出现；lead 给出改法：按 OSD 区域算指纹，选“区域不同于动作前、且区域内静止够久”的第一帧，找不到就失败。已发回 dev-1。
  - 第 2 轮 FAIL（db7ccc2）。上轮的反例已修好。阻断 1 条：区域里有别的东西在变并在 OSD 收回后停住时，仍会把收回后的画面存成 shown。lead 读后的判断：单靠像素分不出区域里变的是谁；改为两条可检查的条件——录制前后检查观测区域内没有别的窗口，所选帧不得晚于动作结束后的一个上限（短于 OSD 停留时间）——不满足就让采集失败。lead 的误判：上一轮给的“收回后区域指纹回到动作前”不成立。已发回 dev-1。
  - 第 3 轮 FAIL（4406683）。上轮反例已拦住；圆角判据、77 段采集、引用完整性、分块导出均核对通过。阻断 1 条：录制开始时 OSD 已展开、录制中先收回再触发动作，仍会把收回后的空画面存成 shown。三轮未过，标 [!]，最后提交存为 failed/T23b（4406683）。
  - lead 的判断与误判：“工具自动挑出某一状态的帧”这件事连续 5 轮各被一个新反例否掉（时间戳文件名、最后变化帧、全屏静止、区域指纹、窗口前提加时间上限），每轮的改法都是 lead 给的，方向错在一直给选帧加规则。设计稿需要的只是可复现的证据引用，不需要工具替人挑帧。改为删掉这套机制：文档引用整段序列并用文字写明要看的状态，由读的人在序列里找。
  - 重拆理由：其余内容都已审过，只剩删除选帧机制与改三处引用；由 T23c 在同一分支上做。
- [x] T23c 设计稿收尾：去掉自动选帧，证据只引用序列（接替 T23b；dev-1，在 4406683 之上继续）
  - 内容：删除观测帧机制（observedFrame、区域指纹、窗口前提、时间上限、固定名帧的导出及其测试、index.json 的 observations）；design.md 里引用固定名帧的三处改为引用所在序列目录，并用文字写明该状态在序列里的样子与大致时段；§0 的证据约定相应改写。圆角判据、分块导出、无变化序列即失败、就绪探测等其余改动保留。OSD 场景切到空工作区的改动可保留。
  - 完成标准：design.md 不再引用任何单帧文件名（带时间戳的或固定名的）；引用的序列目录与截图无缺失；被删机制没有残留的未使用代码；`node tools/reference.mjs --capture` 完整重跑退出 0；T23 的完成标准仍满足；verify 退出 0。
  - 依赖：T5
  - 文件：docs/design.md, tools/lib/reference*.mjs, tools/reference.mjs
  - 第 1 轮 FAIL（0198fe6）。选帧机制已删净并核对通过。阻断 1 条：§12 同一段序列的时刻混用了两次采集的数值。登记：§0 一句对失败条件的描述强于实际检查。已原样发回 dev-1，只改文档。
  - dev-1 改文档时发现（6c6d351）：文中多处时长出自更早的采集，与现存采集出入较大（软件渲染下每次采集的时刻不同）——锁屏入场时长、边框悬停加厚、§1.8 动效表；OSD“连续变化不重新展开”没有对照证据。lead 决定：T23c 里只如实标注“待 T24”，不在本任务补采集。
  - 第 2 轮 PASS（81303ea）。已合并，主分支 verify 退出 0。登记：§12 像素说明的两处细节（最后变化帧与录制末帧的区别、另两个像素的 RGB）可校准。对照虚拟机命令：`node tools/reference.mjs`（`--capture` 采集全部界面）。
- [ ] W2 文案：T23c 设计稿 16 节新增的 12 个 key 与改写 launcher.search.placeholder（writer）
  - 状态：2026-12-08 两次发给 writer 都返回 AGENT_NOT_READY（插件引擎无法恢复该会话）。按规则停下报告，等用户决定换 writer 或恢复。依赖这些文案的返工任务（侧栏时钟、控制中心标签与资源环、媒体页、通知历史标题、启动器占位文字）在文案到位前不派发。
- [>] T24 对照动效时长复测（dev-1）
  - 内容：对照虚拟机的动效时长改为多次采集（不少于 5 次）取范围与中位数，写回 design.md §1.8 动效表及引用它的各节；补两个场景：OSD 显示期间再次改变音量（是否重新展开）、指针停在上边框时的加厚一步；据结果定 handoff 等令牌的时长并更新 §17 里标注“待 T24”的条目判据。
  - 完成标准：design.md 里不再有“待 T24”字样；§1.8 每项时长写明采集次数、范围、中位数；两个新场景有序列证据并在对应节写明所见；`node tools/reference.mjs --capture` 退出 0；verify 退出 0。
  - 依赖：T23c
  - 文件：docs/design.md, tools/lib/reference*.mjs, tools/reference.mjs
- [ ] T20 全流程检查与交付文档
  - 内容：一条 VM 测试用真实键盘鼠标走完：开机动画 → 登录界面输密码 → 桌面 → 点顶栏 AI 入口（AI 面板打开）→ 点顶栏控制中心入口（控制中心打开）→ 快捷键开启动器并启动一个应用 → 启动器里用 AI 前缀输入（AI 面板收到该文本）→ 发通知 → 会话菜单点锁定 → 输密码解锁；每步一个行为断言和一张固定文件名的截图。README 补全：做了什么、没做什么（按 D9、D11）。
  - 完成标准：`test-e2e` 通过；`node tools/screenshots.mjs test-e2e` 导出 `docs/screenshots/e2e-01` 至 `e2e-10` 的 png；verify 退出 0；该分支的 CI 三个任务成功。
  - 依赖：T3, T7b, T8, T9b, T10b, T12, T13c, T14d, T15b, T16b, T17, T18, T19, T21, T22, T23c 及其拆出的返工任务
  - 文件：checks/test/e2e.nix, README.md, docs/screenshots/e2e-*.png
