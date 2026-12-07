# ElyOS：AI 原生发行版调研与规划

Nov 28, 2026 · @Zachary

## 结论速览

**核心判断：ElyOS 的“AI 原生”应当做成“系统级 AI 层”，而不是“内核里的 AI”。** 内核只负责它擅长的三件事：驱动 AI 硬件、调度资源、提供可观测与隔离的原语。记忆、意图、Skills 和自进化全部放在一个受系统保护的用户态服务（下文称 `elyd`）和一个专用的数据分区里，这样同样能做到“一等公民”，而且可升级、可回滚、出错不会让整机崩溃。

五条建议：

1. **内核：定制配置，不改源码。** 用 NixOS 的 `boot.kernelPackages` 和内核配置项打开 NPU/GPU 驱动、sched\_ext、eBPF、Landlock 等能力。第一年不要维护内核补丁。
2. **AI 数据：一个独立加密分区 `/ely` + 一个系统守护进程。** 记忆、意图、Skills 都有固定位置、固定格式、固定接口（D-Bus/Varlink + MCP），所有应用都通过它读写。
3. **Skills：用 Nix 打包。** 系统 Skills 在只读的 `/nix/store`，用户和 AI 生成的 Skills 在 `/ely/skills`，每个都有签名、权限声明和测试。
4. **自进化：先进化“记忆和技能”，后进化“模型”。** 每一次进化都是一个可回滚的“代”（generation），这正是 NixOS 最强的地方。
5. **发行版：一个 flake 仓库就是整个 ElyOS。** 从“可安装的 ISO + 自己的二进制缓存 + `ely.*` 配置选项”起步，ELY Terminal 和 ELY Office 作为一方包和 `elyd` 的第一批客户端。

建议节奏是 5 个阶段、一个人做的话，约 12 个月出开发者预览版，约 18 个月出面向普通人的 1.0。第 0 阶段的前 4 周就能产出一个能装机、开机进 Hyprland、内置本地模型的 ISO。

## 1. 内核层：哪些该放内核，哪些不该

内核的职责是“安全地共享硬件”。放进内核的代码一旦出错就是整机崩溃或提权漏洞，而且只能用 C/Rust、不能用浮点和大内存、升级必须重启。所以判断标准很简单：**只有“必须接触硬件或必须在所有进程之上强制执行”的东西才放内核。** 大模型推理、记忆库、Skills 都不符合这条，放进去只会变慢、变危险、变难维护。

### 逐项判断

| 你提到或可能想到的能力 | 建议层次 | 理由 | 具体做法 |
| --- | --- | --- | --- |
| NPU / GPU 加速 | 内核（已有） | 必须直接管硬件 | 启用 DRM accel 子系统驱动：AMD Ryzen AI 的 [amdxdna](https://docs.kernel.org/7.2/accel/amdxdna/index.html)、Intel NPU 的 ivpu、amdgpu（ROCm）、nvidia-open。只需配置和固件，不需写代码 |
| 为 AI 任务优化调度 | 内核 + eBPF 策略 | 调度必须在内核，但策略可用 eBPF 热加载 | [sched\_ext](https://docs.kernel.org/scheduler/sched-ext.html) 写一个“前台交互优先、后台推理让路”的调度器；再用 cgroup v2 给推理服务划 CPU/内存/IO 配额 |
| 大模型内存效率 | 内核配置 | 大页、内存压力信号只内核能给 | 透明大页、zram、PSI（内存压力通知）让推理服务在内存紧张时主动卸载模型 |
| 感知用户在做什么 | 内核采集 + 用户态理解 | 采集信号在内核最全，但“理解”必须在用户态 | eBPF / fanotify 采集进程启动、文件打开等事件，由 `elyd` 做过滤和意图推断。ElyOS 上默认开启（AI 可读取全部数据），可在设置里关闭 |
| 限制 AI Agent 能做什么 | 内核（已有） | 强制隔离必须在内核，否则可绕过 | Landlock + seccomp + 独立 UID/命名空间，每个 Skill 按其权限声明在沙箱里运行 |
| Skills 完整性 | 内核（已有） | 防篡改校验在内核最可靠 | fs-verity / dm-verity 保护系统 Skills；Secure Boot（lanzaboote）保护内核本身 |
| 大模型推理本身 | 用户态 | 需要大内存、浮点、频繁升级，崩溃不应拖垮系统 | llama.cpp / Ollama / vLLM 作为 systemd 服务，nixpkgs 已有 `services.ollama` |
| AI 记录、意图、记忆 | 用户态服务 + 专用分区 | 这是数据库问题，不是内核问题 | 见第 2 节 |
| Skills 执行与调度 | 用户态服务 | Skills 是脚本和提示词，需要联网和调用应用 | 见第 2 节 |
| 自进化 | 用户态 + Nix generation | 需要训练、评估、回滚 | 见第 3 节 |

### 有没有必要自己改内核源码？

现阶段没有。上表里所有内核能力主线都已经有了，你只需要配置和写 eBPF 程序。自己维护内核补丁意味着每 9 周一次主线版本都要重新移植，这是小团队最容易被拖垮的地方。如果将来确实需要内核级的新接口（例如“AI 资源控制器”），先用 eBPF + cgroup 在用户态验证，证明有价值后再考虑写模块或向上游提交。

### 可参考的做法

- [AIOS](https://arxiv.org/html/2403.16971v5)（罗格斯大学）：把 LLM 当作“内核”来设计 Agent 调度、上下文切换、记忆管理。请注意它的“内核”是一个 Python 用户态服务，正好印证了上面的分层。[代码](https://github.com/agiresearch/AIOS)
- [Windows 的 Agentic OS](https://blogs.windows.com/windowsdeveloper/2025/11/18/ignite-2025-furthering-windows-as-the-premier-platform-for-developers-governed-by-security)：系统级 MCP 注册表、独立账号运行的 Agent 工作区、应用通过“App Actions”向 Agent 暴露能力。全部在用户态，内核只提供隔离。这是大厂的答案，也是 ElyOS 最值得对标的参照。
- Microsoft Recall 的教训：“记录一切”在 2024 年因隐私问题被推迟重做。ElyOS 如果要采集用户行为，必须本地加密、可审计、可一键删除。ElyOS 选择默认全量读取，这几条就是底线。

## 2. 让 AI 记录、意图和 Skills 成为系统一等公民

“一等公民”的真正含义不是“在内核里”，而是三件事：**有固定的系统位置、有统一的系统接口、受系统级的保护和生命周期管理。** 就像用户账号不在内核里，但没人怀疑它是系统一等公民。ElyOS 用“一个分区 + 一个守护进程 + 一套协议”实现。

### 2.1 专用的 AI 分区 `/ely`

独立的 LUKS2 加密 Btrfs 子卷（或独立分区），与 `/home` 和系统分开，重装系统不丢失、可单独备份和快照。配合 NixOS 的 impermanence 模式（根目录每次开机重置），`/ely` 就是“系统里唯一会长大的东西”，这在理念上很契合你想要的“越用越聪明”。

| 目录 | 内容 | 格式建议 |
| --- | --- | --- |
| `/ely/journal` | 所有 AI 对话与 Agent 执行记录，只追加 | SQLite（WAL）+ 按日分片 |
| `/ely/memory` | 长期记忆：事实、偏好、人物、项目 | SQLite + sqlite-vec 向量索引，每条带来源和时间 |
| `/ely/intents` | 意图与任务：想做什么、需要做什么、状态、截止时间 | SQLite 表，结构化字段 |
| `/ely/skills` | 用户安装和 AI 生成的 Skills | 每个 Skill 一个目录 + `SKILL.md` + 权限清单 |
| `/ely/models` | 本地模型权重、LoRA 适配器 | GGUF / safetensors，以哈希命名 |
| `/ely/evolution` | 进化记录、评估结果、各代快照 | 见第 3 节 |

### 2.2 系统守护进程 `elyd`

`elyd` 是 ElyOS 的“AI 内核”，作为 systemd 系统服务运行，独占 `/ely` 的读写权。应用不能直接碰这些文件，只能通过它的接口，这样权限、审计和隐私才能统一管理。建议用 Rust 写，并以依赖嵌入你的 Kigi CLI 作为 Agent 推理循环（见 4.4）。

- **Memory 服务**：写入、检索、遗忘。支持“按应用授权”，例如 ELY Office 只能读文档相关记忆。
- **Intent 服务**：从对话、终端命令、日程、可选的系统事件中抽取“用户想做什么”，维护一个任务图；桌面和应用可以订阅“当前意图”。
- **Skill 运行时**：发现、加载、在 Landlock/bubblewrap 沙箱里执行 Skills，按权限清单授权，超出权限时弹窗确认。
- **Model 路由**：统一接口背后可以是本地模型（NPU/GPU），也可以是云端 API。按任务敏感度和难度路由，敏感数据默认只用本地。
- **Audit**：每次读取记忆、每次 Skill 执行都记入审计日志，用户可以在设置里看到“AI 做过什么”。

### 2.3 接口协议

- **系统内部**：D-Bus 或 Varlink（systemd 生态已在用），供 ELY Terminal、ELY Office、Hyprland 插件调用，并提供 Rust/TypeScript/Python SDK。
- **对 Agent**：对外暴露为 MCP 服务。这样 Claude Code、其它 Agent 工具都能直接使用 ElyOS 的记忆和 Skills。同时做一个系统级 MCP 注册表，应用安装时自动注册自己的 MCP 能力，和 Windows 的做法一致。
- **Skills 格式**：直接采用现在流行的 `SKILL.md`（frontmatter + 说明 + 脚本）格式，只加一个 ElyOS 自己的权限清单字段，保持与生态兼容。

### 2.4 Skills 的三层

| 层 | 位置 | 谁可以改 | 保护方式 |
| --- | --- | --- | --- |
| 系统 Skills | `/nix/store`，由 ElyOS flake 声明 | 只有系统升级 | 只读 + 哈希校验，可随系统 generation 回滚 |
| 用户 Skills | `/ely/skills/user` | 用户安装 | 签名 + 权限清单 |
| 进化 Skills | `/ely/skills/evolved` | AI 自动生成 | 先在“试用区”，通过测试和用户确认后才转正 |

系统层可以做得很“Nix”：在 `configuration.nix` 里写 `ely.skills.enable = [ "git-workflow" "office-report" ];`，就像启用一个服务一样启用 Skill。

## 3. 自进化：用得越多越聪明

**“越用越聪明”的 80% 收益来自记忆和技能的积累，而不是重训模型。** 重训模型成本高、容易训坏、换一个更强的基座模型就白费。记忆和 Skills 则与模型无关，换模型也能继承。所以建议按下面四层从下往上做，每层可独立开关。

| 层 | 进化什么 | 触发方式 | 风险 | 做在哪个阶段 |
| --- | --- | --- | --- | --- |
| L1 记忆 | 事实、偏好、项目背景 | 每次对话后自动抽取，夜间合并去重 | 低，可查看和删除 | 阶段 2 |
| L2 画像与策略 | 你喜欢的回答风格、常用工具、工作时段、模型路由偏好 | 统计你的采纳/修改/拒绝反馈 | 低 | 阶段 2 |
| L3 技能合成 | 新的 Skills：把你反复做的多步操作变成一个 Skill | 发现同一流程重复 3 次以上，自动起草 | 中，需沙箱、测试和确认 | 阶段 3 |
| L4 模型微调 | 本地小模型的 LoRA，用于意图分类、补全等高频小任务 | 夜间插电空闲时，数据足够才跑 | 高，必须过评估才上线 | 阶段 4，可选 |

### 核心机制：每次进化都是一个可回滚的“代”

这是 ElyOS 最有独特性的地方。NixOS 本来就把系统配置做成可回滚的 generation，ElyOS 把同样的思路用在 AI 上：

1. **观察**：`elyd` 记录每次交互的结果信号（你采纳了、改了、重问了、任务成功了）。
2. **提议**：夜间任务从日志里提出变更：新记忆、新 Skill、新策略、新 LoRA。
3. **评估**：每个变更在一套个人评测集上跑（从你过去满意的交互中自动生成），变差就丢弃。
4. **提交**：通过的变更组成一个新的“AI 代”，写入 `/ely/evolution`，并在开机菜单和设置里可见。
5. **回滚**：任何时候觉得“变笨了”，一键回到上一代，就像 `nixos-rebuild switch --rollback`。

### 必须设的边界

- 进化只能改 `/ely` 里的东西，不能改系统配置、不能给自己提权。要改系统时只能生成一个“配置变更提议”给你审核。
- AI 生成的 Skill 默认最小权限，第一次执行必须人工确认。
- 记忆必须可审查、可编辑、可删除，并标明来源，防止错误记忆自我强化。
- 从网页、文件中读到的内容只能作为数据，不能直接变成记忆或 Skill，这是防御提示词注入污染系统的关键。

可参考：MemGPT/Letta 的分层记忆、Voyager 的“技能库自动增长”、以及 Claude Code 等工具里“从重复流程提议新 Skill”的做法。

## 4. 基于 NixOS + Hyprland 做发行版

**基于 NixOS 做发行版，不需要 fork nixpkgs。** ElyOS 本质上是一个 flake 仓库：它引用上游 nixpkgs，叠加你自己的包（overlay）和配置模块（`ely.*` 选项），再产出 ISO。这样你能同时拥有“全部软件自己定制”和“上游 10 万+ 个包免费维护”。

### 4.1 仓库结构（建议）

```
elyos/
  flake.nix              # 入口：锁定 nixpkgs、hyprland、home-manager 版本
  pkgs/                  # 一方包：ely-terminal, ely-office, elyd, ely-shell …
  modules/nixos/         # ely.ai, ely.desktop, ely.kernel, ely.skills 等选项
  modules/home/          # 用户层：Hyprland 配置、主题、快捷键
  skills/                # 系统内置 Skills
  hosts/                 # iso, vm, 你自己的机器
  installer/             # 图形安装器 + 首次开机向导
```

### 4.2 关键技术选择

| 事项 | 建议 | 说明 |
| --- | --- | --- |
| 基线分支 | nixos-unstable，每月冻结一次做发布 | Hyprland 和 AI 工具更新快，稳定分支会拖后腿 |
| 内核 | `linuxPackages_latest` 或 CachyOS 内核的 Nix 版本 | 新 NPU 驱动与 sched\_ext 都在新内核 |
| 桌面 | Hyprland 官方 flake + `programs.hyprland` | 配合 Hyprland 插件 API 做 AI 快捷入口、意图感知的工作区 |
| 桌面 shell | 用 GPUI + Ely 组件自研顶栏/启动器/通知中心（见 4.5） | 这是用户看到“AI 原生”的主要界面 |
| 用户配置 | home-manager | 把 dotfiles 也变成可回滚的配置 |
| 二进制缓存 | Cachix 或自建 attic | 否则用户安装时要本地编译 ELY 全家桶 |
| 构建与测试 | GitHub Actions + NixOS VM 测试框架 | 每次提交自动启动虚拟机，验证能进桌面、`elyd` 能响应 |
| 安装器 | 自研（GPUI + Ely 组件，见 4.7） | disko 负责自动分区，包括创建 `/ely` |
| 安全启动 | lanzaboote | 保护内核和 initrd 不被篡改 |

### 4.3 NixOS 做发行版的两个真实难点

- **普通用户不会写 Nix。** 需要一个图形化设置中心，把开关映射成 `ely.*` 选项。这里正好可以让 AI 帮忙：用户说“帮我装 Blender”，AI 生成配置差异、构建、展示差异、用户确认后切换，失败就回滚。**这可能是 ElyOS 最有说服力的产品点：AI 管理系统，而且永远不会把系统搞坏。**
- **非 Nix 二进制运行不了。** 需要默认启用 `programs.nix-ld`、Flatpak，以及 Distrobox 兆底。

### 4.4 ELY Terminal 与 ELY Office 如何纳入

三个仓库我已经看过（2026-11-28 的默认分支）。**它们和 ElyOS 的契合度很高：全是 Rust + GPUI、原生 Wayland，终端已有 shell integration 和给 Agent 用的控制接口，Office 已有 flake，组件库里已有 Agent 界面组件。** 集成工作量比初稿假设的小。

| 项目 | 技术栈 | 现状 | 对 ElyOS 的意义 |
| --- | --- | --- | --- |
| [ELY Terminal](https://github.com/ELY-Open-Source/ELYTerminal) 0.2.7 | Rust、GPUI（gpui-pre 0.3.8）、alacritty\_terminal 0.26，Wayland/X11 | zsh/bash/fish shell integration；`elyterminal ctl` 让脚本和 Agent 列出、读取、输入会话（回环端口 + token，需在设置里打开）；有 deb/AppImage，没有 Nix 包 | shell integration 和 ctl 就是现成的 elyd 接入点 |
| [ElyOffice](https://github.com/ELY-Open-Source/ElyOffice) 0.1.18 | Rust、GPUI（0.3.14）；7 个应用 + ElyAgent；文档引擎 LibreOfficeKit，PDF 用 MuPDF/Tesseract | 已有 `flake.nix`，但是把发布版 AppImage 包装成 Nix 包，不是源码构建；ElyAgent 内嵌你的 Kigi CLI | Nix 包阶段 0 就能直接用；Kigi 是 elyd 推理循环的现成候选 |
| [Ely-GPUI-Components](https://github.com/ELY-Open-Source/Ely-GPUI-Components) | Rust GPUI 组件库，MIT；含 ely-agent（工具调用、审批、计划、沙箱、记忆等组件）、ely-chat、ely-desktop | 已支持 `follow_omarchy` 跟随 Omarchy 主题 | ElyOS 的设置中心、AI 面板、权限审批弹窗都可以用它写 |

据此调整的集成做法：

1. **打包**：ELY Terminal 新增 `flake.nix`，用 crane 从源码构建（纯 Rust，难度低）。ElyOffice 阶段 0 直接作为 flake input 引用现有包；1.0 前改成源码构建，难点是 LibreOfficeKit，建议链接 nixpkgs 的 libreoffice，而不是自己编译。
2. **统一 GPUI 版本**：终端锁 gpui-pre 0.3.8，Office 锁 0.3.14，两者引用的组件库 commit 也不同。在发行版里统一到一套版本，可以减少体积，也只需修一次 bug。
3. **终端接入 elyd**：把现有 shell integration 的事件（目录、命令、退出码）转发给 elyd。ctl 另加一个 Unix socket 入口，由 elyd 统一授权，这样 Skills 调用终端时也走同一套权限和审计。
4. **Kigi 作为 elyd 的 Agent 核心**：elyd 用 Rust 写，以依赖嵌入 Kigi，复用它的提供商登录、模型配置和会话存储，不另写推理循环。ElyAgent 顺势成为 elyd 的图形前端。
5. **ElyOS 上 AI 可读取全部数据（你 2026-11-28 定）**：elyd 在后台索引邮件、文档、终端历史等全部本地数据，供记忆和意图服务使用。ElyOffice PRD 里“ElyAgent 不自动读取邮件或办公文档”这条只约束 ElyOffice 在其它系统上单独运行的情况；在 ElyOS 上由 elyd 负责读取，Office 本身不用改。全量读取之后，第 2 节的加密、审计、一键删除和第 3 节的防注入边界就是必需项，不再是可选项。
6. **桌面统一**：用 Ely 组件写 ely-shell 的设置中心和 AI 面板；把 `follow_omarchy` 的机制推广为跟随 ElyOS 系统主题，让 Hyprland 和所有 ELY 应用用同一套配色。
7. **可插拔**：三者在没有 elyd 的 macOS、Windows 和其它 Linux 上照常运行，elyd 只是增强。

可参考：[Hyprland 的 NixOS 安装文档](https://wiki.hypr.land/Nix/)、Omarchy（DHH 基于 Arch + Hyprland 的强主张配置，可借鉴“开箱即用”的产品思路）、nixos-generators（一份配置产出 ISO/VM/云镜像）。

### 4.5 全系统统一的 UI、UX 与图标

**做法是“一套设计令牌，生成到所有地方”。** 颜色、字体、圆角、间距、动效、声音都定义在一个 `ely-design` 包里，再由 Nix 在构建时生成各层需要的格式。改一处，整个系统一起变，而且和其它配置一样可回滚。Ely-GPUI-Components 就是这套设计系统的实现基础，它已有的 `follow_omarchy`（读取外部主题、实时跟随）改为跟随 ElyOS 系统主题即可。

| 层 | 内容 | 定制方式 | 能控制到的程度 |
| --- | --- | --- | --- |
| 开机与登录 | 引导菜单、开机动画、登录、锁屏 | systemd-boot/lanzaboote 主题、Plymouth、greetd + 自研登录界面、hyprlock | 完全 |
| 桌面外壳 | 顶栏、启动器、通知中心、AI 面板、设置中心、窗口动效 | 用 GPUI + Ely 组件自研；Hyprland 的边框、圆角、动画从令牌生成 | 完全 |
| ELY 应用 | Terminal、Office 全家桶 | 共用 Ely 组件和令牌 | 完全 |
| 第三方 GTK/Qt 应用 | 浏览器、文件选择器等 | 生成 GTK3/GTK4 样式表、Qt 的 Kvantum 主题；可参考 NixOS 的 Stylix 项目 | 部分：libadwaita 应用只能改配色，改不了布局 |
| 图标 | 应用、文件类型、系统状态图标 | 自研 freedesktop 图标主题 `ely-icons` | 完全，但工作量大，见下文 |
| 光标、字体、声音 | 光标主题、系统字体、提示音 | Hyprcursor 主题、fontconfig、freedesktop 声音主题 | 完全 |

**图标要分批做。** 一套完整的 Linux 图标主题常见有数千个名称，一次做完不现实。建议：先做 ELY 自家应用、桌面外壳和最常用的几百个系统与文件类型图标；缺的由主题的 `Inherits` 回退到一个风格接近的开源主题；然后按使用频率逐批替换。可以用 AI 生成初稿、人工统一线宽和网格，并用脚本检查尺寸和命名是否合规。

**桌面外壳用 GPUI 有一个待验证的前提。** 顶栏、通知等需要 Wayland 的 layer-shell 协议，我在组件库和终端仓库里没有找到相关支持。阶段 0 要先确认 gpui-pre 是否支持；不支持就自己补一个后端，或者暂时用 Quickshell 加从令牌生成的样式顺利过渡。

在各阶段的位置：

- **阶段 0**：定下设计令牌和图标规范（网格、线宽、配色），验证 GPUI layer-shell，Hyprland 和 ELY 应用先统一配色。
- **阶段 1～2**：自研桌面外壳与设置中心，第一批自家图标，GTK/Qt 主题生成。
- **阶段 3～4**：登录、开机、光标、声音；图标覆盖率持续提升，1.0 前常用场景不再看到回退图标。

### 4.6 产品定位带来的调整

你已经定了四件事（2026-11-28）：面向普通人（包括没用过 AI 的人）、全硬件支持（含 ARM）、允许接入云端 API、一个人做并以 MIT 开源。**这四条叠在一起，原来的 12 个月不够做到面向普通人的 1.0。我的建议是第 12 个月先出开发者预览版，第 18 个月左右出面向普通人的 1.0。** 路线图已按此调整。

**普通人用：“点一下就好”**

- 用户永远不接触 Nix、终端和配置文件。装软件、改设置、升级、回滚都是设置中心里的一个按钮，或者对 AI 说一句话。
- 首次开机向导只问必要的事：语言、网络、账户、AI 用什么（一键登录云端，或一键下载本地模型），然后用一个引导任务教会用户“跟电脑说话”。
- 系统自动在后台更新，开机失败自动回到上一代。这对普通人是 NixOS 最大的卖点：不会被更新搞坏。
- 应用商店：ElyOS 自家应用 + Flathub，用 Ely 组件做一个统一的图形商店。
- 可用性验收不靠自己感觉：每个阶段找 3 至 5 个没用过 Linux 和 AI 的人，看他们不看文档能否完成安装和 5 个常见任务。

**全硬件支持：分级支持，不分级会拖垮一个人**

| 级别 | 硬件 | 承诺 | 备注 |
| --- | --- | --- | --- |
| 一级 | x86\_64：Intel / AMD CPU，Intel / AMD / NVIDIA 显卡，Intel NPU、AMD Ryzen AI NPU | 每个版本实机测试，开箱即用 | NVIDIA 专有驱动在安装时自动检测并一键启用 |
| 二级 | aarch64：标准 UEFI 的 ARM 电脑和虚拟机、Apple Silicon（借助 Asahi Linux 的 NixOS 支持） | 自动构建和虚拟机测试，少量实机验证 | ARM 上的 NPU 驱动参差不齐，先用 CPU/GPU 或云端推理 |
| 三级 | 高通 Snapdragon X 笔记本、各类 ARM 开发板 | 能启动即可，社区贡献 | 上游内核支持仍在完善，不适合一个人全包 |

ELY 应用都要加 aarch64-linux 构建（目前 ElyOffice 的 flake 只有 x86\_64）。二进制缓存和 CI 都要同时覆盖 x86\_64 和 aarch64，GitHub Actions 的 ARM 运行器可以用。

**云端 API：本地和云端并存，用户看得见数据去哪里**

- 模型路由支持主流云端提供商和兼容 OpenAI 接口的服务，登录与密钥管理复用 Kigi。密钥存系统密钥环，不进 `/ely`。
- 因为 AI 可以读取全部数据，索引和向量化始终在本地做；只有一次具体的对话或任务需要时，才把相关的几条内容发给云端。
- 界面上始终显示这次用的是本地还是云端，审计日志记录发出了哪些内容。用户可以一键切换到“只用本地”。

**一个人 + MIT 开源：省下一切能省的**

- ElyOS 自己的代码（flake、模块、elyd、桌面外壳、图标）用 MIT。发行版里的第三方软件保留各自许可证，这不影响 ElyOS 自身用 MIT。NVIDIA 驱动等非自由软件作为可选项提供。
- 用户看得见的东西全部自研（见 4.7），只有内核、nixpkgs、浏览器引擎这类引擎级的东西复用上游。
- 沿用你在 Ely 组件库里已经在用的方式：由 AI 编程 Agent 写代码和测试、其它模型交叉审查、你只定目标和做发布决定。NixOS 的 VM 测试是这种模式的安全网。

### 4.7 系统内所有应用全部自研

**用户能看到、能点到的东西，全部用 Rust + GPUI + Ely 组件自研（2026-11-28 你定）。** 开发由最强的 AI 编程 Agent 承担，写代码不再是瓶颈。真正的瓶颈变成了两件事：你审查和做决定的时间，以及在真实硬件上测试的时间。所以自研范围放开，但自动化测试要先行：每个应用都要有 NixOS VM 测试和界面截图回归测试，Agent 提交的改动先过测试再到你面前。

很多组件已经有基础：Ely 组件库里有 ely-files、ely-editor、ely-settings、ely-onboarding、ely-media、ely-terminal 等 crate，ElyOffice 里有 ElyTree（Git）和 ElyMark（Markdown）。

| 自研组件 | 可复用的基础 | 底层仍用的现成东西 | 阶段 |
| --- | --- | --- | --- |
| 安装器（含分区、加密、硬件检测、显卡驱动一键启用） | ely-onboarding、ely-settings | disko、nixos-install | 0 做原型，2 可用，4 完善 |
| 首次开机向导 | ely-onboarding、ely-account | — | 1 |
| 桌面外壳：顶栏、启动器、通知中心、AI 面板 | ely-agent、ely-chat | Hyprland | 0～2 |
| 登录界面与锁屏 | ely-account | greetd、PAM | 2 |
| 设置中心（把所有 `ely.*` 选项变成开关） | ely-settings | NixOS 模块系统 | 1～3 |
| 文件浏览器 | ely-files，ELY Terminal 的 Files 面板 | GIO/udisks（挂载、回收站） | 1 |
| 文本 / 代码编辑器 | ely-editor、ElyMark | tree-sitter、LSP | 1～2 |
| 应用商店与系统更新 | ely-settings | Nix、Flatpak | 2～3 |
| 系统监视器、截图录屏、计算器、字体与电源管理等小工具 | ely-dashboard、ely-charts | PipeWire、xdg-desktop-portal | 2～3 |
| 图片查看器、音视频播放器 | ely-media | FFmpeg / GStreamer | 3 |
| 浏览器 | Ely 组件做界面 | 现成渲染引擎（如 Servo、WebKitGTK 或 Chromium Embedded） | 3～4 |

**只有引擎级的东西不自己重写：** Linux 内核、nixpkgs 的包、浏览器渲染引擎、音视频解码、LibreOffice 文档引擎。它们的问题不是代码量，而是兼容性和安全补丁需要年复一年跟进整个世界的网页、硬件和文件格式，重写反而会让普通用户遇到更多打不开、用不了的情况。这和 ElyOffice 现在“自研界面、复用 LibreOfficeKit 和 MuPDF”的做法一致。

## 5. 整体架构

&#91;embedded content: ElyOS 分层架构 · 4 层\]

从上往下读：所有应用和 Agent 只通过 elyd 的接口访问 AI 能力；elyd 独占 /ely 分区，读取只读的系统 Skills，并调用推理服务；内核在最底层提供硬件加速、资源调度和强制隔离。

## 6. 分阶段 Plan

**约 12 个月出开发者预览版、约 18 个月出面向普通人的 1.0，按“先能日用、再做核心、再做聪明、最后做到人人会用”的顺序。** 时间按你一个人全职、大量使用 AI 编程 Agent 估算。每个阶段结束时必须过一个关口，过不了就不进下一阶段。

&#91;embedded content: ElyOS 路线图 · 5 个阶段，4 个关口\]

关键排序理由：elyd 和 /ely 分区放在最前面，因为记忆、Skills、进化全都依赖它；自进化放在第三阶段，因为它需要前两阶段积累的真实使用数据才有东西可学。

### 第 1 个月逐周任务（阶段 0 前半；第 2 个月用于设计令牌、图标规范和 aarch64 构建）

1. **第 1 周**：建 `elyos` flake 仓库，从你现有 NixOS 配置拆出 `modules/` 和 `hosts/`；在虚拟机里跑通 Hyprland。
2. **第 2 周**：给 ELY Terminal 写源码构建的 Nix 包，ElyOffice 直接引用它现有的 flake，统一 GPUI 版本，并设为默认终端和文档应用。
3. **第 3 周**：加入 `services.ollama`（或 llama.cpp）和 GPU/NPU 驱动配置；用 disko 写好包含 `/ely` 的分区方案。
4. **第 4 周**：产出 ISO，配好 Cachix/attic 缓存和 GitHub Actions 的 VM 测试；在你自己的主力机上安装并开始日用。

### 阶段 1 起就要定下的三份规范

- `/ely` 数据格式规范（表结构、版本号、迁移方式），一旦有真实数据就很难改。
- `elyd` 接口规范（D-Bus/Varlink 接口 + MCP 工具清单），ELY 全家桶都依赖它。
- Skill 清单规范（`SKILL.md` + ElyOS 权限字段），决定生态是否能兼容外部 Skills。

## 7. 风险、待确认问题与参考资料

### 主要风险

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| 范围过大，单人做不完 | 高 | 严格按阶段做，每阶段都要有自己能日用的版本；内核不改源码 |
| 隐私与安全：系统记录一切是巨大的攻击面 | 高 | `/ely` 加密、敏感数据默认只走本地模型、按应用授权、全量审计、一键清除；防提示词注入污染记忆 |
| 自进化变笨或失控 | 中 | 每代必须过评估、可回滚；AI 不能改系统配置和自己的权限 |
| 本地硬件跑不动好模型 | 中 | 模型路由：小任务本地、难任务可选云端；敏感数据强制本地 |
| Nix 对普通用户门槛高 | 中 | 图形设置 + AI 代写配置；用户无需看到 Nix |
| 上游（Hyprland、nixpkgs）破坏性更新 | 中 | flake.lock 锁版本，VM 测试通过才发布 |

### 需要你确认的问题

- [x] 已定（2026-11-28）：ElyOS 上 AI 可读取全部数据，见 4.4。技术栈问题已由三个仓库回答。
- [ ] 已定：面向普通人，包括没用过 AI 的人，要点一下就好（见 4.6）
- [ ] 已定：全部硬件都要支持，包括 ARM（分级方案见 4.6）
- [ ] 已定：允许用户接入云端 API（见 4.6）
- [ ] 已定：一个人，MIT 开源（见 4.6）

### 参考资料

- [AIOS: LLM Agent Operating System（论文）](https://arxiv.org/html/2403.16971v5) · [GitHub](https://github.com/agiresearch/AIOS)
- [Windows Ignite 2025：Agentic OS 与 MCP](https://blogs.windows.com/windowsdeveloper/2025/11/18/ignite-2025-furthering-windows-as-the-premier-platform-for-developers-governed-by-security)
- [Linux 内核 sched\_ext 文档](https://docs.kernel.org/scheduler/sched-ext.html)
- [Linux 内核 amdxdna（Ryzen AI NPU）驱动文档](https://docs.kernel.org/7.2/accel/amdxdna/index.html)
- [Phoronix：Linux 7.2 的 AMDXDNA 更新](https://phoronix.com/news/linux-72-drm-misc-next-more-aie)
- [Hyprland Wiki：Nix](https://wiki.hypr.land/Nix/)

未标链接的项目（Landlock、lanzaboote、disko、impermanence、home-manager、Quickshell、MemGPT/Letta、Voyager、Omarchy）是我根据已有知识列出的，开工前建议逐一确认当前状态。
