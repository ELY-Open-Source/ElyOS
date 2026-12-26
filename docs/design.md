# ElyOS 桌面设计稿

本稿是 ElyOS 桌面 Shell 各界面的实现依据。实现任务（T5、T8–T18、T20）和文案任务（W1）以本稿为准；本稿与任务说明冲突时以任务说明为准，并回报 lead。

## 0. 约定

- **令牌引用**：正文里用反引号写的 `color.*`、`font.*`、`radius.*`、`space.*`、`border.*`、`shadow.*`、`blur.*`、`motion.*`、`opacity.*`、`size.*`、`sound.*` 都是 `design/tokens.json` 里的路径，实现时只能从令牌取值，不写字面量。
- **单位**：长度是逻辑像素（Hyprland 缩放前），时长是毫秒。颜色令牌都是不透明的 `#RRGGBB`；需要半透明时另取 `opacity.*`。这样 QML（`#AARRGGBB`）、Hyprland（`rgba(RRGGBBAA)`）、GTK（`rgba()`）、Plymouth（0–1 浮点）由各自的生成器拼接，不会把通道顺序弄错。
- **曲线**：`motion.curve.*` 是三次贝塞尔的 `[x1, y1, x2, y2]`。QML 用 `Easing.BezierSpline`，`easing.bezierCurve: [x1, y1, x2, y2, 1, 1]`；Hyprland 0.57.2 只读 Lua 配置（`hyprland.lua`），曲线写成 `hl.curve("<名>", { type = "bezier", points = { {x1, y1}, {x2, y2} } })`，动画写成 `hl.animation({ leaf = "<叶子>", enabled = true, speed = <毫秒 / 100>, bezier = "<名>" })`（`speed` 单位是 100 ms）。本稿所有 Hyprland 写法都核对自锁定的 nixos-26.11 里 `hyprland` 0.57.2 的源码（`example/hyprland.lua`、`src/config/`），不用旧版 hyprlang 关键字。
- **阴影**：`shadow.*` 是图层数组，每层 `{x, y, blur, opacity}`，颜色一律是 `color.shadow`。QML 用 `MultiEffect`（`shadowEnabled`）逐层叠加；做不到多层时只取最后一层。
- **来源标注**：〔Ely〕表示取自 Ely-GPUI-Components（MIT，提交 `a1de65bd82d12376ab25300c77c4ea781b12a608`）；〔ElyOS〕表示本稿原创。具体文件见 `design/tokens.json` 的 `meta.sources`。
- **文案**：本稿不写最终文案，界面上的字都以文案 key 表示（如 `launcher.empty`），清单见第 16 节，变量写作 `{名}`。图标名（如 `wifi_off`）是 Material Symbols 的字形名，不是文案。
- **基准**：用户要求（2026-12-08）“Our UI must based on https://github.com/caelestia-dots/shell. All the animation, UI, must be follow that.”，并确认“不抄它的代码，许可证继续用 MIT。外观和动画做到一致就行，用我们自己的实现。” 因此本稿的外观与动效以 caelestia shell 为准，默认与它一致，任何偏离在该节“ElyOS 的做法”里逐条写理由。
- **基准从哪里来（许可证边界）**：caelestia 是 GPL-3.0，ElyOS 是 MIT。本稿的基准只来自两处：(1) 在对照虚拟机里运行它并观察：截图、逐帧序列、在截图上量到的像素与帧时间；(2) 它公开的 README（shell 与 dots 两个仓库）和其中的配置项说明。没有打开它的任何源码文件（QML、C++、着色器、配置），不复制、不改写、不逐行翻译，也不使用它的任何素材（图片、图标、壁纸、字体文件、GIF）。观察不出的数值写成“观察值约 X”并注明量法；README 写明的写成“README：键 = 值”。
- **对照虚拟机与证据文件**：`node tools/reference.mjs --capture` 在 `reference/`（独立 flake，按 caelestia README 的 Nix 安装方式：shell flake 的 `with-cli` 包、caelestia CLI、dots 仓库的 `hypr/` 配置，Hyprland 0.57.2，nixos-unstable）里启动它，自动走一遍各界面，写到 `.cache/reference/<界面>/`（不入库）。静态截图是 `<界面>/<名>.png`（grim，含指针，1280 × 800）；逐帧序列是目录 `<界面>/<名>/`，里面是与上一帧不同的帧和 `index.json`（每一帧的时间、是否与上一帧不同、动作开始与结束的时刻、第一处与最后一处变化的时刻、帧间隔统计）；帧文件名由序号与从录制第一帧算起的毫秒数组成，每次采集都不同。录制用客体内的 wf-recorder 连续取帧（`-D`），只导出与上一帧不同的帧；首帧之后整段都没有变化时采集失败。`node tools/reference.mjs --capture --runs N` 把同一组场景采 N 次，每次新起一台虚拟机，写到 `.cache/reference/runs/<次>/`，并把各序列的动作开始与结束、第一处与最后一处变化的时刻按次汇总成 `.cache/reference/runs/summary.json`（每个时刻和首末变化之差的最小、中位、最大值）；汇总只读这些时刻，不看画面。证据只有两种：截图（固定名 `<界面>/<名>.png`）和整段序列（目录 `<界面>/<名>/` 连同其 `index.json`）。正文引用写成 `` `界面/名` ``，不引用序列里的单帧文件；要看序列里的某个状态时，正文写明那个状态的样子和它在序列里的大致时段（按 `index.json` 的帧时间），由读者在该时段的帧里找。时长写“第一处变化到最后一处变化”的帧时间差，精度受帧间隔限制（各序列的实际帧间隔见 `index.json` 的 `intervals`；本机软件渲染下中位数约 20–50 ms），所以时长都写成“约 X ms”。
- **量法**：尺寸在 1280 × 800、缩放 1 的截图上逐像素量（`颜色变化的第一个像素` 到 `最后一个像素`），颜色是截图上的 sRGB 值。caelestia 的颜色来自它的默认配色方案（dots 安装时执行 `caelestia scheme set -n caelestia`），ElyOS 不取这些颜色值，只取“哪个元素用哪个角色”（1.2）。

## 1. 设计语言

### 1.1 理念：安静的外壳，看得见的 AI

1. **形态跟随 caelestia：一圈边框，面板是边框长出来的抽屉。** 屏幕四周是一圈不透明的边框（2.8），上边加宽成顶栏（第 7 节；caelestia 是左侧竖栏，D22 改到上沿）；桌面和窗口在边框围出的圆角矩形里。所有面板都是从某一段边框“鼓出来”的抽屉：与边框同色、无描边，和边框相接处是内凹圆角，展开、收回都是这块形状在长大、缩回，而不是一张浮在桌面上的卡片飞进飞出。
2. **AI 是唯一有“AI 色”的东西。** 青绿 `color.ai.local` 代表“在本机算”，雪青 `color.ai.cloud` 代表“发到云端”，只用于 AI：AI 入口、模式标识、AI 面板，以及壁纸和开机动画里的两团光。caelestia 用主色（Material 3 的 primary）标“选中、打开、当前”的地方，ElyOS 在这些地方用 `color.focus`（1.2 的角色映射），不挪用 AI 两色。
3. **颜色从不单独表意。** 本地/云端标识永远是“颜色 + 图标 + 文字”三者一起出现（图标 `memory` / `cloud`，文字 `common.ai.mode.local` / `common.ai.mode.cloud`），色弱用户和截图测试都能读出模式。
4. **从哪里来，回哪里去。** 每个抽屉都从唤起它的那段边框（或顶栏上的那个图标下）长出，关闭时缩回原处；动效带一点过冲再回稳（1.8）。
5. **一个标志贯穿开机到桌面。** ElyOS 标志（1.10）在开机动画、登录界面、顶栏左端（caelestia 放发行版标志的位置）、启动器“问 AI”一行里是同一个图形，开机到登录之间它不消失、只移动（2.6）。

### 1.2 配色（深色，默认且唯一）

| 令牌 | 值 | 用途 | 来源 |
| --- | --- | --- | --- |
| `color.bg` | #252525 | 边框、顶栏、所有抽屉的底色（1.2 下表）；窗口背景（GTK/Qt） | 〔Ely〕dark.bg |
| `color.surface` | #2c2c2c | 面板、气泡、卡片底色 | 〔Ely〕dark.surface |
| `color.sunken` | #202020 | 输入框、滑块轨道、代码块 | 〔Ely〕dark.sunken |
| `color.overlay` | #323232 | 面板内的浮起层（菜单、下拉） | 〔Ely〕dark.overlay |
| `color.hover` / `color.active` | #383838 / #3f3f3f | 悬停、按下、启动器选中行 | 〔Ely〕 |
| `color.border` / `color.borderStrong` | #3f3f3f / #555555 | 分隔线、面板描边、非活动窗口边框 / 输入框描边 | 〔Ely〕 |
| `color.fg` / `color.fgMuted` / `color.fgSubtle` / `color.fgDisabled` | #f3f1f0 / #c4c2c0 / #acaaa8 / #5c5a58 | 正文 / 次要文字 / 说明与时间 / 禁用 | 〔Ely〕 |
| `color.onAccent` | #252525 | 外壳与 GTK/Qt 主按钮及选中态上的文字/图标色（底色取 `color.focus`，见下表与第 14 节） | 〔Ely〕 |
| `color.focus` | #69a1e8 | caelestia 的 primary 角色：当前工作区、开关打开态、滑块已填充段、主按钮、日历今天、当前标签、键盘焦点环、活动窗口边框（1.2 下表） | 〔Ely〕dark.focus |
| `color.link` | #7eb1f3 | AI 回复与 Qt 调色板里的链接 | 〔Ely〕 |
| `color.success` / `color.warning` / `color.danger` | #6bbc89 / #e8b45e / #e5756e | 状态色；`color.danger` 用于错误文案、紧急通知图标底 | 〔Ely〕 |
| `color.dangerSubtle` | #3a1d1b | 错误条浅底 | 〔Ely〕 |
| `color.shadow` / `color.scrim` | #000000 | 阴影色 / 遮罩色 | 〔Ely〕 |
| `color.tooltipBg` / `color.tooltipFg` | #4a4a4a / #f3f1f0 | 工具提示 | 〔Ely〕 |
| `color.ai.local` / `color.ai.localSubtle` | #4eb9ad / #173230 | 本地模式标识 / 其浅底 | 〔Ely〕dark.chart[1] Teal；浅底〔ElyOS〕 |
| `color.ai.cloud` / `color.ai.cloudSubtle` | #a998dd / #2a2640 | 云端模式标识 / 其浅底 | 〔Ely〕dark.chart[4] Violet；浅底〔ElyOS〕 |
| `color.wallpaper.base` | #141312 | 壁纸底色、开机动画背景、登录界面首帧背景 | 〔ElyOS〕 |
| `color.wallpaper.glowLocal` / `color.wallpaper.glowCloud` / `color.wallpaper.ring` | 同 AI 两色 / #f3f1f0 | 壁纸与开机动画的光团、细环 | 〔ElyOS〕 |

对比度（在 `color.surface` 上）：`color.fg` 12.4:1，`color.fgSubtle` 6.0:1，`color.ai.local` 5.9:1，`color.ai.cloud` 5.5:1；`color.onAccent` 在 `color.focus` 上 5.7:1；都过 WCAG AA（4.5:1）。`color.fgDisabled` 只用于禁用态，不承载必须读懂的信息。

**caelestia 的颜色角色 → ElyOS 令牌**。caelestia 的界面按 Material 3 的颜色角色上色（它的配色方案可换，README 的 `>scheme`、`>variant` 动作）。ElyOS 不取它的颜色值，只取“哪个元素用哪个角色”，再把角色映射到 ElyOS 令牌。下表左列是在默认方案截图上量到的代表值（只为说明角色，不进令牌）：

| caelestia 上的元素（证据） | 量到的颜色 | 角色 | ElyOS 令牌 |
| --- | --- | --- | --- |
| 边框、侧栏、所有抽屉的底（`background/desktop-empty`、`launcher/apps`） | #0a0f0f | 最底层表面 | `color.bg`，不透明（README：`appearance.transparency.enabled = false`） |
| 抽屉里的卡片、侧栏上的胶囊（工作区、状态图标）（`dashboard/tab-dashboard-static`、`bar/static-one-window`） | #131b1a | 容器表面 | `color.surface` |
| 启动器选中行、悬停行（`launcher/actions`） | 比容器表面亮一级 | 容器表面高一级 / 悬停层 | `color.active`（选中）、`color.hover`（悬停） |
| 输入框（启动器搜索、锁屏密码）（`launcher/apps`、`lock/locked`） | 容器表面 | 输入框底 | `color.sunken` |
| 当前工作区底、开关打开、日历今天、进度环、主按钮（`bar/static-one-window`、`notifications/history`） | #9bd0cc | primary | `color.focus` |
| primary 上的字与图形（当前工作区里的花形） | #0d4946 | onPrimary | `color.onAccent` |
| 关闭态快捷开关、头像底等浅一级强调（`utilities/panel`） | 深青 | primaryContainer / secondaryContainer | 新增 `color.focusSubtle`（14 节） |
| 正文 / 次要文字 | 近白 / 灰 | onSurface / onSurfaceVariant | `color.fg` / `color.fgMuted`；说明与时间 `color.fgSubtle` |
| 分隔线（侧边栏通知区与工具区之间） | 灰 | outlineVariant | `color.border` |
| 电源图标、错误文字、紧急通知图标（`bar/static-one-window`、`lock/after-wrong`） | #fa746f | error | `color.danger` |
| 错误类提示框（`utilities/toasts` 里的 error） | 深红底 | errorContainer | `color.dangerSubtle`；字 `color.fg` |
| 锁屏背后压暗、模糊的壁纸（`lock/locked`） | — | scrim | `color.scrim` × `opacity.layer.lockScrim` |
| 活动窗口边框、窗口光晕（`windows/one-window`） | primary | primary | `color.focus` |

### 1.3 不做浅色

只做深色。理由：

- 壁纸是 QML 绘制的深色生成图，AI 两色光团在深底上才成立；浅色要另做一套壁纸。
- 每多一套配色，T5、T18 的令牌断言和所有截图都要翻倍，而 PRD 和任务都没有要求浅色。
- 将来要做时，Ely 组件库已有 `Palette::light` 可作取值来源；本次不为它留任何开关或分支。

### 1.4 字体

| 令牌 | 值 | 用途 |
| --- | --- | --- |
| `font.family.sans` | Inter | 拉丁字母与数字；时钟、百分比等数字一律用它（开 `tnum` 等宽数字） 〔Ely〕。用户可用 `ely.desktop.font` 换成 Noto Sans CJK SC 或 LXGW WenKai（第 8 节“设置”，T84c） |
| `font.family.cjk` | Noto Sans CJK SC | 中文；fontconfig 把它设为 `sansSerif` 的第二项，QML 只写 `font.family.sans`，中文字形由 fontconfig 回退得到 〔ElyOS〕 |
| `font.family.mono` | JetBrains Mono | AI 回复里的代码 〔Ely〕 |
| `font.family.icon` | Material Symbols Rounded | 外壳里的所有图标；可变轴 `FILL` 0/1 区分未选中/选中，`wght` 固定 400 〔ElyOS〕 |

字号阶梯取自 Ely（`font.size.xs` 11 到 `font.size.xxl` 24），另加外壳专用的 `font.size.title`（22）、`font.size.headline`（28）、`font.size.hero`（72）与 `font.size.lockHour`（160，锁屏和登录界面的大时钟）。外壳正文用 `font.size.md`（14），因为中文在 13 px 下笔画过密；次要信息与时间戳用 `font.size.sm`，顶栏 AI 模式标签用 `font.size.xs`。

字重：`font.weight.regular` 正文，`font.weight.medium` 标题、大时钟与按钮，`font.weight.semibold` 只用于面板标题与日历周末/今日强调。行高：单行控件 `font.lineHeight.tight`，多行正文（通知正文、AI 回复）`font.lineHeight.normal`。

**caelestia 的字体角色 → ElyOS 令牌**（字族沿用 ElyOS，字号按角色对齐 caelestia）。README 的 `appearance.font` 给出四组文字角色和图标尺寸：headline（GoogleSansFlex，32 / 28 / 24，字重 500）、title（22 / 16 / 14，500）、body（16 / 14 / 12，400）、label（14 / 12 / 11，500 / 500 / 400）、mono（CaskaydiaCove NF）、clock 与 workspaces（Rubik）、icon（Material Symbols Rounded，36 / 24 / 18 / 15）。映射：

| caelestia 角色 | ElyOS |
| --- | --- |
| GoogleSansFlex（headline / title / body / label） | `font.family.sans`（Inter，中文回退 `font.family.cjk`） |
| Rubik（时钟、工作区数字） | `font.family.sans` + `tnum` 等宽数字 |
| CaskaydiaCove NF（mono） | `font.family.mono` |
| Material Symbols Rounded | `font.family.icon`（同一字体） |
| headline 32 / 28 / 24 | （32 未使用，T38 删除原 `font.size.display`）/ 新增 `font.size.headline`（28）/ `font.size.xxl`（24） |
| title 22 / 16 / 14 | 新增 `font.size.title`（22）/ `font.size.lg` / `font.size.md`，字重 `font.weight.medium` |
| body 16 / 14 / 12 | `font.size.lg` / `font.size.md` / `font.size.sm`，`font.weight.regular` |
| label 14 / 12 / 11 | `font.size.md` / `font.size.sm` / `font.size.xs` |
| icon 36 / 24 / 18 / 15 | `size.icon.xl` / `size.icon.lg` / `size.icon.md` / `size.icon.sm`，取值改为 36 / 24 / 18 / 15（14 节） |

偏离：字族不用 GoogleSansFlex 与 Rubik，理由是用户要求“颜色与字体沿用 ElyOS 令牌”，且 Inter + Noto Sans CJK SC 已经覆盖中文；锁屏大时钟在 caelestia 上是窄高的字形（`lock/locked`），ElyOS 用 Inter 的 `font.weight.medium`，不追求同样的窄高比例。

### 1.5 圆角

阶梯取自 Ely：`radius.sm` 4（小标签、进度条端）、`radius.md` 6（小按钮）、`radius.lg` 8（气泡里的图片）、`radius.xl` 12（Hyprland 窗口圆角，2.9）；外壳加两级：`radius.xxl` 16（抽屉里的卡片、启动器行）、`radius.full`（胶囊：工作区胶囊、输入框、开关、OSD 滑条）。

caelestia 的圆角（观察）：边框内圈和抽屉外角都是 25（README：`border.rounding = 25`；量法：边框内角处距内边 5 px 的竖线上，边框色一直延续到内边下 10 px，与半径 25 的圆一致，`background/desktop-empty`）；抽屉与边框相接处的内凹圆角也是 25；抽屉里的卡片圆角约 16–20（`dashboard/tab-dashboard-static`）；启动器行、通知条目约 12–16；输入框、侧栏胶囊、快捷开关为全圆角；窗口圆角约 12（`windows/one-window`：窗口上边在 y = 30，左边在 x = 80，圆弧在 y = 42 处回到 x = 80）。ElyOS 新增 `radius.frame` = 25（边框内圈、抽屉外角与内凹角），卡片用 `radius.xxl`，窗口仍用 `radius.xl`。

### 1.6 间距

4 px 网格，取 Ely 控件内边距 8/12/16 与窗口外边距 24 的规律：`space.xxs` 2、`space.xs` 4、`space.sm` 8、`space.md` 12、`space.lg` 16、`space.xl` 24、`space.xxxl` 48。

- 抽屉贴着边框，不留距离（2.8）。
- 组内条目之间：`space.sm`。
- Hyprland（`hl.config({ general = { ... } })`）：`general.gaps_in` = 新增 `size.window.gapsIn`（5），`general.gaps_out` = 新增 `size.window.gapsOut`（20），`general.border_size` = `border.width.window`（改为 1）。依据（`windows/two-windows`、`windows/one-window`）：边框内边（x = 60、y = 10）到窗口边框 20 px；两个并排窗口的边框之间 10 px（每侧 5）；活动窗口边框 1 px。
- 抽屉内边距：caelestia 的抽屉内边距约 16（`launcher/apps`：抽屉左边 x = 349，行底色左边 x = 365），卡片之间约 12–16，卡片内边距约 16。ElyOS 取 `space.lg`（抽屉内边距、卡片内边距）与 `space.md`（卡片间距）。

### 1.7 层级与阴影

**caelestia 的表现**（`border/all-panels`、`background/desktop-empty`、`lock/locked`）：

- 边框、顶栏和所有抽屉是同一种不透明的底色（README：`appearance.transparency.enabled = false`），没有描边，抽屉之间、抽屉与边框之间看不出接缝；同时打开多个抽屉（Super + K，`border/all-panels`）时，它们各自从自己那段边框长出，后打开的盖住先打开的。
- 阴影只在“边框围出的圆角矩形”的内侧：边框内边向桌面投一圈柔和的暗边。量法：`background/wallpaper-2` 第 300 行，壁纸底色 #1e1e2e，从边框内边 x = 60 起依次是 #151520、#191926、#1a1a28……到 x ≈ 71 回到 #1e1e2e；第 640 列从 y = 10 到 y ≈ 20 同样。即内边处约暗 30%，约 12 px 内淡到 0。抽屉伸进桌面区域后，暗边沿着抽屉外轮廓走（`dashboard/tab-dashboard-static`）。
- 遮罩只有锁屏一处：锁屏把壁纸模糊并压暗（`lock/locked`：`background/wallpaper-2` 上宽约 30 px 的斜条纹在锁屏后完全糊成渐变）。启动器、会话菜单打开时桌面不压暗（`launcher/apps`、`session/menu`）。

**ElyOS 的做法**（与它一致）：

| 模块 | layer-shell 层 | namespace | 键盘 | 独占区 | 阴影 | 底色与透明度 |
| --- | --- | --- | --- | --- | --- | --- |
| background | Background | `ely-background` | 无 | 无 | 无 | 不透明 |
| bar（含边框，2.8） | Top | `ely-bar` | 无 | 上 `size.bar.height`，左、右、下各 `size.frame.thickness` | `shadow.frame`，投向桌面内侧 | `color.bg`，不透明 |
| control-center | Top | `ely-control-center` | 按需 | 无 | `shadow.frame`（沿抽屉外轮廓） | `color.bg`，不透明 |
| ai-panel | 无自己的层：显示在 bar 的小窗 `ely-bar-popout`（Top）里，钉住时独占键盘（第 11 节） | — | — | — | 同上 | `color.bg`，不透明 |
| notifications | Overlay | `ely-notifications` | 无 | 无 | 同上 | `color.bg`，不透明 |
| launcher | Overlay | `ely-launcher` | 独占 | 无 | 同上 | `color.bg`，不透明；无遮罩 |
| osd | Overlay | `ely-osd` | 无 | 无 | 同上 | `color.bg`，不透明 |
| session | 无自己的层：显示在 bar 的小窗 `ely-bar-popout`（Top）里，钉住时独占键盘（第 13 节） | — | — | — | 同上 | `color.bg`，不透明；无遮罩 |
| lock | ext-session-lock 表面 | （无 layer，Hyprland 里显示为锁屏表面） | 独占 | — | 大卡 `shadow.modal` | 自绘壁纸经 `blur.lock` 模糊 + `color.scrim` × `opacity.layer.lockScrim`；大卡 `color.bg` 不透明 |
| greeter | Overlay（登录用的独立 Hyprland 里） | `ely-greeter` | 独占 | 无 | 大卡 `shadow.modal` | 同锁屏 |

- 新增令牌（14 节）：`shadow.frame` = `[{x: 0, y: 0, blur: 12, opacity: 0.3}]`（观察值，量法见上）；`blur.lock`（锁屏与登录界面壁纸的模糊半径，观察值约 64：在 1280 × 800 上把宽约 30 px 的条纹完全抹平所需的量级，由实现任务在虚拟机里对照 `lock/locked` 截图验收）。
- 抽屉不再半透明，所以删除原来的模糊图层规则 `ely-blur`；`blur.size`、`blur.passes`、`blur.ignoreAlpha` 不再使用（14 节）。保留一条图层规则：不让 Hyprland 再给外壳图层做进出场动画（进出场由 QML 按本稿自己做，避免叠两层）：`hl.layer_rule({ name = "ely-no-anim", match = { namespace = "^ely-.+$" }, no_anim = true })`。
  - Hyprland 0.57.2 的图层规则写法是 `hl.layer_rule({ name = ..., match = { namespace = <正则> }, <效果> = <值> })`。namespace 正则是**整串匹配**：锁定版本 `src/desktop/rule/matchEngine/RegexMatchEngine.cpp` 的 `CRegexMatchEngine::match` 用 `re2::RE2::FullMatch`，所以正则必须覆盖整个名字（`^ely-` 匹配不到 `ely-bar`，要写 `^ely-.+$`）。
  - 写法来源：`hl.layer_rule` 与 `match.namespace` 见锁定版本 `example/hyprland.lua`；效果名 `no_anim` 见 `src/config/lua/bindings/LuaBindingsConfigRules.cpp`。
- 抽屉不加描边：同色、不透明、与边框相连，边缘由 `shadow.frame` 和桌面的明暗差分出来。
- 抽屉里的卡片（媒体卡、日历、通知条目）不加阴影，用 `color.surface` 底区分（1.2 的角色映射）。
- 多个抽屉重叠时，后打开的在上（同层 layer-shell 表面按创建先后叠放）；锁屏在一切之上。

### 1.8 动效原则

**caelestia 的表现**。采集：`node tools/reference.mjs --capture --runs 5`，5 次，每次新起一台对照虚拟机走完全部场景，各自写到 `.cache/reference/runs/<次>/`；各序列的动作开始与结束、第一处与最后一处变化的时刻按次汇总在 `.cache/reference/runs/summary.json`。第一处到最后一处变化的时长不能直接当动效时长：它包含抽屉内容自己的变化（例如 `dashboard/open-ipc` 是 1320–1826 ms，里面有媒体卡的动图），所以下表按抽屉外沿量。

量法（用 `index.json` 与帧即可复算）：
- 外沿：在表中“取样”一栏的那一行（`row y`）或那一列（`col x`）上，从搜索起点像素向搜索终点像素逐个看，与抽屉填充色（caelestia 是 #0a0f0f）各分量差都 ≤ 2 的最远像素。只解码 `changed` 为真的帧，其余帧沿用前一张变化帧的外沿。
- 基准取样帧：读起点位置的那一帧，它的外沿就是“起点”。一般是第 0 帧；`notifications/toast-expire` 是外沿第一次为 y 91 的帧（指针离开前弹窗还被悬停）；锁屏大卡展开是外沿第一次越出方块（x > 845）的前一帧（方块此前还在转正，外沿在动）。
- 计时起点帧：基准取样帧之后，外沿离开起点超过 T 像素的第一帧（T 为 5；启动器为 10：它收回前外沿还随列表高度微动约 6 px）。表中所有时刻都从这一帧算起，精度受一个帧间隔限制（多为 10–30 ms）。锁屏大卡展开时，方块到大卡之间没有中间帧，计时起点帧就是外沿第一次越出 x 845 的帧（例如第 5 次：基准取样帧 1077.8 ms、x 806，计时起点帧 1102.5 ms）。
- 终点：最后一帧的外沿；锁屏大卡收回（`lock/unlock`）取锁屏表面消失前最后一帧的外沿。行程 = |终点 − 起点|，逐次取该次自己的值。
- t50：外沿第一次到达或越过起点与终点中点的帧。计时起点帧本身就已过中点时记 0。
- 首次越过终点：外沿第一次到达或越过终点的帧。
- 停稳：外沿落入终点 ±1 px 并且此后不再离开的第一帧。过冲只有 1–2 px 的小抽屉（OSD、会话菜单）会在越过终点之前就落入 ±1 px，所以停稳可以早于首次越过终点。
- 过冲：外沿越过终点的最大像素数；收回时越过的是边框内沿。比例 = 该次过冲 / 该次行程。
- 中段：从计时起点帧到首次越过终点的帧之间，外沿严格介于起点与终点之间的不同位置数。表中未排除的各次都至少 2 个。
- 排除卡顿：某次的帧间隔中位数大于上限，或从计时起点帧到停稳（或首次越过终点，取较晚的）之间有大于 100 ms 的帧间隔，这一次不计入，对每一项都这样执行。上限 40 ms，只用于 caelestia 的对照采集（本表）；ElyOS 自己的录制不用这一条，按规则 6 的“有效次数”逐个帧间隔判定（上限 20 ms，理由见规则 6 后的验证）。本表被排除的次数写在“次数”一栏的括号里。
- 时刻写作“范围 / 中位数”，单位 ms，舍入到整数；过冲单位 px。比较用的原始端点见规则 6。

| 动作（证据） | 取样，起点 → 终点（最远） | 次数 | t50 | 首次越过终点 | 停稳 | 过冲（比例） | 形态 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| dashboard 展开（`dashboard/open-ipc`） | 下沿，`col 640` 自 y 0 向 y 700 找，9 → 556（566–569） | 5 | 0–70 / 42 | 145–177 / 161 | 351–421 / 391 | 10–13 / 12（1.83–2.38%） | 前段冲过终点，再慢慢回落 |
| dashboard 收回（`dashboard/close-leave`；`dashboard/close-ipc`） | 同上，556 → 9（3–6） | 5；3（排除 2） | 70–128 / 91；71–141 / 91 | 233–327 / 256；240–310 / 249 | 398–532 / 482；424–482 / 431 | 3–6 / 4；4–6 / 4 | 一开始就快、逐渐减速；越过边框内沿再弹回 |
| 启动器展开（`launcher/open-super`；`launcher/open-ipc`） | 上沿，`col 640` 自 y 799 向 y 100 找，790 → 387（378–379） | 5；3（排除 2） | 28–55 / 28；28–111 / 57 | 137–166 / 159；137–187 / 169 | 355–378 / 372；372–411 / 391 | 8–9 / 9（1.99–2.23%）；同 | 同 dashboard 展开 |
| 启动器收回（`launcher/close-escape`；`launcher/close-ipc`） | 同上，383–388 → 790（792–793） | 4（排除 1）；5 | 0–79 / 62；0–89 / 60 | 173–224 / 204；154–241 / 214 | 347–389 / 351；263–402 / 357 | 2–3 / 2.5；2–3 / 3 | 同 dashboard 收回 |
| 侧边栏展开 / 收回（`sidebar/open`、`sidebar/close`） | 左沿，`row 400` 自 x 1279 向 x 500 找，1270 ↔ 840（835–836 / 1274–1275） | 5；4（排除 1） | 61–94 / 67；38–106 / 84 | 208–280 / 270；145–325 / 199 | 381–506 / 460；308–464 / 370 | 4–5 / 4（0.93–1.16%）；4–5 / 4 | 同上 |
| utilities 展开 / 收回（`utilities/open`、`utilities/close`） | 上沿，`col 1000` 自 y 799 向 y 100 找，790 ↔ 233–234（216–219 / 792–793） | 4（排除 1）；5 | 34–75 / 52；44–135 / 102 | 152–215 / 191；213–282 / 268 | 429–562 / 474；351–399 / 385 | 15–17 / 16（2.69–3.06%）；2–3 / 2 | 同上 |
| 会话菜单展开 / 收回（`session/open-ctrl-alt-delete`、`session/close-escape`） | 左沿，`row 400` 自 x 1279 向 x 900 找，1270 ↔ 1167（1165–1166 / 1272–1273） | 5；4（排除 1） | 0–48 / 29；81–98 / 88 | 152–181 / 162；173–202 / 179 | 89–270 / 260；205–235 / 218 | 1–2 / 2（0.97–1.94%）；2–3 / 2 | 同上 |
| OSD 展开 / 收回（`osd/open-ipc`、`osd/close-ipc`） | 左沿，`row 400` 自 x 1279 向 x 1100 找，1270 ↔ 1219（1218 / 1270） | 5；5 | 59–97 / 82；47–115 / 76 | 163–228 / 192；149–235 / 182 | 143–195 / 153；125–198 / 161 | 1 / 1（1.96%）；0 / 0 | 同上；收回越过的部分落在边框里，看不到 |
| 通知弹出 / 收起（`notifications/toast-in`、`notifications/toast-expire`） | 下沿，`col 1100` 自 y 0 向 y 300 找，9 ↔ 91（93 / 9） | 4（排除 1）；3（排除 1，另一次录制开始时弹窗已不在） | 0–123 / 41；0–58 / 35 | 129–220 / 143；164–242 / 196 | 316–356 / 328；164–242 / 196 | 2 / 2（2.44%）；0 / 0 | 同上 |
| 侧栏弹出小窗（`bar/hover-active-window`） | 右沿，`row 380` 自 x 0 向 x 700 找，59 → 490（506–507） | 5 | 0–76 / 0 | 49–156 / 73 | 295–417 / 303 | 16–17 / 17（3.71–3.94%） | 很快越过终点，再回落 |
| 小窗在侧栏项之间切换（`bar/hover-switch-to-tray`；`bar/hover-switch-to-clock`） | 没有单一外沿：相邻两帧之间变化超过 1 万像素的第一帧到最后一帧 | 5；5 | — | — | 359–556 / 498；147–188 / 162 | — | 位置与大小一起变形，小幅过冲 |
| dashboard 切换标签（`dashboard/tab-media`；`tab-performance`；`tab-weather`；`tab-dashboard`） | 下沿，`col 640` 自 y 0 向 y 700 找，556 → 430 → 498 → 677 → 556（宽度同时变化：媒体页左沿 149；性能页 169；天气页 229） | 4（排除 1）；4（排除 1）；5；5 | 99–188 / 137；46–87 / 71；50–129 / 79；0–113 / 78 | 265–361 / 339；163–200 / 196；196–321 / 254；149–303 / 271 | 214–361 / 339；143–200 / 196；233–289 / 275；124–286 / 248 | 1 / 1；1 / 1；0–2 / 1；1 / 1 | 减速，无明显过冲 |
| 壁纸切换（`background/wallpaper-change`） | 第一处到最后一处变化（`summary.json`） | 3（排除 2） | — | — | 408–464 / 446 | — | 新旧壁纸交叉淡变，伴随轻微缩放 |
| 锁屏大卡展开（`lock/lock-super-l`，第 5 节） | 右沿，`row 400` 自 x 640 向 x 1279 找，806–845 → 1136（1141–1142）；行程 291、298、330 | 3（排除 2） | 48–66 / 53 | 174–263 / 189 | 369–478 / 385 | 5–6 / 5（1.68–1.82%：5/291、5/298、6/330） | 前快后慢，过冲后回落 |
| 锁屏大卡收回（`lock/unlock`，第 5 节） | 同上，1136 → 784–790 | 4（排除 1） | 48–191 / 64 | 169–246 / 190 | 同首次越过终点（随后锁屏表面消失） | 0 / 0 | 单调缩回方块 |

逐帧拟合（记录）：对表中各抽屉的展开序列（dashboard、启动器两种、侧边栏、utilities、会话菜单、OSD、通知弹出）与收回序列（dashboard 两种、启动器两种、侧边栏、utilities、会话菜单、OSD、通知收起）各拟合一条三次贝塞尔和一个时长，排除卡顿的次数同上。进度 = (外沿 − 起点) / (终点 − 起点)；时间 = (帧时刻 − t₀) / 时长，t₀ 每一次单独取，在“起点前一帧 − 40 ms”到“起点帧”之间按 1 ms 取使该次误差平方和最小的值；每一次取从起点前 3 帧到停稳后 150 ms 的帧；目标是所有次、所有这些帧的误差平方和最小（坐标下降，步长逐次减半）。结果：

- 展开：`[0.39, 0.98, 0.19, 1.08]`、436 ms，均方根误差 0.045。36 次中每一次的最大逐帧偏差：dashboard 0.06–0.16，启动器 0.11–0.21，侧边栏 0.16–0.21，utilities 0.09–0.19，会话菜单 0.08–0.13，OSD 0.05–0.12，通知弹出 0.12–0.32；在 0.08 以内的 2 次。
- 收回：`[0.45, 0.32, 0.56, 0.92]`、228 ms，均方根误差 0.040。38 次的最大逐帧偏差：dashboard 0.06–0.18，启动器 0.04–0.23，侧边栏 0.11–0.23，utilities 0.13–0.21，会话菜单 0.09–0.11，OSD 0.07–0.14，通知收起 0.10–0.29；在 0.08 以内的 9 次。
- 侧栏弹出小窗对上面的展开曲线最大偏差 0.25–0.40；单独拟合是 `[1, −0.16, 0, 0.8]`、123 ms，最大偏差 0.04–0.19，但这条曲线不过冲，对不上小窗 16–17 px 的过冲。
- 结论：单条曲线的逐帧偏差超过 0.08；按抽屉分组也不行：只拿某一抽屉的某一次单独拟合，也有超过 0.08 的（例如侧边栏展开第 1 次，0.105）。原因在时刻：展开前段外沿走得最快，帧时刻差一个帧间隔，进度就差出 0.1 上下；这些录制的帧时刻是录屏程序取到画面的时刻，渲染在软件里完成、帧间隔不均。所以验收（规则 6）不按逐帧进度比，改按上表的 t50、首次越过终点、停稳、过冲比。

选值（启发式搜索，文档给的是结果，不是唯一最优）：
- 推算：令牌曲线 `[x1, y1, x2, y2]` 在参数 u = 0, 1/4000, …, 1 共 4001 处求值，时刻 = x(u) × 时长，进度 = y(u)，外沿 = 起点 + 进度 × 行程。行程取 caelestia 该序列各次的中位数（大卡取 ElyOS 自己的：(`size.lock.cardWidthRatio` × 1280 − `size.lock.seed`) / 2 = 349 px）；计时起点是进度 × 行程第一次超过 T 的时刻，t50、首次越过终点、停稳按上面的定义取；过冲比例是曲线最大进度 − 1，与行程无关。收回在曲线结束后加规则 1 的回弹：过冲记为 `motion.distance.nudge`（4 px），停稳记为回弹结束，即曲线结束后 `motion.duration.fast`（120 ms）。
- 目标函数：对每个参与比较的序列求 ((t50 − 该序列中位数) / 50 ms)² + ((首次越过终点 − 中位数) / 50 ms)² + ((停稳 − 中位数) / 50 ms)² + ((过冲比例 − 中位数) / 0.5%)²（收回不含最后一项），全部相加；任一项落在比较范围外（共用令牌：本组并集；专用令牌：自己的范围；都用原始值）加 1000。
- 约束：0 ≤ x1、x2 ≤ 1；y1 ≥ x1（前快后慢，各序列形态都如此）；x(u) 单调；时长 ≥ 60 ms。
- 搜索：300 个起点，由伪随机数 mulberry32（种子 1）依次取 x1 ∈ [0, 1)、y1 ∈ [0, 2)、x2 ∈ [0, 1)、y2 ∈ [0.7, 1.3)、时长 ∈ [100, 700) ms。每个起点做 60 轮坐标下降：每轮依次对 x1、y1、x2、y2、时长试 −步长与 +步长，变好就接受；一轮里都没变好，所有步长减半。初始步长 0.1、0.2、0.1、0.2、40 ms。取 300 个结果里目标最小的，控制点舍入到 0.01、时长舍入到 1 ms，再在这个网格上逐个坐标 ±0.01 / ±1 ms 下降，到不再变好为止。照做得到的值应与下面相近；起点或步长不同可能得到目标相近而参数不同的另一组。
- 收回例外：首次越过终点只由时长和起点决定，停稳由回弹决定，过冲是固定的 nudge，这几项定不下曲线形状，所以收回曲线沿用上面的逐帧拟合，只在 100–500 ms 内逐 1 ms 选时长。

结果：
- `motion.duration.drawerIn` / `motion.curve.drawerIn`：483 / `[0.23, 1.31, 0.36, 0.97]`，最大进度 1.0187（过冲比例 1.87%）。
- `motion.duration.drawerOut` / `motion.curve.drawerOut`：221 / `[0.45, 0.32, 0.56, 0.92]`，加回弹。
- `motion.duration.popout` / `motion.curve.popout`（新增）：309 / `[0, 1.01, 0, 1.12]`，侧栏弹出小窗首次出现，与 `bar/hover-active-window` 自己比，过冲比例 3.90%。T27e2 起小窗改用 `motion.spring`，这两个令牌删除；规则 6 的验证仍用这组值。
- `motion.duration.cardExpand` / `motion.curve.cardExpand`（新增）：403 / `[0.28, 1.01, 0.19, 1.06]`，锁屏与登录界面的大卡展开，与 `lock/lock-super-l` 自己比，过冲比例 1.69%。
- 锁屏大卡收回（第 5 节解锁）用 `motion.duration.drawerOut` + `motion.curve.drawerOut`，不加回弹，与 `lock/unlock` 自己比。
- `motion.duration.wallpaperFade` 取 450：壁纸切换 3 次中位数 446 ms。
- 上面各项按推算都落在规则 6 的比较范围内（下表）。

已知偏离：caelestia 各抽屉之间的时长有差别（例如首次越过终点 dashboard 展开 145–177、侧边栏展开 208–280，两段不重叠），共用一对令牌无法逐个复现，验收只能与本组并集比。下表是按令牌推算的四项与各序列自己范围的对比（✗ 为落在自己范围外；共用令牌的各行都在本组并集内），给以后要细调的人参考。括号里是该序列的“范围 / 中位数”；过冲写作“像素 = 比例”，推算不足 1 px 的只写像素（规则 6）。

| 序列 | 令牌 | 行程 | t50 | 首次越过终点 | 停稳 | 过冲 |
| --- | --- | --- | --- | --- | --- | --- |
| dashboard 展开（`dashboard/open-ipc`） | `drawerIn` | 547 | 49（0–70 / 42） | 187（145–177 / 161 ✗） | 452（351–421 / 391 ✗） | 10.2 px = 1.87%（1.83–2.38%） |
| 启动器展开（`launcher/open-super`） | `drawerIn` | 403 | 47（28–55 / 28） | 186（137–166 / 159 ✗） | 373（355–378 / 372） | 7.5 px = 1.87%（1.99–2.23% ✗） |
| 启动器展开（`launcher/open-ipc`） | `drawerIn` | 403 | 47（28–111 / 57） | 186（137–187 / 169） | 373（372–411 / 391） | 7.5 px = 1.87%（1.99–2.23% ✗） |
| 侧边栏展开（`sidebar/open`） | `drawerIn` | 430 | 49（61–94 / 67 ✗） | 187（208–280 / 270 ✗） | 376（381–506 / 460 ✗） | 8.0 px = 1.87%（0.93–1.16% ✗） |
| utilities 展开（`utilities/open`） | `drawerIn` | 556–557 | 49（34–75 / 52） | 187（152–215 / 191） | 453（429–562 / 474） | 10.4 px = 1.87%（2.69–3.06% ✗） |
| 会话菜单展开（`session/open-ctrl-alt-delete`） | `drawerIn` | 103 | 45（0–48 / 29） | 184（152–181 / 162 ✗） | 324（89–270 / 260 ✗） | 1.9 px = 1.87%（0.97–1.94%） |
| OSD 展开（`osd/open-ipc`） | `drawerIn` | 51 | 41（59–97 / 82 ✗） | 180（163–228 / 192） | 159（143–195 / 153） | 0.95 px，不足 1 px（1–1 px） |
| 通知弹出（`notifications/toast-in`） | `drawerIn` | 82 | 44（0–123 / 41） | 183（129–220 / 143） | 308（316–356 / 328 ✗） | 1.5 px = 1.87%（2.44–2.44% ✗） |
| dashboard 收回（`dashboard/close-leave`） | `drawerOut` + 回弹 | 547 | 95（70–128 / 91） | 218（233–327 / 256 ✗） | 338（398–532 / 482 ✗） | 4（3–6） |
| dashboard 收回（`dashboard/close-ipc`） | `drawerOut` + 回弹 | 547 | 95（71–141 / 91） | 218（240–310 / 249 ✗） | 338（424–482 / 431 ✗） | 4（4–6） |
| 启动器收回（`launcher/close-escape`） | `drawerOut` + 回弹 | 404 | 90（0–79 / 62 ✗） | 214（173–224 / 204） | 334（347–389 / 351 ✗） | 4（2–3 ✗） |
| 启动器收回（`launcher/close-ipc`） | `drawerOut` + 回弹 | 403 | 90（0–89 / 60 ✗） | 214（154–241 / 214） | 334（263–402 / 357） | 4（2–3 ✗） |
| 侧边栏收回（`sidebar/close`） | `drawerOut` + 回弹 | 430 | 94（38–106 / 84） | 217（145–325 / 199） | 337（308–464 / 370） | 4（4–5） |
| utilities 收回（`utilities/close`） | `drawerOut` + 回弹 | 556 | 95（44–135 / 102） | 218（213–282 / 268） | 338（351–399 / 385 ✗） | 4（2–3 ✗） |
| 会话菜单收回（`session/close-escape`） | `drawerOut` + 回弹 | 103 | 84（81–98 / 88） | 207（173–202 / 179 ✗） | 327（205–235 / 218 ✗） | 4（2–3 ✗） |
| OSD 收回（`osd/close-ipc`） | `drawerOut` + 回弹 | 51 | 71（47–115 / 76） | 195（149–235 / 182） | 315（125–198 / 161 ✗） | 4（0–0 ✗） |
| 通知收起（`notifications/toast-expire`） | `drawerOut` + 回弹 | 82 | 80（0–58 / 35 ✗） | 204（164–242 / 196） | 324（164–242 / 196 ✗） | 4（0–0 ✗） |
| 侧栏弹出小窗（`bar/hover-active-window`） | `popout` | 431 | 2（0–76 / 0） | 73（49–156 / 73） | 303（295–417 / 303） | 16.8 px = 3.90%（3.71–3.94%） |
| 锁屏大卡展开（`lock/lock-super-l`） | `cardExpand` | 349 | 53（48–66 / 53） | 189（174–263 / 189） | 386（369–478 / 385） | 5.9 px = 1.69%（1.68–1.82%） |
| 锁屏大卡收回（`lock/unlock`） | `drawerOut`，不加回弹 | 349 | 93（48–191 / 64） | 217（169–246 / 190） | 213（169–246 / 190） | 0.0（0） |

**ElyOS 的做法**：所有抽屉用同一对展开 / 收回动效，形状是“抽屉在长大、缩回”，不是卡片平移或缩放淡入（2.8）；侧栏弹出小窗的首次出现与锁屏、登录界面的大卡展开各有专用的一对（见上）。

| 令牌 | 值 | 用在 |
| --- | --- | --- |
| `motion.duration.drawerIn` | 483（新增，按 1.8 的量选） | 所有抽屉展开：dashboard（控制中心）、侧边栏（AI 面板）、OSD、会话菜单。顶栏小窗、通知卡与启动器的尺寸用 `motion.spring`（液态动效，启动器见第 8 节）；锁屏与登录界面的大卡不是抽屉，用 `motion.duration.cardExpand` |
| `motion.curve.drawerIn` | `[0.23, 1.31, 0.36, 0.97]`（新增，按 1.8 的量选） | 同上 |
| `motion.duration.drawerOut` | 221（新增，按 1.8 的量选） | 上述抽屉收回；锁屏大卡缩回方块（不加回弹，第 5 节）；通知卡收起前的淡出（第 9 节） |
| `motion.curve.drawerOut` | `[0.45, 0.32, 0.56, 0.92]`（新增，拟合值） | 同上；抽屉收回到底后再做一次 `motion.distance.nudge` 的回弹（越过边框再回来），`motion.duration.fast` + `motion.curve.decelerate` |
| `motion.duration.fast` | 120 〔Ely〕 | 悬停、按下、开关拨动、行选中移动 |
| `motion.duration.base` | 200 〔Ely〕 | 小部件状态变化 |
| `motion.duration.slow` | 320 〔Ely〕 | 抽屉内容换页导致的尺寸变化（dashboard 切标签，`motion.curve.decelerate`）；加载指示每次变形 |
| `motion.duration.wallpaperFade` | 450（新增，观察值） | 壁纸交叉淡变（第 6 节） |
| `motion.duration.popout` / `motion.curve.popout` | 删除（T27e2） | 原用于侧栏弹出小窗首次出现；小窗改用 `motion.spring` |
| `motion.duration.cardExpand` | 403（新增，按 1.8 的量选） | 锁屏与登录界面的大卡从方块展开（第 4、5 节） |
| `motion.curve.cardExpand` | `[0.28, 1.01, 0.19, 1.06]`（新增，按 1.8 的量选） | 同上 |
| `motion.spring.stiffness` / `motion.spring.dampingRatio` | 450 / 0.62（新增，D22 (5)） | 液态动效：从栏长出的面、抽屉与大卡的开合与换位（见下文“液态动效”）；各面改用它之前仍按上面的令牌 |
| `motion.duration.handoff` | 600 〔ElyOS〕 | 开机到登录的交接、登录成功后的淡出 |
| `motion.duration.stagger` | 24 〔ElyOS〕 | 列表逐项入场的间隔（只用于前 7 项） |
| `motion.duration.caretBlink` | 530 〔ElyOS〕 | AI 流式回复末尾的光标闪烁半周期 |
| `motion.duration.osdHold` | 2000（改，原 1500；README：`osd.hideDelay = 2000`） | OSD 最后一次变化后停留多久 |
| `motion.duration.notificationTimeout` | 5000 〔ElyOS〕（README：`notifs.defaultExpireTimeout = 5000`，相同） | 通知未指定超时时的停留时间 |
| `motion.duration.tooltipDelay` | 500 〔ElyOS〕 | 悬停多久出工具提示 |
| `motion.duration.errorHold` | 5000 〔ElyOS〕 | 临时错误提示停留多久 |
| `motion.duration.lockIdleFade` | 删除 | 原用于锁屏无输入时隐去输入卡；caelestia 锁屏的大卡一直显示（第 5 节），不再需要 |
| `motion.duration.bootLoop` | 2400 〔ElyOS〕 | 开机动画一个循环 |
| `motion.duration.wallpaperDrift` | 90000 〔ElyOS〕 | 壁纸光团漂移一个周期 |

| 令牌 | 曲线 | 用在 |
| --- | --- | --- |
| `motion.curve.drawerIn` / `motion.curve.drawerOut` | 见上表 | 抽屉展开 / 收回 |
| `motion.curve.cardExpand` | 见上表 | 锁屏与登录界面的大卡展开 |
| `motion.curve.decelerate` | ease-out-cubic 〔Ely〕 | 非抽屉的“进场”（文字、图标、行） |
| `motion.curve.accelerate` | ease-in-cubic 〔ElyOS〕 | 非抽屉的“退场” |
| `motion.curve.standard` | ease-in-out-cubic 〔Ely〕 | 在屏幕内移动、交接、循环动画、交叉淡变 |
| `motion.curve.emphasized` | 小幅回弹 〔ElyOS〕 | 工作区指示移动、Hyprland 窗口弹出、AI 入口点的弹跳 |

规则：

1. 抽屉展开用 `motion.duration.drawerIn` + `motion.curve.drawerIn`，收回用 `motion.duration.drawerOut` + `motion.curve.drawerOut` 再加回弹；动的是抽屉沿展开方向的尺寸（形状在长大），内容随形状被裁切显出，不另做淡入。抽屉的位置不动：贴着边框的那条边始终贴着边框。
2. 非抽屉元素进场用 `motion.curve.decelerate`，退场用 `motion.curve.accelerate`；位移距离 `motion.distance.slide`，轻推反馈（开机动画里磁盘密码输错，第 3 节）`motion.distance.nudge`。
3. 动画不阻塞输入：抽屉一开始展开就接收键盘，启动器打开即可打字。
4. 抽屉的尺寸动画只改变一个 `Item` 的宽或高，里面的内容按最终尺寸布局一次、用裁切显出，不随每帧重排。这条取代原来“不动宽高”的规定：caelestia 的抽屉就是尺寸在变（上表）。
5. 循环动画只有五处：开机动画、壁纸漂移、AI 等待首段（及面板关闭时仍在回复）的标志点脉动、AI 流式光标闪烁、加载指示。
6. 验收方法（给实现任务）：
   - 录制：各 VM 测试自己录制，不调用对照工具，做法与 `tools/reference.mjs --capture` 相同（录屏，每帧带时刻、标出与前一帧是否不同）；同一动作录不少于 5 次。判规则 6 时壁纸不飘动（`background toggle` 暂停；锁屏与登录界面的壁纸本来就不飘），`test-theme` 判壁纸自己的出现除外：壁纸飘动时每帧重画全屏，测试虚拟机是软件渲染，步子因此超过 20 ms 的更多（T77c）。
   - 量法：按本节“量法”，外沿用 ElyOS 自己的填充色（令牌 `color.bg`，各分量差 ≤ 2），起点、终点、行程取 ElyOS 该抽屉自己的；排除按下一条。
   - 有效次数：先判排除，再对剩下的各次测量；被排除的那次不做任何测量，测量上的异常不报错。窗口从计时起点帧的前一帧起，到“计时起点帧时刻 + 按令牌推算的停稳时刻 + 20 ms”止；窗口内任一帧间隔大于 20 ms 的那次排除，录制在窗口结束前就结束的那次也排除（不算通过也不算失败）。窗口用令牌推算的停稳而不用实测的停稳来定，漏掉的帧落在误测的停稳之后也能抓到。外沿没有离开起点超过阈值的录制，窗口取整次录制。剩下不足 5 次时无法验收，测试报错，不判通过。
   - 区间：t50、首次越过终点、停稳都是两帧时刻之差，而起点事件与终点事件各自真实发生在“该帧与它前一帧之间”。所以每次量得的是区间 [事件帧的前一帧时刻 − 计时起点帧时刻, 事件帧时刻 − 计时起点帧的前一帧时刻]；多次取中位数时，区间下端与上端各取中位数。
   - 断言（有效的各次）：① 与 caelestia 比：t50、首次越过终点、停稳中，按令牌与该抽屉行程推算的值落在比较范围内的项，其中位数区间与比较范围有交集；推算值不在比较范围内的项不与 caelestia 比，只做 ②，过冲与中段照 ③、④（适用的行程见下面“推算不在范围内的项”）。② 与令牌比：推算用该 ElyOS 抽屉自己的行程，在间隔 0.01 ms 的帧上按同一套量法（整数像素、同样的阈值与 ±1 px）求得，取所在 0.02 ms 区间的中点。t50、首次越过终点的中位数区间包含推算值。停稳逐次判定：有效的每一次，其停稳区间都包含该次允许的推算值之一。允许的推算值首先是推算的停稳；推算里最后一段越出终点 ±1 px 的时长短于 20 ms 时，另有备选值：去掉这一段后的停稳（仍短于 20 ms 的继续往前去掉，每去掉一段得一个备选值）。备选值的资格只按起点区间与帧时刻判：设一段被去掉的越出在推算里是计时起点后 [a, b] ms，该次计时起点帧时刻为 t₀、其前一帧为 t₀′，真实起点在 (t₀′, t₀] 内；时刻为 f 的帧对起点落在 [f − b, f − a] 内的情况必定采到这段越出。把该次每一帧对去掉的每一段的这个区间取并集，(t₀′, t₀] 里仍有不在并集内的起点时，才可用这个备选值（一个备选值去掉多段时，各段的区间一起取并集）。满足资格的录制，即使越出那几帧被削到终点 ±1 px 内，也会通过。已知界限：越出终点 ±1 px、时长短于 20 ms 的那段越出，在帧间隔大于其时长处可能验不出来；由此被放行的偏差上限就是这一段（不超过该令牌推算越出的像素与时长），其余各量（t50、首次越过终点、中段、过冲）照常判。③ 过冲：推算过冲 = (令牌曲线最大进度 − 1) × 该抽屉行程；推算不足 1 px 时不比比例，只要求各次越过终点都不超过 1 px；否则每次按该次自己的行程算过冲比例的区间 [(过冲 − 0.5 px) / 行程, (过冲 + 0.5 px) / 行程]（实测过冲是整数像素），各次区间的下端与上端各取中位数，与比较范围有交集。收回组按像素比，含回弹。④ 中段：每次从计时起点帧到首次越过终点的帧之间，外沿至少有 2 个不同位置严格介于起点与终点之间。
   - 参考实现：`tools/lib/reference.mjs` 的 `frameGapExcluded`（排除）、`motionMeasures`（一次录制的各项与区间）、`predictMotion`（令牌推算）、`allowedSettles`（该次允许的停稳推算值）、`judgeMotion`（上面的断言），配 `tools/lib/reference-motion.test.mjs`；实现任务的 VM 测试按同样的判定写。
   - 停稳逐次判定的例外（D20，已由 D28 取代）：顶栏（`BarWindow.qml`）原由 `wf-recorder` 录屏计时并按 D20 豁免逐次停稳（由 `tools/lib/bar-motion.test.mjs` 断言）；自 D28 起顶栏开合改用自身 `FrameAnimation` 帧日志计时（`judgeMotion` 带 `rests: true`，含逐次停稳校验），并每方向做 1 次 `wf-recorder` 录屏交叉核对，与下文“液态动效”和锁屏/登录大卡同一口径。原 D23（小窗首次越过终点只记日志）随小窗改用弹簧（T27e2）取消。
   - 精度：用原始、未舍入的数值比较；时刻与时刻差（帧间隔、各区间、窗口、推算值）先四舍五入到 0.001 ms 再与阈值或彼此比较，即按时间戳的精度（0.1 ms）比较，不受浮点相减的误差影响；下面的端点是原始值（时刻到 0.1 ms，比例到 0.01%）。
   - 比较范围（t50；首次越过终点；停稳；过冲）：共用 `drawerIn` 的抽屉与展开组并集比：0.0–123.3；128.5–279.8；89.1–561.8 ms；比例 0.93–3.06%。共用 `drawerOut` 的与收回组并集比：0.0–140.8；144.6–326.6；124.9–531.7 ms；0–6 px（含回弹）。有专用令牌的与自己的序列比：小窗 `popout` 与 `bar/hover-active-window`：0.0–75.9；49.2–155.6；294.5–417.2 ms；3.71–3.94%。大卡 `cardExpand` 与 `lock/lock-super-l`：48.2–65.5；173.7–263.3；368.5–477.9 ms；1.68–1.82%。大卡缩回（`drawerOut`，不加回弹）与 `lock/unlock`：47.6–191.3；169.0–245.7；169.0–245.7 ms；过冲 0（越过不超过 1 px）。没有外沿的（壁纸淡变）按 TASKS.md D27 判 shell 的帧日志：帧间隔大于 20 ms 的那次排除，有效次数不足 5 次时无法验收；每帧落在令牌曲线上，第一帧到达 `motion.duration.wallpaperFade` 时结束；录屏只核对日志确实画出，不与 caelestia 的 408.3–463.7 ms 比。
   - 推算不在范围内的项（① 的例外，按 10–1000 px 逐 1 px 推算，行程都是 px）：`drawerIn` 首次越过终点 10–16、停稳 10–14；`drawerOut`（含回弹）首次越过终点 10–21；`popout` 首次越过终点 10–12、停稳 10–270；`cardExpand` t50 10–102、104、106、108、110，首次越过终点 10–81，停稳 10–262（登录界面的大卡 34 px 三项都在内）；大卡缩回（`drawerOut` 不加回弹）t50 10–26、28，首次越过终点 10–35，停稳 10–49。其余行程与项都与 caelestia 比。`judgeMotion` 对任何行程都按同一条件现算，不查这张表。
   - 不验证的：各时刻从计时起点帧算起，规则 6 不验证“触发到动作开始的延迟”，也不验证完整曲线形状（只验证 t50、首次越过终点、停稳、过冲与中段）。现有的对照采集里动作时刻与帧时刻不在同一原点（各序列 `index.json` 的 clock 字段），给不出 caelestia 的触发延迟范围；触发是否生效由各条目已有的交互断言（`state()` 的 open / shown 等）覆盖，触发延迟与 caelestia 的比较不在本稿范围内。

规则 6 的验证（合成录制，`tools/lib/reference-motion.test.mjs`）：按各令牌生成外沿（`drawerIn` 取行程 51、81、82、103、403、430、547、557 px；`drawerOut` 取 51、82、103、403、430、547、557 px；`popout` 431 px；`cardExpand` 34、89、349 px；`drawerOut` 含回弹：曲线结束后前 60 ms 以 `motion.curve.decelerate` 越出 `motion.distance.nudge`，后 60 ms 同样回到终点），按帧间隔 8、11、16.7、20、33、40 ms 取帧，每个帧间隔取 10 个相位（0、1/10、…、9/10 个帧间隔，20 ms 含 18 ms），外沿取整数像素，同一相位录 5 次，按规则 6 判定。表中是 10 个相位里判为通过的个数；33、40 ms 一栏是不排除时的判定结果，实际按规则 6 这样的录制全部排除、无法验收。

| 实现 | 8 ms | 11 ms | 16.7 ms | 20 ms | 33 ms（不排除时） | 40 ms（不排除时） |
| --- | --- | --- | --- | --- | --- | --- |
| `drawerIn` 按令牌，8 种行程 | 10/10 | 10/10 | 10/10 | 10/10 | 82 px 7/10、其余 10/10 | 82 px 6/10、其余 10/10 |
| `drawerOut` 按令牌，7 种行程 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 |
| `popout` 按令牌 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 8/10 |
| `cardExpand` 按令牌，3 种行程（含 349 px、20 ms、相位 18 ms） | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 | 10/10 |
| 四个令牌各自时长 × 1.5 或 × 0.5，所有行程 | 0/10 | 0/10 | 0/10 | 0/10 | 0/10 | 0/10 |
| 瞬移：500 px 行程先移 10 px，160 ms 跳到 510 px，480 ms 回到 500 px（与 `drawerIn` 比） | 0/10 | 0/10 | 0/10 | 0/10 | 0/10 | 0/10 |

- 只与 caelestia 的组范围比时，`drawerIn`、`drawerOut` × 1.5 在所有帧间隔下都通过：组并集很宽（例如 `drawerIn` × 1.5 在 547 px 首次越过终点 260–300、停稳 540–580，仍与 128.5–279.8、89.1–561.8 有交集）。拦住它们的是令牌检查（②）：所有 × 1.5、× 0.5 的组合都至少有一项不包含令牌推算值。
- 20 ms 上限的理由：帧间隔 33、40 ms 时，按令牌实现也会被误判。`drawerIn` 在 82 px 推算过冲 1.5 px，取整后越出终点 2 px 的最后一段有 23.4 ms，不短于 20 ms，② 不给它另一个停稳推算值，帧间隔大于它时可能整段漏掉，停稳量得偏早，不包含推算值；`popout` 约 73 ms 就越过终点，40 ms 一帧时中段只剩 1 个位置。帧间隔 ≤ 20 ms 时所有按令牌的组合都通过。
- `drawerIn` 81 px、`cardExpand` 89 px 的最后一段越出只有 14.9、10.1 ms，漏掉它的录制靠 ② 的备选值通过；所有可能起点都有帧落进越出的录制没有备选资格：`drawerIn` 81 px 每 4 ms 一帧时 248、252、256 ms 三帧越出终点 2 px，把这三帧削到 1 px，停稳区间成了 160–168 ms，不包含推算的 254.12 ms，判为不通过；以 0、16、…、192 ms 后每 4 ms 一帧取样再削这三帧，同样不通过。
- 削帧统计（`tools/lib/reference-motion.test.mjs`）：帧间隔逐帧在 4–20 ms 内随机、时刻取 0.1 ms，各 200 个种子，只算确有帧落进越出的录制，把这些帧削到终点 ±1 px 内。`drawerIn` 81 px 191 例：107 不通过、84 通过；`cardExpand` 89 px 153 例：36 不通过、117 通过；通过的全部在 (t₀′, t₀] 内有可避开起点。构造方法：取最早的可避开起点 E（按 0.01 ms 枚举），以 E 为起点按令牌在同一组帧时刻上取样生成录制；每一例都满足 t₀、t₀′ 相同，整段漏采该越出，按规则 6 通过，且允许同一个备选值。但削后的录制一般不等于任何一个按令牌生成的录制：在可避开的 84、117 例里，存在某个可避开起点使生成的录制与削后逐帧相同的只有 `drawerIn` 1 例、`cardExpand` 2 例；使规则 6 各量（t50、首次越过终点、停稳、过冲、中段、t₀、t₀′）全部相同的 26、47 例；只比停稳区间与 t₀、t₀′ 相同的 51、88 例。
- `cardExpand` 34、89 px 的停稳推算（34 px 三项都是）不在 `lock/lock-super-l` 的范围内，按 ① 的例外只与令牌比。
- 漏帧：上表各实现按令牌、帧间隔 16 ms、10 个相位，逐个去掉一帧（首尾帧除外）各判一次，结果只有通过或排除，没有不通过：`drawerIn` 通过 5653、排除 1771；`drawerOut` 5016、1480；`popout` 717、211；`cardExpand` 2207、577。例如 `drawerIn` 82 px 每 16 ms 一帧、去掉 256 ms（外沿 84）那帧：窗口内有 32 ms 的帧间隔，排除；若不排除，停稳会量成 144–176 ms，不包含推算值 258.76 ms。
- 时间戳给到 0.1 ms 的录制：`drawerIn` 82 px 在 0、0.1、20.1、…、260.1 ms 取帧，帧间隔正好 20 ms（浮点相减得 20.00000000000003），判为有效并通过；各令牌、各行程在相位 0.1、0.3、7.7、13.9、19.9 ms 每 20 ms 取帧都通过，每 20.1 ms 取帧都排除。
- 另按帧间隔 4–20 ms 每 1 ms、每档 10 个相位，对行程 34、51、81、82、89、103、200、349、403、431、547、557、800 px 与五个令牌用法（含大卡缩回）共 11050 组判定，全部通过。
7. Hyprland 窗口动画见 2.9。外壳图层不由 Hyprland 做动画（1.7 的 `no_anim` 规则）。

**液态动效（D22 (5)）**：开合与换位用欠阻尼弹簧，有过冲（“Q 弹”），面与栏相接处的内凹圆角随展开拉伸，像液体从栏里流出。不再以 caelestia 的减速曲线为基准。

- 范围：从栏长出的面（栏小窗、托盘菜单、AI、天气、控制中心、会话菜单）、其余抽屉（通知、启动器、OSD）、锁屏与登录界面的大卡入场。各面在自己的返工任务里改用弹簧（T27e2、T27d2、T34、T29、T27f、T28、T30、T31、T32、T33），改之前仍按规则 1 与上面的令牌。Hyprland 窗口动效（2.9）与壁纸淡变（第 6 节）不改。
- 弹簧：令牌 `motion.spring.stiffness` k = 450 s⁻²（质量 1）、`motion.spring.dampingRatio` ζ = 0.62；ω = √k ≈ 21.2 rad/s，ω_d = ω√(1 − ζ²) ≈ 16.6 rad/s。外沿 x(t) = 终点 + e^(−ζωt)(c₁ cos ω_d t + c₂ sin ω_d t)，c₁ = 起点 − 终点，c₂ = (v₀ + ζω c₁) / ω_d，v₀ 为出发时的速度（px/s）。定义域：终点与范围（第 7 节）是整像素，各面在定义处取整（T27 第 2 轮第 1 项）；起点可以不是整数（换位时取当前外沿）。终点不是整数时 `springAt` 抛错，范围不是整数时 `drawerAt` 抛错。画出的外沿是取整后的值。实现是 `shell/modules/bar/motion.mjs` 的 `springAt`：闭式解，按墙钟时间求值，不用 Qt 的 `SpringAnimation`（T26 查明 VM 里 Qt 动画按假定刷新率步进）。
- 由令牌推算（从静止出发）：推算的外沿 = min(自由外沿, 范围)，即自由闭式解逐点夹到该面的范围（`tools/lib/reference.mjs` 的 `springMotion`，与 `drawerAt` 各自实现、互相核对）。夹边只在越过终点之后起作用，t50 与首次越过终点不受影响；停稳按夹后的曲线算。不夹时第一次过冲 e^(−πζ/√(1 − ζ²)) = 8.35% 的行程，只有这一次超过 1%；首次越过终点 (π − atan(√(1 − ζ²)/ζ)) / ω_d ≈ 135 ms，过冲最大处 π / ω_d ≈ 189 ms（均从动作开始算）；行程 T 的外沿落入终点 ±1 px 不晚于 ln(T / √(1 − ζ²)) / (ζω) 秒。按规则 6 的量法（计时起点为离开起点超过 5 px 的帧）推算：

| 行程 | t50 | 首次越过终点 | 停稳 | 过冲 |
| --- | --- | --- | --- | --- |
| 展开 40 px | 35.27 | 103.09 | 230.34 | 3.3 px |
| 展开 120 px | 48.95 | 118.13 | 278.71 | 10.0 px |
| 展开 432 px | 56.76 | 126.45 | 434.61 | 36.1 px |
| 展开 800 px | 58.93 | 128.72 | 461.22 | 66.8 px |
| 收回 432 px | 56.76 | 126.45 | 125.82 | 0 |
| 展开 300 px，范围 300 px（640 × 400 屏） | 55.08 | 124.68 | 411.75 | 0 |
| 展开 290 px，范围 300 px | 54.90 | 124.50 | 409.12 | 10 px |

- 被夹住时停稳不一定提前：640 × 400 屏展开到 300 px，过冲被截掉，但过冲之后的回摆低于终点 2 px 以上，停稳与不夹时同为 411.75 ms。

- 结束：包络 e^(−ζωt)·√(c₁² + c₂²) 不超过 0.01 px 时外沿取终点、动画结束。终点是整像素，这一步跳变不超过 0.01 px，结束前的外沿离终点不到 0.5 px，取整后已经是终点，画出的像素不变；小于 0.5 px 的任何阈值都有这个性质，取 0.01 px 是为了丢掉的速度不超过 ω × 0.01 ≈ 0.2 px/s。收回（终点在栏下沿）在外沿第一次到达栏下沿时结束（包络先落到 0.01 px 内则按上一条结束）：越过的部分在栏里看不到，若继续振荡会再露出一条细边，所以收回没有过冲，停稳不晚于首次越过终点。
- 换位与打断：动画中途换目标（小窗在栏项之间移动、展开中收回、收回中再展开），新的一段里下沿、左沿、右沿、颈部四个量都从画出的值与当前速度出发，位置与速度都连续；这一段没给目标的量走向原来的目标（收回只给下沿与颈部，左右沿照旧走完原来的换位）；被范围拦住的那条边速度取 0（`motion.mjs` 的 `retarget` 生成这一段，`drawerAt` 返回各边画出的外沿与速度）。收回在下沿与颈部到达栏下沿时结束，左右沿停在那一帧（此时面已收起，看不到）。过冲越过可放置范围的那条边停在范围边上；下沿的范围是栏下沿（0）到底边转角，两头都夹，夹只在 `drawerAt` 一处，画出的与记下的是同一个值。收回中途再展开且收回速度够大时，下沿先回到栏下沿停几帧、再重新长出：这是“到范围就停”的结果。左右沿相距不小于这一段起点宽与目标宽中较小者的一半，缩窄时的过冲不会让两侧相碰（第 7 节，`drawerAt`）。
- 颈部：颈部 n 是同一弹簧上的一个量，展开与换位时从当前值与速度走向 1，收回时走向 0（同收回的结束规则）。面的宽 w、当前伸出 h，与栏相接的两个内凹圆角半径 = min(`radius.frame` × clamp(n, 0, 1), h / 2)，外角半径 = min(`radius.frame`, h / 2, w / 2)（`motion.mjs` 的 `neckAt`）。从收起展开时 n 与 h / H（H 为到位伸出）走同一条曲线，展开初期内凹圆角小、颈部窄，随伸出变宽到 `radius.frame`；收回时反向。n 不随目标伸出跳变，换项时颈部连续。展开到位静止时 n = 1，就是静止形状（2.8）。n 无量纲，结束阈值按 n 算（包络 ≤ 0.01），结束时内凹圆角跳变不超过 `radius.frame` × 0.01 = 0.25 px；终点 0 与 1 是整数，在定义域内。n 会过冲到约 1.08，`neckAt` 把它夹在 1：内凹圆角不过冲，最大就是静止形状的 `radius.frame`，Q 弹由外沿体现。
- 属性测试（`tools/lib/bar-motion.test.mjs`）：外沿与速度从出发值开始、逐 0.1 ms 连续、始终在包络内、最后停在终点；从静止出发的最大过冲等于推算的第一次过冲；收回第一次到达终点即结束、此前不越过；内凹圆角随颈部单调、变化有界，展开静止时等于静止形状；随机的展开、换位（宽 40–640 px，含 640 → 40 px）、中途打断、收回序列里，外形每 0.5 ms 都是不自交的闭合图形、圆角连续，最后收起；外沿按规则 6 量法的各项与令牌推算完全相同（含 640 × 400 屏展开到范围 300 px、299、290、250、200 px），动画结束不早于推算的停稳；结束时画出的像素不变；终点或范围不是整像素时抛错（审查第 2 轮原例 100.497 → 100.503 px）；被范围拦住的边速度为 0；随机的打断序列里每次换目标四个量的位置与速度都连续，下沿始终在栏下沿与范围之间，收回结束时下沿与颈部为 0（T27e2 审查第 2 轮原例：移动 400 px 第 32 ms 收回，左右沿速度不丢；收回 400 px 第 112 ms 改展开到 53 px，下沿停在栏下沿而不是越过）。
- 规则 6 用于弹簧（有振荡时）：首次越过终点是外沿第一次到达或越过终点的帧（第一次摆过去）；停稳是外沿落入终点 ±1 px 且此后不再离开的第一帧，之后的摆动越出 ±1 px 就推后停稳；过冲是整次录制里越过终点的最大像素数，从静止出发就是第一次摆过去的那次。判下沿（伸出）的外沿；换项时下沿行程小于计时阈值（5 px，同高的两项之间）则下沿不动、无可判，改判左右沿中行程较大的那条，它的范围是那一侧的边框转角（左沿右移时再减去两侧最小间距）；另一条沿（还受两侧最小间距推动）与颈部不按规则 6 判，由上面的属性测试约束。不与 caelestia 比（D22 (5)），只做 ② 与令牌比、③ 过冲（自由过冲 P₀ = 8.35% × 行程，R 为范围 − 终点，推算过冲 P = min(P₀, R)；帧落不到峰顶，所以逐次判定：该次过冲在 [min(R, P₀ − ω²·P₀·g²/8) − 0.5, P + 0.5] px 内，g 为该次窗口内最大的帧间隔（秒），ω²·P₀·g²/8 是峰顶附近抛物线在半个帧间隔内的落差，0.5 是取整；不夹时（R ≥ P₀）下限就是 P₀ − (ω²·P₀·g²/8 + 0.5)，例如 432 px、g = 20 ms 时下限 34.78 px；夹住时峰顶是一段平台，640 × 400 屏展开到 300 px 时 R = 0，区间为 [−0.5, 0.5]。合成核对：行程 12、20、34、40、81、120、200、300、432、547、800、1000 px，R 取不夹、0、1、⌊P₀/2⌋、⌊P₀⌋ − 1、⌊P₀⌋、⌈P₀⌉，帧间隔 4–20 ms、每档 25 个相位，共 31875 组全部落在区间内，离下限最近 0.016 px、离上限最近 0.033 px。推算不足 1 px 时各次越过不超过 1 px；收回各次越过不超过 1 px）与 ④ 中段；停稳逐次判定照 ②。
- 规则 6 的计时（取代 D20、D23 的“只记日志”）：弹簧动效的面在动画期间每推进一步，记下距动作开始的墙钟毫秒数与这一步的外沿（整数像素）；机器忙时上屏的帧比步数少（T77b）；规则 6 的排除、量法与判定都用这份记录，不用录屏的帧时刻（T27h 查明录屏取到画面的时刻滞后于画面且漂移）。记录止于动画结束的那一帧，此后外沿静止、不再出帧，所以记录在窗口结束前止不算提前结束（`frameGapExcluded` 的 `rests`），窗口内的帧间隔照常判。实现：小窗每次动画结束（或被打断）时记一行 `bar: popout <open|move|close> motion <ended|interrupted> …; frames [[毫秒, 下沿, 左沿, 右沿], …]`，判定是 `tools/lib/reference.mjs` 的 `judgeSpring`。规则 6 只判从静止出发的动作：被打断的一段没有确定的计时起点，由属性测试约束。录屏只用来核对画面：录到的各帧外沿依次对上记录里的外沿（±1 px，顺序与记录一致），从起点到终点，中间至少有 2 个严格在起点与终点之间的位置，即画出来的就是记下来的。

### 1.9 图标

外壳图标全部用 `font.family.icon` 的字形，尺寸 `size.icon.sm`（行内）、`size.icon.md`（顶栏、行首）、`size.icon.lg`（控制中心标签）、`size.icon.xl`（会话菜单）。应用图标从图标主题取（第 15 节），取不到时画一个 `radius.lg` 的 `color.overlay` 方块，中间写应用名首字（`font.size.lg`、`font.weight.medium`）。

本稿用到的字形名：`memory`（本地）、`cloud`（云端）、`wifi`、`wifi_off`、`signal_wifi_0_bar`、`network_wifi_1_bar`、`network_wifi_2_bar`、`network_wifi_3_bar`、`signal_wifi_4_bar`、`lan`、`volume_up`、`volume_down`、`volume_mute`、`volume_off`、`battery_0_bar` 至 `battery_full`、`battery_charging_full`、`bluetooth`、`bluetooth_disabled`、`brightness_medium`、`notifications`、`notifications_off`、`do_not_disturb_on`、`power_settings_new`、`lock`、`logout`、`restart_alt`、`search`、`arrow_forward`、`stop`、`send`、`content_copy`、`refresh`、`add_comment`、`close`、`play_arrow`、`pause`、`skip_next`、`skip_previous`、`chevron_left`、`chevron_right`、`keyboard_capslock`、`error`、`music_note`、`expand_more`、`check`；T23 新增 `calendar_month`、`dashboard`、`speed`、`developer_board`、`memory_alt`、`hard_drive`、`clear_all`。以上字形名已逐个核对锁定的 `material-symbols`（源码 google/material-design-icons@737e3324）里 `MaterialSymbolsRounded[FILL,GRAD,opsz,wght].codepoints`，全部存在（T23 新增的 7 个于 2026-12-08 在同一文件里核对）；该字体没有 `signal_wifi_1_bar` 至 `signal_wifi_3_bar`，中间三档要用 `network_wifi_*`。

### 1.10 ElyOS 标志

原创图形〔ElyOS〕：**一个缺口朝右上的圆环，缺口里停着一个实心点。** 环代表系统，点代表 AI；点的颜色就是当前 AI 模式色。

几何（96 × 96 画布，角度从 3 点钟方向顺时针计，y 轴向下）：

- 圆环：圆心 (48, 48)，半径 40，描边宽 6，圆头端点；弧从 340° 顺时针画到 290°（缺口 290°–340°，宽 50°）。
- 点：圆心在 315° 方向、半径 40 处，即 (76.28, 19.72)，半径 6。
- 颜色：环用 `color.fg`。点在开机动画和登录界面里固定用 `color.ai.local`（登录前没有用户的 AI 设置，且要与 2.6 的交接帧一致）；在侧栏、启动器、AI 面板里随当前 AI 模式取 `color.ai.local` 或 `color.ai.cloud`，未配置 AI 时用 `color.fgSubtle`（`color.fgDisabled` 在侧栏底色上不够图形的 3:1）。

缩放到 `size.mark.boot`、`size.mark.greeter`、`size.mark.bar` 时等比缩放，描边宽随之缩放，但在 `size.mark.bar` 下描边不小于 `size.mark.minStroke`（2）。

T17 在 `boot/plymouth/` 里放标志的 SVG 源文件（本仓库原创，MIT）；T8、T16 在 QML 里用 `Shape` + `PathArc` 按上述几何直接画，不用位图。

### 1.11 声音

系统提示音〔ElyOS〕由 `sound.*` 令牌合成，不用采样素材。每个声音是一到三个音，音高写在 `sound.notes`（赫兹），后一个音比前一个晚 `sound.stagger`；每个音在 `sound.attack` 内升到最响，之后按时间常数 `sound.decay` 指数衰减，带一个强度为 `sound.overtone` 的二次谐波；峰值是 `sound.level`。上行表示完成或接入，下行表示警告、错误或断开。

`design/sound.nix` 生成 freedesktop 声音主题 `ely-sounds`，事件名与声音的对应只写在该文件；主题没有的事件回退到 `freedesktop` 主题。

外壳播放的事件：

| 时机 | 事件 |
| --- | --- |
| 普通和低优先级通知弹出 | `message-new-instant` |
| 紧急通知弹出 | `dialog-warning` |
| 音量变化让 OSD 出现或停留 | `audio-volume-change` |

每个新气泡出声一次：替换（`replaces_id`）让通知重新弹出时按替换后的提示播放，在原气泡里更新时不播。不弹出的通知（勿扰）不出声。发送方的 `suppress-sound`、`sound-file`、`sound-name` 提示优先于上表。通知和 OSD 各自一次只播一个声音，播放期间的新请求丢弃并记日志。

## 2. 全局约定

### 2.1 模块、namespace 与 IPC

模块名固定为下表十个。layer-shell namespace 为 `ely-<模块名>`，IPC 目标名等于模块名，调用方式 `qs ipc call <模块名> <函数>`。IPC 只给进程外的调用方用（快捷键、会话菜单执行的命令、测试）；同一进程里模块之间读状态用下面“跨模块状态”的单例。下表只列面向用户的函数；测试用的读取函数由各实现任务自行登记，不在本稿约束内。

| 模块 | 函数 | 说明 |
| --- | --- | --- |
| background | `toggle()` | 暂停/继续壁纸漂移（截图测试可先暂停以得到确定的画面） |
| bar | `toggle()` | 隐藏/显示顶栏（收到边框厚度，独占区随之改回边框厚度） |
| launcher | `toggle()`、`open()`、`close()` | |
| notifications | `toggleDnd()`、`clearAll()` | 勿扰开关、清空历史 |
| control-center | `toggle()`、`open()`、`close()` | |
| ai-panel | `toggle()`、`open()`、`close()`、`ask(text: string)` | `ask` 打开面板并立即把 `text` 作为一条用户消息发送 |
| osd | `showBrightness()` | 亮度键改完背光后调用；音量 OSD 由模块自己监听 PipeWire 触发，不经 IPC |
| session | `toggle()`、`open()`、`close()` | |
| lock | `lock()` | 只锁，不提供解锁函数 |
| greeter | 无面向用户的函数 | 独立进程：登录用的 Hyprland 里单独运行的 Quickshell（T16）。目标 `greeter` 只在该进程里注册 |

**T5 用 `qs ipc show` 核对的目标清单**：桌面 Shell 进程里共 9 个——`background`、`bar`、`launcher`、`notifications`、`control-center`、`ai-panel`、`osd`、`session`、`lock`。`greeter` 是独立进程，不在这份清单里，由 T16 在登录界面的进程里核对。

**跨模块状态**：上面 9 个模块在同一个 Quickshell 进程里（`shell/shell.qml`），模块之间读状态一律用 QML 单例的属性绑定，不用 IPC。单例文件由 T5 随空壳一起建，属性名、类型、默认值按下表；每个属性只有“提供方”写，其他模块只读、只做绑定。

| 单例.属性 | 类型 | 默认 | 提供方 | 读取方 | 含义 |
| --- | --- | --- | --- | --- | --- |
| `AiState.mode` | string | `"none"` | ai-panel | bar、launcher | 当前选中提供方的 `kind`：`"local"` 或 `"cloud"`；没有可用提供方时 `"none"`。回复进行中不会变（第 11 节） |
| `AiState.busy` | bool | `false` | ai-panel | bar | 有回复在等待首段或流式输出 |
| `AiState.unseenError` | bool | `false` | ai-panel | bar | 面板关闭期间最近一次回复以错误结束；面板打开时置回 `false` |
| `NotificationState.dnd` | bool | `false` | notifications | bar、control-center | 勿扰是否开启 |
| `NotificationState.unreadCount` | int | `0` | notifications | lock | 自上次打开控制中心以来进入历史的通知数；notifications 在 `PanelState.controlCenterOpen` 变为 `true` 时置 0 |
| `PanelState.controlCenterOpen` | bool | `false` | control-center | ai-panel、bar、osd、notifications | 控制中心是否打开（含进场动画期间） |
| `PanelState.aiPanelOpen` | bool | `false` | ai-panel | control-center、bar | AI 面板是否打开（含进场动画期间） |
| `PanelState.sessionOpen` | bool | `false` | session | bar | 会话菜单是否打开；栏小窗按它显示会话菜单的面（T30） |
| `PanelState.confirmOpen` | bool | `false` | ai-panel | bar | 越权确认弹窗有请求或错误要显示；栏小窗按它显示确认的面（11 节“越权确认”，T60） |

跨模块写与请求入口（同进程，不经 IPC）：`NotificationState.setDnd(on: bool)` 由 notifications 实现，控制中心的勿扰磁贴调用；`PanelState` 提供 `aiPanelToggleRequested`、`aiPanelCloseRequested`、`aiAskRequested(text: string)`、`controlCenterToggleRequested`、`controlCenterCloseRequested`、`sessionToggleRequested`、`sessionCloseRequested` 信号，由顶栏与启动器发出、对应拥有状态的模块接收（T21）；`confirmCloseRequested` 由栏小窗在离开确认的面时发出，ai-panel 接收后按拒绝处理（T60）。`PanelState.weatherRequested` 由启动器的设置发出，聚焦屏的栏打开天气小窗；`PanelState.settingsDraftRequested(tag: int, text: string)` 由启动器的设置发出，ai-panel 交给 elyd，答复为 `AiState.settingsDrafted(tag: int, patch: string, error: string)`，`patch` 是 JSON 原文，没有时为空、`error` 是错误名（T85c）；`SettingsState.applied` 由启动器在系统应用了改动后发出，从 `/etc/ely` 读配置的模块（lock、weather）重读（T84b、T84c）。

**互斥**：control-center（上边框抽屉）和 ai-panel（右边框全高抽屉）在屏幕右上部分重叠，各自监听对方的 `PanelState.*Open`：对方变为 `true` 时自己以收回动画关闭（同时对方开始展开）。会话菜单也是栏小窗的一个面（第 13 节），与 AI、控制中心互斥由栏小窗完成（2.8）；launcher 打开时，其余面板保持原状但不接收键盘。

**多显示器**：background、bar 每块屏一个实例；其余面板只出现在当前聚焦的屏上；lock 每块屏一个锁屏表面，输入卡只在聚焦屏上。

### 2.2 全局快捷键

| 键 | 调用 |
| --- | --- |
| `SUPER + Space` | `qs ipc call launcher toggle` |
| 单击 `SUPER`（按下到松开之间没有按其他键） | `qs ipc call launcher toggle`（跟随 caelestia，见下） |
| `SUPER + A` | `hl.plugin.ely.ai()`：ely-hyprland 插件在 Hyprland 的事件 socket 发 `ely>>ai`，ai-panel 收到后切换开合，同 `qs ipc call ai-panel toggle`（D59） |
| `SUPER + I` | `hl.plugin.ely.intent_focus()`：切到当前意图记下的工作区（2.9） |
| `SUPER + N` | `qs ipc call control-center toggle` |
| `SUPER + SHIFT + N` | `qs ipc call notifications toggleDnd` |
| `SUPER + L` | `qs ipc call lock lock` |
| `SUPER + Escape` | `qs ipc call session toggle` |
| `CTRL + ALT + Delete` | `qs ipc call session open` |
| `XF86AudioRaiseVolume` / `XF86AudioLowerVolume` | `wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+` / `5%-`（OSD 自动出现） |
| `XF86AudioMute` | `wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle`（OSD 自动出现） |
| `XF86MonBrightnessUp` / `XF86MonBrightnessDown` | `brightnessctl set 5%+` / `5%-`，随后 `qs ipc call osd showBrightness` |

写法（Hyprland 0.57.2 Lua，核对自锁定版本 `example/hyprland.lua` 与 `src/keybinds/Resolver.cpp`）：普通键 `hl.bind("SUPER + Space", hl.dsp.exec_cmd("qs ipc call launcher toggle"))`；修饰键名用 `SUPER`、`SHIFT`、`CTRL`、`ALT`，以 ` + ` 连接。音量和亮度键加选项 `{ locked = true, repeating = true }`：`locked` 设置 `BIND_FLAG_LOCKED`，`repeating` 设置 `BIND_FLAG_REPEAT`（`src/config/lua/bindings/LuaBindingsToplevel.cpp`）；会话锁定时只执行带 `BIND_FLAG_LOCKED` 的绑定（`src/keybinds/Manager.cpp` 的 `isSessionLocked` 判断），所以这些键在锁屏时仍生效；按住连发由 T5 在虚拟机里验证，例如 `hl.bind("XF86AudioMute", hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true, repeating = true })`。表外的窗口管理键位由 T5 自定，但不得占用本表的键。

**与 caelestia 键位的对照**（dots 仓库 README 的键位表；ElyOS 的组件逻辑与测试按上表，下面只列取舍）：

- 单击 Super 打开启动器：跟随，加在上表；`SUPER + Space` 保留。写法：`hl.bind` 的选项 `release = true` 设置 `BIND_FLAG_RELEASE`（锁定版本 `src/config/lua/bindings/LuaBindingsToplevel.cpp`）；“按下与松开之间按了其他键（如 `SUPER + Q`）时不触发”由实现任务在虚拟机里验证。
- Super + N（caelestia 打开侧边栏：通知与工具）：ElyOS 同键打开控制中心，通知历史在控制中心里（第 9、10 节），功能对应。
- Ctrl + Alt + Delete 打开会话菜单、Super + L 锁屏：相同。
- Super + K（同时显示所有抽屉，`border/show-all-super-k`）：不做。control-center 与 ai-panel 互斥（2.1），同时显示所有抽屉与之冲突；组件逻辑保留。
- 窗口管理键（Super + T 终端、Super + Q 关闭、Super + F 全屏、Super + Alt + Space 浮动、Super + S 特殊工作区、Super + 数字切换工作区）：按“表外的窗口管理键位由 T5 自定”，不在本稿约束内。

### 2.3 启动器到 AI 的约定

- **前缀**：输入以半角 `?` 或全角 `？` 开头时进入“问 AI”模式：结果列表只剩一行“问 AI”，回车经同进程信号 `PanelState.aiAskRequested('<去掉前缀和首尾空白后的文本>')` 交由 ai-panel 打开面板并发送，启动器关闭（进程外仍可调 `qs ipc call ai-panel ask`）。去掉前缀后为空则回车无效果。
- **不带前缀也能问**：任何非空输入，结果列表最后一行固定是“问 AI”行；选中它回车，或在任意行上按 `CTRL + Enter`，效果同上（发送的是完整输入）。
- 选全角也认，是因为中文输入法开着时打出的问号默认是全角。

### 2.4 本地/云端标识规则

- 当前模式 = AI 面板里当前选中的提供方的 `kind`（D5：`ely.ai.providers.<名>.kind`；elyd 自带的对话模型为 `local`），由 `AiState.mode` 提供给其他模块；打开“只用本地”时只能选 `local`。
- 每条回复另有自己的去向标识：在发出请求的那一刻按实际请求的提供方确定，等待、流式输出、结束、出错期间一直显示，之后不随选择变化（第 11 节）。
- 标识组件 `ModeBadge`：胶囊（`radius.full`），高 `size.control.badgeHeight`，左右内边距 `space.sm`，图标 `memory` 或 `cloud`（`size.icon.sm`）+ 文字 `common.ai.mode.local` 或 `common.ai.mode.cloud`（`font.size.sm`、`font.weight.medium`）；本地是 `color.ai.localSubtle` 底、`color.ai.local` 字，云端是 `color.ai.cloudSubtle` 底、`color.ai.cloud` 字。未配置任何提供方时显示 `common.ai.mode.none`，`color.sunken` 底、`color.fgSubtle` 字（7.0:1）。这个状态下入口仍可点（打开的面板说明如何配置），所以文字不用禁用色。
- 出现位置：顶栏 AI 入口（横排，第 7 节）、启动器“问 AI”行、AI 面板标题栏、AI 面板每条回复的底部（记录这一条实际用的模式，切换模式后旧回复的标识不变）。

### 2.5 共用控件

- **开关**：跟随 caelestia（`sidebar/panel` 的“保持唤醒”开关）：轨道 `size.control.switchWidth` × `size.control.switchHeight`，`radius.full`；关为 `color.active` 轨道、`color.fgSubtle` 圆钮（钮里 `close` 字形），开为 `color.focus` 轨道、`color.onAccent` 圆钮（钮里 `check` 字形，`color.focus`）；拨动 `motion.duration.fast` + `motion.curve.standard`。
- **滑块**：轨道高 `size.control.sliderTrack`、`color.sunken`、`radius.full`；已填充段 `color.focus`；圆钮直径 `size.control.sliderThumb`、`color.fg`、`shadow.raised`。OSD 的竖向滑条见第 12 节。拖动时数值实时生效，不等松手。
- **输入框**：跟随 caelestia 的胶囊输入框（`launcher/apps`、`lock/locked`）：高 `size.auth.fieldHeight`（登录/锁屏）或 `size.launcher.inputHeight`（启动器）；`color.sunken` 底、单行 `radius.full`、多行（AI 面板）`radius.xxl`，无描边；聚焦时不加描边（光标即焦点），键盘焦点环只用于按钮类元素。
- **焦点环**：键盘焦点在任何可点元素上都画 `border.width.focus` 的 `color.focus` 外描边，外扩 `space.xxs`。鼠标点击不显示焦点环。
- **工具提示**：悬停 `motion.duration.tooltipDelay` 后出现，`color.tooltipBg` 底、`color.tooltipFg` 字、`font.size.sm`、`radius.full`、内边距 `space.xs` × `space.sm`，进出 `motion.duration.fast`。顶栏上的项不用工具提示，悬停也不出小窗（D26）；点击栏项打开小窗（第 7 节）。
- **加载指示**：直径 `size.icon.md` 的圆弧，描边 2，`color.fgSubtle`，每圈 `motion.duration.bootLoop` 匀速旋转，只在等待时出现。

### 2.6 开机 → 登录 → 桌面的连续性

1. **交接帧**（开机动画的最后一帧 = 登录界面的第一帧，逐项相同）：
   - 背景：整屏 `color.wallpaper.base`，没有其他图层。
   - 光晕：圆心在屏幕中心，直径 `size.boot.halo`，径向渐变中心色 `color.wallpaper.glowLocal`、边缘全透明，整体不透明度 `opacity.boot.haloMin`。
   - 圆环：标志的环（1.10 的几何），圆心在屏幕中心，直径 `size.mark.boot`，`color.fg`，不透明度 1。
   - 点：在 315°（缺口正中），直径 `size.boot.dot`，`color.ai.local`，不透明度 1。
   - 没有密码输入行，没有文字。
   - 尺寸与缩放（结果要求）：同一块显示器上，开机动画和登录界面首帧里光晕、圆环、点的**物理像素**尺寸和位置完全相同。唯一依据是这块显示器当前模式的物理像素高度 H：缩放系数 S = 2（H ≥ 1440）或 1（H < 1440）；两边最终的物理尺寸都等于令牌值 × S（例如圆环直径 = `size.mark.boot` × S，点直径 = `size.boot.dot` × S，光晕直径 = `size.boot.halo` × S），圆心都在这块显示器物理像素的正中。“这块显示器”指 Plymouth 的主显示器（脚本里的 window 0），登录界面在同一块显示器上画首帧。
2. **开机动画一侧**：
   - 已查证的事实（Plymouth 26.134.222 源码）：脚本里 `Window.GetWidth()` / `Window.GetHeight()` 返回 `ply_pixel_display_get_width/height`（`src/plugins/splash/script/script-lib-sprite.c` 的 `sprite_window_get_width/height`），不带序号时是所有显示器里的最大值，带序号（`Window.GetHeight(0)`）时是该显示器的值，即像素缓冲区的逻辑尺寸（`src/libply-splash-core/ply-pixel-buffer.c` 的 `logical_area`）；各显示器按最大尺寸居中排布（同文件 `script_lib_sprite_setup`），所以 window 0 的中心也是每块显示器的中心，等于物理尺寸除以 Plymouth 的设备缩放；绘制时再按设备缩放放大（同文件 `ply_pixel_buffer_adjust_area_for_device_scale`）。设备缩放默认按显示器 DPI 估算，结果为 1 或 2（`src/libply/ply-utils.c` 的 `get_device_scale`），可被环境变量 `PLYMOUTH_FORCE_SCALE` 或 plymouthd 配置文件里的 `[Daemon] DeviceScale` 覆盖（`src/main.c` 的 `load_settings`）。
   - 要求（缩放）：开机动画画到屏幕上的物理尺寸必须等于第 1 条的“令牌值 × S”，计入 Plymouth 已应用的设备缩放；不能把 `Window.GetHeight()` 当作物理高度。候选做法（未验证）：用 `[Daemon] DeviceScale=1` 把设备缩放固定为 1，此时 `Window.GetHeight()` 等于物理高度，脚本据此算 S 并选用 1x 或 `@2x` 图。具体做法由 T17 实现并验证。
   - 要求（交接帧上屏）：开机动画必须在显示器仍由 Plymouth 持有时切到交接帧，并且交接帧已经画到屏幕上，然后 Plymouth 才放开显示器（第 3 条）。不能依赖退出回调（`Plymouth.SetQuitFunction`）来画交接帧：审查指出保留画面的退出路径在执行退出回调之前已移除显示器。触发方式（T17 实现）：执行 `plymouth display-message --text=ely-handoff`，脚本的 `Plymouth.SetDisplayMessageFunction` 只认这个字符串，收到后停止循环并把三个精灵设成交接帧。plymouthd 先调处理函数再应答（`src/ply-boot-server.c` 处理 `PLY_BOOT_PROTOCOL_REQUEST_TYPE_SHOW_MESSAGE` 的分支），script 插件的 `display_message` 在脚本回调之后立即重画（`src/plugins/splash/script/plugin.c` 的 `display_message` 调 `script_lib_sprite_refresh`），所以命令返回时交接帧已经画出，不用等刷新周期。不用 `plymouth update --status`：同文件的 `update_status` 只调脚本回调、不重画，要等下一次刷新；而紧接着的 `plymouth deactivate` 先暂停显示（`src/main.c` 的 `on_deactivate` 调 `ply_device_manager_pause`），交接帧可能画不上。
3. **交接时机**（T17 按实测改写）：
   - 顺序：① greetd 启动之前，交接帧上屏（第 2 条），接着 `plymouth deactivate`：Plymouth 交出 DRM master、停止绘制，但不释放正在显示的帧缓冲，画面停在交接帧；② greetd 启动登录用的 Hyprland；③ 登录界面画出首帧之后才执行 `plymouth quit --retain-splash`。系统默认的、不带 `--retain-splash` 的退出（`plymouth-quit.service`）和等它的 `plymouth-quit-wait.service` 不再随 `multi-user.target` 启动，greetd 也不等它们（NixOS 的 `services.greetd.greeterManagesPlymouth`）。
   - 谁触发退出：plymouthd 只接受 root 的请求（`src/ply-boot-server.c` 的 `ply_boot_connection_is_from_root`），登录界面以 greeter 用户运行，所以由它报告首帧、root 的单元执行退出：登录界面收到窗口第一次 `frameSwapped` 时写 `/run/ely-boot/greeter-drawn`，systemd 路径单元 `ely-boot-quit.path` 监视这个文件的修改，启动执行退出的 `ely-boot-quit.service`。
   - 设了 `ely.desktop.autoLogin.user` 时开机不经过登录界面，以上交接不启用：Plymouth 按 NixOS 默认由 `plymouth-quit.service` 退出，greetd 等它退出后直接启动桌面会话（`checks/test/autologin.nix` 验证配置）。
   - `ely-boot-quit.service` 执行一次后保持 active 到关机，注销后新的登录界面再写这个文件不会再触发退出。
   - 原稿的顺序（先 `quit --retain-splash`，再由 greetd 启动 Hyprland）做不到：退出时 Plymouth 拆除设备，drm 渲染插件经 `ply_renderer_close` → `unmap_from_device` → `ply_renderer_buffer_free` 对正在扫描输出的缓冲调 `drmModeRmFB`（`src/plugins/renderers/drm/plugin.c`），内核随即关掉这个 CRTC；`--retain-splash` 只是不先清屏。只要 Plymouth 早于下一个 DRM 客户端退出，屏幕必然变黑，T17 的截帧里实测出现了纯黑帧和控制台光标。
   - 文本控制台不进 tty1（启用登录界面时）：greetd 启动会话前把目标 VT 设为文本模式并清屏（greetd 的 `greetd/src/session/worker.rs`），tty1 若有 fbcon 就会在交接帧上画出整屏黑色，直到登录用 Hyprland 画出首帧（VM 实测约 10 s）。内核参数 `fbcon=vc:2-63` 让 fbcon 只接管 tty2 起的 VT，tty1 是 dummy 控制台。代价：tty1 上没有文字。登录用 Hyprland 起不来时画面停在开机画面，切到 tty2（Ctrl+Alt+F2）由 logind 起 getty 登录文本控制台（test-boot 验证）。开机失败进 emergency shell 时，它的 sulogin 用系统控制台 `/dev/console`，即前台的 tty1，屏幕上看不到，tty2 也没有 getty（logind 未启动）；恢复办法是在启动菜单里选上一代系统，或编辑这一项的内核参数去掉 `fbcon=vc:2-63`（开 Secure Boot 时参数在签名之内，改不了，只能选上一代）。
   - Hyprland 接管显示的一段（D18）：登录用 Hyprland 首次设模式时，主平面换成它还没画的 swapchain 缓冲，屏幕纯黑，直到它画出首帧（VM 的软件渲染上约 1 s；真机上的时长未验证）。不改 Hyprland。登录用 Hyprland 在登录界面的面打开前背景为黑，收到命名空间 `ely-greeter` 的 `layer.opened` 后改为 `color.wallpaper.base`（登录界面淡出时露出的底色）：登录界面起来之前（VM 上 1–2 s）它画的帧除指针外纯黑，屏幕从接管到交接帧只有一段黑，不出现没有光晕的纯底色帧（T69b 实测曾出现）。
   - 验收（T17）：从来宾第一次出图起逐帧截图。主平面的帧缓冲仍属 Plymouth 时，无纯黑帧、无控制台文字；换成登录用 Hyprland 的之后、它第一张非黑帧之前，只允许一段连续的纯黑帧；之后不许再黑；控制台帧始终不许。test-boot 在来宾里逐次读主平面正在显示的帧缓冲（属主取自 DRM debugfs，像素经 `GETFB2` 映射读出）判前两条，宿主截帧判黑帧只成一段且只在来宾见到 Hyprland 黑缓冲时出现、控制台帧不出现。开机动画最后一帧与登录界面首帧在以显示器中心为圆心、直径 `size.boot.halo` × S 的区域内逐像素比对一致，这一项归 T33（登录界面外观返工），容差由 T33 定，判据按 D18 写。
4. **登录界面一侧**：首帧逐项等于交接帧（登录界面用 QML 自己画同样的光晕、环、点，不读 Plymouth 的图片）。登录用的 Hyprland 给这块显示器设缩放 S（同一规则，由 H 算出），QML 里令牌值是逻辑像素，乘以 S 即第 1 条的物理尺寸；按物理高度设缩放的具体写法由 T16 实现并验证。首帧之后才开始过渡到登录界面自己的状态，按第 4 节“动效”的“交接”一段：正中的圆角方块转正并展开成大卡（锁屏入场的形态），标志随卡移到卡顶并缩到 `size.mark.greeter`，光晕淡出到 0，壁纸光团从 0 淡入。整个过程没有一帧是纯黑，也没有控制台文字。
5. **登录 → 桌面**：按第 4 节“登录流程”，登录界面先淡出到 `color.wallpaper.base`，再启动用户会话；用户会话的 background 以 `color.wallpaper.base` 开始、光团从 0 淡入（第 6 节“动效”），侧栏与边框随后从左、四周长出（第 7 节“动效”），看起来是登录卡消失、壁纸重新亮起、外壳长出来。

### 2.7 日期与时间

- 所有界面（顶栏、登录、锁屏、通知历史、控制中心月历）的日期、星期、月份一律按 zh_CN 区域格式化，与系统或进程的 `LANG` 无关（登录界面以 greeter 用户运行，不能依赖其环境的区域设置）。
- 唯一写法：`Qt.locale("zh_CN").toString(<Date>, <格式串>)`，格式串取 `common.format.*` 的文案值。QML 的 `Locale.toString(Date, string)` 自 Qt 6.5 起提供，锁定的 `qt6.qtbase` 是 6.12.0。
- 禁止用 `Qt.formatDateTime` / `Qt.formatDate` / `Qt.formatTime` 传字符串格式。在锁定的 Qt 6.12.0 上用 `qml` 运行器实测（offscreen，`LANG=C.UTF-8`，日期 2026-12-07 周一 14:32）：
  - `Qt.formatDateTime(d, "M月d日 dddd ddd")` → `12月7日 Monday Mon`（英文，不可用）
  - `Qt.locale("zh_CN").toString(d, "M月d日 dddd ddd HH:mm")` → `12月7日 星期一 周一 14:32`
- 月历的星期行用 `Qt.locale("zh_CN").dayName(<0–6>, Locale.NarrowFormat)`（0 为周日）；月历标题用 `control.calendar.title` 填 `{year}`、`{month}` 两个数字。

### 2.8 边框与抽屉（整体形态）

**caelestia 的表现**（`background/desktop-empty`、`border/all-panels`、`border/show-all-super-k`、`border/hide-all-super-k`）：

- 屏幕四周一圈不透明的边框，上、右、下各 10 px（README：`border.thickness = 10`），左边加宽成 60 px 的竖向侧栏（x 0–59，第 7 节），颜色同边框。边框围出的区域是一个圆角矩形，内圈圆角 25（README：`border.rounding = 25`；量法见 1.5）。桌面和窗口都在这个圆角矩形里，边框内边向里投一圈暗边（1.7）。
- 每个面板都是从某一段边框鼓出来的抽屉：与边框同色、不透明、无描边；抽屉外角圆角 25；抽屉两侧与边框相接处各有一个半径 25 的内凹圆角，看起来像边框“流”出了一块。各抽屉的位置：

| 抽屉 | 依附的边 | 位置（1280 × 800 上量到） | 证据 |
| --- | --- | --- | --- |
| dashboard | 上边 | 水平居中，x 229–1099，下沿 y 557（随标签页变化，1.8） | `dashboard/tab-dashboard-static` |
| 启动器 | 下边 | 水平居中，x 349–980，上沿 y 386（随结果行数变化） | `launcher/apps` |
| 侧边栏 | 右边 | 全高，左沿 x 839 | `sidebar/panel` |
| utilities（提示框与工具） | 右下角 | x 840–1270，上沿 y 233 | `utilities/panel` |
| 会话菜单 | 右边 | 垂直居中，左沿 x 1168 | `session/menu` |
| OSD | 右边 | 垂直居中（y 约 228–572），左沿 x 约 1217 | 序列 `osd/volume-in`：约 0.57 s 起 OSD 从右边展开，约 0.77 s 左沿到 x 约 1219，约 1.06 s 起到录制结束（约 2.24 s）不再变化：完全展开，两根滑条 |
| 通知弹出 | 右上角 | x 840–1270，下沿 y 92（一条时） | `notifications/toast-two` |
| 侧栏弹出小窗 | 侧栏右沿 | 与悬停的侧栏项垂直对齐，右沿随内容（活动窗口小窗到 x 485） | `bar/popout-active-window` |

- 侧边栏打开后，桌面圆角矩形的右下、右上内圆角移到侧边栏左沿（`notifications/history`：窗口在 x = 840 处被侧边栏盖住，盖住处是圆角）。
- 唤起方式：dashboard 在指针碰到上边框中段时展开（README：`dashboard.showOnHover = true`），离开抽屉即收回（`dashboard/close-leave`）；侧栏弹出小窗在指针悬停侧栏项时出现（README：`bar.popouts.activeWindow / tray / statusIcons`）；启动器、侧边栏不随悬停展开（README：`launcher.showOnHover = false`、`sidebar.showOnHover = false`），由快捷键或点击唤起。悬停上边框中段时直接展开成 dashboard，没有单独的“加厚”一步：`dashboard/hover-top-edge-rest`（指针一步放到 (640, 1) 后不动）与 `dashboard/open-hover-top-edge`（指针 12 步从屏幕中央移上去）各采集 5 次（1.8），指针到达后的第一帧变化就是 dashboard 已展开到下沿 y 95–295，之后连续展开，没有一帧只出现一段几十像素高的加厚；指针到达到这一帧，前者 121–233 ms，后者 291–364 ms（4 次；另一次渲染卡顿，录制的 2 s 内没有展开）。本次采集里，前者指针约 0.35 s 到达、约 0.49 s 的帧里下沿已到 y 约 142；后者约 0.60 s 到达、约 0.88 s 的帧里下沿已到 y 约 159。此前一次采集记下的“先出现约 30 px 的加厚、两步相隔约 1.3 s”（那次帧很稀，最大帧间隔约 297 ms）未能复现，本稿不采用。
- 同时打开多个抽屉时各自独立展开收回（`border/show-all-super-k`），重叠处后打开的在上。

**ElyOS 的做法**（与它一致）：

- **边框**：由 bar 模块绘制（第 7 节），每块屏一组。边框左、右、下厚 `size.frame.thickness`（新增，10），上边是高 `size.bar.height`（40）的顶栏（D22；caelestia 是左边 60 宽的竖栏）；颜色 `color.bg`，不透明；内圈圆角 `radius.frame`（新增，25）；向桌面内侧投 `shadow.frame`。
- **独占区**：显示器的保留区为上 `size.bar.height`、左右下各 `size.frame.thickness`；窗口再离保留区边 `size.window.gapsOut`（2.9）。实现提示：layer-shell 表面只能在一条边上声明独占区，可用四个只声明独占区的表面（namespace 同为 `ely-bar`）加一个铺满全屏、只在边框处接收输入的绘制表面；具体做法由实现任务定并测试。
- **抽屉**：control-center、ai-panel、launcher、notifications、osd、session 都画成抽屉：
  - 形状：一个 QML `Shape`，贴边框的一边向外延伸 `size.frame.thickness` 盖住边框（看不出接缝），两侧与边框相接处画半径 `radius.frame` 的内凹圆角，外角 `radius.frame`；填充 `color.bg`；阴影 `shadow.frame`。
  - 位置：各节“ElyOS 的做法”写明依附的边和对齐方式，沿用上表 caelestia 的位置。
  - 动效：1.8 规则 1：展开时贴边的那条边不动，形状沿展开方向长大；内容按最终尺寸布局、随形状裁切显出。
- **控制中心不悬停展开**（D22 (4)，T29）：上沿是顶栏，不再有上边框中段的抽屉和悬停展开。控制中心是从状态胶囊长出的钉住的栏小窗（第 10 节）：点状态胶囊、时钟或 `SUPER + N` 打开，按 `Esc`、点面外或再点状态胶囊、时钟收回；悬停状态胶囊不打开任何面（D26）。
- 互斥：control-center 与 ai-panel 的互斥（2.1）保留：组件逻辑不变，抽屉形态只改视觉。
- **从栏长出的面：互斥与钉住（D22 (8)）**。栏小窗、托盘菜单、AI、天气、控制中心、会话菜单都是从栏项长出的面，同一时刻只开一个；control-center 与 ai-panel 的互斥是它的一部分。
  - 不悬停打开（D26，用户要求：悬停预览与点击弹出重合）：指针停在栏项上不打开任何面，栏项只有悬停底色；面只由点击或快捷键打开。指针离开栏与面不收回面；托盘菜单开着子菜单时，指针离开按 2.10 的关闭延时关子菜单。
  - 钉住：打开的面都是钉住的。悬停别的栏项不替换它；按 `Esc`、点面外或再点该栏项收回。钉住期间点别的栏项，换成那一项的面，仍钉住。多块屏时全局只钉住一个：一块屏的面钉住，其他屏开着的面收回；在任一块屏上点面外、按 `Esc` 都收回它；它所在的屏被拔掉时不再有钉住的面。实现（T27e2，`Popout.qml`、`Bar.qml` 的 `pinnedPopout`，钉住的是哪个只由它决定）：钉住时小窗取键盘（独占），指针在哪块屏 `Esc` 都到它，先关托盘的子菜单，没有子菜单时收回；钉住期间每块屏的小窗表面都铺满栏以下整屏、整块接收输入（同控制中心的做法），点在钉住的抽屉与托盘菜单卡片之外即由 `Bar.qml` 收回钉住的面，这一下不传给下面的窗口。不用 Hyprland 的焦点抓取：抓取开始时它把键盘交给指针下的抓取表面（栏），小窗收不到 `Esc`（`src/managers/SeatManager.cpp` 的 `refocusGrab`）；层表面转为键盘独占时它又结束已有抓取（`src/desktop/view/LayerSurface.cpp`）。点击打开的栏项（T27e2、D26）：活动窗口标题、天气、托盘 `more_horiz` 项（左键）与托盘图标（右键，收进 `more_horiz` 的也一样）；AI 入口（T34）、状态胶囊与时钟（T29）的点击打开从栏长出的 AI 弹窗与控制中心，也是钉住的；会话按钮的点击长出会话菜单（T30，第 13 节），也是钉住的。
  - 替换：已开着的面换成另一项时不先收回再展开，同一个面按 1.8 的液态动效移到新栏项、换成新尺寸（换位）。
  - 不在此列：通知弹出、OSD、启动器不从栏长出，与这些面各自独立。

### 2.9 窗口与工作区（Hyprland）

**caelestia 的表现**（dots 仓库的 `hypr/` 配置下的 Hyprland 0.57.2）：

- 间距（`windows/one-window`、`windows/two-windows`）：窗口边框离边框内边 20 px；两个并排窗口的边框之间 10 px（每侧 5）。
- 边框与圆角：活动窗口边框 1 px，青色（在默认配色下量到 #8ebfbb）；窗口圆角约 12（1.5）；活动窗口外有一圈约 10 px 宽的青色光晕（`windows/one-window` 第 400 行：x 70–79 从 #151615 渐变到 #1b2928，第 80 列是边框）。
- 打开窗口（`windows/open-first`、`windows/open-second`）：窗口从约 85% 大小放大到原大并淡入，约 250 ms；随后活动边框的亮段沿窗口边绕行一段（从右边经底边到左边），约 350 ms，整段约 600 ms。
- 关闭窗口（`windows/close-one`）：被关的窗口原地缩小并淡出，约 200 ms（序列 `windows/close-one`：约 0.46 s 首次变化，约 0.58–0.65 s 的几帧里被关的窗口已缩小、只剩描边，还没有消失）；剩下的窗口同时从原平铺位置移动、放大到新位置，整段约 590 ms。
- 工作区切换（`windows/workspace-2`、`windows/workspace-1`）：整屏窗口水平平移，切到编号更大的工作区时向左移出，约 300 ms；侧栏上的工作区指示同时移动（第 7 节）。
- 全屏（`windows/fullscreen-on`、`windows/fullscreen-off`）：窗口放大到整屏，盖住边框和侧栏，约 530 ms；退出时反向，约 680 ms。
- 浮动 / 平铺切换（`windows/float-toggle`、`windows/tile-toggle`）：窗口移动并改变大小到新位置，约 540 ms。
- 特殊工作区（`windows/special-open`、`windows/special-close`）：打开一个空的特殊工作区时，桌面上看不到动画，侧栏工作区指示变化。

**意图感知工作区**（ElyOS，D59）：外壳启动时先告诉插件没有当前意图（`hl.plugin.ely.intent(0, 0)`），之后每次收到桥的意图行（含与上次相同时；桥不在时按没有），调 `hl.plugin.ely.intent(<意图 ID>, <创建时间>)`，没有为 `0, 0`。外壳不在运行时插件保留最后告知的值。插件以 ID 与创建时间认意图（清除后 ID 从 1 重新编号）。一个意图第一次成为当前意图时，ely-hyprland 插件记下当时聚焦的工作区，之后不改；意图变化时不切换工作区（意图在用户打字时自动变化，D58）。`SUPER + I` 切到当前意图记下的工作区，没有当前意图或没记过时不动。记录只在 Hyprland 进程内，Hyprland 重启后清空。

**ElyOS 的做法**（与它一致，令牌生成，写法见第 0 节“曲线”）：

- `hl.config({ general = { ... } })`：`gaps_in` = `size.window.gapsIn`（新增，5），`gaps_out` = `size.window.gapsOut`（新增，20），`border_size` = `border.width.window`（改为 1），`col.active_border` = `color.focus` 到 `color.focusSubtle` 的渐变（让边框绕行能被看到），`col.inactive_border` = `color.border`。
- `decoration`：`rounding` = `radius.xl`；`shadow` 用 `color.focus` 作颜色、`range` = `size.window.glow`（新增，10），只给活动窗口（`decoration:shadow:color_inactive` 取全透明）；`blur.enabled = false`（外壳面板不透明，见 1.7）。
- 动画叶子（`hl.animation`）：
  - `windowsIn` = `motion.duration.base` + `motion.curve.emphasized`，`style = "popin 85%"`（观察值约 250，取最近的 `motion.duration.base`；新增 `motion.scale.window` = 0.85，观察值）；
  - `windowsOut` = `motion.duration.base` + `motion.curve.accelerate`，`style = "popin 85%"`；
  - `windowsMove` = `motion.duration.drawerIn` + `motion.curve.drawerIn`（观察值约 540–590，浮动切换与关闭后补位）；
  - `workspaces` = `motion.duration.slow` + `motion.curve.drawerIn`，`style = "slide"`；
  - `fade` = `motion.duration.base` + `motion.curve.standard`；
  - `border` = `motion.duration.base` + `motion.curve.standard`；
  - `borderangle` = `motion.duration.slow` + `motion.curve.standard`，`style = "once"`（获得焦点时亮段绕行一次；观察值约 350，取最近的 `motion.duration.slow`）。
  - 叶子名与 `style` 取值核对自锁定版本：`windowsMove`、`borderangle` 是 `src/config/shared/animation/AnimationTree.cpp` 建的节点（`windowsMove` 的父节点是 `windows`），`borderangle` 由 `src/render/decorations/CHyprBorderDecoration.cpp` 用于边框渐变；以 `angle` 结尾的叶子只接受 `loop` 或 `once`，`popin <百分比>` 用于 `windows*`（`src/animation/AnimationManager.cpp`）。
  - 光晕用 `decoration:shadow`（窗口外侧），不用 `decoration:glow`：后者在锁定版本里是“inner glow”（`src/config/values/ConfigValues.cpp`），画在窗口内侧，与观察到的外侧光晕不符。
- 外壳图层不由 Hyprland 做动画（1.7 的 `no_anim` 规则）。

### 2.10 界面规则（D17）

D17 的五条对所有界面生效，T26–T35 的完成标准都含此节。下面三张表给出可检查的内容；表里每一行对应一条返工任务。

**次要操作及其出现条件**。“出现”指淡入，`motion.duration.fast` + `motion.curve.standard`；条件不再成立后淡出，同一时长。四种条件：指针在该区域内；键盘焦点在该区域内（含区域里的控件）；区域所在列表正在滚动（滚轮、键盘、拖动滚动条均算），滚动停止前视口内的每个区域；开始操作该区域（拖动、选中文字、按住）。下表“区域”一栏写明以哪块为准。

| 界面 | 次要操作 | 区域 | 平时 | 归属 |
| --- | --- | --- | --- | --- |
| 通知气泡（第 9 节） | 展开 / 收起正文的 `expand_more` 按钮 | 该气泡 | 隐藏 | T28 |
| 通知历史（第 9 节） | 每行的关闭按钮 | 该行 | 隐藏 | T28 |
| 通知历史（第 9 节） | “清除全部” | 历史区 | 隐藏（历史为空时始终不显示） | T28 |
| 控制中心媒体页与概览媒体卡（第 10 节） | 上一首、下一首（播放 / 暂停常显） | 媒体页 / 媒体卡 | 隐藏 | T29b |
| 控制中心月历卡（第 10 节） | 左右翻月箭头、回到本月 | 月历卡 | 隐藏 | T29b |
| AI 面板（第 11 节） | 回复底部的复制、重试 | 该条回复 | 隐藏（原稿“回复结束后出现”改为此条） | T34 |
| AI 面板（第 11 节） | 头部的新对话按钮（关闭按钮、“只用本地”开关常显） | 面板头部 | 隐藏 | T34 |
| 登录界面（第 4 节） | 上一个 / 下一个用户 | 头像与输入卡 | 隐藏（只有一个用户时始终不显示） | T33 |
| 登录界面（第 4 节） | 重启、关机按钮 | 屏幕右下角电源区 | 隐藏 | T33 |

顶栏、启动器、OSD、会话菜单、锁屏、壁纸没有次要操作：顶栏项和会话菜单的四项都是主操作，启动器的“问 AI”行只在输入后出现。

**多级菜单**（只有托盘菜单，第 7 节，T27b、T27d2）：第一级在从栏下沿向下长出的面里（2.8、1.8），子菜单从它的左右两侧飞出；下表的延时与安全三角区对每一级子菜单生效。

| 项 | 值 |
| --- | --- |
| 开启延时 | `motion.duration.menuOpenDelay` = 200 ms：指针停在有子菜单的项上满 200 ms 才打开子菜单；点击或按 `→` 立即打开，另一项已打开的子菜单随即关闭；悬停时另一项的子菜单已打开，等它按关闭延时关闭后再打开；到期时按指针当时所在的项重新判断，该项已不在指针下（指针移动或列表滚动）、不可用或没有子菜单则不打开；滚动把另一项带到指针下时，该项重新计 200 ms |
| 关闭延时 | `motion.duration.menuCloseDelay` = 300 ms：指针离开父项、子菜单和安全三角区满 300 ms 才关闭子菜单；指针在三角区内时不计时，回到三处任一处则取消关闭；指针离开整个小窗时子菜单同样按关闭延时关闭，小窗保持打开（D26）；滚动把已打开子菜单的父项带离指针时按指针离开处理；计时只在指针离开三处时开始（按键打开、指针从未到过的子菜单不计时）；指针不动而父项、任一级子菜单的卡片或屏幕变化时同样判定，离开则开始计时、回到则取消，每一级都如此 |
| 安全三角区 | 指针从父项移向子菜单时，以当前指针坐标与子菜单靠近父菜单一侧的上、下端点连成三角形（指针每移动一次，新位置在旧三角形内则以新位置为顶点）；指针在三角形内时子菜单保持打开，途经的其他项不触发开启延时；指针离开三角形后按普通悬停处理 |
| 展开方向 | 子菜单在父菜单右侧飞出，第一项的顶边与父项顶边对齐；右侧放不下时改到左侧（尺寸上限保证至少一侧放得下）；更深一级沿上一级的方向继续，那一侧放不下时才换到另一侧；下沿越出屏幕时上移到贴住屏幕下沿 |
| 尺寸上限 | 每一级菜单的宽、高都有上限：第一级宽不超过 `size.bar.popoutPreview` 与左右边框转角之间的宽度，高不超过栏下沿到下边框转角的高度，子菜单宽不超过父菜单左右两侧中较宽一侧的屏幕宽度、高不超过屏幕，从不盖住父菜单。超高时内容竖向滚动，每次打开的子菜单从顶部开始，滚动后按指针所在的项重新判断悬停，键盘选中项（含按键打开时的第一项）滚入视野；超宽时宽取上限，标签末尾省略，不横向滚动 |
| 外观 | 子菜单是小抽屉：`color.bg`、`radius.xxl`、`shadow.floating`，内边距 `space.sm`；菜单项上下内边距 `space.sm`，指针或键盘所在项与已打开子菜单的父项底色 `color.hover`（`radius.lg`）；复选项前 `check_box` / `check_box_outline_blank`，单选项前 `radio_button_checked` / `radio_button_unchecked`；不可用项 `opacity.disabled` |
| 键盘 | 打开的小窗独占键盘（2.8），点击菜单后菜单取得小窗里的焦点；`↑` / `↓` 移动，`→` / `Enter` 打开子菜单并选中第一项（`Enter` 在无子菜单的项上执行该项），`←` / `Esc` 关闭当前子菜单回到父项；指针停在该父项上不重新打开它，指针离开该项后恢复悬停打开 |

延时取值是假设（取推荐项，TASKS.md T25a）。偏离 caelestia：它的托盘菜单在同一个小窗里切入子菜单（锁定版本 `modules/bar/popouts/TrayMenu.qml` 是 `StackView`，点有子菜单的项 `push` 子菜单页，子菜单页的菜单项之后、页底一行 `chevron_left` 返回；对照采集里 nm-applet 的菜单没有子菜单，序列看不到这一步）。D17(2) 要求父菜单与子菜单同时可见、有安全三角区，同窗切入做不到，按 D17 优先改为侧向飞出。

**按 D17(4) 处理的文案 key**（标语、副标题、次级标签、解释文字；D4 的错误与空状态、D5 的本地 / 云端标识、只写控件名称的工具提示不在此列）：

| key | 现文 | 处理 | 归属 |
| --- | --- | --- | --- |
| `launcher.search.placeholder` | 搜索应用 | writer 改短为控件名称，不提示前缀；W2 的改写“搜索应用，或先输入 ? 问AI”是解释文字，不采用 | T31 |
| `launcher.hint.open`、`launcher.hint.ask_ai`、`launcher.hint.prefix`、`launcher.hint.ask_ai_prefix_mode`、`launcher.hint.close` | 提示行 | 删除提示行与这五个 key | T31 |
| `session.greeting` | 要做什么，{user}？ | 删除 | T30 |
| `session.hint` | Esc取消，L锁定，O注销，R重启，P关机 | 删除 | T30 |
| `ai.welcome.title` | 有什么想问的 | 删除；空对话只显示建议按钮 | T34 |
| `ai.welcome.body` | 在下面输入即可开始，上方会显示这次用的是本地还是云端。 | 删除 | T34 |
| `ai.local_only.hint` | 打开后，对话内容不会离开这台电脑，也不会发到云端。 | 删除；开关只用 `ai.local_only.label` | T34 |
| `ai.provider.picker` | 选择本地或云端的AI | writer 改写为控件名称 | T34 |
| `bar.session.tooltip` | 锁定、注销、重启或关机 | T27 改写为控件名称；D26 删除 | T29e |
| `bar.dnd.tooltip` | 勿扰已打开，普通通知不再弹出 | T27 改写为状态名称；D26 删除 | T29e |
| `bar.ai.tooltip`、`bar.network.*.tooltip`、`bar.volume.tooltip`、`bar.volume.muted.tooltip`、`bar.battery.tooltip`、`bar.battery.charging.tooltip` | 栏项小窗里的说明 | D26 删除：栏项悬停不出小窗，状态胶囊点击打开控制中心 | T29e |

T25a 删去了当时没有任何源码引用的 11 个 key（`control.media.*` 7 个、`control.calendar.*` 4 个，原文见提交 882f3a4 的 `shell/strings/zh_CN.json`）；T29b 实现媒体页与月历时按原文加回。此后 `rule-strings-used` 要求 `zh_CN.json` 的每个 key 都被 `shell/`、`greeter/`、`lock/` 的源码引用：完整 key 出现在某个引号里（任何字符串都算，包括与取文案无关的）。源码不用模板字符串拼 key；拼出来的 key 会被判为未引用。

**D17 逐界面核对表（T38）**：

| 界面 | 截图 | 结论 | 核对要点与小修 |
| --- | --- | --- | --- |
| 顶栏 | `docs/screenshots/bar.png`、`docs/screenshots/bar-tray-menu.png` | 通过 | D17(1) 无次要操作；D17(2) 托盘多级菜单具开启/关闭延时与安全三角区，小修 `shell/modules/bar/TrayMenu.qml` 使按键打开子菜单且指针在打开项外时不误置安全三角（避免指针离开三角区时误启关闭计时）；D17(3) 与边框一体无多余分割线（菜单分隔线取自 DBusMenu）；D17(4)(5) 无标语/副标题/解释文字，靠排版与间距区分 |
| 天气 | `docs/screenshots/weather.png` | 通过 | D17(1) 无次要操作；D17(3) 单面呈现当前天气与 5 天预报，无套卡与分割线；D17(4)(5) 仅温度、状况、地名与逐日星期/温度范围（另含未配置/加载/失败状态），层级靠字号、字色与列对齐 |
| 启动器 | `docs/screenshots/launcher.png` | 通过 | D17(1) 无次要操作（“问 AI”行仅输入后出现）；D17(3) 单抽屉、底部搜索胶囊与选中底块，无套卡与分割线；D17(4)(5) 占位为“搜索应用”，提示行已删，小修 `shell/modules/launcher/{ResultRow,Launcher}.qml` 去掉行内 `.desktop` 副文字（`GenericName` 仍参与搜索匹配，`Comment` 不参与）并重导出截图 |
| 通知 | `docs/screenshots/notifications.png`、`docs/screenshots/control-center-notifications.png` | 通过 | D17(1) 气泡展开钮、历史行关闭钮与“清除全部”平时均隐藏，小修 `shell/modules/notifications/HistoryGroup.qml` 使组重排移位在静止指针下即时重算行关闭钮与徽章命中，T38b 将通知组拖动状态接入 `NotificationHistory.qml` 使拖动期间（含焦点在历史区外且历史区收缩/指针离开）“清除全部”保持显出、松手后淡出；D17(3) 抽屉内单层通知/分组卡，无卡套卡与分割线；D17(4)(5) 无标语与解释文字，空态与错误条属 D4 |
| 控制中心 | `docs/screenshots/control-center.png`、`docs/screenshots/control-center-media.png`、`docs/screenshots/control-center-performance.png`、`docs/screenshots/control-center-notifications.png` | 通过 | D17(1) 概览媒体卡与媒体页上一首/下一首、月历翻月与回到本月平时均隐藏，小修 `shell/modules/control-center/MediaPage.qml` 在拖动进度条指针移出页外时保持显出；D17(3) 单面布局、无卡片网格、标签排下无分割线；D17(4)(5) 磁贴副文字为实时状态，层级靠排版与间距 |
| AI 面板 | `docs/screenshots/ai-panel.png` | 通过 | D17(1) 头部新对话钮在标题行悬停或获焦点时淡入，回复复制与重试钮在回复悬停、获焦点（选中文字即获焦点）或消息区滚动时淡入；D17(3) 标题行、消息区、输入区同面无套卡与分割线；D17(4)(5) 已删欢迎语与说明，保留 D5 模式标识与 D4 错误/不可用文案 |
| OSD | `docs/screenshots/osd.png` | 通过 | D17(1) 无次要操作；D17(3) 单抽屉内两根竖向滑条，无套卡与分割线；D17(4)(5) 无可见文字，仅图标与填充长度 |
| 会话菜单 | `docs/screenshots/session-menu.png` | 通过 | D17(1) 无次要操作；D17(3) 单面四枚圆角图标按钮，无遮罩、无套卡与分割线；D17(4)(5) 已删问候语与提示行，标签仅作屏幕阅读器名称，错误卡属 D4 |
| 锁屏 | `docs/screenshots/lock.png` | 通过 | D17(1) 无次要操作；D17(3) 小修 `lock/LockSurface.qml` 去掉大卡内左右栏的 `color.surface` 嵌套卡底并重导出截图，保留三栏布局靠对齐与留白区分，无嵌套卡片与分割线；D17(4)(5) 仅时钟、日期、头像首字、未读数、密码占位及 D4 空态/错误提示 |
| 登录 | `docs/screenshots/greeter.png` | 通过 | D17(1) 右下角电源按钮平时隐藏、悬停或获焦点时淡入；多用户切换箭头在指针入卡、焦点在卡内（密码框或箭头）或切换动画期间显示，指针与焦点离卡后淡出；D17(3) 单居中卡无套卡与分割线；D17(4)(5) 仅标志、时钟、日期、头像、用户名与密码占位，错误条与无用户提示属 D4 |
| 开机动画 | `docs/screenshots/boot-05.png`、`docs/screenshots/boot-password.png`、`docs/screenshots/boot-password-cleared.png` | 通过 | D17(1)(3)(4)(5) 纯底色上仅光晕、标志及 LUKS 锁图标与圆点，无文字、无框、无分割线 |

### 2.11 引导菜单（T77）

- 平时不显示，开机从固件画面直接进入开机动画。开机时按住上方向键显示菜单，方向键选择，回车启动。按住 `1`–`9` 或小写 `l` 不显示菜单，直接启动：数字是第几项，超出项数取最后一项；`l` 是从默认项起第一个 Linux 项，通常就是默认项。
- 不开 Secure Boot（systemd-boot）：条目名为 `ElyOS`；有多代系统时 systemd-boot 自己在名字后加代号与构建日期。之后是 AI 代的条目（`docs/elyd.md` 第 3 节的开机菜单）。
- 开 Secure Boot（lanzaboote）：条目名由 lanzaboote 写进签名的映像，只有一代时也是 `ElyOS <NixOS 代号> <版本> (Linux <内核版本>) (Generation <n>, <构建日期>)`。之后是 AI 代的条目，标题同上。
- 菜单由 systemd-boot 画在固件的文本控制台上，字体、布局不能改，颜色保持它的默认；能控制到的程度与理由见 TASKS.md D83。
- 截图：`docs/screenshots/boot-menu.png`，不开 Secure Boot 时的菜单。

## 3. 开机动画（Plymouth）

### caelestia 的表现

caelestia 没有开机动画：shell 与 dots 的 README 都不涉及；对照虚拟机由 greetd 自动登录，开机过程中没有它的画面。

### ElyOS 的做法

沿用的形态与动效：开机动画不是面板，对应 caelestia 锁屏入场的第一段：全屏背景上只有正中一个小图形在动（`lock/lock-super-l`：正中一个转动的圆角方块和锁图标）。ElyOS 的小图形是标志，点沿环转动。开机到登录的衔接沿用锁屏入场的后一段：正中的小方块展开成大卡（第 4 节“动效”）。本节的布局、状态、动效、操作保持原样。

#### 布局

```
┌──────────────────────────────────────────────┐
│                                              │
│                                              │
│                  ░░░░░░░░░                   │  ← 光晕 halo，直径 size.boot.halo
│                ░░  ◜‾‾‾‾◝ ●░░                 │     ● = 点，沿环运动
│                ░░ (       )░░                 │  ← 标志，直径 size.mark.boot
│                ░░  ◟____◞  ░░                 │
│                  ░░░░░░░░░                   │
│                                              │
│                                              │
│                   ▢ ••••                     │  ← 只在需要密码（磁盘加密）时出现
└──────────────────────────────────────────────┘
背景：color.wallpaper.base 纯色，铺满
```

- 整屏背景 `color.wallpaper.base`；内容在屏幕正中。
- 三个图层：光晕（halo）、圆环（ring，即标志去掉点）、点（dot）。
- 密码输入（只在 initrd 需要解锁磁盘时出现）：标志下方 `space.xxxl` 处（自标志外框底边 `centre_y + size.mark.boot × S / 2` 量到密码行顶边），一个锁图标（`size.icon.lg`、`color.fgSubtle`）+ 一行圆点（直径 `space.sm`、`color.fg`，每输入一个字符多一个，上限取 32 与当前屏宽扣除两侧各 `(space.lg + motion.distance.nudge) × S` 后可容纳圆点数的较小值；超出上限后继续接收输入，画面保持上限，1 倍与 2 倍缩放下均不越出屏幕），没有文字。有圆点时锁图标与首个圆点间距 `space.md`，相邻圆点间距 `space.sm`；锁图标与圆点在行内垂直居中对齐，整行（含锁图标与已显示圆点）在屏幕中心 `centre_x` 水平居中。

**实现方式**：Plymouth `script` 插件（`ModuleName=script`），主题名 `ely`。文件（T17 放在 `boot/plymouth/`）：

| 文件 | 内容 | 产生方式 |
| --- | --- | --- |
| `ely.plymouth` | 主题描述，`[script] ImageDir`、`ScriptFile` | 手写 |
| `ely.script` | 动画脚本（见“动效”） | 手写，背景色和时长在构建时从令牌代入 |
| `ring.svg` → `ring.png`、`ring@2x.png` | 标志的圆环部分，`size.mark.boot` 与其 2 倍 | 原创 SVG，构建时用 `rsvg-convert` 渲染，颜色从令牌代入 |
| `dot.svg` → `dot.png`、`dot@2x.png` | 实心圆，直径 `size.boot.dot` | 同上，颜色 `color.ai.local` |
| `halo.svg` → `halo.png`、`halo@2x.png` | 径向渐变：中心 `color.wallpaper.glowLocal` 不透明到边缘全透明，直径 `size.boot.halo` | 同上 |
| `lock.svg` → `lock.png`、`lock@2x.png` | 原创锁形图标，`size.icon.lg`（24 px）与其 2 倍，`color.fgSubtle` | 同上 |
| `bullet.svg` → `bullet.png`、`bullet@2x.png` | 实心圆，直径 `space.sm`（8 px）与其 2 倍，`color.fg` | 同上 |

脚本按 2.6 第 1 条的 S 选 1x 或 `@2x` 图；S 怎么在脚本里得到见 2.6 第 2 条（不能直接把 `Window.GetHeight()` 当物理高度）。整套没有文字，因此 initrd 里不需要中文字体。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常启动 | 进场后进入循环，直到 Plymouth 退出 |
| 需要磁盘密码 | 动画继续；标志下方出现锁图标和圆点行；输错时圆点行清空并左右抖动一次 |
| 显示消息（`Plymouth.SetDisplayMessageFunction`） | 不显示任何文字（避免出现英文和控制台风格文字）；若 T17 用它做交接触发，只认交接字符串 |
| 关机/重启（`Plymouth.GetMode()` 为 `shutdown` 或 `reboot`） | 同一画面，但点不沿环运动，只做光晕呼吸，表示“正在结束” |
| 主题加载失败 | 本稿不为它设计呈现；T17 的测试断言主题名为 `ely`，加载失败会让该测试失败 |

#### 动效

所有时间由脚本里的帧计数换算（脚本刷新函数默认每秒调用 50 次，Plymouth 26.134.222 `src/plugins/splash/script/plugin.c` 的 `FRAMES_PER_SECOND`）。

1. **进场**（0 → `motion.duration.handoff`）：光晕不透明度 0 → `opacity.boot.haloMin`，圆环 0 → 1，曲线 `motion.curve.decelerate`；点在进场末尾出现在 315° 位置（缺口正中）。
2. **循环**（周期 `motion.duration.bootLoop`）：点从缺口出发沿圆环顺时针绕一圈回到缺口，角度随时间按 `motion.curve.standard` 变化（慢起、快过底部、慢回缺口）；光晕不透明度在 `opacity.boot.haloMin` 与 `opacity.boot.haloMax` 之间按正弦呼吸，同一周期，相位让点经过缺口时光晕最亮。
3. **交接**：收到 2.6 第 2 条的交接触发后停止循环，不做过渡，隐藏密码行并把三个精灵直接设成交接帧（点回到 315°、光晕 `opacity.boot.haloMin`、圆环不透明度 1），之后画面不再变化，直到保留画面的退出。
4. **密码输错抖动**：提交密码后同一磁盘再次弹出空密码提示时（首次提示、退格删空、换盘提示不触发），密码行在 `motion.duration.slow`（320 ms，16 帧）内以 `motion.curve.standard` 曲线按 `0 → +motion.distance.nudge → −motion.distance.nudge → 0` 连续往返两周（6 等段，振幅 `motion.distance.nudge × S`），结束后回到 0。

脚本里的三次贝塞尔用 `motion.curve.standard` 的四个数在构建时代入，按二分法求 t（30 次），写成一个 `fun ease(x)`。

#### 操作

- 只有输入磁盘密码时接受键盘：字符输入、`Backspace` 删一个、`Enter` 提交。
- `Esc`：本主题不处理；Plymouth 守护进程自身对 Esc 的处理（`src/main.c` 的 `on_escape_pressed`）不改。
- 无鼠标操作。

## 4. 登录界面（greeter）

### caelestia 的表现

caelestia 没有登录界面（README 不涉及；对照虚拟机由 greetd 自动登录）。与它最接近的是锁屏（第 5 节）：模糊压暗的壁纸上一张居中的大卡，正中一列是时钟、日期、六边形头像和密码胶囊；入场时正中先出现一个转动的圆角方块，再展开成大卡；输错时密码胶囊收窄显示加载图形，失败后下方出现红色错误行（`lock/lock-super-l`、`lock/wrong-password`、`lock/after-wrong`）。

### ElyOS 的做法

沿用锁屏大卡的形态和锁屏的入场、输错、退场动效。登录流程的结果要求（下面“登录流程”一段）原样保留，只改视觉与动效。

#### 布局

```
┌──────────────────────────────────────────────────────────┐
│  （壁纸，经 blur.lock 模糊 + 压暗）                          │
│                ╭──────────────────────────╮              │
│                │           ◜◝●            │ 标志 size.mark.greeter
│                │          14 32           │ 时钟（第 5 节中栏同款）
│                │      12月7日 星期一       │
│                │    ‹    ⬡ 头像 ⬡    ›     │ 六边形头像；多用户时左右箭头
│                │          用户名           │
│                │  ( 🔒 ••••••        → )  │ 密码胶囊
│                │      错误/大写锁定提示     │
│                ╰──────────────────────────╯              │
│                                              [⟲] [⏻]     │ 重启、关机，右下角
└──────────────────────────────────────────────────────────┘
```

- 背景：壁纸（第 6 节同一组件）经 `blur.lock` 模糊，再叠 `color.scrim` × `opacity.layer.lockScrim`，与锁屏相同。
- 大卡：锁屏大卡（第 5 节）的中栏单独成卡，屏幕正中；宽 `size.auth.fieldWidth` + 2 × `space.xl`，高随内容；`color.bg` 不透明、`radius.lock`、内边距 `space.xl`、`shadow.modal`。不显示锁屏大卡的左右两栏（媒体卡空态、通知数量）：登录前没有用户会话，这些内容没有来源。这是相对锁屏形态的唯一偏离。
- 卡内自上而下，间距 `space.lg`：标志（`size.mark.greeter`）；时钟与日期（写法同第 5 节中栏）；头像（同第 5 节的六边形，用户没有 `~/.face` 时六边形里画用户名首字，`font.size.xl`、`color.fgMuted`）；用户名（`font.size.lg`、`font.weight.medium`）；密码胶囊（同第 5 节，占位 `greeter.password.placeholder`）；提示行（`font.size.sm`：错误 `color.danger`，大写锁定 `color.warning` + `keyboard_capslock`）。
- 多于一个可登录用户时，头像左右 `space.lg` 处出现 `chevron_left` / `chevron_right` 按钮；只有一个时不显示。默认选上次登录的用户。
- 右下角距边框内边 `space.xl`：重启、关机两个方形按钮（`restart_alt`、`power_settings_new`；边长 `size.control.height` + `space.sm`，`radius.xxl`，`color.bg` 底，形态同第 13 节会话菜单按钮的缩小版）。
- 登录界面没有边框和顶栏（它们属于用户会话的 bar 模块）。
- 不显示会话选择（只有 Hyprland 一个会话）。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 交接中 | 首帧是 2.6 的交接帧，随后按 2.6 第 4 条过渡；过渡期间已可打字 |
| 加载用户 | 输入卡位置显示加载指示，不显示输入框 |
| 正常 | 如布局 |
| 验证中 | 密码框只读、`opacity.disabled`；提交按钮变成加载指示；提示行 `greeter.verifying`（`color.fgSubtle`）。进入与退出见下面“登录流程” |
| 密码错误 | 清空密码框并保持焦点，输错反馈（“动效”：胶囊恢复宽度、提示行淡入，不抖动）；提示行 `greeter.error.auth_failed`。何时可再提交见下面“登录流程” |
| 大写锁定 | 提示行 `greeter.caps_lock`；有错误时错误优先，大写锁定提示放在错误下一行 |
| 没有可登录用户 | 不显示输入卡，原位显示 `greeter.error.no_users`（`color.danger`）；电源按钮仍可用 |
| 会话启动失败 | 按下面“登录流程”回到可提交，提示行 `greeter.error.session_failed` |
| 连不上 greetd | 输入卡换成错误条：`color.dangerSubtle` 底，`error` 图标 + `greeter.error.greetd_unavailable` |
| 电源操作失败 | 右下角按钮上方出现一行 `greeter.power.error`，`{detail}` 为 `systemctl` 的错误输出 |
| 登录成功 | 按下面“登录流程”：先淡出到 `color.wallpaper.base`，再启动会话 |

**登录流程**（本段只定看得见的结果；怎么用 Quickshell 的 `Greetd` 接口做到，由 T16 实现并以测试验证）。

界面状态：

| 界面状态 | 含义 | 密码框 | 能否提交 | 提示行（现有文案 key） |
| --- | --- | --- | --- | --- |
| 可提交 | 没有进行中的认证，可以开始新的一次 | 可编辑、有焦点 | 能 | 无；或上一次失败留下的 `greeter.error.auth_failed` / `greeter.error.session_failed`，下次提交时清除 |
| 验证中 | 已提交，等待认证结果 | 只读、`opacity.disabled` | 否 | `greeter.verifying` |
| 要求回应 | 同一次认证里又需要用户输入（例如第二次要求密码） | 清空后可编辑、有焦点 | 能：提交的内容交给进行中的这次认证，不开始新的认证；提交后回到“验证中” | 无 |
| 淡出中 | 认证成功，界面正在淡出 | 只读 | 否 | 不变 |
| 启动会话 | 淡出完成，已请求启动用户会话 | 只读（界面已不可见） | 否 | — |
| 连不上 | 与 greetd 无法建立或保持连接，或这次尝试长时间无响应 | 不显示 | 否 | 错误条 `greeter.error.greetd_unavailable` |

要求：

1. **每个等待状态都有出口。** “验证中”“要求回应”之后的等待、“淡出中”“启动会话”都必须在下列情况退出等待，不得停留：
   - 认证失败 → 回到“可提交”：密码框清空，输错反馈（“动效”），提示行 `greeter.error.auth_failed`。
   - 会话启动失败 → 若界面已淡出，先以 `motion.duration.base` + `motion.curve.decelerate` 淡回；然后回到“可提交”，提示行 `greeter.error.session_failed`（`{detail}` 填能取得的失败描述，取不到时为空字符串）。
   - 与 greetd 的连接失败（启动时连不上，或提交时才发现连不上）或中途断开 → 若界面已淡出先淡回；然后进入“连不上”。
   - 长时间无响应（“验证中”或“启动会话”超过超时仍无结果）→ 不请求取消；若界面已淡出先淡回，然后进入“连不上”。这次尝试仍算进行中。超时时长由 T16 定并写进测试，本稿不设令牌（合适的时长取决于 PAM 的失败延迟配置）。
   - 离开“连不上”只有两条路：
     - (a) 超时后这次尝试的结果迟到，照常处理：认证通过则淡出并启动会话，启动成功则完成交接（登录界面不再绘制，见 2.6 第 5 条）；又要求回应则进入“要求回应”；认证失败或会话启动失败则按上面对应的一条回到“可提交”。
     - (b) 启动时没连上后连上，或连接断开后重新连上 greetd，且此时后端没有属于旧尝试的进行中认证或待启动会话 → 回到“可提交”。是否自动重连、怎样重连、怎样判断这一点由 T16 定并测试；判断不了就一直留在“连不上”。
2. **界面状态与实际认证状态一致。**
   - 后台仍有进行中的认证时，界面不得处于“可提交”；只有确认上一次尝试已结束后才开放提交。“确认已结束”指收到后端对这次尝试的最终失败结果：认证失败或会话启动失败；只凭本地状态变化不算。除此之外，进入“可提交”只有要求 1 的“离开连不上 (b)”一条路。
   - 不得清空用户正在输入的内容后又继续旧的认证；“要求回应”状态下用户输入的内容只交给当前这次认证。
   - 认证在后台被自动重建时（例如 greetd 返回“a session is already being configured”的情形），界面保持“验证中”，不经过“可提交”，也不清空密码框。
3. **只输一次密码。** 用户在“可提交”状态输入并提交的密码，就是这次认证第一次要求的密码，不需要再输入一次。认证过程中不要求回应的消息（含可恢复的错误消息）不改变界面状态，原文只写日志，不上屏（没有对应文案 key）。
4. **淡出在启动会话之前完成。** 淡出（`motion.duration.handoff` + `motion.curve.accelerate`，整个界面淡到 `color.wallpaper.base`）结束后才请求启动用户会话。依据：Quickshell 0.3.2 `Greetd` 文档（https://quickshell.org/docs/v0.3.2/types/Quickshell.Services.Greetd/Greetd/）写明 “Performing animations and such should be done before calling launch”。会话启动成功后登录界面不再绘制，衔接见 2.6 第 5 条。

T16 必须以测试覆盖的场景：

- 输错密码：读到 `greeter.error.auth_failed`，之后输对能登录。
- 连接失败（greetd 套接字连不上）：进入“连不上”，不停在“验证中”。
- 认证中途断开：退出“验证中”，进入“连不上”。
- 启动会话失败后再次登录成功。
- 认证在后台被自动重建（greetd 返回“a session is already being configured”）：界面始终是“验证中”，结束后状态正确。
- 长时间无响应：超时后进入“连不上”，显示 `greeter.error.greetd_unavailable`，不可提交。
- 启动成功的答复晚于超时：仍完成交接，进入桌面。
- 失败的答复晚于超时：回到“可提交”，之后可再次登录成功。

视觉用语的对应：上表和“登录流程”里的“输入卡”指大卡里的密码胶囊与提示行；“输错反馈”指本节“动效”里“验证中与输错”一段（胶囊恢复宽度、提示行淡入，不抖动）；“加载指示”指密码胶囊里的形变图形；“错误条”画在大卡里密码胶囊的位置。

#### 动效

- 交接（2.6）：从交接帧开始。①正中出现一个 `color.bg` 的圆角方块（边长 `size.lock.seed`，`radius.frame`），托在标志下面，从旋转 45° 转正，`motion.duration.base` + `motion.curve.decelerate`；同时光晕不透明度 `opacity.boot.haloMin` → 0，壁纸光团 0 → 目标值，模糊与压暗从 0 到目标值，`motion.duration.handoff` + `motion.curve.standard`。②方块展开成大卡，`motion.duration.cardExpand` + `motion.curve.cardExpand`，标志随卡移到卡顶并缩到 `size.mark.greeter`。③卡内其余内容在展开结束后以 `motion.duration.stagger` 间隔淡入，单项 `motion.duration.base`。依据：锁屏入场（第 5 节）。
- 切换用户：头像、用户名向被点方向的反侧滑出 `motion.distance.slide` 并淡出（`motion.duration.base` + `motion.curve.accelerate`），新用户从另一侧滑入（`motion.duration.base` + `motion.curve.decelerate`）。
- 验证中与输错：同第 5 节（密码胶囊收窄、显示形变图形；失败后胶囊恢复宽度、提示行淡入）。不再左右抖动。
- 登录成功：按“登录流程”第 4 条淡出到 `color.wallpaper.base`。
- 时钟每分钟跳变不做动画。

#### 操作

| 输入 | 行为 |
| --- | --- |
| 任意字符 | 直接输入到密码框（打开即聚焦） |
| `Enter` / 点提交按钮 | 提交 |
| `Esc` | 清空密码框 |
| `Left` / `Right`（密码框为空时）、点左右箭头 | 切换用户 |
| `Tab` / `SHIFT + Tab` | 在密码框、用户切换按钮、重启、关机之间移动焦点 |
| 点重启 / 关机 | 直接执行 `systemctl reboot` / `systemctl poweroff`（登录前没有未保存的工作，不确认） |

## 5. 锁屏（lock）

### caelestia 的表现

证据：`lock/locked`、`lock/lock-super-l`、`lock/type`、`lock/typed`、`lock/wrong-password`、`lock/after-wrong`、`lock/unlock`。

- 布局：壁纸被模糊、压暗，铺满全屏，看不到边框与侧栏。正中一张大卡（x 约 137–1141、y 约 118–680，即约屏宽 78%、屏高 70%；圆角约 35），底色同边框，分三栏：
  - 左栏三张卡：天气、系统信息（终端风格的 WM / USER / UP 三行）、媒体（“无播放”时显示提示和上一首 / 播放 / 下一首三个按钮）。
  - 中栏：大时钟（小时两位数字很大、窄高，约 120 px 高；分钟较小放在右上；下面是 AM 胶囊）、日期一行（大写星期 • 日 月）、六边形头像框（约 230 × 160）、密码胶囊（锁图标 + 占位文字 + 右端圆形箭头按钮，约 265 × 44）。
  - 右栏：资源卡（三个不规则形状的百分比：CPU、内存、存储）、通知卡（无通知时是小恐龙插画和“无通知”文字）。
- 入场（`lock/lock-super-l`；本次采集：约 0.66 s 方块出现，约 0.98 s 起展开，约 1.18 s 大卡右沿首次越过终点，约 1.22 s 过冲到最远，约 1.44 s 外沿最后一次变化，之后到约 2.82 s 只有右上 x 865–1015、y 175–197 一小块在变。5 次采集的时长见 1.8 表中锁屏大卡两行与下面）：壁纸先变模糊压暗，正中出现一个约 300 px 的圆角方块（底色同边框），带锁图标，倾斜约 45°，随即转正、锁图标变化；锁图标淡出后方块展开成大卡（约 300 × 300 → 1004 × 562），前快后慢、过冲约 5 px 后回落；卡内内容随后出现。5 次采集，按 1.8 的标准排除卡顿的 2 次后：方块出现到开始展开 336–379 ms、中位数 354 ms；大卡展开首次越过终点 174–263 ms、中位数 189 ms，停稳 369–478 ms、中位数 385 ms。
- 输入（`lock/type`、`lock/typed`）：每输入一个字符，胶囊里多一个实心圆点；提交按钮在有输入时变成青色。
- 输错（`lock/wrong-password`、`lock/after-wrong`）：提交后胶囊收窄，左边是一个不断变形的青色圆角多边形，右边是“Loading...”字样；约 1.5–2 s 后（PAM 的失败延迟）胶囊淡回占位文字并恢复宽度，下方出现一行红色错误文字。卡片不抖动。
- 解锁（`lock/unlock`）：大卡缩回正中约 330 × 300 的方块，单调、不过冲（5 次采集排除卡顿的 1 次后，首次越过终点 169–246 ms、中位数 190 ms，见 1.8），随后整个锁屏表面消失（约 80 ms），回到桌面。
- README：`lock.hideNotifs`（锁屏隐藏通知，默认 false）、`lock.enableSessionControls`（锁屏上的会话控制，默认 true；本机截图里没有看到会话按钮）。

### ElyOS 的做法

跟随它的大卡形态与入场、输错、解锁动效。偏离三处，理由逐条写在下面。认证的结果要求（状态表里锁仍在、键盘不到达窗口、PAM 决定放行、不泄露内容）原样保留。

#### 布局

```
┌──────────────────────────────────────────────────────────┐
│  （壁纸，经 blur.lock 模糊 + 压暗）                          │
│   ╭────────────────────────────────────────────────────╮ │
│   │ ┌──────────┐        14   32          ┌──────────┐ │ │
│   │ │ ♪        │                          │ 通知      │ │ │
│   │ │ 媒体空态  │     12月8日 星期二        │  🔔 3     │ │ │
│   │ │          │                          │          │ │ │
│   │ │          │        ⬡ 头像 ⬡          │          │ │ │
│   │ │          │                          │          │ │ │
│   │ │          │   ( 🔒 ••••       → )    │          │ │ │
│   │ └──────────┘        提示行             └──────────┘ │ │
│   ╰────────────────────────────────────────────────────╯ │
└──────────────────────────────────────────────────────────┘
```

- 用 ext-session-lock 协议（Quickshell `WlSessionLock`），每块屏一个表面；每个表面都画壁纸组件，经 `blur.lock` 模糊并叠 `color.scrim` × `opacity.layer.lockScrim`；大卡只在聚焦屏上，其他屏只有模糊壁纸。
- 大卡：屏幕正中，宽 = 屏宽 × `size.lock.cardWidthRatio`（新增，0.78），高 = 屏高 × `size.lock.cardHeightRatio`（新增，0.7）；`color.bg` 不透明，`radius.lock`（新增，35，观察值），内边距 `space.lg`，`shadow.modal`。三栏：左右栏各宽卡宽 × `size.lock.sideRatio`（新增，0.27，观察值：左栏 x 约 158–433），中栏占其余，栏间距 `space.md`；按 D17(3) 不在大卡内嵌套 `color.surface` 子卡片底，靠对齐与间距分栏。
- 窄屏、矮屏（最小支持 640 × 400，同 T27f）：左右栏宽取卡宽 × `size.lock.sideRatio` 与 (卡宽 − 2 × `space.lg` − 2 × `space.md` − `size.auth.fieldWidth`) / 2 中的小者，中栏总放得下密码胶囊；左右栏宽小于 2 × `space.md` 加空态图标与空态文字中较宽者时，左右栏隐藏，中栏占卡内全宽。中栏的时钟、日期、胶囊或错误条（实际高度）与两行提示加间距放不下时，卡高增到它们的高 + 2 × `space.lg`，至多屏高 − 2 × `space.lg`；头像只在中栏还放得下它时显示。
- 中栏，自上而下：
  - 时钟：小时两位用 `font.size.lockHour`（新增，160；观察值：数字高约 120 px，Inter 数字高约 0.73 em）、`font.weight.medium`、`color.focus`；分钟在小时右侧、顶端对齐，`font.size.hero`、`color.focus`。24 小时制，不显示 AM/PM（偏离 1：zh_CN 用 24 小时制，2.7）。小时与分钟的格式串用新增文案 key `common.format.hour`、`common.format.minute`（16 节）。
  - 日期：`common.format.date_long`，`font.size.lg`、`font.weight.medium`、`color.fg`。
  - 头像：六边形框（尖角朝左右，宽 `size.lock.avatarWidth` 新增 230，高 `size.lock.avatarHeight` 新增 160，观察值），`color.surface` 底，里面是用户的 `~/.face` 裁成六边形；没有时画用户名首字（`font.size.xxl`、`color.fgMuted`）。
  - 密码胶囊：宽 `size.auth.fieldWidth`、高 `size.auth.fieldHeight`、`radius.full`、`color.sunken` 底；左端 `lock` 图标（`size.icon.sm`、`color.fgSubtle`）；中间是占位 `lock.password.placeholder` 或圆点（每个字符一个直径 `size.control.statusDot` × 2 的实心圆，`color.fg`）；右端圆形提交按钮（`arrow_forward`，空输入时 `color.surface` 底、`color.fgMuted` 图标，有输入时 `color.focus` 底、`color.onAccent` 图标）。
  - 提示行：胶囊下 `space.sm`，`font.size.sm`：错误 `color.danger`；大写锁定 `color.warning` + `keyboard_capslock`。
- 左栏：媒体空态（依据 `lock/locked` 的空媒体态，按 D17(3) 不画内层卡片底）：`music_note` 图标（`size.icon.xl`、`color.fgSubtle`）+ `control.media.empty`（`font.size.sm`、`color.fgSubtle`），不读当前媒体、不放任何控制。原锁屏（T14c）不提供媒体与资源信息，T23 只改视觉与动效：锁屏上显示实时曲目、艺术家、封面或资源读数，以及媒体控制，都是新的数据读取与交互，须另行确认后由单独的任务加入；在那之前不放资源信息。偏离 2：不放天气和系统信息。天气在顶栏（第 7 节），锁屏不重复；系统信息显示用户名、主机与运行时长，锁屏不对未解锁的人展示这些。
- 右栏：通知计数（按 D17(3) 不画内层卡片底），只显示 `NotificationState.unreadCount`（2.1）：大于 0 时 `notifications` 图标 + 该数量（`font.size.headline`、`color.fg`），为 0 时 `notifications_off` 图标 + `notifications.empty`（`color.fgSubtle`）；不显示通知内容。偏离 3：caelestia 默认在锁屏显示通知（README：`lock.hideNotifs = false`），ElyOS 保持“只显示数量”的隐私规则。
- 不放会话控制（README 的 `lock.enableSessionControls`，本机也没有看到）：避免不知道密码的人结束别人的会话。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 如布局，密码框已聚焦 |
| 验证中 | 密码胶囊只读，按“动效”收窄，里面是形变图形和 `lock.verifying` |
| 密码错误 | 清空，输错反馈（“动效”），提示行 `lock.error.auth_failed`；锁仍在，键盘输入不会到达任何窗口或全局快捷键（音量、亮度键除外） |
| 尝试过多（PAM 拒绝） | 提示行 `lock.error.too_many`；密码框保持可输入，由 PAM 决定何时再放行 |
| PAM 不可用 | 密码胶囊换成错误条（同宽、`radius.full`）：`color.dangerSubtle` 底，`lock.error.pam_unavailable`，`{detail}` 为 PAM 返回的消息；错误条文字至多 2 行（640 × 400 上放得下的行数），超出以省略号截断，PAM 原始诊断只给界面、不进日志（T14）；锁不解除 |
| 大写锁定 | 提示行 `lock.caps_lock` |
| 空闲自动锁定 | 与手动锁定完全相同 |
| 解锁成功 | 按“动效”的解锁一段收回大卡、淡出模糊与压暗，然后释放锁 |

#### 动效

- 入场（依据 `lock/lock-super-l`；从合成器确认锁定时开始，它在每块屏的锁屏表面上屏后才确认，入场不在上屏前走掉）：①模糊与压暗从 0 到目标值，`motion.duration.base` + `motion.curve.decelerate`；同时正中出现边长 `size.lock.seed`（新增，300，观察值）、`radius.frame`、`color.bg` 的方块，里面是 `lock` 图标（`size.icon.xl`、`color.fg`），从旋转 45° 转正，`motion.duration.base` + `motion.curve.decelerate`。②锁图标淡出（`motion.duration.fast`），方块展开成大卡，`motion.duration.cardExpand` + `motion.curve.cardExpand`，过冲后回落（caelestia 3 次未卡顿的采集：方块阶段 336–379 ms、中位数 354 ms，与 ① 的 `base` 加锁图标淡出的 `fast` 共 320 ms 相近；大卡展开首次越过终点 174–263 ms、停稳 369–478 ms、过冲 5–6 px，见 1.8。大卡展开 t50 48–66 ms、过冲比例 1.68–1.82%（逐次按各自行程）。`cardExpand` 按这些量单独选值，推算 t50 53 ms、首次越过终点 189 ms、停稳 386 ms、过冲为行程的 1.69%；登录界面的大卡用同一段展开（第 4 节），两处共用。不复用 `drawerIn`：大卡不是抽屉，按 `drawerIn` 推算首次越过终点与停稳都与大卡自己的范围对不上）。③卡内各卡片以 `motion.duration.stagger` 间隔淡入，单项 `motion.duration.base`。密码胶囊从①开始就能接收输入。
- 输入：圆点逐个出现，`motion.duration.fast` 放大淡入；提交按钮底色在 `color.surface` 与 `color.focus` 之间 `motion.duration.fast` 过渡。
- 验证中：密码胶囊宽度收窄到“形变图形 + `lock.verifying`”的宽度，`motion.duration.base` + `motion.curve.standard`；形变图形是 `size.icon.md` 的 `color.focus` 圆角多边形，在 5 边形、6 边形、圆之间循环变形，每次 `motion.duration.slow`，`motion.curve.standard`（ElyOS 自己的实现）。这是 1.8 规则 5 的“加载指示”在锁屏与登录界面里的形态。
- 输错：验证结果为失败后，胶囊淡回占位文字并恢复宽度（`motion.duration.base`），提示行 `motion.duration.base` 淡入。不抖动。
- 解锁：大卡缩回正中 `size.lock.seed` 的方块，`motion.duration.drawerOut` + `motion.curve.drawerOut`，不加回弹（按 1.8 推算首次越过终点 217 ms，caelestia 169–246 ms）；然后模糊、压暗与方块在 `motion.duration.fast` 内淡出，释放锁。

#### 操作

| 输入 | 行为 |
| --- | --- |
| 任意字符 | 输入密码（入场动画期间的按键也不丢） |
| `Enter` / 点提交 | 提交 |
| `Esc` | 清空密码框 |
| 音量键、亮度键 | 照常生效（2.2 里这些键带 `locked = true`） |

锁屏上没有关机、注销按钮：避免不知道密码的人结束别人的会话。

## 6. 壁纸（background）

### caelestia 的表现

- 壁纸是用户放在 `~/Pictures/Wallpapers` 的图片（对照虚拟机放了两张 nixos-artwork 的图），铺满全屏，边框与侧栏盖在它上面；桌面只露出边框内的圆角矩形（`background/wallpaper-1`、`background/wallpaper-2`、`background/desktop-empty`）。
- 切换壁纸（`background/wallpaper-change`、`background/wallpaper-back`）：新旧两张交叉淡变，新图同时有轻微缩放，约 450 ms。
- 桌面时钟默认关闭（README：`background.desktopClock.enabled = false`），截图里桌面上没有任何部件。
- 配色可以从壁纸取色（README 的 `>scheme`、`>variant` 动作，第 8 节）。

### ElyOS 的做法

- 跟随：壁纸铺满全屏，边框和顶栏（2.8）盖在它上面，桌面只露出边框内的部分；桌面上不放部件。
- 偏离：壁纸仍由 QML 生成，不用图片，也不提供切换壁纸、从壁纸取色。理由：用户要求颜色沿用 ElyOS 令牌；壁纸的两团光是 AI 两种模式色（1.1），换成任意图片后这层含义就没有了；ElyOS 不随系统分发壁纸图片素材（15 节）。
- 因为没有切换壁纸，caelestia 的交叉淡变只用在“壁纸首次出现”上：光团从 0 到目标值时，整层同时从 102% 缩放到 100%，`motion.duration.wallpaperFade` + `motion.curve.standard`（取代原来的 `motion.duration.handoff`）。

#### 布局

全屏，每块屏一个实例，纯 QML 绘制，不读任何外部图片。四层，自下而上：

```
┌──────────────────────────────────────────────────────────┐
│ ▓▓▓▓▓▓                                                    │
│ ▓▓▓▓▓▓▓▓▓      ← 光团 A：本地青绿                          │
│  ▓▓▓▓▓▓▓                                                  │
│                                                          │
│                                    ░░░░░░░               │
│                               ░░░░░░░░░░░░░    ← 光团 B：云端雪青
│                                 ░░░░░░░░░░               │
│                                           ╭───────       │
│                                        ╭──╯   ← 细环     │
│                                       │                  │
└──────────────────────────────────────────────────────────┘
底色 color.wallpaper.base + 颗粒
```

1. **底色**：`Rectangle`，`color.wallpaper.base`。
2. **两团光**：各一个 `Shape` 椭圆，填充 `RadialGradient`，中心色分别为 `color.wallpaper.glowLocal`、`color.wallpaper.glowCloud`，中心不透明度 `opacity.wallpaper.glowLocal`、`opacity.wallpaper.glowCloud`，边缘透明。
   - 光团 A（本地）：中心起点在 (20% 宽, 15% 高)，横半径 55% 宽，纵半径 45% 高。
   - 光团 B（云端）：中心起点在 (75% 宽, 60% 高)，横半径 45% 宽，纵半径 50% 高。
3. **细环**：一个 `Shape` 圆弧，圆心在 (100% 宽, 100% 高)（屏幕右下角外），半径 60% 屏高，描边 `border.width.hairline`，颜色 `color.wallpaper.ring`，不透明度 `opacity.wallpaper.ring`；弧上 225° 方向（朝屏幕内）留一个 6° 的缺口，呼应标志。
4. **颗粒**：一个 `ShaderEffect`，片元着色器输出按像素坐标哈希得到的灰度噪声，幅度 `opacity.wallpaper.grain`，用于消除渐变色带。着色器源文件放在 `shell/modules/background/`，构建时用 `qt6.qtshadertools` 的 `qsb` 编译成 `.qsb`。

所有比例按屏幕宽高计算，所以任何分辨率构图一致。

构图按整块屏幕计算（被边框盖住的部分也画），这样边框宽度变化不影响构图。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 两团光漂移 |
| 暂停（`background toggle`、有全屏窗口覆盖时、锁屏运行时或没有显卡渲染时） | 光团停在当前位置；全屏窗口覆盖时和锁屏运行时暂停是为了省 GPU，窗口离开全屏、解锁后继续；没有显卡渲染（Mesa 报的渲染器是软件的 `llvmpipe` 或 `softpipe`）时，漂移全靠 CPU 画，会拖慢别的程序，所以外壳启动后查到这一点就暂停，除非用户已用 `background toggle` 选过；锁屏自己的壁纸一开始就暂停，光团直接显示，不做首次出现的淡入 |
| 着色器加载失败 | 第 4 层不显示，其余照常；错误写入 Quickshell 日志（不吞错，但壁纸不因此变成纯色） |
| 在登录界面、锁屏中复用 | 同一组件；锁屏时光团暂停 |

#### 动效

- 漂移：同原稿（光团 A 沿小椭圆轨迹运动，周期 `motion.duration.wallpaperDrift`，光团 B 相位相反、半径乘 0.8，正弦驱动、匀速循环）。
- 首次出现：见上（`motion.duration.wallpaperFade`）。
- 细环和颗粒不动。

#### 操作

无。壁纸层不接收鼠标和键盘。`qs ipc call background toggle` 暂停/继续漂移。

## 7. 顶栏（bar）

### caelestia 的表现

证据：`bar/static-one-window`、`bar/hover-workspaces`、`bar/popout-active-window`、`bar/popout-tray`、`bar/popout-status-icons`、`bar/hover-clock`，序列 `bar/hover-active-window`、`bar/hover-switch-to-status-icons`、`bar/hover-switch-to-tray`、`bar/hover-switch-to-clock`、`bar/hover-switch-to-power`、`bar/hover-leave`、`bar/workspace-click-3`、`bar/workspace-click-1`、`bar/workspace-scroll-down`、`bar/workspace-scroll-up`。

- 位置与形态：屏幕左边一条竖栏，宽 60（x 0–59），全高，颜色同边框，是边框的加宽部分（2.8）；常驻（README：`bar.persistent = true`）。内容在竖栏中线上居中，自上而下（1280 × 800 上量到的中心 y）：
  1. 发行版标志（约 y 25）。
  2. 工作区胶囊（x 10–50，y 约 50–257，`color.surface` 角色，全圆角）：固定 5 个槽位（README：`bar.workspaces.shown = 5`），槽距约 36。空工作区是一个小圆点；有窗口但非当前的工作区是一个小圆角方块，下面列出其窗口的应用图标；当前工作区是 primary 色的胶囊，里面是一个花形标记和窗口的应用图标。
  3. 活动窗口：应用图标（约 y 315）和竖排的窗口标题（文字旋转 90°，从上往下读，约 y 335–445）。
  4. 托盘图标（约 y 510）。
  5. 时钟：日历图标（约 y 554）下面是竖排三行“时 / 分 / am”（约 y 580–615）。
  6. 状态胶囊（x 10–50，y 约 640–748）：音频、蓝牙、电池类图标竖排。
  7. 电源图标（约 y 771），error 色（红）。
- 悬停弹出小窗（README：`bar.popouts.activeWindow / tray / statusIcons = true`）：小窗是从竖栏右沿长出的抽屉（2.8），与悬停项垂直对齐：
  - 活动窗口小窗（`bar/popout-active-window`，x 60–485）：应用图标、窗口标题、应用 id、右侧 `>` 箭头，下面是窗口的实时缩略图。
  - 托盘小窗（`bar/popout-tray`）：该托盘程序的菜单（本例是 nm-applet 的菜单项与分隔线）。
  - 状态图标小窗（`bar/popout-status-icons`）：悬停哪个图标显示哪项的面板；本例悬停蓝牙：标题、“已启用”“发现中”两个开关、设备数、底部“打开设置”按钮。
  - 时钟悬停没有小窗（`bar/hover-clock`）。
- 小窗动效：首次出现 5 次中位数 73 ms 首次越过终点、303 ms 停稳，过冲 16–17 px（1.8）（`bar/hover-active-window`）；在侧栏项之间移动指针时，同一个小窗边移动边变形到新项的位置和大小，中位数 162–498 ms（随两项的距离与大小差，1.8），小幅过冲（`bar/hover-switch-to-*`）；指针离开后收回（`bar/hover-leave`）。
- 工作区切换（`bar/workspace-click-3`）：当前工作区的胶囊从旧槽位向新槽位滑动，滑动中拉长，到位后收短成新槽位的胶囊，约 500 ms；旧槽位变成“有窗口”的小方块。滚轮在工作区胶囊上切换工作区（`bar/workspace-scroll-down`、`bar/workspace-scroll-up`；README：`bar.scrollActions.workspaces = true`），README 还写了在音量、亮度上滚动调节（`bar.scrollActions.volume / brightness`）。

### ElyOS 的做法

跟随：边框的一部分、常驻、从栏长出的弹出小窗、工作区胶囊的三种槽位形态与切换动效、滚轮手势。偏离（D22，用户要求，类似 macOS）：栏在屏幕上沿横排，不是 caelestia 的左侧竖栏；小窗从栏下沿长出；小窗只由点击打开，悬停不打开（D26，用户要求：悬停预览与点击弹出重合）。模块名、namespace（`ely-bar`）与 IPC 不变。其他偏离逐条写在各项下。

#### 布局

高 `size.bar.height`（新增，40；假设，与原竖栏胶囊宽相同），贴屏幕上沿、全宽；底色 `color.bg`，不透明，无描边，与边框（2.8）是一个整体。独占区见 2.8。元素在栏的中线上垂直居中，分左右两组：左组从左边框内沿起自左向右，右组到右边框内沿止；同组元素之间 `space.lg`；胶囊高 `size.bar.height` − 2 × `space.xs`（即 32）。

```
┌──────────────────────────────────────────────────────────────────────────┐
│ ◜◝● ▣ 本地  ╭─────────────────╮  ▣ 窗口标题…        ▣ ▣ ⋯  ╭────╮ 14:32 ⏻ │
│             │ ● ▣  ·  ▪▣  ·   │                           │≋ 🔊│        │
│             ╰─────────────────╯                           ╰────╯        │
└──────────────────────────────────────────────────────────────────────────┘
  1. AI 入口   2. 工作区胶囊       3. 活动窗口           4. 托盘 6. 状态 5. 时钟 7. 会话
```

1. **AI 入口**（caelestia 放发行版标志的位置，1.1 第 5 条）：标志（`size.mark.bar`，点为当前模式色），右边 `space.xs` 处模式图标（`memory` / `cloud`，`size.icon.sm`，模式色），再右边模式文字（`common.ai.mode.*`，`font.size.xs`、`font.weight.medium`、模式色），横排。颜色 + 图标 + 文字三者一起出现（1.1 第 3 条）。悬停底色 `color.hover`（`radius.full`）。偏离：caelestia 这里是不可交互的发行版标志，ElyOS 这里是 AI 入口，这是 ElyOS 的核心入口。
2. **工作区胶囊**：`color.surface` 底、`radius.full`，固定 `size.bar.workspacesShown`（新增，5）个槽位，槽宽 `size.bar.workspaceSlot`（新增，36）。槽位 5 个一页（1–5、6–10……），只显示当前工作区所在的一页（跟随 caelestia，D21）。胶囊可用的宽度（栏宽减去两侧边框、AI 入口、右组中托盘以外的各项、各项间距与标题的最小宽度）放不下各槽的全部应用图标时，各槽列出的图标数统一减少到放得下为止，最少 0 个。槽位三种形态：
   - 空：直径 `size.bar.workspaceDot` 的圆点，`color.fgDisabled`。
   - 有窗口、非当前：边长 `size.bar.workspaceDot` 的小方块（`radius.sm`），`color.fgMuted`；其右列出该工作区窗口的应用图标（`size.icon.sm`，单色 `color.fgMuted`，最多 3 个，同一应用只列一次），槽位随之加宽。
   - 当前：高 `size.bar.workspaceActive`（改为 24）、`radius.full` 的 `color.focus` 胶囊，里面左边一个直径 `size.bar.workspaceDot` × 2 的 `color.onAccent` 实心圆（ElyOS 自己的标记，代替 caelestia 的花形），右边是该工作区窗口的应用图标（`color.onAccent`）。
3. **活动窗口**：应用图标（`size.icon.md`），右边 `space.xs` 处窗口标题一行，`font.size.md`、`color.fgMuted`；标题占据工作区胶囊与右组之间的剩余宽度，超出末尾省略。无聚焦窗口时显示 `bar.window.empty`（`color.fgSubtle`）。
4. **托盘**（新增，跟随 caelestia）：系统托盘（StatusNotifierItem）每个程序一个图标，`size.icon.md`，横排，间距 `space.sm`；没有托盘程序时整项不显示（不占位）。溢出：标题的宽度不足 `size.bar.titleMinWidth`（新增，120；假设）时，托盘只留下能让标题保有这个宽度的图标，其余收进托盘末尾的 `more_horiz` 项（`size.icon.md`），至少收进一个；全部收进后标题仍不足，标题继续缩短，最少 0（几何为纯函数，`shell/modules/bar/layout.mjs`）。
5. **时钟**：一行“时:分”（`common.format.time`，按 2.7 格式化），`font.size.md`、`font.weight.medium`、`color.fg`、等宽数字。24 小时制，不显示上午 / 下午（偏离：zh_CN 用 24 小时制）。
6. **状态胶囊**：`color.surface` 底、`radius.full`，内含网络、勿扰（仅开启时）、音量、电量（仅有电池时）图标横排，`size.icon.md`、`color.fg`，间距 `space.sm`。图标选择规则同原稿：网络按信号强度 0–4 档依次为 `signal_wifi_0_bar`、`network_wifi_1_bar`、`network_wifi_2_bar`、`network_wifi_3_bar`、`signal_wifi_4_bar` / `lan`（有线）/ `wifi_off`（无连接）；音量 `volume_off`（静音）/ `volume_mute`（0）/ `volume_down`（≤50%）/ `volume_up`；电量 `battery_0_bar`–`battery_full`（按 1/7 分档）/ `battery_charging_full`；勿扰 `notifications_off`。
7. **会话按钮**：`power_settings_new`（`size.icon.md`），`color.danger`（caelestia 的电源图标是 error 色）。
8. **天气**（D22 (3)，T27f；caelestia 的天气在仪表盘里，ElyOS 放在栏上）：天气图标（`size.icon.md`，`color.fg`）+ 当前温度（`weather.temperature`，`font.size.md`、`font.weight.medium`、`color.fg`、等宽数字），悬停底色 `color.hover`。还没有天气数据时只有图标，`color.fgSubtle`：未设置位置 `location_off`，加载中 `cloud`，出错 `cloud_off`。图标按 WMO 天气代码取（`shell/modules/weather/weather.mjs`），只用白天的字形。

右组的次序是托盘、天气、状态胶囊、时钟、会话按钮。栏的最小宽度是 664 逻辑像素：最坏的组合是有电池、勿扰开启、托盘收到只剩“更多”项、AI 未设置（模式文字最长）、天气项只留图标、标题宽 0（`BarWindow.qml` 的 `least`，`test-weather` 实测 663.95）。窄于它的屏放不下，间距被压破，栏写一条 `bar: <屏> is <宽> px wide, the bar needs <最小宽度>` 警告，不做别的。按 2.6 第 1 条，缩放 2 从物理高 1440 起用，横屏得到的逻辑宽不低于 1280，竖放的 1440 宽屏是 720；低于 664 只出现在手动设缩放时。托盘收到只剩“更多”项后仍放不下温度时，天气项只留图标，温度在天气弹窗里看（`layout.mjs` `keeps`）。验收（T27f 第 2 轮审查）：640 逻辑像素（1280 × 800、缩放 2）、无电池、托盘为空、勿扰开启时，温度显示，标题只剩约 13 px，按第 4 项缩短到放不下一个字，各项间距不变；再加电池与托盘程序，栏写出上面的警告、最小宽度 664；768 逻辑像素（缩放 5/3）、同一组合下，相邻各项间距都等于 `space.lg`（`check_bar`）。

**弹出小窗**（抽屉，2.8）：点击栏项后立即从栏下沿长出，钉住（2.8）；悬停不打开（D26），水平中心与该项对齐（贴近屏幕左右边时向内收，不越过边框转角）；内容的宽不超过左右边框转角之间，高不超过栏下沿到下边框转角；内边距 `space.lg`，内容如下。栏项没有工具提示（D26）。

| 点击项 | 小窗内容 |
| --- | --- |
| AI 入口 | AI 弹窗（第 11 节） |
| 工作区胶囊 | 无小窗（跟随 caelestia：`bar/hover-workspaces` 没有小窗）；悬停的槽位底色 `color.hover` |
| 活动窗口 | 应用图标（`size.icon.xl`）、完整标题（`font.size.lg`，最多 2 行）、应用 id（`font.size.sm`、`color.fgSubtle`）；下面是窗口的实时缩略图（宽 `size.bar.popoutPreview`，新增 400，观察值；`radius.xxl`），用 Quickshell 的屏幕拷贝组件实现。无聚焦窗口时无小窗；小窗开着时聚焦的窗口关闭，小窗收回：开着的小窗独占键盘，Hyprland 不把焦点交给别的窗口（T29e） |
| 托盘图标（右键） | 该程序的菜单（DBusMenu），菜单项 `font.size.md`，分隔线 `color.border`；有子菜单的项右侧 `chevron_right`。没有菜单的程序显示它的提示标题（没有时为标题或 id） |
| 时钟、状态胶囊 | 控制中心（第 10 节）；完整日期 `common.format.date_long` 在控制中心里可见 |
| 会话按钮 | 会话菜单（第 13 节），从按钮长出的面（T30） |
| 天气 | 有数据时：天气图标（`size.icon.xl`）右边三行：温度（`font.size.xxl`、`font.weight.medium`）、天气状况（`weather.condition.*`，`color.fgMuted`）、位置名（`font.size.sm`、`color.fgSubtle`）；下面 5 行预报，每行日（首行 `weather.today`，其余 `weather.format.day`）、图标（`size.icon.md`，`color.fgMuted`）、低高温（`weather.range`，`color.fgMuted`，右对齐），三列各按最宽的一项对齐。更新失败而有旧数据时，当前天气下多一行：`weather.error`（`color.danger`）+ `weather.updated`（旧数据到达的时刻，`common.format.time`，`color.fgSubtle`），都是 `font.size.sm`。还没有数据时只有一行：`weather.unset` / `weather.loading`（`color.fgMuted`）或 `weather.error`（`color.danger`） |
| 托盘的 `more_horiz` 项 | 收进来的托盘图标竖排；左键激活该程序，右键在同一小窗里显示它的菜单 |

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 无聚焦窗口 | 标题处显示 `bar.window.empty`（`color.fgSubtle`）；活动窗口无小窗 |
| 无托盘程序 | 托盘项不显示（不占位） |
| 无电池 | 电量图标不显示（不占位） |
| 无网络设备 / 断开 | `wifi_off`，`color.fgSubtle` |
| 音频服务未就绪 | 音量图标 `volume_off`，`opacity.disabled` |
| 勿扰开启 | 状态胶囊多一个 `notifications_off` |
| 未配置 AI 提供方（`AiState.mode` 为 `"none"`） | AI 入口仍可点；点、图标（`memory`）和文字 `common.ai.mode.none` 都用 `color.fgSubtle` |
| AI 正在回复（`AiState.busy` 且 `PanelState.aiPanelOpen` 为假） | AI 入口的点做脉动：缩放 1 → 1.3 → 1，周期 `motion.duration.bootLoop`；点色为 `AiState.mode` 的模式色 |
| AI 回复出错（`AiState.unseenError`） | AI 入口的点变成 `color.danger`，直到下次打开 AI 面板 |
| 对应面板已打开 | 该项保持 `color.active` 底（`radius.full`） |
| 电量 ≤ 10% 且未充电 | 电量图标 `color.danger` |

#### 动效

- 顶栏随会话出现：从上沿长到 `size.bar.height`，`motion.duration.drawerIn` + `motion.curve.drawerIn`；`bar toggle` 隐藏 / 显示同此动画反向（收回用 `motion.duration.drawerOut` + `motion.curve.drawerOut`）。
- 工作区切换（依据 `bar/workspace-click-3`）：当前工作区胶囊的左沿和右沿分别移动到新槽位：朝移动方向的那条沿先走（`motion.duration.base`），另一条沿后到（`motion.duration.slow`），两者都用 `motion.curve.emphasized`，于是胶囊在途中拉长、到位后收短。这里允许动宽度：只改胶囊自己的宽度，不触发其他元素重排。
- 弹出小窗（T27e2 起按 1.8“液态动效”）：首次出现时下沿与颈部从 0 沿 `motion.spring` 长到位，左右沿直接取目标位置；点另一项时，同一个小窗的下沿、左右沿与颈部从当前位置和速度各走一段同一弹簧，内容交叉淡变 `motion.duration.fast`；收回（`Esc`、点小窗以外、再点同一项）时下沿与颈部回到 0，第一次到达栏下沿即结束（D26）。小窗的左右沿留在两侧边框圆角之间，下沿不低于下边框圆角，右沿不越过左沿：过冲要越过这些界限，那条沿就停在界限上，其他沿照常过冲回落。界限与终点都在定义处取整（弹簧的定义域）。小窗显示期间表面一直是整屏（T29e：表面改尺寸时 Hyprland 把旧画面压进新尺寸显示一帧）。
- 窗口标题变化：旧标题淡出、新标题淡入，`motion.duration.fast`。
- 图标切换：交叉淡变 `motion.duration.fast`。
- AI 模式切换：点、模式图标和文字的颜色在 `motion.duration.base` 内过渡，点按 `motion.curve.emphasized` 做一次 1 → 1.3 → 1 的弹跳。
- 悬停：底色 `motion.duration.fast`。

#### 操作

| 位置 | 鼠标 | 键盘 |
| --- | --- | --- |
| AI 入口 | 左键：`ai-panel toggle`（AI 弹窗，钉住） | `SUPER + A` |
| 工作区槽位 | 左键：切到该工作区；在工作区胶囊上滚轮：切到上 / 下一个工作区 | Hyprland 工作区键 |
| 活动窗口 | 左键：钉住的小窗（2.8）；点小窗的缩略图：聚焦该窗口并关闭小窗 | 钉住时 `Esc` 收回 |
| 托盘图标 | 左键：激活该程序（`activate`）；右键：小窗里的菜单，钉住（2.8）；点菜单项执行 | 钉住时 `Esc` 收回 |
| 托盘的 `more_horiz` 项 | 左键：钉住的小窗（2.8） | 钉住时 `Esc` 收回 |
| 时钟 | 左键：`control-center toggle` | — |
| 状态胶囊 | 左键：`control-center toggle`；在音量图标上滚轮：音量 ±5%（触发 OSD） | `SUPER + N` |
| 会话按钮 | 左键：`session toggle` | `SUPER + Escape` |
| 天气 | 左键：钉住的小窗（2.8） | 钉住时 `Esc` 收回 |

亮度滚轮（README：`bar.scrollActions.brightness`）不做：栏上没有亮度图标，滚动的目标不明确。栏本身不接收键盘焦点。

#### 天气（D22 (3)）

- 数据：Open-Meteo 的预报接口（`https://api.open-meteo.com/v1/forecast`，免费档无需密钥），一次请求取当前温度与天气代码（`current=temperature_2m,weather_code`）和 5 天的天气代码、最高最低温（`daily=weather_code,temperature_2m_max,temperature_2m_min`，`timezone=auto`，`forecast_days=5`），摄氏度，取整到度。shell 启动时请求一次，之后每 30 分钟一次（`shell/modules/weather/Weather.qml`，一个进程一份，各屏共用）。每次请求、应答与失败写日志（`weather:` 开头，写请求编号，不写地址和经纬度；来自应答的只写 HTTP 状态码，应答读不懂时写哪个字段不合什么要求，不引用应答的内容）。一个请求 30 秒内仍没有完整应答，按失败处理并中止；间隔短于 30 秒时（内部选项 `interval`，测试用 3 秒），到下一次请求时仍没有完整应答也按失败处理。应答缺字段、非数字、日期不在日历上或有文档外的天气代码都按失败处理并写明原因；失败保留上次的数据，下一次成功清除失败状态。代码 97（强雷暴）归入 `weather.condition.thunderstorm`。
- 位置：只取 NixOS 选项 `ely.desktop.weather.location`（`latitude`、`longitude`、`name`），经 `/etc/ely/weather.json` 交给 shell；不做 IP 定位。默认空：不发任何请求，天气项和小窗只显示未设置状态。交付主机与预览不设位置（D22 (10)）。设置里应用了改动后外壳重读（T84c）：位置变了就丢掉旧预报与在等的请求，马上请求一次；别的途径改的要重启 shell（或重新登录）。
- 隐私：设置位置后，Open-Meteo 看得到请求里的经纬度（发出前取 2 位小数，约 1 km）和本机的 IP 地址；位置名不发出。在设置里查地名时（第 8 节），输入的地名与本机 IP 发给它的地名接口，只在按 `Enter` 时发。除此之外不发送任何数据。
- 条款与署名（2026-12-11 查 open-meteo.com/en/terms）：免费档只用于非商业用途，每天少于 10000 次、每小时 5000 次、每分钟 600 次；每 30 分钟一次远低于此。数据按 CC BY 4.0 提供，署名“Weather data by Open-Meteo.com”并链接 https://open-meteo.com/ ，写在这里与 README；界面不放说明文字（D17 (4)）。地名接口的数据来自 GeoNames（https://www.geonames.org ），同处署名。

## 8. 启动器（launcher）

### caelestia 的表现

证据：`launcher/apps`、`launcher/filtered`、`launcher/actions`、`launcher/calc`、`launcher/scheme`、`launcher/variant`、`launcher/wallpaper`、`launcher/special`，序列 `launcher/open-super`、`launcher/open-ipc`、`launcher/hover-item`、`launcher/type-filter`、`launcher/prefix-*`、`launcher/close-escape`、`launcher/close-ipc`。

- 位置与形态：从下边框中段长出的抽屉（2.8），水平居中，x 349–980（宽约 631），打开 7 行时上沿 y 386。桌面不压暗。
- 内容自下而上：最底部是搜索胶囊（全圆角，`color.surface` 角色，左端放大镜图标，占位文字 `Type ">" for commands`）；其上是结果列表，最多 7 行（README：`launcher.maxShown = 7`），行高约 65，每行左边应用图标（约 32）、右边两行文字（应用名 + 说明，说明为次要文字色）。选中行（默认第一行）是高一级的底色，圆角约 16。
- 列表从下往上排：第一项紧贴搜索胶囊。行数变少时抽屉变矮（上沿下移），反之变高。
- 前缀模式（README：`launcher.actionPrefix = ">"`、`specialPrefix = "@"`）：输入 `>` 列出动作（Calculator、Scheme、Wallpaper、Variant、Random、Light、Dark 等，每行图标 + 名称 + 说明，`launcher/actions`）；`>calc` 后输入算式，结果作为一行（`launcher/calc`）；`>scheme`、`>variant` 列出配色方案和变体（`launcher/scheme`、`launcher/variant`）；`>wallpaper` 变成壁纸缩略图网格（`launcher/wallpaper`，抽屉变宽）；`@` 本例显示“No results”（`launcher/special`）。
- 动效：Super 键单击打开（dots 的键位），抽屉从下边框长出，5 次中位数 159 ms 首次越过终点、372 ms 停稳，过冲 8–9 px；`Esc` 收回中位数 204 ms 首次越过终点、351 ms 停稳，越过边框内沿 2–3 px（1.8）。输入过滤时抽屉高度随结果数变化（`launcher/type-filter`）；悬停某行，选中底块移到该行（`launcher/hover-item`）。

### ElyOS 的做法

跟随：下边框抽屉、搜索胶囊在底部、列表自下而上、最多 7 行、选中底块、无遮罩、前缀切换功能。保留并改造 ElyOS 的 AI 入口：`?` 前缀和“问 AI”行（2.3）放进 caelestia 的形态里。偏离逐条写在下面。

#### 布局

```
              ╭──────────────────────────────────────────╮
              │ [◜◝●] 问 AI：“firef”              [本地]  │ ← “问 AI”行，固定最上
              │  [图] Firefox 隐私窗口                     │
              │  [图] Firefox                              │ ← 选中行：color.active 底
              │ ( 🔍  firef▏                           )  │ 搜索胶囊，固定最下
              ╰──────────────────────────────────────────╯
══════════════════════════ 下边框 ══════════════════════════
```

- 抽屉（2.8）：依附下边框，水平居中，宽 `size.launcher.width`（改为 632，观察值），高随内容；内边距 `space.lg`。不加遮罩（`opacity.layer.dim` 不再用于启动器）。
- 搜索胶囊：固定在抽屉最下，高 `size.launcher.inputHeight`，`radius.full`、`color.sunken` 底；左端 `search` 图标（`size.icon.md`、`color.fgSubtle`），文字 `font.size.lg`，占位 `launcher.search.placeholder`。
- 结果列表：在搜索胶囊上方 `space.sm`，从下往上排：匹配度最高的一行紧贴搜索胶囊。行高 `size.launcher.rowHeight`（改为 64，观察值），`radius.xxl`，左内边距 `space.md`；应用图标 `size.icon.xl`；右侧单行应用名 `font.size.md`、`color.fg`，垂直居中（偏离 caelestia：按 D17(4) 不显示 `.desktop` 的 `GenericName`/`Comment` 副文字，仅 `GenericName` 保留用于搜索匹配，`Comment` 不参与）。选中行 `color.active` 底。原稿左边缘的 `color.focus` 竖条去掉（caelestia 只有底块）。
- 列表最多 `size.launcher.maxRows`（7）行，含“问 AI”行，超出部分滚动。
- **“问 AI”行**：输入非空时固定在列表最上（离搜索胶囊最远的一端，对应原稿“固定最后”；前缀模式下是唯一一行）。图标位置画标志（点为当前模式色）；标题 `launcher.ask_ai`（`{query}` 为将发送的文本，超长省略）；右侧一个 `ModeBadge`。
- 提示行：去掉（caelestia 没有提示行，只在占位文字里提示前缀）。占位文字 `launcher.search.placeholder` 由 writer 改短为控件名称，不提示 `?` 前缀（D17，见 2.10）；`launcher.hint.*` 不再使用。
- 前缀：`?` / `？` 进入“问 AI”模式（2.3，不变）。caelestia 的 `>` 动作（换壁纸、配色、计算器、关机等）不做：换壁纸与配色与 ElyOS 的“颜色沿用令牌”冲突（第 6 节）；关机等在会话菜单里。`@` 特殊前缀不做。偏离理由：功能范围不变，只改外观与动效。

匹配与排序：对应用名、`GenericName`、`Keywords`、可执行名做不区分大小写的子串匹配；名称前缀匹配排在前，其余按名称 `localeCompare`（zh_CN）。空输入时显示全部应用按同一规则排序。“排在前”指离搜索胶囊最近。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 空输入 | 全部应用与“设置”行；不显示“问 AI”行 |
| 有匹配 | 匹配的应用 + 最上的“问 AI”行；默认选中离搜索胶囊最近的一行 |
| 无匹配 | 列表区显示一行 `launcher.empty`（`color.fgSubtle`，居中）+ “问 AI”行，默认选中“问 AI”行 |
| 前缀模式（`?` / `？`） | 只有“问 AI”行，已选中；前缀后为空时该行 `opacity.disabled` 且回车无效果 |
| 系统里没有任何应用 | 列表区在“设置”行之上显示 `launcher.no_apps` |
| AI 未配置 | “问 AI”行仍显示但 `opacity.disabled`，标题换为 `launcher.ai_unavailable`，回车无效果 |
| 启动失败 | 启动器不关；搜索胶囊上方出现一行 `color.danger` 的 `launcher.error.launch_failed`（`{app}` 为应用名），`motion.duration.errorHold` 后消失 |

#### 设置（T84b，TASKS.md D95）

“设置”是列表里的一行（图标 `settings`），与应用一起匹配、排序，匹配名称与关键字 `settings`。选中后抽屉不关，列表换成设置的列表，搜索胶囊清空、占位换成 `settings.search.placeholder`；抽屉高度按“结果数变化”改向。设置里没有“问 AI”行和 `?` 前缀，`CTRL + Enter` 等同 `Enter`；交给 AI 改设置的一行见下面“对 AI 说一句话”。

每行左边是图标（`size.icon.lg`），中间标题，右端是当前值（`color.fgMuted`）或选中的勾（`check`，`color.focus`）。从搜索胶囊往上：

| 层 | 行 |
| --- | --- |
| 设置 | 进行中的改动（有才显示）；可改的选项：自动锁屏、自动登录、应用跟随系统外观、系统字体、天气位置；打开已有面板：控制中心、AI 面板、天气、会话菜单 |
| 选项 | 它的几个值，当前值带勾；选当前值即返回。系统字体在值之后多一行 `settings.font.relogin` |
| 天气位置 | 见“天气位置”表 |
| 对 AI 说一句话 | 见“对 AI 说一句话”表 |
| 改动 | 见下表 |

- `Esc` 退回上一层，在应用列表才关闭。打开面板的行关闭启动器。
- 本机没有配置通道（`ely.config`）或当前用户不是主人时，不显示可改的选项，列表最上是 `settings.unavailable`。
- 同一时间只有一处改动。改动不随启动器关闭而中止；它准备好、失败或应用完时，若用户没在看这一层（启动器关着、在别的层，或被输密码挡住），发一条桌面通知。每次从应用列表进入设置都从设置的列表开始；已应用或失败的改动，用户看过后就不再列出。

| 改动的状态 | 从搜索胶囊往上 |
| --- | --- |
| 准备中 | `settings.change.preparing`；“原值 → 新值” |
| 准备好 | 应用、放弃；有软件变化时 `settings.change.packages`；“原值 → 新值”，原值是提出改动时系统的值 |
| 等密码、放弃中 | “原值 → 新值”；通道答复之前没有别的行 |
| 应用中 | `settings.change.applying`；“原值 → 新值” |
| 已应用 | `settings.change.applied`；系统字体另有 `settings.font.relogin`；“原值 → 新值” |
| 被拒，或结果可能不来（提议可能还开着） | 放弃；“原值 → 新值”；错误行同“失败”，放弃成功才不再列出 |
| 外壳重启后认回的（T85a） | 放弃；“原值 → 新值”，原值是系统当前值；没有错误行，原值已等于新值时例外（`settings.error.stale`，只能放弃）；之后才构建好的转为“准备好” |
| 失败 | “原值 → 新值”；搜索胶囊上方是错误行（`color.danger`，最多 3 行），离开这一层才消失 |

装卸软件的改动没有原值与新值：表里“原值 → 新值”处每个软件一行 `settings.packages.install` 或 `settings.packages.remove`；设置的列表里“进行中的改动”只有一行，软件名用“、”连接，放不下时截断。通知里的 `{setting}` 是 `settings.packages.label`。

对 AI 说一句话（T85c，TASKS.md D97、D98）：在设置的列表里打的字没有匹配的行时，`settings.empty` 之上多一行 `settings.ai.ask`（ElyOS 标志、`local` 的 `ModeBadge`：elyd 只问本机的模型，与当前选中的提供方无关）。没有启用 `ely.ai`、没有配置通道或当前用户不是主人时没有这一行；启用了而 elyd 不在时有，答复按 `settings.ai.error.failed`。选中它才把打的字交给 elyd（`docs/elyd.md` 第 3 节 `Settings.Draft`）；答复只用来显示，用户选了“开始准备更改”才成为一处改动，从“准备中”走上表。

| 状态 | 从搜索胶囊往上 |
| --- | --- |
| 等答复 | `settings.ai.drafting` |
| 有改动 | `settings.ai.prepare`、`settings.change.discard`；“原值 → 新值”，或装、卸的软件各一行 |
| 没有改动 | 没有行；错误行：没看出要改什么 `settings.ai.error.not_found`，已经是这样 `settings.ai.error.same`，其余 `settings.ai.error.failed` |

- 补丁要是设置能完整说明的一处改动（同外壳重启后认回时的规则，`docs/elyd.md` 第 6 节），否则按 `settings.ai.error.failed`：自动锁屏超过选项的上限的不认；说明里有一行超过 96 个字、含换行或看不见的控制字符的，也不认，认回开着的提议时同样。96 是最小支持屏（640 × 400）上一行 464 px 放得下的 32 个字乘 3 行：提示行在任意字之间折行，最多 3 行；每个字按 14.5 px 算，默认字体与系统字体的另两种里，软件名能用的字符与这些文案的字连排时都不超过它（最宽的是 Inter 的连写 W，14.125 px，用 Qt 6 逐对量得）。只对要显示的文字要求，列表里不变的软件不算。做不到完整的：比 640 更窄的屏；地名或用户名里比 14.5 px 还宽的字。自动登录换成另一个用户时，原值与新值写两边的用户名。系统现在的值已是新值时按“已经是这样”。
- 说明是列表里的行，排在操作行之后，列表放不下时要滚动才看得到：640 × 400 上放得下 3 行，“有改动”时一个软件看得到；“准备好”且有 `settings.change.packages` 时说明在第 4 行，看不到。说明行不能用键盘选中，滚动要用指针。
- 离开这一层（`Esc`、放弃、关闭启动器）就丢掉这句话的答复，之后才到的也不显示、不通知。已有一处改动在进行时，选“开始准备更改”转到那处改动，这句话的不做。启动器里按住 `Enter` 只算按一次，不会接着选中刚出现的行。
- 外壳与两个桥的日志不写这句话，也不写改成什么，只写第几次、结果是哪一项或哪一种错误。

应用成功后外壳重读 `/etc/ely` 里由选项生成的文件，不重启。字体例外：外壳的令牌与 GTK、Qt 应用的字体都在启动时读，重新登录后才换（T84c，D96）。

天气位置（T84c）：搜索胶囊在这一层用来查地名，占位 `settings.weather.search.placeholder`，输入不筛选列表。按 `Enter` 才向 Open-Meteo 的地名接口查一次（`https://geocoding-api.open-meteo.com/v1/search`，`name`、`count=6`、`language=zh`）；结果没变时再按 `Enter` 是选中行，查失败时是重查。10 秒没有完整应答算失败。应答不是查地名的结果、或经纬度越界也算失败。

地名与经纬度留在哪里（T84c）：(1) 只查过、没选中的地名不留下：外壳的日志只写第几次查询、找到几处与 HTTP 状态码，应答读不懂时写哪个字段不合什么要求，不引用应答的内容。(2) 选中即提出改动，地名与经纬度随补丁留在本机：`/etc/nixos` 的提议分支（放弃后删除分支），开了 AI 层时还有 `config_proposals` 与审计的 `config.proposed`（`docs/elyd.md` 第 4、6 节），放弃了也在；应用后还在 `/etc/nixos` 的历史与 `/etc/ely` 的文件里。(3) 外壳与 `ely-settings-bridge` 的日志只写改了哪一项、到哪一步和错误的名字，不写值，也不转录通道的原文；`ely-configd` 的日志照写校验、构建与切换失败的原文，其中可能引用设置的值。

| 搜索胶囊 | 从搜索胶囊往上 |
| --- | --- |
| 空 | 当前位置（有才显示，带勾）；`settings.weather.none`（没有位置时带勾）；`settings.weather.privacy` |
| 有字，还没查 | `settings.weather.privacy` |
| 查找中 | `settings.weather.searching` |
| 查到 | 最多 6 处，换成它时说明说不全的不列出（见“对 AI 说一句话”的 96 个字，T85c），标题是地名，右端是它所在的市、省、国家（去掉重复，用“ · ”连接，最宽占行宽一半）；选中即提出改动 |
| 没有 | `settings.weather.empty` |
| 失败 | `settings.weather.error` |

选中的地名与取到 2 位小数的经纬度写进 `ely.desktop.weather.location`。原值与新值同名而不同处时，“原值 → 新值”在两边的地名后各加经纬度（“上海 · 31.22, 121.46”）。

#### 输密码（T84b）

外壳是登录会话的 polkit 认证代理。有程序要认证时，启动器换成这一层；它原本关着，就为此打开，结束后关闭。没有列表：搜索胶囊变成密码输入（图标 `lock`，占位 `auth.password.placeholder`，验证中为 `auth.verifying` 且不可输入），上方是程序给的说明（`font.size.md`，折行）。

- 要的是别的管理员的密码时，说明下一行写 `auth.account`；当前用户能认证时总用当前用户。
- 密码不对：错误行 `auth.error.failed`，可以再输。没有要密码就中断：错误行 `auth.error.unavailable`，这一层留到 `Esc`。
- `Esc`、点抽屉外：取消这次认证。

#### 动效

- 打开：抽屉从下边框长出，液态弹簧（1.8，D22 (5)）。打开即可输入。
- 关闭：同一弹簧收回下边框，到 0 即止。
- 结果数变化：抽屉高度随之变化，同一弹簧从当前位置和速度改向（1.8 重定向）；行本身不逐行入场（原稿的逐行入场去掉：caelestia 的行随抽屉显出，`launcher/open-super`）。
- 选中行移动：`color.active` 底块从旧行滑到新行，`motion.duration.fast` + `motion.curve.standard`。
- 进入前缀模式：其他行在 `motion.duration.fast` 内淡出，抽屉按“结果数变化”收矮到只剩“问 AI”行。

#### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + Space`；单击 `SUPER`（松开时未与其他键组合） | 打开 / 关闭（后者跟随 caelestia 的键位） |
| 打字 | 过滤；以 `?` / `？` 开头进入前缀模式 |
| `Up` / `Down`、`CTRL + P` / `CTRL + N` | 移动选中行（`Up` 远离搜索胶囊，到头不循环） |
| `Enter` | 启动选中应用并关闭启动器；选中“问 AI”行时调用 `ai-panel ask` 并关闭 |
| `CTRL + Enter` | 不论选中哪行，把完整输入发给 `ai-panel ask` 并关闭 |
| `Esc` | 关闭；在设置里退回上一层，输密码时取消 |
| 鼠标悬停 | 选中该行 |
| 单击行 | 等同 `Enter` |
| 点抽屉外 | 关闭 |

## 9. 通知（notifications）

### caelestia 的表现

证据：`notifications/toast-one`、`notifications/toast-two`、`notifications/toast-hovered`、`notifications/toast-critical`、`notifications/history`、`notifications/history-cleared`、`notifications/history-empty`，序列 `notifications/toast-in`、`notifications/toast-second-in`、`notifications/toast-hover`、`notifications/toast-expire`、`notifications/toast-critical-in`、`notifications/history-open-super-n`、`notifications/clear`、`notifications/history-close-super-n`、`notifications/history-empty-open`；另有 `utilities/*`（caelestia 自己的提示框）。

- 弹出：从右上角长出的抽屉（2.8），x 840–1270（宽约 430），一条时下沿 y 92。内容是一张卡（`color.surface` 角色，圆角约 16）：左边圆形图标底（primary container 色，里面是通知图标），右边标题 · 时间（“now”）一行、正文一行，最右一个展开箭头。紧急通知的图标底是 error 色（红）（`notifications/toast-critical`）。
- 多条：新通知到来时替换显示的那条，抽屉先变矮再长高，约 360 ms（`notifications/toast-second-in`）。
- 超时：默认 5000 ms（README：`notifs.defaultExpireTimeout = 5000`），悬停时不消失（`notifications/toast-hover`），指针离开后约 5 s 收起，收起 3 次中位数 196 ms 首次越过终点（`notifications/toast-expire`，1.8）。
- 历史：在右侧全高的侧边栏抽屉里（Super + N，`notifications/history`）：顶部标题“N notifications”，下面按应用分组，组头是应用图标（紧急为红色圆底）、应用名、时间和一个红色计数徽章，组内每条一行“标题 正文”（最多显示 3 条，README：`notifs.groupPreviewNum = 3`）；右下角一个清除按钮。分隔线下面是工具区：保持唤醒、屏幕录制、快捷开关（Wi-Fi、蓝牙、麦克风、设置、游戏模式、录屏、勿扰）。无通知时是插画和“All up to date!”（`notifications/history-empty`）。
- 清除（`notifications/clear`，在打开的历史侧边栏上执行 `notifs clear`）：组卡和清除按钮整体淡出，5 次 178–199 ms、中位数 184 ms（本次采集第一处变化约 0.98 s，到约 1.18 s 只剩空态），空态插画同时淡入；侧边栏尺寸不变。之后到约 1.96 s 的变化帧是空态插画自己的动画，不属于清除。只有一组，看不出组与组之间有无间隔。
- 侧边栏开合：从右边框长出，5 次中位数 270 ms 首次越过终点、460 ms 停稳，过冲 4–5 px；收回中位数 199 ms 首次越过终点、370 ms 停稳（1.8）（`notifications/history-open-super-n`、`notifications/history-close-super-n`）。
- README：拖动超过卡宽 30% 清除（`notifs.clearThreshold = 0.3`），下拉 20 px 展开（`notifs.expandThreshold = 20`）。

### ElyOS 的做法

跟随：弹出用右上角抽屉、卡片形态、圆形图标底、紧急用红色、悬停不消失、默认 5000 ms、拖动清除。通知历史留在控制中心（第 10 节）里，不搬到侧边栏：ElyOS 的右侧全高抽屉是 AI 面板（第 11 节），两者互斥会让“看通知”和“问 AI”不能同时进行。这是偏离，理由如上。

#### 布局

**弹出**：右上角抽屉（2.8），依附上边框和右边框的拐角，宽 `size.notification.width`（改为 430，观察值），高随内容；内边距 `space.md`。最多同时显示 `size.notification.maxVisible` 条，竖排，间距 `space.sm`，新的在最上；更多时最下方显示一个小胶囊 `notifications.more`（`{count}` 为未显示的数量）。偏离：caelestia 只显示一条（新的替换旧的），ElyOS 保持最多 `size.notification.maxVisible` 条，理由是“替换”会让连续到来的通知在 5 s 内被下一条覆盖而看不到；抽屉随条数长高。

```
╭──────────────────────────────────────────╮
│ ┌──────────────────────────────────────┐ │
│ │ (●图)  标题 · 刚刚                  ⌄ │ │ 卡：color.surface，radius.xxl
│ │        正文第一行…                    │ │
│ │        [ 动作 1 ] [ 动作 2 ]          │ │ 有动作时
│ └──────────────────────────────────────┘ │
╰──────────────────────────────────────────╯
```

- 卡：`color.surface` 底、`radius.xxl`、内边距 `space.md`。左边圆形图标底：直径 `size.notification.image`（改为 42，观察值），`color.focusSubtle` 底，里面是应用图标；没有图标时画 `notifications` 字形（`color.focus`）；带图片的通知用图片填满这个圆。
- 右边：标题（`font.size.md`、`font.weight.medium`）· 时间（`notifications.time.*`，`font.size.sm`、`color.fgSubtle`）一行；正文（`font.size.md`、`color.fgMuted`）收起时一行，展开时最多 5 行；有动作时下面一排次按钮。
- 最右 `expand_more` 按钮：展开 / 收起正文。原稿悬停才出现的 `close` 按钮去掉，关闭靠单击正文、拖动或超时（跟随 caelestia：卡上没有关闭按钮）。
- 紧急通知（urgency = critical）：圆形图标底换成 `color.danger`，图标 `error`（`color.onAccent`）；不自动消失。

**历史**：可复用组件，嵌在控制中心里（第 10 节），形态跟随 caelestia 侧边栏里的通知卡：

```
 3 条通知                                   
 ┌────────────────────────────────────────┐
 │ (●图) 应用名            刚刚  [3 ⌄]    │  组头：应用图标、应用名、时间、计数徽章
 │       标题  正文…                    ✕  │  组内最多 3 行，每行一个关闭按钮
 │       标题  正文…                    ✕  │
 └────────────────────────────────────────┘
                                   [清除全部]
```

- 标题：`notifications.history.count`（新增，`{count}`），`font.size.lg`、`color.fgMuted`。
- 按应用分组（偏离原稿的“不合并”，跟随 caelestia）；组卡 `color.surface` 底、`radius.xxl`、内边距 `space.md`；组头：应用图标（圆形底，紧急组用 `color.danger`）、应用名（`font.size.md`）、最新一条的时间、计数徽章（`color.danger` 底、`color.onAccent` 字、`radius.full`，`font.size.sm`）+ `expand_more`；组内最多 `size.notification.groupPreview`（新增，3）行“标题 正文”，点徽章展开全部。组按最新一条的时间倒序。
- 逐条删除（保留现有的已验收操作）：每行右端一个关闭按钮（`close` 字形，`size.icon.sm`、`color.fgSubtle`，工具提示与屏幕阅读器名称 `notifications.close`），行悬停或按钮获得键盘焦点时显示；按下只从历史删除这一条，不改变 `NotificationState.unreadCount`。键盘焦点顺序：“清除全部”，然后按显示顺序逐组：该组各可见行的关闭按钮，再是该组的展开（徽章）按钮。
- 清除全部：组列表右下角一个方形按钮（`clear_all` 字形，`color.focus` 底、`color.onAccent` 图标、`radius.xxl`），工具提示 `notifications.clear_all`。
- 时间：`notifications.time.just_now`（1 分钟内）、`notifications.time.minutes_ago`、`notifications.time.hours_ago`（今天内）、`notifications.time.yesterday`，更早用 `common.format.date_short`。
- 历史只保存在内存里，注销后清空；上限 100 条，超出丢最旧的。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 普通通知 | 弹出 `expire_timeout`，未指定或为 −1 时 `motion.duration.notificationTimeout`；悬停时暂停计时 |
| 紧急通知 | 不自动消失；勿扰开启时也弹出 |
| 勿扰开启 | 普通和低优先级通知不弹出，只进历史；顶栏状态胶囊显示 `notifications_off` |
| 无应用名 | 历史组头显示 `notifications.app.unknown` |
| 无图标 | 圆形图标底里画 `notifications` 字形 |
| 带图片 | 图片裁成圆形填满图标底 |
| 正文含链接 / 标记 | 只渲染纯文本（声明的能力里不含 body-markup） |
| 历史为空 | 历史区显示 `notifications_off` 图标（`size.icon.xl`）+ `notifications.empty`（`color.fgSubtle`，居中），“清除全部”隐藏。caelestia 这里是插画，ElyOS 不用插画素材（15 节） |
| 通知服务名已被占用（另有通知守护进程） | 模块写错误日志并在历史区顶部显示错误条 `notifications.error.service_taken` |

#### 动效

- 尺寸走弹簧，透明度与横移走曲线：每张卡的高度只由 `motion.spring` 改，目标是“打开时卡高 + `space.sm`，否则 0”，目标一变就从当前高度、按上一帧的速度重定（1.8 的重定规则）；抽屉高度是各卡高度之和，拐角的凹圆角按同一弹簧从窄颈张开。
- 弹出：抽屉从右上角长出（向下长高）。已有弹出时新卡插在最上，抽屉长高，旧卡下移。
- 收起（超时、点击、关闭）：卡先按 `motion.duration.drawerOut` + `motion.curve.drawerOut` 淡出，再由弹簧把它的高度收到 0，下面的卡上移补位；最后一条收起时整个抽屉缩回拐角。
- 展开正文：卡高度随目标重定，同一弹簧。
- 拖动清除：拖动时卡跟手横移，不透明度随距离线性降低；松手时超过卡宽 × `motion.distance.dismissRatio`（新增，0.3；README：`notifs.clearThreshold = 0.3`）就继续滑出关闭，否则 `motion.duration.base` 弹回。`motion.distance.dismiss` 不再使用。
- 历史条目或组删除：该行（或组）高度收起 + 淡出，`motion.duration.base`；组内删掉一行后，组里下一条（若有）补进预览。清除全部：组以 `motion.duration.stagger` 间隔依次淡出（最多前 7 组有间隔，其余同时）。

#### 操作

| 输入 | 行为 |
| --- | --- |
| 单击卡正文 | 触发 `default` 动作（若有）并收起，通知仍在历史里 |
| 单击动作按钮 | 触发该动作并收起 |
| 点 `expand_more` | 展开 / 收起正文 |
| 悬停卡 | 暂停超时 |
| 中键单击 | 收起（仍在历史） |
| 横向拖动超过卡宽 × `motion.distance.dismissRatio` | 收起 |
| 历史行的关闭按钮：单击，或 `Tab` 到它后按 `Space` / `Enter` | 从历史删除这一条，未读数不变 |
| 历史组上横向拖动超过阈值 | 从历史删除该组 |
| `Tab` / `SHIFT + Tab`（历史里） | 按上面的焦点顺序移动 |
| 历史“清除全部” | `notifications clearAll` |
| `SUPER + SHIFT + N` | 切换勿扰 |

弹出的卡不接收键盘焦点（不打断用户正在打字的窗口）。

## 10. 控制中心（control-center）

### caelestia 的表现

证据：`dashboard/tab-dashboard`（静态图 `dashboard/tab-dashboard-static`）、`dashboard/tab-media-static`、`dashboard/tab-performance-static`、`dashboard/tab-weather-static`，序列 `dashboard/open-ipc`、`dashboard/open-hover-top-edge`、`dashboard/close-ipc`、`dashboard/close-leave`、`dashboard/tab-media`、`dashboard/tab-performance`、`dashboard/tab-weather`、`dashboard/tab-dashboard`、`dashboard/hover-calendar-day`。

- 位置与形态：从上边框中段长出的抽屉（2.8），“Dashboard”页时 x 229–1099、下沿 y 557。指针碰到上边框中段时展开（README：`dashboard.showOnHover = true`），离开即收回。
- 顶部一排四个标签：Dashboard、Media、Performance、Weather，每个是图标在上、文字在下；当前标签的文字和图标是 primary 色，下面一条 primary 色的短横线；标签排下面一条贯通的细分隔线。
- “Dashboard”页是卡片网格（卡片 `color.surface` 角色，圆角约 25，卡间距约 12）：第一行天气卡（大图标 + 温度 + 天气）、用户卡（头像、WM 名胶囊、运行时长胶囊）、媒体竖卡（封面占位与环形进度，跨两行）；第二行竖向时钟卡（时 ••• 分 AM）、月历卡（月份标题两侧翻页箭头，周日开头，今天用 primary 色的花形底）、资源卡（CPU、内存、存储三个环形进度）。
- 其他页：Media 页是大封面、曲名、进度与控制按钮（另有一张 GIF 装饰）；Performance 页是几个大号环形仪表；Weather 页是当前天气与预报。切换标签时抽屉宽高同时变化，约 300 ms，减速（1.8）。
- 悬停月历的某一天，该格出现底色（`dashboard/hover-calendar-day`）。
- 展开 / 收回的时长与曲线见 1.8（`dashboard/open-ipc`、`dashboard/close-leave`）。

### ElyOS 的做法

跟随：顶部标签排、切换标签时抽屉变形。控制中心原有的内容（快捷磁贴、滑块、媒体、月历、通知历史）放进这个形态里；原来的组件逻辑和状态不变。偏离：

- 按 D22 (4)：不是上边框中段的抽屉，也不悬停上边框展开（上沿现在是顶栏）；它是从顶栏状态胶囊长出的面，与栏小窗、AI 弹窗是同一个面（第 7 节、2.8），用 1.8 的液态动效，钉住。
- 不做卡片网格：一个面里不再套卡片（2.10 D17 (1)），各组之间只用间距区分；标签排下不画分隔线。

- 不做天气页和天气卡：天气是顶栏的天气项与它的小窗（第 7 节“天气”），只在设置了位置时向 Open-Meteo 请求。
- 多一个“通知”页，放通知历史（第 9 节说明了为什么历史不搬到侧边栏）。
- 不做用户卡（头像、WM 名、运行时长）：这些信息在 ElyOS 里没有用途；它的位置放快捷磁贴。

#### 布局

栏小窗（2.8）在状态胶囊下：上沿贴栏下沿，水平中心对齐状态胶囊，贴近屏幕右边时内收到边框转角以内；宽高随标签排与当前标签页的内容，小窗内边距 `space.lg`。概览页宽 `size.controlCenter.width` + `space.lg` + `size.controlCenter.mediaCard`（新增，160），媒体列在右；小窗给的宽度不够时（如 640 逻辑像素宽的屏）宽 `size.controlCenter.width`，媒体列移到磁贴与滑块下、居中（假设，TASKS.md T29b）。实现（T29）：control-center 提供视图 `PanelState.controlView`，打开时由键盘焦点所在屏的栏小窗以内容键 `control` 显示（`ViewSlot.qml`，与 AI 弹窗相同）；Esc、点面外、再点状态胶囊或时钟都收回它并经 IPC 关闭控制中心。下图是 T23 的卡片稿，卡片与分隔线按上面的偏离不画。

```
═══════════════════════════ 上边框 ═══════════════════════════
   ╭──────────────────────────────────────────────────────╮
   │   ▦ 概览        ♫ 媒体        ◔ 性能        🔔 通知      │ 标签排
   │   ‾‾‾‾‾                                                │ 当前标签下的短横线
   │ ──────────────────────────────────────────────────── │
   │ ┌──────────────────────────────┐ ┌──────────┐ ┌─────┐ │
   │ │ ≋ 无线网络  ᛒ 蓝牙  ⊖ 勿扰    │ │ 🔊 ━━━○─ │ │ 媒体 │ │ 第一行：快捷磁贴、滑块、媒体竖卡
   │ └──────────────────────────────┘ │ ☀ ───── │ │ 竖卡 │ │
   │ ┌──────┐ ┌──────────────────┐ ┌──┴──────────┤ │     │ │
   │ │  14  │ │ ‹  2026年12月  ›  │ │ ◔ CPU       │ │     │ │ 第二行：时钟竖卡、月历、资源环
   │ │ ••• │ │ 一 二 三 四 五 六 日 │ │ ◔ 内存      │ │     │ │
   │ │  32  │ │  …  (8)  …        │ │ ◔ 存储      │ │     │ │
   │ └──────┘ └──────────────────┘ └─────────────┘ └─────┘ │
   ╰──────────────────────────────────────────────────────╯
```

- **标签排**：四个标签 `control.tab.overview`、`control.tab.media`、`control.tab.performance`、`control.tab.notifications`（新增文案 key），图标分别 `dashboard`、`music_note`、`speed`、`notifications`（`size.icon.lg`），图标在上、文字在下（`font.size.md`）；当前标签图标与文字 `color.focus`，下方一条宽同文字、高 `border.width.focus`、`radius.full` 的 `color.focus` 横线；其余 `color.fgMuted`。标签排下不画分隔线（D17）。
- **分组**：不做卡片底；概览页从上到下是错误条、磁贴一行、滑块两行，再一行时钟、月历、资源环，组间距 `space.lg`；媒体列跨这两部分。
- **概览页**：
  1. 快捷磁贴：无线网络、蓝牙、勿扰三个磁贴横排（内容、副标签、状态规则同原稿）。磁贴改为全圆角胶囊（`radius.full`，跟随 caelestia 侧边栏的快捷开关 `sidebar/panel`）：关为 `color.active` 底、`color.fg` 图标，开为 `color.focus` 底、`color.onAccent` 图标与字。
  2. 滑块：音量、亮度两行（结构、数值与禁用规则同原稿 2.5 的滑块）。
  3. 媒体竖卡（跨两行，跟随 caelestia；宽 `size.controlCenter.mediaCard`）：环形进度（直径同卡宽，`color.focus`，宽 `border.width.focus`）里是圆形封面（与环隔 `space.xs`；无封面时 `color.sunken` 圆 + `music_note`；圆形才能放进环里，不用 `radius.xxl`），下面曲名、艺术家、三个按钮。多个播放器时取最近一个改变播放状态的，否则第一个在播放的，否则第一个。封面只取本地文件（`file://`）；其他地址不请求，按无封面显示（D24）。
  4. 时钟竖卡：时、`•••`、分三行竖排（`font.size.headline`、`font.weight.medium`、`color.focus`，等宽数字；`•••` 为 `color.fgSubtle`），格式串 `common.format.hour`、`common.format.minute`，24 小时制不显示上午 / 下午。
  5. 月历卡：标题 `control.calendar.title`（`{year}`、`{month}`，`color.focus`），左右 `chevron_left` / `chevron_right` 翻月；星期行用 `Qt.locale("zh_CN")` 的窄格式星期名，周一开头（偏离：caelestia 周日开头，zh_CN 习惯周一开头）；行距 `size.controlCenter.calendarCell`（改为 32）；今天用 `color.focus` 圆形底、`color.onAccent` 字（caelestia 是花形，ElyOS 用圆，不复制它的图形）；周末日期 `color.fg` 加粗，其余 `color.fgMuted`；非本月日期 `color.fgDisabled`；悬停某天 `color.hover` 圆形底。翻到别的月时标题右侧出现文字按钮 `control.calendar.today`。
  6. 资源卡：CPU、内存、存储三个环形进度竖排（直径 `size.controlCenter.resourceRing`，新增 64，观察值），环 `color.focus`、轨道 `color.active`、宽 2 × `border.width.focus`，环中心是图标 `developer_board`、`memory_alt`、`hard_drive`（`size.icon.lg`）；屏幕阅读器名称 `control.resource.cpu`、`control.resource.memory`、`control.resource.storage`（新增，`{percent}`）。
- **媒体页**：大封面（`size.controlCenter.mediaArtLarge`，新增 200）居左；右侧曲名（`font.size.title`）、艺术家（`font.size.lg`、`color.fgMuted`）、进度条（2.5 的滑块，可拖动跳转；拖动期间固定在按下时的播放器上，该播放器换曲即结束这次拖动，不再写位置）与时间 `control.media.position`（新增，`{position}`、`{length}`）、三个按钮（`size.icon.xl`）、播放器名（`font.size.sm`、`color.fgSubtle`）。不放 caelestia 的 GIF（素材）。
- **性能页**：CPU、内存、存储、电池（仅有电池时）四个大号环形仪表横排（直径 `size.controlCenter.gauge`，新增 160，间距 `space.lg`；小窗给的宽度不够时折行），中心是百分比（`font.size.headline`、等宽数字）与名称（`control.resource.*.name`）；屏幕阅读器名称 `control.resource.*`。CPU 取 `/proc/stat` 两次读数之间的忙碌占比，内存取 `/proc/meminfo` 的 MemTotal 减 MemAvailable，存储取 `df -P /` 的已用 / （已用 + 可用），电池取 UPower 的显示设备；只在控制中心打开时读。数据每 `motion.duration.resourcePoll`（新增，1000；README：`dashboard.resourceUpdateInterval = 1000`）刷新一次。
- **通知页**：第 9 节的通知历史组件（宽 `size.controlCenter.width`），控制中心打开时载入；超出小窗能给的高度时与其他页一样在页内滚动（偏离原定的“最多 5 组高度”：组高随行数与展开变化，按小窗的界限滚动，TASKS.md T29b）。

#### 状态（含虚拟机无设备）

| 项 | 状态 | 呈现 |
| --- | --- | --- |
| 无线网络 | 无无线网卡 | 磁贴不可点，整块 `opacity.disabled`，图标 `wifi_off`，副标签 `control.wifi.unavailable` |
| 无线网络 | 切换失败 | 磁贴恢复原状态，面板顶部出现错误条（`color.dangerSubtle` 底，`control.wifi.error`，`{detail}` 为 NetworkManager 返回的消息），`motion.duration.errorHold` 后消失 |
| 蓝牙 | 无蓝牙适配器（虚拟机） | 磁贴保留在原位，不可点，`opacity.disabled`，图标 `bluetooth_disabled`，副标签 `control.bluetooth.unavailable`；悬停工具提示同副标签。不隐藏，是为了用户知道这里本应有蓝牙 |
| 亮度 | 无背光设备（虚拟机、台式机外接显示器） | 行保留，图标 `brightness_medium` `opacity.disabled`；滑块整体 `opacity.disabled` 且不可拖动，填充段为 0；右侧数值位置显示 `control.brightness.unavailable` |
| 音量 | 无输出设备 | 同亮度：滑块禁用，右侧 `control.volume.unavailable`，图标 `volume_off` |
| 音量 | 静音 | 图标 `volume_off`，填充段改为 `color.fgDisabled`，右侧 `control.volume.muted` |
| 媒体 | 无播放器 | 卡片收成一行：`music_note` + `control.media.empty`（`color.fgSubtle`） |
| 媒体 | 缺曲名 / 艺术家 | `control.media.unknown_title` / `control.media.unknown_artist` |
| 媒体 | 播放器不支持上一首/下一首 | 对应按钮 `opacity.disabled` |
| 通知 | 空 | 见第 9 节 |
| 资源 | 读不到某项（如无存储信息） | 该环显示 0、`opacity.disabled`，读取失败写日志 |

#### 动效

- 打开 / 关闭：栏小窗从状态胶囊下长出 / 收回，1.8 的液态动效（弹簧）；已开着别的栏小窗时就地变形过来。小窗表面显示后第一帧很慢（VM 里 50–90 ms）；表面显示期间一直铺满整屏，收回时也不改尺寸，改尺寸的那一帧 Hyprland 把旧画面压进新尺寸（T29e），动作的计时从表面按当前尺寸呈现出一帧（窗口的 `frameSwapped`）之后开始，不跳过动作的开头；尺寸没变的换向不等；等 `1 s` 仍没有这一帧时记一次错误日志，继续等到这一帧再开始；小窗还没画出来时关闭，立即收掉，不等这一帧（T77f）。
- 切换标签：小窗宽高按 1.8 的弹簧同时变到新页的尺寸（换位）；旧页内容 `motion.duration.fast` 淡出（淡完前保留它的位置和滚动位置，由小窗正在收的边裁切；淡出中不接受指针和按键，键盘焦点离开它），淡完后回到顶部；新页内容 `motion.duration.base` 淡入；页高超过小窗能给的高度时页内竖向滚动，每页各自滚动，键盘焦点移到的控件滚入视野；标签下的横线滑到新标签，`motion.duration.base` + `motion.curve.emphasized`。
- 与 AI 面板互换：一个收回的同时另一个开始展开。
- 磁贴开关：底色 `motion.duration.fast`。
- 滑块：拖动时圆钮跟手无动画；外部改变（如按音量键）时圆钮以 `motion.duration.base` + `motion.curve.standard` 移到新值。
- 环形进度：数值变化时弧长 `motion.duration.slow` + `motion.curve.standard`。
- 翻月：日期格整体向翻页方向滑出 `motion.distance.slide`、新月从另一侧滑入，`motion.duration.base`。
- 错误条：从顶部 `motion.distance.nudge` 处淡入 `motion.duration.base`。

#### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + N`、点顶栏时钟或状态胶囊 | 打开/关闭 |
| `Esc`、点抽屉外 | 关闭 |
| `Tab` / `SHIFT + Tab` | 在磁贴、滑块、媒体按钮、月历箭头、通知条目间移动焦点 |
| `Space` / `Enter` | 切换聚焦的磁贴，按下聚焦的按钮 |
| `Left` / `Right`（滑块聚焦时） | ±5% |
| `Page Up` / `Page Down`（月历聚焦时） | 上/下一月 |
| 滑块上滚轮 | ±5% |
| 拖动滑块、点轨道 | 设为对应值 |
| 点音量图标 | 切换静音 |
| 点媒体按钮 | 上一首/播放暂停/下一首 |
| 点标签；标签排聚焦时 `Left` / `Right` | 切换标签页 |

## 11. AI 面板（ai-panel）

### caelestia 的表现

caelestia 没有 AI 面板。与它形态最接近的是侧边栏（`sidebar/panel`、`notifications/history`，序列 `sidebar/open`、`sidebar/close`）：从右边框长出的全高抽屉，x 839–1270（宽约 431），里面是竖排的卡片（`color.surface` 角色、圆角约 16、卡间距约 12）；打开后桌面圆角矩形的右侧圆角移到抽屉左沿；展开 5 次中位数 270 ms 首次越过终点、460 ms 停稳，过冲 4–5 px；收回中位数 199 ms 首次越过终点、370 ms 停稳（1.8）。

### ElyOS 的做法

按 D22 (2)：AI 面板是从顶栏 AI 入口长出、黏着顶栏的弹窗，与栏小窗是同一个面（第 7 节、2.8），用 1.8 的液态动效。悬停 AI 入口不打开任何面（D26）；点击时 AI 弹窗从栏下沿长出，已开着别的栏小窗时就地变形过来，不先收回再展开。内容、状态、隐私规则与操作不变。

#### 布局

栏小窗（2.8）的抽屉：上沿贴栏下沿，水平居中对齐 AI 入口，离屏幕边太近时内收到边框转角之内（与其他小窗同一规则）；宽 `size.aiPanel.width`（432），内边距 `space.lg`；高随内容（标题行 + 当前任务行 + 消息 + 输入区），上限为小窗的界限：屏高减去栏、下边框与下边框转角（2 × `radius.frame`）。设计稿原定的“减 `space.xl`”（24）小于转角所需的 50，按转角取（假设，TASKS.md T34）。标题行、消息区、输入区排在同一个面里，不分卡、不加分割线，层级靠间距：标题行下、输入区上各 `space.lg`。

```
┌──────────────────────────────────────────────┐
│ ◜◝● AI   [本地 ▾ qwen2.5]   只用本地 [◯━] [+] [×]│ 标题行，高 size.control.height + 2×space.sm；[+] 平时隐藏
│ 当前任务：整理季度预算                        │ 当前任务行：没有当前意图时不占高度
│                                              │
│                        ┌──────────────────┐  │
│                        │ 帮我总结这段话…   │  │ 用户消息：右对齐气泡
│                        └──────────────────┘  │
│ 这段话的要点有三个：                          │ 助手回复：左对齐，无气泡
│ 1. …▍                                        │ 流式：末尾光标
│ [本地 · qwen2.5]                 [⧉] [⟳]      │ 去向标签；复制、重试平时隐藏
│                                              │
│ ┌──────────────────────────────────┐  (➤)    │ 输入框与发送按钮
│ │ 输入消息…                        │         │
│ └──────────────────────────────────┘         │
└──────────────────────────────────────────────┘
```

**标题行**：

- 左：标志（`size.mark.bar`，点为当前模式色）+ 标题 `ai.title`（`font.size.md`、`font.weight.semibold`）。
- 中：提供方选择器：一个 `ModeBadge` + 提供方名 + 模型名（`font.size.sm`、`color.fgMuted`）+ `expand_more`，工具提示 `ai.provider.picker`；点开是下拉菜单：从选择器下沿长出的小抽屉（`color.bg`、`radius.xxl`、`shadow.floating`，内边距 `space.sm`，菜单项底色 `color.hover`、`radius.lg`），分两组 `ai.provider.group.local`、`ai.provider.group.cloud`，每项前有该组的模式图标。“只用本地”开启时云端组整组 `opacity.disabled` 不可选，组标题旁显示 `ai.provider.disabled_local_only`。小窗比菜单矮时随菜单增高；到小窗界限后菜单高取界限、内容竖向滚动，键盘选中项滚入视野。
- 右：“只用本地”开关（标签 `ai.local_only.label`，无工具提示）；新对话按钮 `add_comment`（工具提示 `ai.new_chat`，平时隐藏，指针或键盘焦点在标题行时淡入，2.10）；关闭按钮 `close`（工具提示 `common.close`）。
- 宽度不够时（提供方名加模型名过长），模型名先省略，再省略提供方名；`ModeBadge` 永不省略。

**当前任务行**（T55）：标题行正下方一行 `ai.intent.current`，`{title}` 是 elyd 当前意图（`Intents.Current`）的标题，`font.size.sm`、`color.fgMuted`，纯文本（不解析富文本）、只占一行：过长在末尾省略，含换行时只显示第一行；没有当前意图、连不上 elyd 或外壳没有 `intents.read` 时不显示、不占高度。标题由 `ely-shell-bridge` 订阅 `Current` 的 `PropertiesChanged` 后查 `Intents.List` 得到。

**消息区**（上下各 `space.lg`，消息间距 `space.lg`，自动滚到底；用户向上滚动后停止自动滚动，底部出现一个 `expand_more` 圆形按钮，点击回到底部并恢复自动滚动）：

- 用户消息：右对齐，最大宽 80%，`color.overlay` 底、`radius.lg`，内边距 `space.sm` × `space.md`，`font.size.md`、`font.lineHeight.normal`。
- 助手回复：左对齐、全宽、无底色，`font.size.md`、`font.lineHeight.normal`、`color.fg`。支持 Markdown 的段落、列表、粗体、行内代码、代码块和链接：代码用 `font.family.mono`，代码块要求 `color.sunken` 底、`radius.md`、内边距 `space.sm`（现状走 `TextEdit.MarkdownText` 系统等宽字族，代码块底框未定制，见 `TASKS.md` T13 登记）；链接 `color.link`，点击用默认浏览器打开。
- 去向标签：每条助手回复（含等待首段、流式输出、完成、停止、错误块）从发出请求的那一刻起就在回复底部左侧显示小号 `ModeBadge` 风格的标签 `ai.message.via`（`{mode}` 填 `common.ai.mode.local` 或 `common.ai.mode.cloud` 的文案，`{model}` 为模型名），颜色按这次请求实际发往的提供方的 `kind`。它在请求发出时确定，之后不随标题栏的选择变化。
- 回复结束后，同一行右侧有有用（`thumb_up`，工具提示 `ai.feedback.adopt`，只在完整的回复上）、没用（`thumb_down`，工具提示 `ai.feedback.reject`，同上）、复制（`content_copy`，工具提示 `ai.copy`）、重试（`refresh`，工具提示 `ai.retry`，只在最后一条回复上）；平时隐藏，指针或键盘焦点在该条回复上、或消息区滚动时淡入（2.10）。
- 有用、没用调 elyd 的 `Chat.Feedback`（`adopted`、`rejected`，`docs/elyd.md` 第 3 节，T61a）：elyd 记下后，那个按钮的图标为 `color.focus`、工具提示换成 `ai.feedback.adopted` 或 `ai.feedback.rejected`；可以改按另一个，以最后一次为准。elyd 没记下时，回复下方一行 `ai.feedback.failed`（`color.fgSubtle`、`font.size.sm`），已标记的保持不变，再点任一个时消失。

**输入区**：多行输入框（共用输入框样式），占位 `ai.input.placeholder`；右侧 `space.sm` 处圆形发送按钮（`send`，`color.focus` 底、`color.onAccent` 图标，工具提示 `ai.send`）；回复进行中按钮变为停止（`stop`，工具提示 `ai.stop`）。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 空对话 | 消息区只有三个建议胶囊按钮 `ai.suggestion.1`–`ai.suggestion.3`（`color.overlay` 底、`radius.full`），点击即发送其文案；不放欢迎标题与说明（2.10） |
| 等待首段 | 回复位置显示标志的点（这次请求的模式色）做脉动 + `ai.thinking`（`color.fgSubtle`），下方已有去向标签；按钮为停止；提供方选择器不可点 |
| 流式输出 | 文字随到随显；末尾光标（宽 2、高一行、`color.fg`）按 `motion.duration.caretBlink` 闪烁；用户未上滚时自动滚到底 |
| 完成 | 光标消失，去向标签右侧出现复制、重试按钮；提供方选择器恢复可点 |
| 用户停止 | 保留已收到的文字，末尾加一行 `ai.stopped`（`color.fgSubtle`、`font.size.sm`）；可重试 |
| 反馈没有记下（elyd 拒绝 `Feedback`、连不上 elyd，或 elyd 重启后忘了这一轮） | 回复下方一行 `ai.feedback.failed`；再点有用或没用会再发一次 |
| 未配置任何提供方 | 整个消息区换成不可用页：`memory` 和 `cloud` 两个图标 + `ai.unavailable.no_provider`；输入框禁用；标题栏 `ModeBadge` 显示 `common.ai.mode.none` |
| 连不上 elyd | 不可用页换为 `ai.error.unavailable`；elyd 回到总线后恢复（T50） |
| 云端密钥缺失 | 发送后在回复位置显示错误块：`ai.error.no_key`（`{provider}`） |
| 认证失败（401/403） | 错误块 `ai.error.auth`（`{provider}`） |
| 其他 HTTP 错误 | 错误块 `ai.error.http`（`{status}`） |
| 连接失败 | 错误块 `ai.error.network`（`{detail}`） |
| elyd 拒绝开始这轮（`Denied`） | 错误块 `ai.error.denied` |
| elyd 出错、回复途中 elyd 离开总线 | 错误块 `ai.error.failed` |
| elyd 拒绝停止这轮（`Cancel` 的审计写不了） | 面板保持忙，回复停在已收到的文字，等 elyd 结束这轮后标 `ai.stopped`；再按停止会再请求一次；其间提的问题排队，在这轮之后发出 |
| elyd 拒绝更改“只用本地” | 开关回到 elyd 报的值；打开时已切到本地的选择不还原 |
| 超时（60 秒内无首段） | 错误块 `ai.error.timeout` |
| 流中途断开 | 保留已收到的文字，下面接错误块 `ai.error.interrupted` |
| 面板关闭时仍在回复 | 继续接收；顶栏 AI 入口的点脉动（第 7 节） |
| 消息增多 | 小窗随内容增高，到上限后消息区滚动；增高按液态动效（1.8），一次动作结束后才跟随下一次变化 |

**错误块**：`color.dangerSubtle` 底、`radius.lg`、内边距 `space.sm` × `space.md`，`error` 图标（`color.danger`）+ 错误文案（`color.fg`）+ 右侧文字按钮 `ai.retry`。错误块也带模式标识（这次请求本来要发往本地还是云端）。错误块不会被当作对话内容发给模型。

**隐私规则**：

- “只用本地”开启时，任何路径（发送、重试、建议按钮、`ai-panel ask`）都不向 `kind = "cloud"` 的提供方发请求。
- 回复进行中（等待首段或流式输出）提供方选择器不可点（`opacity.disabled`），因此标题栏、侧栏、启动器显示的模式始终等于正在进行的这条回复的去向。
- 打开“只用本地”时，按顺序：① 若有云端回复正在进行，立即中止这次请求（关闭连接，不再发送也不再接收），这条回复保留已收到的文字和它的云端去向标签，末尾加 `ai.stopped`；② 再把标题栏的选择切到第一个本地提供方（elyd 自带的对话模型总在本地组里，T50）。开关的值属于 elyd（`docs/elyd.md` 第 3 节）：打开时面板立刻按打开处理，由 elyd 结束进行中的云端对话；关闭在 elyd 广播新值后生效。这样打开开关之后没有数据发往云端，界面上任何时刻都不会把云端内容标成本地。

#### 动效

- 打开：小窗按 1.8 的液态动效（弹簧，颈部随展开变宽）从栏下沿长出；小窗已在显示另一项时，同一个面从当前的大小与位置按同一弹簧变到 AI 弹窗（换位动作）；输入框获得焦点。
- 关闭：小窗按液态动效收回到栏下沿。
- 新消息：用户消息从下方 `motion.distance.nudge` 处淡入上移，`motion.duration.base` + `motion.curve.decelerate`；助手回复的占位同样。
- 流式文字：不逐字动画，直接追加；光标闪烁按 `motion.duration.caretBlink`（亮、灭各一个周期，硬切换）。
- 等待脉动：点缩放 1 → 1.3 → 1，周期 `motion.duration.bootLoop`，`motion.curve.standard`。
- 模式切换：所有当前模式色（标题栏标志的点、`ModeBadge`）在 `motion.duration.base` 内交叉过渡；标志的点按 `motion.curve.emphasized` 弹一下。
- 下拉菜单：小抽屉的下沿从选择器下沿按 1.8 的弹簧伸出；收起按同一弹簧收回（收回路径到达即止，不回弹）。
- 输入框增高：随行数变化，不做动画。

#### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + A`、点顶栏 AI 入口 | 打开/关闭；在键盘焦点所在的屏幕上打开，钉住（2.8）：悬停别的栏项不替换它，点小窗外、`Esc`、再点 AI 入口或点别的栏项都会关闭它 |
| 启动器 `?` 前缀 / “问 AI”行 / `CTRL + Enter` | 经 `ai-panel ask` 打开并发送 |
| `Enter` | 发送（输入为空时无效果；回复进行中时无效果） |
| `SHIFT + Enter` | 换行 |
| `Esc` | 关闭面板（回复不中断） |
| `CTRL + L` | 新对话（当前回复进行中时先停止） |
| `Up`（输入框为空时） | 把上一条用户消息放回输入框以便修改 |
| 点停止 | 停止当前回复 |
| 点复制 | 复制该条回复的 Markdown 原文到剪贴板，图标在 `motion.duration.osdHold` 内变成勾再变回 |
| 点重试 | 删掉最后一条回复（或错误块），用同一条用户消息重新请求 |
| 点“只用本地”开关 | 切换；已有回复的去向标签不变；云端回复进行中时按“隐私规则”先中止再切换 |
| 点提供方选择器 | 打开下拉（回复进行中不可点）；`Up` / `Down` 选择，`Enter` 确认，`Esc` 收起 |
| `Tab` / `SHIFT + Tab` | 在标题栏控件、消息区按钮、输入框之间移动焦点 |

对话只在内存里，关闭面板不清空，注销后清空。

### 越权确认（T60，TASKS.md D63）

elyd 要确认一个 Skill 的权限时（用户层 Skill 首次运行、运行中要清单外的程序），经 `ely-shell-bridge` 让外壳弹窗。ai-panel 拥有它（它拥有桥）。

- 形态：栏小窗的一个面 `confirm`，挂在 AI 入口下，与 AI、控制中心、会话菜单同一套液态动效；请求到来时自己出现，顶替当前的面。宽同预览（`size.bar.popoutPreview`）且不超过小窗内可用宽度。
- 内容自上而下，间距 `space.md`：标题（`confirm.first_run.title` 或 `confirm.beyond.title`，`{skill}` 为 Skill 名，`font.size.lg`、`font.weight.semibold`、`color.fg`）；说明（`confirm.first_run.body` 或 `confirm.beyond.body`，`font.size.sm`、`color.fgMuted`）；权限逐行（`confirm.permission.*`，`font.size.sm`、`color.fg`，行距 `space.xs`；小窗高不够时这一段竖向滚动）；首次运行且清单为空时只有一行 `confirm.first_run.none`（`color.fgSubtle`）；底行左边倒计时 `confirm.countdown`（`font.size.xs`、`color.fgSubtle`，从收到请求时按 elyd 给的 `seconds` 倒数），右边“拒绝”`confirm.deny`、“允许”`confirm.allow` 两个胶囊按钮（高 `size.control.height`、`radius.full`、左右内边距 `space.lg`、间距 `space.sm`、`font.size.md`、`font.weight.medium`；拒绝 `color.surface` 底、悬停 `color.hover`，允许 `color.focus` 底、`color.onAccent` 字）。
- 一次一个：多个请求排队，答完一个显示下一个；排队时倒计时也在走，到了就从队列里拿掉。
- 默认焦点在“拒绝”；`Tab` / `SHIFT + Tab` / `Left` / `Right` 在两个按钮间换，`Enter` / `Space` 执行聚焦的按钮，单击按钮执行。单击答的是按下时显示的那个请求：松开时它已换掉或已到时就不答；新请求出现后 `Qt.styleHints.mouseDoubleClickInterval` 内的按下不答；按住不放的自动重复按键不答。
- 拒绝：点“拒绝”、`Esc`、点小窗外、换到别的面、栏隐藏；倒计时到时不再答复（elyd 已按到时拒绝），只拿掉这个请求。还有请求排队时，弹窗随后再出现。
- 答复失败（elyd 不收这次答复，或桥没在运行）：错误卡（`color.dangerSubtle` 底、`radius.xxl`、内边距 `space.md`，`font.size.sm`、`color.danger`）在弹窗顶部显示 `confirm.error.answer_failed`（`{detail}` 为错误名），下一个请求在时也显示在它上方，`motion.duration.errorHold` 后消失；没有请求时弹窗随之关闭。
- elyd 离开总线或桥退出：排队的请求全部丢弃（elyd 按拒绝结束它们）。

## 12. OSD（osd）

### caelestia 的表现

证据：序列 `osd/volume-in`（约 0.57 s 起 OSD 从右边展开，约 0.77 s 左沿到 x 约 1219，之后到约 1.06 s 只有抽屉内小范围变化，约 1.06 s 起到录制结束约 2.24 s 不再变化：完全展开，两根滑条；序列结束后再截的静态图会落在 OSD 收起之后，所以不另截）、`osd/volume-change`（录制开始时上一次的 OSD 已收起；约 0.58 s 起展开，约 0.80 s 左沿到 x 约 1219，约 1.04 s 起不再变化；约 2.56–2.59 s 之间开始向右收回，约 2.79 s 抽屉主体已退出，之后到约 2.83 s 右边框内沿还有一条窄边在变，最后一处变化在约 3.10 s，只在 x 1264–1269）、`osd/volume-repeat`（OSD 还开着时再改一次音量，见下）、`osd/open-ipc`、`osd/close-ipc`、`osd/ipc`。收回后的画面不一定与改音量之前逐像素相同：本次采集里 `osd/volume-change` 最后一帧（约 3.10 s）与第 0 帧在 OSD 所在区域（x 1200–1280、y 210–590）有 x = 1269 一列的 380 个像素不同，只差一级（(19, 22, 22) 对 (20, 21, 21)）；此前三次采集同一列分别是 380 个（在终端窗口上方录）、67 个和 3 个（后两次切到空工作区后录），也都只差一级。来源未查明。

- 位置与形态：从右边框中段长出的窄抽屉（2.8），x 约 1217–1270、y 约 228–572，垂直居中。里面两根竖向滑条上下排列（宽约 30、各高约 150，全圆角）：上面音量，下面亮度。滑条从下往上填充（primary 色的浅一级），填充段顶端是一个白色圆钮；音量圆钮里画音量图标，亮度圆钮在没有背光设备时是空心圆。没有数字。
- 唤起：改音量时出现（本例用 `wpctl` 改 null sink 的音量），两根滑条同时出现；最后一次变化后约 2000 ms 收回（README：`osd.hideDelay = 2000`；`osd/volume-change` 里 OSD 约 0.58 s 起展开、`wpctl` 在约 0.74 s 返回，收回在约 2.56–2.59 s 之间开始，距开始展开约 2.0 s）；README：`osd.enableBrightness = true`、`osd.enableMicrophone = false`。
- 动效：展开 5 次中位数 192 ms 首次越过终点、153 ms 停稳（过冲只有 1 px，越过终点之前已落入 ±1 px），收回中位数 182 ms 首次越过终点、161 ms 停稳（1.8）。连续改音量时不重新展开（`osd/volume-repeat`，5 次）：其中 4 次第二次改音量时 OSD 仍完全展开（第 0 帧左沿 x 1219），之后左沿一直停在 1219，只有音量滑条的圆钮与填充段在动；收回从第二次改音量的第一处变化起 1978–2101 ms 开始，即停留从最后一次变化重新计时。另一次第二次改音量的命令比其他几次晚约 0.8 s 才开始，到来时 OSD 已在收回，于是重新展开、停留后再收回。本次采集里第 0 帧左沿在 1219，约 0.59 s 起圆钮移动，约 2.59–2.60 s 之间开始收回（距第一处变化约 2.0 s），约 2.80 s 退出。

### ElyOS 的做法

跟随：右边框中段的窄抽屉、两根竖向滑条同时显示、圆钮里画图标、不显示数字、停留 2000 ms。

#### 布局

```
                                          ╭────╮
                                          │╭──╮│
                                          ││  ││ 音量滑条（上）
                                          ││🔊││ ← 圆钮里画图标
                                          ││██││
                                          │╰──╯│
                                          │╭──╮│
                                          ││  ││ 亮度滑条（下）
                                          ││☀ ││
                                          ││██││
                                          │╰──╯│
                                          ╰────╯
                                      右边框 ║
```

- 抽屉（2.8）依附右边框，在整屏上垂直居中，内边距 `space.md`；与右边框相接处是内凹圆角，形状与顶栏小窗相同（第 7 节），只是从右边框向左长出。
- 两根滑条：宽 `size.osd.width`（改为 30），高 `size.osd.height`（改为 150），间距 `space.md`，`radius.full`；轨道 `color.sunken`，填充段（自下而上）`color.focus`；填充段顶端圆钮直径 `size.osd.width`、`color.fg`，里面是图标（`size.icon.sm`、`color.onAccent`）：音量同侧栏规则，亮度 `brightness_medium`。
- 不显示数字；屏幕阅读器名称用 `osd.volume.label` / `osd.brightness.label`（带 `{percent}`），静音时用 `osd.volume.muted`，无背光或读取失败时用 `osd.brightness.unavailable`（不沿用上次的百分比）。`size.osd.bottomOffset` 不再使用。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 音量或亮度变化 | 展开 OSD，两根滑条都显示当前值 |
| 静音 | 音量圆钮图标 `volume_off`，填充段 `color.fgDisabled` |
| 音量超过 100% | 填充段到满为止 |
| 读不到背光设备 | 亮度滑条 `opacity.disabled`，填充段为 0，圆钮为空心（`color.fgDisabled` 描边）；`osd showBrightness` 不展开 OSD，并在日志记录一次 |
| 连续变化 | 不重新展开，只更新填充段并重置停留计时（跟随 caelestia，`osd/volume-repeat`） |

#### 动效

- 展开、收回：液态动效（1.8，T30）：深度与颈部按 `motion.spring.*` 的弹簧从右边框向左长出、缩回；收回到首次回到边框为止。展开或收回途中反向时从当前画出的位置与速度改道。
- 停留：最后一次变化后 `motion.duration.osdHold`（改为 2000）。
- 填充段长度变化：`motion.duration.fast` + `motion.curve.standard`。

#### 操作

OSD 不接收鼠标和键盘（输入区域为空，点击穿透到下面的窗口）。由音量键、亮度键、侧栏音量滚轮、控制中心滑块触发；`PanelState.controlCenterOpen` 为真时不出现（控制中心自己的滑块已显示数值）。

## 13. 会话菜单（session）

### caelestia 的表现

证据：`session/menu`、`session/focus-second`，序列 `session/open-ctrl-alt-delete`、`session/open-bar-power`、`session/focus-down`、`session/close-escape`、`session/close-ipc`。

- 位置与形态：从右边框中段长出的抽屉（2.8），左沿 x 1168，垂直居中（y 约 150–650）。桌面不压暗，没有问候语和文字标签。
- 里面一列五项，每项约 80 × 80、圆角约 26：注销、关机、一张动图（装饰）、休眠、重启（README：`session.icons` 为 `logout`、`power_settings_new`、`downloading`、`cached`）。当前焦点项是 primary container 色底，其他是 `color.surface` 角色的底；图标约 36。
- 唤起：Ctrl + Alt + Delete 或点顶栏会话按钮；`Esc` 收回。打开时焦点在第一项；方向键移动焦点，焦点底色移到新项（`session/focus-down`）。
- 动效：展开 5 次中位数 162 ms 首次越过终点、260 ms 停稳，收回中位数 179 ms 首次越过终点、218 ms 停稳，过冲 1–3 px（1.8）。

### ElyOS 的做法

跟随：竖排方形图标按钮、焦点项高亮底色、无遮罩、无可见文字标签。偏离：菜单是从顶栏会话按钮长出的面（D22 (8)，T30），不是右边框中段的抽屉；四项是锁定、注销、关机、重启（保留原稿的“锁定”并放在第一项，默认焦点在最无害的一项；不做休眠：虚拟机里不可靠、本次不验证；不放动图：素材，15 节）。

#### 布局

```
                                       顶栏 …  时钟  ⏻
                                          ╭──────╮
                                          │┌────┐│
                                          ││ 🔒 ││ 锁定（默认焦点，color.focusSubtle 底）
                                          │└────┘│
                                          │┌────┐│
                                          ││ ⇥  ││ 注销
                                          │└────┘│
                                          │┌────┐│
                                          ││ ⏻  ││ 关机
                                          │└────┘│
                                          │┌────┐│
                                          ││ ⟲  ││ 重启
                                          │└────┘│
                                          ╰──────╯
```

- 顶栏小窗的一个面（第 7 节、2.8）：在会话按钮下方居中（靠屏幕右边时按小窗的边界收住），内边距 `space.lg`，按钮间距 `space.lg`。与 AI、控制中心、其他小窗互斥。小窗高不够时（逻辑高约 400 的屏）按钮列竖向滚动，键盘焦点项滚入视野，打开时滚到默认焦点项“锁定”；错误卡不随按钮列滚动，贴视野顶部，宽同预览（`size.bar.popoutPreview`）且不超过小窗内可用宽度，文字行数以小窗高为限，超出的行省略。换到别的面时，栏小窗立即停止向这个面送按键（AI、控制中心同样），菜单随后关闭。
- 按钮：`size.session.button`（改为 80）见方、`radius.frame`（观察值约 26，取 25）；底色 `color.surface`，悬停 `color.hover`，焦点项 `color.focusSubtle`；图标 `size.icon.xl`（`lock`、`logout`、`power_settings_new`、`restart_alt`），`color.fg`。
- 文字标签不显示：`session.lock`、`session.logout`、`session.poweroff`、`session.reboot` 只作屏幕阅读器名称。不做工具提示：面按自身轮廓裁剪，按钮旁边没有放提示的位置（T30）。`session.greeting`、`session.hint` 已删除（16 节）。
- 原稿“关机按钮悬停变红”去掉（caelestia 没有）。

#### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 如布局，焦点在“锁定” |
| 执行中 | 被点按钮的图标换成加载指示，四个按钮都不可点 |
| 执行失败 | 按钮恢复；按钮列左侧、与第一个按钮顶端对齐出现一张错误卡（宽 `size.bar.popoutPreview`，`color.dangerSubtle` 底、`radius.xxl`、内边距 `space.md`，文字 `font.size.sm`、`color.danger`，可换行），内容 `session.error.action_failed`（`{action}` 为按钮标签文案，`{detail}` 为命令的错误输出），`motion.duration.errorHold` 后消失；面随之变宽、变窄 |

执行的命令与结果判定沿用 T15 已核对的契约（TASKS.md 的 T15、T15b 条目），T23 不改：锁定 = 主 shell 的 `lock lock`，IPC 成功后等合成器确认会话已锁定（限时的确认脚本），确认成功才收回菜单；确认失败或到时限时菜单保留，按“执行失败”显示 `session.error.action_failed`（`{action}` 为锁定）。注销 = `loginctl terminate-session -- $XDG_SESSION_ID`（结束这个 logind 会话）；重启 = `systemctl reboot`；关机 = `systemctl poweroff`。不再弹确认框：菜单本身就是一次确认，且默认焦点在锁定。

#### 动效

- 打开、关闭：顶栏小窗的液态动效（第 7 节）；从别的面换过来时按换位动作。
- 焦点移动：焦点底色在 `motion.duration.fast` 内从旧按钮滑到新按钮，`motion.curve.standard`。
- 错误卡：出现与消失时面按弹簧改变宽度。
- 选中锁定：锁屏入场照第 5 节进行；菜单在合成器确认会话已锁定之后才按“关闭”收回（在锁屏表面之下，看不到），确认失败时不收回。

#### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + Escape`、点顶栏会话按钮 | 打开 / 关闭（再点按钮收回） |
| `CTRL + ALT + Delete` | 打开 |
| `Up` / `Down`、`Tab` / `SHIFT + Tab` | 移动焦点（按钮竖排，所以用上下键） |
| `Enter` / `Space` | 执行聚焦的项 |
| `L` / `O` / `R` / `P` | 直接执行锁定 / 注销 / 重启 / 关机 |
| 单击按钮 | 执行 |
| `Esc`、点面外、点别的栏项 | 关闭（点别的栏项时换成那一项的面） |

## 14. 令牌到各层的映射（给 T5、T17、T18）

| 层 | 用到的令牌 |
| --- | --- |
| QML `Theme` 单例（T5） | 全部令牌，按 JSON 路径生成同名属性（如 `Theme.color.surface`、`Theme.motion.duration.fast`） |
| Hyprland 0.57.2（T5，Lua：`hl.config`、`hl.curve`、`hl.animation`、`hl.layer_rule`、`hl.bind`） | 按 2.9：`border.width.window` → `general.border_size`；`color.focus` 到 `color.focusSubtle` 的渐变 → `general.col.active_border`；`color.border` → `general.col.inactive_border`；`radius.xl` → `decoration.rounding`；`size.window.gapsIn` / `size.window.gapsOut` → `general.gaps_in` / `general.gaps_out`；`decoration.blur.enabled = false`；`color.focus` 与 `size.window.glow` → `decoration.shadow`（`color`、`range`），`decoration.shadow.color_inactive` 全透明；`motion.duration.*` 与 `motion.curve.*` → 2.9 的动画叶子（`windowsIn`、`windowsOut`、`windowsMove`、`workspaces`、`fade`、`border`、`borderangle`）；1.7 的 `ely-no-anim` 图层规则。`blur.*` 不再使用。选项名核对自锁定版本 `src/config/values/ConfigValues.cpp`（该文件里的选项名是冒号形式，如 `decoration:rounding`、`general:col.active_border`；T5 的 test-theme 用 `hyprctl getoption` 按这个名字读回验证） |
| Plymouth（T17、T37） | `color.wallpaper.base`、`color.fg`、`color.fgSubtle`、`color.ai.local`、`color.wallpaper.glowLocal`、`size.mark.boot`、`size.boot.dot`、`size.boot.halo`、`size.icon.lg`、`space.sm`、`space.md`、`space.lg`、`space.xxxl`、`opacity.boot.haloMin`、`opacity.boot.haloMax`、`motion.duration.bootLoop`、`motion.duration.handoff`、`motion.duration.slow`、`motion.curve.standard`、`motion.curve.decelerate`、`motion.distance.nudge` |
| GTK3/GTK4（T18）、Qt（T78） | `color.bg`（窗口背景）、`color.surface`（视图、卡片）、`color.sunken`（输入框）、`color.fg`、`color.fgMuted`、`color.fgDisabled`、`color.border`、`color.focus`（选中与焦点）、`color.onAccent`、`color.danger`、`color.warning`、`color.success`、`radius.md`（只用于 GTK；Qt 用 Kvantum 底版的固定圆角，D86）、`font.family.sans`、`font.size.md` |
| freedesktop 声音主题（T76） | `sound.*`（1.11） |

**新增与修改的令牌（T23，只列出，不改 `design/tokens.json`）**：

| 令牌 | 值 | 状态 | 依据 |
| --- | --- | --- | --- |
| `color.focusSubtle` | #1d2d41 | 新增 | 1.2：primaryContainer 角色；取法见下 |
| `font.size.headline` / `font.size.title` | 28 / 22 | 新增 | 1.4 |
| `font.size.lockHour` | 160 | 新增 | 第 5 节，观察值 |
| `size.icon.sm` / `md` / `lg` / `xl` | 15 / 18 / 24 / 36 | 修改（原 16 / 20 / 24 / 32） | 1.4，README：`appearance.font.size` 的图标尺寸 |
| `radius.frame` | 25 | 新增 | 1.5，README：`border.rounding` |
| `radius.lock` | 35 | 新增 | 第 5 节，观察值 |
| `border.width.window` | 1 | 修改（原 2） | 2.9 |
| `shadow.frame` | `[{x: 0, y: 0, blur: 12, opacity: 0.3}]` | 新增 | 1.7，观察值 |
| `blur.lock` | 64 | 新增 | 1.7，观察值 |
| `blur.size` / `blur.passes` / `blur.ignoreAlpha` | — | 不再使用 | 1.7 |
| `opacity.layer.bar` / `opacity.layer.panel` / `opacity.layer.dim` | — | 删除（抽屉不透明、无遮罩；`dim` 于 T31 删除，`bar`/`panel` 于 T38 删除） | 1.7 |
| `opacity.layer.scrim` | — | 删除（会话菜单无遮罩，T30） | 1.7 |
| `motion.duration.drawerIn` / `motion.curve.drawerIn` | 483 / `[0.23, 1.31, 0.36, 0.97]` | 新增 | 1.8，按 1.8 的量选 |
| `motion.duration.drawerOut` / `motion.curve.drawerOut` | 221 / `[0.45, 0.32, 0.56, 0.92]` | 新增 | 1.8，曲线为拟合值，时长按 1.8 的量选 |
| `motion.duration.popout` / `motion.curve.popout` | — | 不再使用（T27e2：小窗改用 `motion.spring`） | 1.8 |
| `motion.duration.cardExpand` / `motion.curve.cardExpand` | 403 / `[0.28, 1.01, 0.19, 1.06]` | 新增 | 1.8、第 5 节，按 1.8 的量选 |
| `motion.duration.wallpaperFade` | 450 | 新增 | 1.8、第 6 节，观察值 |
| `motion.duration.osdHold` | 2000 | 修改（原 1500） | README：`osd.hideDelay` |
| `motion.duration.resourcePoll` | 1000 | 新增 | README：`dashboard.resourceUpdateInterval` |
| `motion.duration.lockIdleFade` | — | 删除 | 第 5 节 |
| `motion.distance.dismissRatio` | 0.3 | 新增 | README：`notifs.clearThreshold` |
| `motion.spring.stiffness` / `motion.spring.dampingRatio` | 450 / 0.62 | 新增 | 1.8 液态动效，D22 (5) |
| `motion.distance.dismiss` | — | 不再使用 | 第 9 节 |
| `motion.scale.window` | 0.85 | 新增 | 2.9，观察值 |
| `size.frame.thickness` | 10 | 新增 | 2.8，README：`border.thickness` |
| `size.bar.height` | 40 | 修改（原 36；D22 顶栏的高，假设） | 第 7 节 |
| `size.bar.width` | — | 删除（D22 改为顶栏，由 `size.bar.height` 取代） | 第 7 节 |
| `size.bar.titleMinWidth` | 120 | 新增（假设） | 第 7 节，托盘溢出 |
| `size.bar.workspacesShown` / `size.bar.workspaceSlot` | 5 / 36 | 新增 | README：`bar.workspaces.shown`；观察值 |
| `size.bar.workspaceActive` | 24 | 修改（原 20；D22 起是当前工作区胶囊的高） | 第 7 节 |
| `size.bar.titleMaxWidth` | — | 删除 | 第 7 节 |
| `size.bar.popoutPreview` | 400 | 新增 | 第 7 节，观察值 |
| `size.window.gapsIn` / `size.window.gapsOut` / `size.window.glow` | 5 / 20 / 10 | 新增 | 2.9，观察值 |
| `size.launcher.width` / `size.launcher.rowHeight` | 632 / 64 | 修改（原 640 / 48） | 第 8 节，观察值 |
| `size.launcher.topRatio` / `size.launcher.selectionBar` | — | 删除（启动器贴下边框，选中行无竖条） | 第 8 节 |
| `size.notification.width` / `size.notification.image` | 430 / 42 | 修改（原 360 / 40） | 第 9 节，观察值 |
| `size.notification.groupPreview` | 3 | 新增 | README：`notifs.groupPreviewNum` |
| `size.controlCenter.width` / `size.controlCenter.tileHeight` | 380 / 56 | 保留（概览列与磁贴使用） | 第 10 节 |
| `size.controlCenter.mediaArt` / `size.auth.avatar` | — | 删除（T38，已由 `mediaCard`/`mediaArtLarge` 与 `size.lock.avatar*` 取代） | 第 5、10 节 |
| `color.accent` / `color.accentHover` / `color.info` / `color.successSubtle` / `color.warningSubtle` / `color.infoSubtle` | — | 删除（T38，无源码引用） | 1.2 |
| `font.size.base` / `font.size.display` / `font.weight.light` / `space.xxl` | — | 删除（T38，无源码引用） | 1.4、1.6 |
| `size.controlCenter.calendarCell` | 32 | 修改（原 28） | 第 10 节，观察值 |
| `size.controlCenter.resourceRing` / `size.controlCenter.gauge` / `size.controlCenter.mediaArtLarge` | 64 / 160 / 200 | 新增 | 第 10 节 |
| `size.controlCenter.mediaCard` | 160 | 新增 | 第 10 节，概览页的媒体列宽（T29b） |
| `size.aiPanel.width` | 432 | 修改（原 440） | 第 11 节，观察值 |
| `size.osd.width` / `size.osd.height` | 30 / 150 | 修改（原 280 / 56，含义改为竖向滑条的宽与长；随 O1 的竖向 OSD 一起改，T1 保留原值） | 第 12 节，观察值 |
| `size.osd.bottomOffset` | — | 删除 | 第 12 节 |
| `size.session.button` | 80 | 修改（原 112） | 第 13 节，观察值 |
| `size.lock.cardWidthRatio` / `size.lock.cardHeightRatio` / `size.lock.seed` / `size.lock.sideRatio` / `size.lock.avatarWidth` / `size.lock.avatarHeight` | 0.78 / 0.7 / 300 / 0.27 / 230 / 160 | 新增 | 第 5 节，观察值 |

`color.focusSubtle` 的取法〔ElyOS〕：与 `color.ai.local` → `color.ai.localSubtle` 同一比例，`color.focus` 各通道乘 0.28（#69a1e8 → #1d2d41）；`color.focus` 在其上的对比度 5.2:1，`color.fg` 在其上的对比度满足 4.5:1。


## 15. 素材清单

只用 nixpkgs 里已有、许可证可随 MIT 项目一同分发的包；例外是用户自己的 OmaPixIcon（D33），作为 flake 输入锁定版本。许可证以 `node tools/nix.mjs eval --raw nixpkgs#<包>.meta.license.spdxId` 的输出为准（2026-12-07 用本仓库 `flake.lock` 锁定的 nixos-26.11，nixpkgs `26.11.20261203.dd3cfca`，以 `node tools/nix.mjs eval --raw --inputs-from . nixpkgs#<包>.meta.license.spdxId` 查证；`qt6.qtshadertools` 是多许可证列表，用 `--json ... meta.license --apply` 列出）。

| 名称 | nixpkgs 包名 | 许可证 | 用途 |
| --- | --- | --- | --- |
| Inter | `inter` | OFL-1.1 | 界面拉丁字母与数字（`font.family.sans`）；Ely 组件库同款 |
| Noto Sans CJK SC | `noto-fonts-cjk-sans` | OFL-1.1 | 界面中文（`font.family.cjk`） |
| LXGW WenKai（霞鹜文楷） | `lxgw-wenkai` | OFL-1.1 | 用户在设置里选了才安装（`ely.desktop.font`，T84c），代替 `font.family.sans` |
| JetBrains Mono | `jetbrains-mono` | OFL-1.1 | AI 回复中的代码（`font.family.mono`）；Ely 组件库同款 |
| Material Symbols Rounded | `material-symbols` | Apache-2.0 | 外壳图标字形（`font.family.icon`），包内文件 `MaterialSymbolsRounded[FILL,GRAD,opsz,wght].ttf` |
| phinger-cursors（`phinger-cursors-dark`，换色为 `ely-cursors`） | `phinger-cursors` | CC-BY-SA-4.0 | 光标主题（T75、D81）：`design/cursor.nix` 把它的 SVG 换成令牌颜色，生成 Hyprcursor 与 XCursor 两种格式；换色版仍以 CC-BY-SA-4.0 发布，许可证与署名装在 `share/licenses/ely-cursors/` |
| catppuccin-kvantum（`catppuccin-frappe-blue`，换色为 `Ely`） | `catppuccin-kvantum` | MIT | Qt 控件的 Kvantum 主题（T78、D86）：`design/kvantum.nix` 把它的 SVG 与配置换成令牌颜色，许可证装在 `share/licenses/ely-kvantum/` |
| Kvantum | `qt6Packages.qtstyleplugin-kvantum` | GPL-3.0-or-later | 画 Qt 控件的样式插件；补一行，让调色板的 Accent 等于 Highlight（D86） |
| OmaPixIcon（渲染为 `ely-icons`） | 非 nixpkgs：flake 输入 `omapixicon`（用户仓库） | MIT | 系统图标主题（T74、D80）：其 `engine/render.py` 按令牌生成的 `colors.toml` 渲染，许可证装在 `share/licenses/ely-icons/` |
| freedesktop 声音主题 | `sound-theme-freedesktop` | 多许可证（CC-BY-3.0、CC-BY-SA-2.5、GPL-2.0 等，按文件） | `ely-sounds` 缺的事件回退到它（`Inherits=freedesktop`）；NixOS 的 `xdg.sounds` 默认安装，不修改 |
| canberra-gtk-play | `libcanberra-gtk3` | LGPL-2.0-or-later | 外壳用它按事件名播放声音主题 |
| Adwaita 图标主题 | `adwaita-icon-theme` | CC-BY-SA-3.0 | `ely-icons` 缺的名字回退到它（`Inherits=Adwaita,hicolor`），也是 GTK 的默认回退主题 |
| Plymouth（`script` 插件） | `plymouth` | GPL-2.0-or-later | 运行开机动画的程序；ElyOS 只提供主题文件（MIT，原创），不修改、不链接 Plymouth |
| rsvg-convert | `librsvg` | LGPL-2.0-or-later | 构建时把开机动画的原创 SVG 渲染成 PNG；只在构建时运行，不随系统分发其产物以外的东西 |
| qsb | `qt6.qtshadertools` | GPL-2.0-or-later / LGPL-3.0-or-later 等（多许可证） | 构建时把壁纸颗粒着色器编译成 `.qsb`；只在构建时运行 |

**不用 caelestia 的任何素材**（T23）：caelestia shell 是 GPL-3.0。ElyOS 不复制、不改写它的源码，也不使用它的素材：它的字体选择（GoogleSansFlex、Rubik、CaskaydiaCove NF，1.4）、会话菜单与媒体卡里的动图、锁屏与侧边栏里的插画（小恐龙）、工作区与日历上的花形标记都不进 ElyOS；对应位置用 ElyOS 自己的令牌、字形或图形（第 5、7、9、10、13 节）。对照用的截图和帧只放在 `.cache/reference/`，不入库。对照虚拟机（`reference/`）只在开发机上运行，按 caelestia README 的方式从它的仓库取包，不进交付模块，也不随 ElyOS 分发。

许可证说明：

已查证的事实：

- **再分发条件**：OFL-1.1 允许字体与任何软件一同再分发，条件是每份副本带版权声明和许可证文本（第 2 条），字体不得单独出售（第 1 条）；Apache-2.0 要求再分发时附许可证副本（第 4(a) 条）；CC-BY-SA-3.0 / 4.0 要求署名并附许可证或其链接，修改版以相同许可证发布；GPL-2.0 发布二进制时须按第 3 节随附对应源码或书面要约，GNU 的 GPL FAQ 说明“源码在别处能下载”不等于履行了这一义务。
- **包内是否带许可证文本**（在锁定版本上对各包输出执行 `find <输出> -iname '*licen*' -o -iname 'OFL*' -o -iname 'copying*'`）：只有 `adwaita-icon-theme` 带，路径 `share/licenses/adwaita-icon-theme/COPYING`、`COPYING_CCBYSA3`、`COPYING_LGPL`。`inter`、`noto-fonts-cjk-sans`、`jetbrains-mono`、`material-symbols`、`phinger-cursors` 的输出里没有许可证文件（字体包由 nixpkgs 的 `installFonts` 只安装字体文件）。
- **许可证文本在哪里**：上游源码（`<包>.src`）里有：`inter` 的 `LICENSE.txt`、`noto-fonts-cjk-sans` 的 `LICENSE`、`jetbrains-mono` 的 `OFL.txt`、`material-symbols` 的 `LICENSE`、`lxgw-wenkai` 源码压缩包里的 `OFL.txt`。`phinger-cursors.src` 是发布压缩包，其中没有许可证文件；其上游主页（`meta.homepage`）为 https://github.com/phisch/phinger-cursors 。nixpkgs 的 `spdx-license-list-data`（CC0-1.0）的 `text` 输出含各 SPDX 许可证标准文本，如 `text/CC-BY-SA-4.0.txt`、`text/Apache-2.0.txt`、`text/OFL-1.1.txt`。
- **ElyOS 与这些包的关系**：ElyOS 不修改上述字体和 Adwaita 图标主题，只按名字引用；phinger-cursors 只换颜色，署名文件写明改动；Plymouth 主题文件和 QML 是 ElyOS 自己的文件（MIT），由 Plymouth、Quickshell 读取；ElyOS 不修改、不链接 Plymouth、librsvg、qtshadertools。

对实现任务的要求：

- **T5（字体）与 T18（光标、图标）**：系统里随包装入许可证文本，放在 `share/licenses/<包名>/`；模块须把 `/share/licenses` 加进 `environment.pathsToLink`（系统环境按 `environment.pathsToLink` 生成链接，见 nixpkgs `nixos/modules/config/system-path.nix`；对锁定 nixpkgs 的最小 NixOS 配置求值，`environment.pathsToLink` 里既没有 `/share/licenses` 也没有 `/share`），并把装有这些文件的包放进 `environment.systemPackages`。验收：在虚拟机里 `/run/current-system/sw/share/licenses/<包名>/` 下能读到对应文件（T5 断言字体的，T18 断言光标的）。来源：`inter`、`noto-fonts-cjk-sans`、`jetbrains-mono`、`material-symbols` 用上面列出的 `<包>.src` 里的文件；`phinger-cursors` 用 `spdx-license-list-data.text` 的 `text/CC-BY-SA-4.0.txt`，并附一个署名文件写明主题名、作者、上游主页（取自上游主页）与改动，随换色后的主题装在 `share/licenses/ely-cursors/`；`adwaita-icon-theme` 已自带，不重复。
- **对外发布二进制时（ISO、二进制缓存；不在本次任务范围）**：发布方须为其中 GPL/LGPL 的包（含 Plymouth、librsvg、qtshadertools）按各自许可证提供对应源码，不能只依赖“nixpkgs 上可以找到”。本次任务只在本机构建和运行虚拟机，不对外发布。

**考虑过但不选的 GPL 图标与光标主题**：`papirus-icon-theme`（GPL-3.0-only）、`morewaita-icon-theme`（GPL-3.0-only）、`tela-icon-theme`（GPL-3.0-only）、`fluent-icon-theme`（GPL-3.0-or-later）、`bibata-cursors`（GPL-3.0-only）。不选的理由：它们会让对外发布时多出一批需要提供源码的包；PRD 计划自研 `ely-icons` 并用 `Inherits` 回退到一个开源主题，回退主题用 CC-BY-SA 的 Adwaita 许可证边界更简单。
- `hicolor-icon-theme`（GPL-2.0-only）是 freedesktop 规定的基础回退目录，NixOS 默认就装，只含索引文件，不在本稿额外引入。

## 16. 文案 key 清单

规则：key 用 `<分组>.<名称>`，小写和下划线；变量写 `{名}`；同一含义只有一个 key，多处复用。开机动画（第 3 节）和壁纸（第 6 节）没有文字，不占 key。

**T23 的变化**（本稿只列 key，不改 `zh_CN.json`；缺的文案由 lead 找 writer）：

- 新增：`common.format.hour`、`common.format.minute`、`notifications.history.count`、`control.tab.overview`、`control.tab.media`、`control.tab.performance`、`control.tab.notifications`、`control.resource.cpu`、`control.resource.memory`、`control.resource.storage`、`control.resource.battery`、`control.media.position`。下面各组表里标“T23 新增”。
- 需要改写：`launcher.search.placeholder`，D17 之后改短为控件名称，见 2.10。
- 用途改变：`bar.*.tooltip` 改为顶栏弹出小窗里的文字（第 7 节；D26 取消悬停小窗后这些 key 已删除，T29e）；`session.lock`、`session.logout`、`session.reboot`、`session.poweroff` 改为屏幕阅读器名称（第 13 节，不做工具提示）；`osd.volume.muted` 只作屏幕阅读器名称（第 12 节）；`lock.notifications.count` 仍是屏幕阅读器名称，数量在锁屏右栏显示（第 5 节）。
- 不再使用（实现删掉引用后，由 lead 决定是否从 `zh_CN.json` 删除）：`bar.workspace.tooltip`、`bar.control_center.tooltip`、`common.format.weekday_short`（侧栏时钟只有时、分）、`notifications.history.title`（被 `notifications.history.count` 取代）。`session.greeting`、`session.hint` 已在 T30 删除，`launcher.hint.*` 已在 T31 删除。

### common（多处复用）

| key | 用途 |
| --- | --- |
| `common.ai.mode.local` | 本地模式短标签（`ModeBadge`、顶栏、回复底部） |
| `common.ai.mode.cloud` | 云端模式短标签 |
| `common.ai.mode.none` | 未配置 AI 时的模式标签 |
| `common.close` | 通用“关闭”按钮的工具提示 |
| `common.percent` | 百分比数值；变量 `{value}` |
| `common.format.time` | 时间格式（Qt 日期时间格式串，时:分；按 2.7 用 zh_CN 区域格式化） |
| `common.format.weekday_short` | 星期简写格式（模式串） |
| `common.format.date_long` | 完整日期格式（模式串，含月、日、星期），登录、锁屏、顶栏时钟提示用 |
| `common.format.date_short` | 短日期格式（模式串，月、日），通知历史中超过昨天的时间用 |
| `common.format.hour` | 小时格式串（两位，24 小时制；锁屏与登录界面大时钟）（T23 新增；D22 起顶栏用 `common.format.time`，T27d 从 `zh_CN.json` 删去，T29b 为控制中心的竖排时钟加回） |
| `common.format.minute` | 分钟格式串（两位）（同上） |

### greeter（登录界面）

| key | 用途 |
| --- | --- |
| `greeter.password.placeholder` | 密码框占位 |
| `greeter.password.any_text` | 同上，输入任意文字即可登录时（T84b 新增） |
| `greeter.submit` | 提交按钮的工具提示和屏幕阅读器名称 |
| `greeter.verifying` | 验证中提示 |
| `greeter.caps_lock` | 大写锁定已打开的提示 |
| `greeter.user.previous` | 上一个用户按钮的工具提示 |
| `greeter.user.next` | 下一个用户按钮的工具提示 |
| `greeter.power.reboot` | 重启按钮的工具提示 |
| `greeter.power.poweroff` | 关机按钮的工具提示 |
| `greeter.power.error` | 电源操作失败；变量 `{detail}` |
| `greeter.error.auth_failed` | 密码错误 |
| `greeter.error.no_users` | 没有可登录的普通用户 |
| `greeter.error.session_failed` | 会话启动失败；变量 `{detail}` |
| `greeter.error.greetd_unavailable` | 连接 greetd 失败 |

### lock（锁屏）

| key | 用途 |
| --- | --- |
| `lock.password.placeholder` | 密码框占位 |
| `lock.password.any_text` | 同上，用户密码为空、输入任意文字即可解锁时（安装盘，`ely.desktop.anyPassword`；T84b 新增） |
| `lock.unlock` | 提交按钮的工具提示和屏幕阅读器名称 |
| `lock.verifying` | 验证中提示 |
| `lock.caps_lock` | 大写锁定已打开的提示 |
| `lock.notifications.count` | 左下角未读通知数的屏幕阅读器名称；变量 `{count}` |
| `lock.error.auth_failed` | 密码错误 |
| `lock.error.too_many` | 尝试次数过多，暂时被拒绝 |
| `lock.error.pam_unavailable` | 无法验证密码（PAM 出错）；变量 `{detail}` |

### bar（侧栏）

| key | 用途 |
| --- | --- |
| `bar.control_center.tooltip` | 状态区（控制中心入口）的工具提示 |
| `bar.workspace.tooltip` | 工作区点的工具提示；变量 `{index}` |
| `bar.window.empty` | 没有聚焦窗口时标题处的文字 |

### weather（顶栏天气，T27f）

| key | 用途 |
| --- | --- |
| `weather.condition.clear`、`.mainly_clear`、`.partly_cloudy`、`.overcast`、`.fog`、`.drizzle`、`.freezing_drizzle`、`.rain`、`.freezing_rain`、`.snow`、`.snow_grains`、`.rain_showers`、`.snow_showers`、`.thunderstorm`、`.thunderstorm_hail` | 天气状况名，按 WMO 代码（`weather.mjs`） |
| `weather.unset` | 未设置位置时小窗的唯一一行 |
| `weather.loading` | 第一次数据到达前小窗的唯一一行 |
| `weather.error` | 请求失败 |
| `weather.updated` | 失败时旧数据到达的时刻；变量 `{time}` |
| `weather.today` | 预报首行的日 |
| `weather.format.day` | 其余预报行的日（日期格式串，2.7） |
| `weather.temperature` | 当前温度；变量 `{value}` |
| `weather.range` | 预报行的低高温；变量 `{low}`、`{high}` |

### launcher（启动器）

| key | 用途 |
| --- | --- |
| `launcher.search.placeholder` | 输入框占位 |
| `launcher.empty` | 没有匹配的应用 |
| `launcher.no_apps` | 系统里没有任何应用 |
| `launcher.ask_ai` | “问 AI”行标题；变量 `{query}` |
| `launcher.ai_unavailable` | 未配置 AI 时“问 AI”行的标题 |
| `launcher.error.launch_failed` | 搜索胶囊上方的启动失败行；变量 `{app}` |

### settings、auth（启动器里的设置与认证，T84b 新增）

| key | 用途 |
| --- | --- |
| `settings.title` | 启动器里“设置”行的标题；通知的应用名 |
| `settings.search.placeholder` | 设置里搜索胶囊的占位 |
| `settings.empty` | 没有匹配的设置 |
| `settings.unavailable` | 本机没有配置通道，或当前用户不是主人 |
| `settings.ai.ask`、`settings.ai.drafting`、`settings.ai.prepare` | 对 AI 说一句话：交给 AI 的一行、等答复、看过后开始准备（T85c） |
| `settings.ai.error.not_found`、`settings.ai.error.same`、`settings.ai.error.failed` | 这句话没有改动的原因（T85c） |
| `settings.packages.label`、`settings.packages.install`、`settings.packages.remove` | 软件：通知里的名称、装、卸；变量 `{names}`（T85c） |
| `settings.panel.control_center`、`settings.panel.ai`、`settings.panel.weather`、`settings.panel.session` | 打开已有面板的四行 |
| `settings.idle_lock.label`、`settings.auto_login.label`、`settings.apps_theme.label` | 三个可改的选项 |
| `settings.idle_lock.minutes`、`settings.idle_lock.never`、`settings.idle_lock.seconds` | 闲置锁屏的值；变量 `{minutes}`、`{seconds}`；`seconds` 用于不是整分钟的值（T85c） |
| `settings.value.on`、`settings.value.off` | 开关类选项的值 |
| `settings.font.label`、`settings.font.default`、`settings.font.relogin` | 系统字体的名称、不换字体的值、何时生效（T84c）；字体名原样显示 |
| `settings.weather.label`、`settings.weather.none` | 天气位置的名称、不设位置的值（T84c） |
| `settings.weather.search.placeholder`、`settings.weather.privacy`、`settings.weather.searching`、`settings.weather.empty`、`settings.weather.error` | 查地名：占位、发给谁、查找中、没有、失败（T84c） |
| `settings.change.summary` | 一处改动；变量 `{setting}`、`{from}`、`{to}` |
| `settings.change.preparing`、`settings.change.applying`、`settings.change.applied` | 改动的进度 |
| `settings.change.packages` | 随之变化的软件项数；变量 `{count}` |
| `settings.change.apply`、`settings.change.discard` | 准备好后的两行 |
| `settings.error.busy`、`settings.error.refused`、`settings.error.prepare_failed`、`settings.error.apply_failed`、`settings.error.stale`、`settings.error.unreachable` | 改动的错误；变量 `{detail}`（`refused`、`prepare_failed`、`apply_failed`） |
| `settings.notify.ready`、`settings.notify.failed`、`settings.notify.applied` | 改动不在眼前时的通知；变量 `{setting}` |
| `auth.password.placeholder`、`auth.verifying` | 密码输入的占位：等输入、验证中 |
| `auth.account` | 不是当前用户时，用哪个账户的密码；变量 `{user}` |
| `auth.error.failed`、`auth.error.unavailable` | 密码不对；认证自己中断，变量 `{detail}` |

### notifications（通知）

| key | 用途 |
| --- | --- |
| `notifications.close` | 历史条目关闭按钮的工具提示和屏幕阅读器名称（T23 起气泡上没有关闭按钮） |
| `notifications.more` | 气泡超出可见数量时的胶囊；变量 `{count}` |
| `notifications.app.unknown` | 通知没有应用名时的替代 |
| `notifications.history.count` | 历史区标题，带条数；变量 `{count}`（T23 新增，取代 `notifications.history.title`；T28 删除后者） |
| `notifications.expand` | 气泡展开按钮、历史组徽章在收起时的工具提示和屏幕阅读器名称（T28 新增） |
| `notifications.collapse` | 同上，展开时（T28 新增） |
| `notifications.clear_all` | 清除全部按钮 |
| `notifications.empty` | 历史为空 |
| `notifications.time.just_now` | 1 分钟内 |
| `notifications.time.minutes_ago` | N 分钟前；变量 `{minutes}` |
| `notifications.time.hours_ago` | N 小时前；变量 `{hours}` |
| `notifications.time.yesterday` | 昨天 |
| `notifications.error.service_taken` | 通知服务已被其他程序占用 |

### control（控制中心）

| key | 用途 |
| --- | --- |
| `control.wifi.label` | 无线网络磁贴主标签 |
| `control.wifi.connected` | 已连接；变量 `{ssid}` |
| `control.wifi.disconnected` | 已打开但未连接 |
| `control.wifi.off` | 已关闭 |
| `control.wifi.unavailable` | 没有无线网卡 |
| `control.wifi.error` | 切换失败；变量 `{detail}` |
| `control.bluetooth.label` | 蓝牙磁贴主标签 |
| `control.bluetooth.on` | 已打开 |
| `control.bluetooth.off` | 已关闭 |
| `control.bluetooth.unavailable` | 没有蓝牙设备 |
| `control.dnd.label` | 勿扰磁贴主标签 |
| `control.dnd.on` | 勿扰已打开 |
| `control.dnd.off` | 勿扰已关闭 |
| `control.volume.label` | 音量滑块的屏幕阅读器名称 |
| `control.volume.muted` | 已静音（数值位置） |
| `control.volume.unavailable` | 没有音频输出设备（数值位置） |
| `control.brightness.label` | 亮度滑块的屏幕阅读器名称 |
| `control.brightness.unavailable` | 没有可调亮度的屏幕（数值位置） |
| `control.media.empty` | 没有正在播放的媒体 |
| `control.media.unknown_title` | 缺曲名时的替代 |
| `control.media.unknown_artist` | 缺艺术家时的替代 |
| `control.media.previous` | 上一首按钮的工具提示 |
| `control.media.play` | 播放按钮的工具提示 |
| `control.media.pause` | 暂停按钮的工具提示 |
| `control.media.next` | 下一首按钮的工具提示 |
| `control.calendar.title` | 月历标题；变量 `{year}`、`{month}` |
| `control.calendar.previous` | 上个月按钮的工具提示 |
| `control.calendar.next` | 下个月按钮的工具提示 |
| `control.calendar.today` | 回到本月的按钮 |
| `control.tab.overview` | 控制中心“概览”标签（T23 新增） |
| `control.tab.media` | “媒体”标签（T23 新增） |
| `control.tab.performance` | “性能”标签（T23 新增） |
| `control.tab.notifications` | “通知”标签（T23 新增） |
| `control.resource.cpu` | CPU 环的名称与屏幕阅读器名称；变量 `{percent}`（T23 新增） |
| `control.resource.memory` | 内存环；变量 `{percent}`（T23 新增） |
| `control.resource.storage` | 存储环；变量 `{percent}`（T23 新增） |
| `control.resource.battery` | 电池环；变量 `{percent}`（T23 新增） |
| `control.media.position` | 媒体页的播放进度；变量 `{position}`、`{length}`（T23 新增） |
| `control.media.seek` | 媒体页进度滑块的屏幕阅读器名称（T29b 新增） |
| `control.resource.cpu.name` / `control.resource.memory.name` / `control.resource.storage.name` / `control.resource.battery.name` | 性能页仪表中心的名称（T29b 新增） |

### ai（AI 面板）

| key | 用途 |
| --- | --- |
| `ai.title` | 面板标题 |
| `ai.local_only.label` | “只用本地”开关标签 |
| `ai.local_only.hint` | “只用本地”开关的工具提示，说明打开后不会向云端发送任何内容 |
| `ai.provider.picker` | 提供方选择器的工具提示 |
| `ai.provider.group.local` | 下拉菜单本地组标题 |
| `ai.provider.group.cloud` | 下拉菜单云端组标题 |
| `ai.provider.disabled_local_only` | 只用本地开启时云端组旁的说明 |
| `ai.new_chat` | 新对话按钮的工具提示 |
| `ai.input.placeholder` | 输入框占位 |
| `ai.send` | 发送按钮的工具提示 |
| `ai.stop` | 停止按钮的工具提示 |
| `ai.copy` | 复制按钮的工具提示 |
| `ai.retry` | 重试按钮（工具提示和错误块里的文字按钮） |
| `ai.feedback.adopt` | 有用按钮的工具提示 |
| `ai.feedback.reject` | 没用按钮的工具提示 |
| `ai.feedback.adopted` | elyd 记下“有用”后该按钮的工具提示 |
| `ai.feedback.rejected` | elyd 记下“没用”后该按钮的工具提示 |
| `ai.feedback.failed` | elyd 没记下反馈时回复下方的一行 |
| `ai.thinking` | 等待首段时的提示 |
| `ai.stopped` | 用户停止后回复末尾的标记 |
| `ai.message.via` | 回复底部的来源标签；变量 `{mode}`（填 `common.ai.mode.*` 的文案）、`{model}` |
| `ai.welcome.title` | 空对话欢迎标题 |
| `ai.welcome.body` | 空对话欢迎说明 |
| `ai.suggestion.1` | 建议问题一（点击即发送） |
| `ai.suggestion.2` | 建议问题二 |
| `ai.suggestion.3` | 建议问题三 |
| `ai.unavailable.no_provider` | 未配置任何提供方 |
| `ai.error.no_key` | 云端提供方的密钥在密钥环里找不到；变量 `{provider}` |
| `ai.error.auth` | 认证失败；变量 `{provider}` |
| `ai.error.http` | 服务返回错误状态；变量 `{status}` |
| `ai.error.network` | 连接失败；变量 `{detail}` |
| `ai.error.timeout` | 长时间没有响应 |
| `ai.error.interrupted` | 回复中途断开 |
| `ai.error.denied` | elyd 拒绝开始这轮对话 |
| `ai.error.failed` | elyd 出错，或回复途中 elyd 离开总线 |
| `ai.error.unavailable` | 连不上 elyd |
| `ai.provider.builtin` | 下拉菜单与选择器里 elyd 自带对话模型的名字 |

### osd

| key | 用途 |
| --- | --- |
| `osd.volume.label` | 音量浮层的屏幕阅读器名称；变量 `{percent}` |
| `osd.volume.muted` | 静音时音量浮层的屏幕阅读器名称 |
| `osd.brightness.label` | 亮度浮层的屏幕阅读器名称；变量 `{percent}` |
| `osd.brightness.unavailable` | 无背光或读取失败时亮度浮层的屏幕阅读器名称（T30） |

### session（会话菜单）

| key | 用途 |
| --- | --- |
| `session.lock` | 锁定按钮的屏幕阅读器名称 |
| `session.logout` | 注销按钮的屏幕阅读器名称 |
| `session.reboot` | 重启按钮的屏幕阅读器名称 |
| `session.poweroff` | 关机按钮的屏幕阅读器名称 |
| `session.error.action_failed` | 操作失败；变量 `{action}`、`{detail}` |

### confirm（越权确认，T60 新增）

| key | 用途 |
| --- | --- |
| `confirm.first_run.title` | 首次运行的标题；变量 `{skill}` |
| `confirm.first_run.body` | 首次运行的说明 |
| `confirm.first_run.none` | 首次运行、清单为空 |
| `confirm.beyond.title` | 清单外权限的标题；变量 `{skill}` |
| `confirm.beyond.body` | 清单外权限的说明 |
| `confirm.permission.files_read` | 读文件的权限；变量 `{path}` |
| `confirm.permission.files_write` | 写文件的权限；变量 `{path}` |
| `confirm.permission.programs` | 运行程序的权限；变量 `{name}` |
| `confirm.permission.network` | 访问网络的权限 |
| `confirm.permission.memory_read` | 读记忆的权限；变量 `{category}` |
| `confirm.permission.memory_write` | 写记忆的权限；变量 `{category}` |
| `confirm.permission.intents_read` | 读任务的权限 |
| `confirm.permission.intents_write` | 改任务的权限 |
| `confirm.allow` | 允许按钮 |
| `confirm.deny` | 拒绝按钮 |
| `confirm.countdown` | 自动拒绝前的倒计时；变量 `{seconds}` |
| `confirm.error.answer_failed` | 答复没有送达；变量 `{detail}` |

## 17. 差距清单（现有实现 → 本稿）

现有实现以主分支 063f5a0（已含 T16b 登录界面、T11b、T7b、T19）的 `shell/modules/*`、`lock/*`、`greeter/*`、`design/default.nix`、`modules/nixos/ely-desktop/hyprland.nix` 与 `checks/test/*.nix` 为准（2026-12-08）；未合入的 T15（`failed/T15`）与 T15b 只引用其已核对的契约。每条写现状、目标（本稿的节）、可在虚拟机里独立核对的判据，以及会动到的现有 VM 测试断言（“无”表示只需新增断言）。判据里的 `state()` 指各模块现有的测试读取函数（2.1 末尾的约定），字段名由实现任务定；`W`、`H` 是屏幕宽高；位置都按 1280 × 800、缩放 1 写，换算按比例。动效的判据统一用 1.8 规则 6：同一动作录不少于 5 次，按 1.8 的量法（外沿用 `color.bg`）求 t50、首次越过终点、停稳、过冲，中位数落在规则 6 给的比较范围内（共用 `drawerIn` / `drawerOut` 的抽屉与本组并集比，有专用令牌的与自己的序列比；推算过冲不足 1 px 的只要求越过终点不超过 1 px），并且中段至少有 2 个位置。

**T24 已复测的条目**（5 次采集，1.8）：规则 6 改为按 t50、首次越过终点、停稳、过冲与 caelestia 的范围比，另查中段不是单帧跳完，不再逐帧比进度；各时刻按帧量化成区间，区间与范围有交集、且包含按令牌推算的值才通过，ElyOS 录制在令牌停稳窗口内有大于 20 ms 的帧间隔的那次排除，推算不在比较范围内的项只与令牌比（规则 6 及其验证表）；规则 6 不验证触发到动作开始的延迟与完整曲线形状，对照采集的动作时刻与帧时刻不在同一原点，给不出 caelestia 的触发延迟范围；触发是否生效由各条目已有的交互断言覆盖，触发延迟与 caelestia 的比较不在本稿范围内（规则 6“不验证的”）；B13、L4、C7、A2、A3 与 `drawerIn`（483）/ `drawerOut`（221）的本组并集比；B10、B11 的小窗首次出现改用新增的 `popout`（309），与 `bar/hover-active-window` 比；K3 的大卡展开改用新增的 `cardExpand`（403，`motion.curve.cardExpand`，允许过冲），与 `lock/lock-super-l` 比；G2 的登录卡共用 `cardExpand`，但行程只有 34 px，按令牌与 1 px 的过冲上限验收；K6 的大卡缩回改用 `drawerOut`、不加回弹，与 `lock/unlock` 比；W1 与壁纸切换 3 次未卡顿的 408.3–463.7 ms 比；B14、C2 去掉“先加厚”一步：10 段悬停序列里都没有单独的加厚（2.8）；O3 的依据由 `osd/volume-repeat` 给出（第 12 节）。

圆角的判据（凡是圆角改变的条目：N1、C4、A1、A3、G1）只用覆盖率确定的像素，不用反走样后的部分覆盖像素。元素外接矩形左上角为 (x, y)、宽 w、高 h，圆角半径 r；角上对角线的像素 [x + k, x + k + 1] × [y + k, y + k + 1]：
- 覆盖 100%（颜色 == 填充色）当且仅当它离圆心 (x + r, y + r) 最远的点 (x + k, y + k) 在弧内：(r − k)·√2 ≤ r，或 k ≥ r（已在直边上）；
- 覆盖 0%（颜色 ≠ 填充色）当且仅当最近的点 (x + k + 1, y + k + 1) 在弧外：(r − k − 1)·√2 ≥ r；
- 其余是部分覆盖（记作 p），颜色取决于反走样，判据不用。

`tools/lib/reference.mjs` 的 `cornerCoverage(r, k)` 按这两条算，并有 node 测试。按令牌实际值（`radius.lg` 8、`radius.xl` 12、`radius.xxl` 16、`radius.frame` 25、`radius.lock` 35，磁贴高 `size.controlCenter.tileHeight` 56 的胶囊半径 28）算出（F = 100%，0 = 0%）：

| r \ k | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 8 | F | F | F | F | F | F | F | F | F | F |
| 12 | p | F | F | F | F | F | F | F | F | F |
| 16 | 0 | p | F | F | F | F | F | F | F | F |
| 25 | 0 | 0 | 0 | 0 | p | F | F | F | F | F |
| 28 | 0 | 0 | 0 | 0 | 0 | p | F | F | F | F |
| 35 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | p | F | F |

例：r = 16、k = 3：(16 − 4)·√2 = 16.97 ≥ 16，0%；r = 8、k = 3：(8 − 3)·√2 = 7.07 ≤ 8，100%；r = 35、k = 8：(35 − 9)·√2 = 36.77 ≥ 35，0%；r = 25、k = 8：(25 − 8)·√2 = 24.04 ≤ 25，100%；r = 16、k = 8：(16 − 8)·√2 = 11.31 ≤ 16，100%；r = 35、k = 11：(35 − 11)·√2 = 33.94 ≤ 35，100%；r = 16、k = 5：(16 − 5)·√2 = 15.56 ≤ 16，100%。

每个条目取一个“旧半径下 100%、新半径下 0%”的 k₁（断言 ≠ 填充色）和一个“新半径下 100%”的 k₂（断言 == 填充色）；四个角都取，其余三角按对称换算：(x + w − 1 − k, y + k)、(x + k, y + h − 1 − k)、(x + w − 1 − k, y + h − 1 − k)。表里找不到这样一对整数 k 的（12 → 16：k = 3 时 12 是 p、k ≥ 4 时 16 不是 0%；25 与 28：任一 k 两者不是一个 0%、一个 100%），改为核对 `state()` 报告的圆角半径等于令牌值，不用像素。

### bar（第 7 节、2.8）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| B1 | 顶部横条，高 `size.bar.height`（36），独占区只在上边 | 顶栏 `size.bar.height`（40）+ 左右下边框 `size.frame.thickness`（10），2.8（D22；原目标是左侧竖栏） | `hyprctl -j monitors` 的 `reserved` == `[10, 40, 10, 10]`；截图 (800, 20)、(5, 400)、(1275, 400)、(640, 795) 的像素 == `color.bg`；各项在栏内、垂直居中，左组 AI 入口、工作区、标题，右组托盘、状态胶囊、时钟、会话按钮，同组相隔 `space.lg` | `bar.nix` 的 `wait_reserved(BAR_HEIGHT)` / `wait_reserved(FRAME)`（`[FRAME, 上边, FRAME, FRAME]`）、`check_bar` 的各项在栏内、垂直居中、次序与间距断言 |
| B2 | 没有边框 | 边框内圈圆角 `radius.frame`，向桌面投 `shadow.frame` | 截图：(15, 45) == `color.bg`（圆角内），(10 + `radius.frame`, 40 + `radius.frame`) 是壁纸；(800, 42) 比 (600, 400) 暗、比栏收起时暗，(800, 60) 与栏收起时相同 | 无 |
| B3 | 底色 `color.bg` × `opacity.layer.bar`，经模糊 | 不透明 `color.bg`，无描边 | 截图 (800, 20) 像素与 `color.bg` 完全相等（换任何壁纸都一样） | `theme.nix` 的模糊断言见 H3 |
| B4 | AI 入口是横向胶囊：标志 + 模式文字 | 横排：标志、模式图标、模式文字（D22） | `state()` 的 AI 入口在栏内、垂直居中；模式图标字形 == `memory` / `cloud`；文字 == `common.ai.mode.*` | `bar.nix` 对 `rects["ai"]` 的 y 范围断言 |
| B5 | 工作区：每个存在的工作区一个点，当前是宽 `size.bar.workspaceActive`（20）的横向胶囊 | 横向工作区胶囊，固定 5 个槽位，显示当前工作区所在的一页，空 / 有窗口 / 当前三种形态，列应用图标（D22 改横向） | `state()` 的槽位数 == 5、编号是当前工作区所在页的 5 个；最窄屏（640 逻辑像素）上图标放不下时各槽图标数相同 | `bar.nix` 的 `dots` 与 `capsule` 断言（`[dot["id"] ...] == [1]`、`capsule == {"visible": True, "x": ..., "width": SLOT}`、`capsule["x"] == SLOT + ...`、`dot["width"] == DOT`） |
| B6 | 工作区切换：胶囊位置与宽度 `motion.duration.base` 平移 | 前沿先走（`base`）、后沿后到（`slow`），途中拉长 | 录制空工作区 2 → 空槽 4：胶囊长度先大于槽宽再回到槽宽，超出不少于 1/4 槽宽；`state()` 的 `settled` 最终为真 | `bar.nix` 的 `capsule_settled` 仍可用，判定条件随 B5 改 |
| B7 | 窗口标题横排，最大宽 `size.bar.titleMaxWidth` | 应用图标 + 一行标题，占工作区与右组之间的剩余宽度，末尾省略；不足 `size.bar.titleMinWidth` 时托盘收进 `more_horiz`（D22） | `state()` 的标题区：右沿 ≤ 托盘左沿 − `space.lg`；200 个 W 的标题 `titleLines` == 1；最窄屏上托盘收进 `more_horiz`，小窗不越出屏幕 | `bar.nix:253` 的 `title["x"] + title["width"] <= clock["x"] - TOKENS["space"]["sm"]` |
| B8 | 没有托盘 | 系统托盘（StatusNotifierItem） | 启动 `nm-applet --indicator` 后 `state()` 的托盘项数 == 1，退出后 == 0 且不占位 | 无 |
| B9 | 时钟一行“时:分 星期”（`common.format.time` + `common.format.weekday_short`） | 一行“时:分”（`common.format.time`）（D22；原目标是竖排两行） | `state()` 的时钟 == `date +%H:%M` | `bar.nix:168` 的格式串断言与 `:176` 的 `f"{time} {WEEKDAYS[...]}"` |
| B10 | 悬停显示工具提示（`bar.*.tooltip`） | 按 D26 取消：栏项悬停不出工具提示，也不出小窗；点击打开小窗（B11） | 指针在 AI 入口、工作区、标题、天气、网络、音量、时钟、会话按钮与托盘图标上各停 `motion.duration.tooltipDelay` + 500 ms，`state()` 的小窗仍关闭（`shown`、`engaged` 为假，项为空），`hyprctl -j layers` 没有小窗表面 | `bar.nix:186`、`:189`、`:204` 等 `status` 断言里的 `"tooltip"` 字段 |
| B11 | 无 | 活动窗口小窗（标题、应用 id、实时缩略图）、托盘菜单小窗、天气小窗，点击打开（D26）；在项之间换时同一小窗变形 | 点活动窗口标题：`state()` 小窗项 == window、标题 == `hyprctl activewindow` 的标题，多出小窗表面；右键托盘图标换过去：小窗不先消失（`state()` 的 `shown` 一直为真）且最终项 == tray；截图核对缩略图区域不是纯色；右键无菜单的托盘程序展开、点天气（高度不变）、点状态胶囊换成控制中心（高度变）、再点状态胶囊收回，每批 5 次，直到各有 5 次可用，至多 30 次，按 1.8“液态动效”用小窗的帧记录判定（展开、换项、收回判下沿，同高换项判左右沿中行程较大的一条）；录屏四次（在空工作区录：foot 的底色与 `color.bg` 太近，盖住小窗边沿）：展开、换项（高度变，在天气与控制中心小窗重叠处取列）、收回各在小窗不碰圆角的一列上自下而上取下沿，同高换项在小窗中部一行上取左右沿中被判的那条；各帧依次对上记录中的外沿（±1 px），从起点到终点、中间至少 2 个严格在两者之间的位置；展开时（点击后 300 ms）点天气打断，换项从展开记下的最后一帧出发；钉住：点活动窗口标题后小窗钉住，悬停音量、指针离开都不替换不收回，`Esc`、点面外、再点标题各收回一次，钉住时右键托盘图标换成托盘菜单且仍钉住；两块屏：点标题（有窗口的屏）或右键托盘图标（两块屏各试）钉住 × 本屏或另一屏上点面外、按 `Esc`、另一屏钉住，各收回，悬停另一屏不打开，拔掉钉住所在的屏后点天气照常打开（T27e2、D26） | 无 |
| B12 | 会话按钮 `color.fg` | `color.danger` | `state()` 或截图：会话图标像素 == `color.danger` | 无 |
| B13 | 侧栏从上方滑入（`slow` + `decelerate`） | 从上沿长出（`drawerIn`）（D22） | 按 D28：收集 `bar toggle` 显示、隐藏各至少 5 份可用帧日志（`BarWindow.qml` 自身 `FrameAnimation` 日志，`judgeMotion` 带 `rests: true`，含逐次停稳与展开组/收回组并集比较、中段至少 2 个位置），并每方向做 1 次 `wf-recorder` 录屏交叉核对屏幕外沿与日志逐帧匹配（±1 px、顺序一致、至少 2 个中间位置） | 无 |
| B14 | 无 | 按 D22 (4) 取消：上沿是顶栏，不再悬停上边框展开控制中心；悬停状态胶囊不打开任何面（D26） | 无 | 无 |

### launcher（第 8 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| L1 | 只有 `shown` 开关，没有界面（`shell/modules/launcher/Launcher.qml`） | 下边框中段的抽屉：搜索胶囊在下、列表自下而上、最多 7 行，无遮罩 | 打开后 `hyprctl -j layers` 有 `ely-launcher`；`state()` 的抽屉：下沿 == H，水平中心 == W / 2（±1），宽 == `size.launcher.width`；搜索胶囊在最下；截图 (100, 400) 与打开前相同（无遮罩） | `theme.nix` 的 `SUPER + Space` 开关断言保留 |
| L2 | `SUPER + Space` | 另加单击 `SUPER` | 发送单独的 `meta_l` 按下松开 → `shown` 为真；发送 `meta_l-q` → `shown` 不变 | 无（`theme.nix` 新增） |
| L3 | 无 | “问 AI”行固定最上；无提示行；`launcher.search.placeholder` 改写 | 输入“firef”：`state()` 的行序最后一项（离胶囊最远）是“问 AI”；没有 `launcher.hint.*` 文本 | 无 |
| L4 | 无 | 展开、收回与行数变化走液态动效（D22 (5)），从当前位置与速度改向 | 录制打开、`Esc` 收回（帧间隔超过 20 ms 的按规则 6 排除，各至少留 5 次）：抽屉上沿的帧日志按 1.8 规则 6 的液态动效判定（`judgeSpring`，令牌推算）；行数变化中按 `Esc`，收回从当时的位置与非零速度开始；输入过滤后 `state()` 的抽屉高度 == 行数 × 行高 + 胶囊 + 内边距 | 无 |

### notifications（第 9 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| N1 | 右上一列气泡，在顶栏下 `space.sm`，`radius.xl`、`shadow.floating`、半透明，从右侧滑入 | 右上角抽屉（贴上边框与右边框），不透明，卡片 `radius.xxl`，按抽屉长高 | `state()` 的抽屉：右沿 == W、上沿 == 0；卡片宽 == `size.notification.width`；截图卡片底像素 == `color.surface`；圆角：`state()` 报告的卡片圆角 == `radius.xxl`（16）。原 `radius.xl` 12 与 16 之间没有覆盖率确定的取样点（本节开头的表），不用像素 | `notifications.nix` 的截图（`machine.screenshot("notifications")`）需重新核对 |
| N2 | 气泡上悬停出现 `close` 按钮，工具提示 `notifications.close` | 去掉关闭按钮；右侧 `expand_more` 展开正文 | `state()` 的气泡没有关闭按钮；点展开后正文行数 > 1 | `notifications.nix:88` 的 `found[0]["tooltip"] == STRINGS["notifications.close"]`；用关闭按钮收起气泡的步骤 |
| N3 | 紧急通知：`color.danger` 描边 | 圆形图标底换成 `color.danger`，图标 `error` | `state()` 的 `critical` 为真且图标底颜色 == `color.danger` | `notifications.nix:78` 的 `critical` 断言保留，描边相关的读取改为图标底 |
| N4 | 拖动超过 `motion.distance.dismiss`（80 px）关闭 | 超过卡宽 × `motion.distance.dismissRatio`（0.3 × 430 = 129 px）关闭 | 拖 6 × 20 = 120 px 松手 → 弹回；拖 7 × 20 = 140 px → 关闭 | `notifications.nix:116–117`（“Six steps of 20 px: 120 px, past motion.distance.dismiss”）在新阈值下不再关闭，步数要改 |
| N5 | 图标 `size.notification.image`（40）方形图 | 直径 42 的圆形图标底，图片裁成圆 | `state()` 的图标底宽 == 42 且是圆（截图四角是卡片底色） | `notifications.nix:175` 的 `icon` 路径断言保留 |
| N6 | 历史：按时间倒序、不合并，条目带关闭按钮；只在测试窗口 `ely-test-history` 里挂载 | 按应用分组、计数徽章、每组最多 3 行、组头数量标题（`notifications.history.count`）；每行保留关闭按钮与逐条删除；挂进控制中心“通知”页（C5） | 同一应用发 4 条：`state()` 的组数 == 1、徽章 == 4、可见行 == 3；`Tab` 依次到 `clearAll`、第一行的 `close`，按 `Space` 后 `historyCount` 减 1、`unreadCount` 不变、组徽章 == 3 | `notifications.nix:233–242` 的键盘断言（`Tab` → `clearAll` → `close`，`Space` 只删一条且未读数不变）原样保留；只是条目改为在组内显示 |
| N7 | 历史为空：`notifications_off` + `notifications.empty` | 不变（不用插画） | — | 无 |

### control-center / dashboard（第 10 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| C1 | 右侧抽屉，宽 `size.controlCenter.width`（380），半透明、`radius.xl`、`shadow.floating` | 状态胶囊下的栏小窗（D22 (4)），钉住，宽高随标签页，不透明 | `bar state()` 的小窗：内容键 `control`、钉住、上沿 == 栏高、左沿 == 状态胶囊中心 − 宽 / 2（夹在两侧边框转角之间）、宽高 == 视图宽高 + 2 × `space.lg` | `control-center.nix` 的 `reserved` 不变断言保留；截图（`machine.screenshot("control-center")`）重新核对 |
| C2 | 只能点击或 `SUPER + N` 打开 | 按 D22 (4) 取消悬停打开：点状态胶囊、时钟或 `SUPER + N` 打开 | 点状态胶囊打开、再点收回（`control-center.nix` 已有用例） | 无 |
| C3 | 无标签 | 四个标签（概览、媒体、性能、通知），切换时抽屉变形 | `state()` 的标签 == [overview, media, performance, notifications]；点性能标签后小窗宽高 == 该页尺寸 + 内边距，点击到停稳只有一段跑完的 move，且有一帧的高与宽都不等于起点和终点 | 无 |
| C4 | 磁贴：`radius.lg` 方块，关 `color.overlay`、开 `color.focus` | 全圆角胶囊，关 `color.active`、开 `color.focus`，一行三个 | `state()` 的磁贴字段不变；圆角：`state()` 报告的磁贴圆角 == 磁贴高的一半（`size.controlCenter.tileHeight` 56 → 28，`radius.full` 按高度一半绘制）。不用像素：r = 25 与 r = 28 在任一 k 上都不是一个 0%、一个 100%（本节开头的表），像素判据分不开 25 px 圆角的矩形和胶囊 | `control-center.nix:203`、`:260` 的 `tiles` 字典断言保留 |
| C5 | 媒体卡、月历、通知历史在设计里有，实现里没有（只有磁贴与滑块） | 概览页：媒体竖卡、时钟竖卡、月历、资源环；媒体页；性能页；通知页挂通知历史 | 播放一个 MPRIS 测试播放器后 `state()` 的媒体曲名 == 其曲名；月历今天 == `date +%-d`；资源环 CPU ∈ [0, 100]，每 `motion.duration.resourcePoll` 刷新；发 3 条通知后打开通知页：页内各组计数之和 == notifications 模块测试读取的 `historyCount`（`shell/modules/notifications/Notifications.qml:39`，即 `NotificationStore.history.count`；不用 `unreadCount`，打开控制中心时它被置 0） | 无 |
| C6 | 键盘焦点顺序 wifi → dnd → volume → wifi | 标签排加入焦点顺序 | `Tab` 依次经过标签排与当前页控件 | `control-center.nix:163` 的 `seen == ["wifi", "dnd", "volume", "wifi"]` |
| C7 | 从右侧滑入（`slow` + `decelerate`） | 从状态胶囊下长出，液态动效（D22 (5)） | 打开、收回各录 20 次（帧间隔超过 20 ms 的按规则 6 排除，至少留 5 次）：小窗下沿的帧日志按 1.8 规则 6 的液态动效判定（`judgeSpring`，令牌推算） | `control-center.nix` 的 `settled` 等待保留 |

### osd（第 12 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| O1 | 只有 `shown` 开关，没有界面（`shell/modules/osd/Osd.qml`） | 右边框中段的窄抽屉，音量、亮度两根竖向滑条，无数字 | 按音量键后 `hyprctl -j layers` 有 `ely-osd`；`state()` 的抽屉：右沿 == W、垂直中心 == H / 2（±1）；两根滑条，音量填充比例 == 当前音量；亮度滑条（虚拟机无背光）`available` 为假 | 无 |
| O2 | 原稿停留 1500 | `motion.duration.osdHold` 2000 | 最后一次按键后约 2000 ms（±1 帧）`shown` 变假 | 无 |
| O3 | 无 | 展开 / 收回按抽屉；连续变化不重新展开 | 连按两次音量键：录制里只有一次展开（依据 `osd/volume-repeat`，第 12 节） | 无 |

### session（第 13 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| S1 | 主分支只有 `shown` 开关，没有界面（`shell/modules/session/Session.qml`）；菜单逻辑在 `failed/T15`（61901ee），由 T15b 接替，未合入 | 从顶栏会话按钮长出的面（D22 (8)），竖排 4 个 80 见方的按钮（锁定、注销、关机、重启），无遮罩、无文字 | 打开后 `hyprctl -j layers` 有 `ely-bar-popout`、小窗的 `item` 为 `session`，在会话按钮下方居中（靠右时收在边框转角以内，第 7 节）；`state()` 的按钮 == [lock, logout, poweroff, reboot]，焦点 == lock；`Down` 后焦点 == logout；截图 (100, 400) 与打开前相同；点锁定后，在 `hyprctl locked` 报告已锁定之前 `state()` 的 `open` 一直为真 | 以 T15b 合入后的 `osd-session.nix` 为准，其断言全部保留（本条只改外观与动效）；`session.nix` 测的是登录会话，不受影响 |
| S2 | 无 | 执行失败时按钮列左侧出错误卡 | 让 `systemctl reboot` 失败（测试里替换命令）：`state()` 的错误卡文字 == `session.error.action_failed` 填好的值，`motion.duration.errorHold` 后消失；锁屏单元被屏蔽时点锁定：菜单仍打开、错误卡 `{action}` == `session.lock` | T15 / T15b 的 `osd-session.nix` 断言全部保留（锁定确认、注销走 logind、失败时菜单保留），本条只改错误卡的外观 |

### lock（第 5 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| K1 | 时钟在上部（屏高 1/6），输入卡在下部，未读数在左下角 | 正中大卡（屏宽 78%、屏高 70%），三栏：媒体卡空态 / 时钟、日期、六边形头像、密码胶囊 / 通知数量 | 1280 × 800：`state()` 的大卡矩形 == (W × 0.11, H × 0.15, W × 0.78, H × 0.7)（±2），左右栏与头像显示；800 × 500（缩放 1.6）：左右栏显示、头像隐藏，胶囊在左右栏之间；640 × 400（缩放 2）：左右栏与头像隐藏；两种窄屏上大卡在屏内，胶囊、输错后的提示行与错误条在大卡内，10 行的 PAM 诊断截成 2 行，1 行的不截；右栏文字只有数量，不含任何通知标题或正文；有 MPRIS 播放器在播时左栏文字仍只有 `control.media.empty`，且左栏没有可聚焦或可点击的控件 | `lock.nix` 的截图（`machine.screenshot("lock")`）；读取 `state["card"]` 的字段（`hint`、`length`）保留 |
| K2 | 壁纸 + `color.scrim` 遮罩，不模糊 | 壁纸经 `blur.lock` 模糊再压暗 | 截图：锁屏前壁纸上相距 30 px 的两点颜色差 > 锁屏后同两点的差 | 无 |
| K3 | 入场：时钟落下、输入卡升起（`slow`） | 正中方块转正（`base`）后展开成大卡（`cardExpand` + `motion.curve.cardExpand`，第 5 节） | 录制 `lock lock` 不少于 5 次：第一处变化里正中出现约 300 见方的 `color.bg` 方块；之后大卡右沿（起点为方块右沿，行程约 349 px）按 1.8 规则 6 与 `lock/lock-super-l` 比：t50、首次越过终点、停稳的区间分别与 48.2–65.5、173.7–263.3、368.5–477.9 ms 有交集并包含按 `cardExpand` 推算的值，过冲比例的中位数在 1.68–1.82%（推算 (1.0169 − 1) × 349 = 5.9 px），中段至少 2 个位置 | 无 |
| K4 | 输错时输入卡左右抖动 | 胶囊收窄 + 形变图形；失败后恢复宽度、提示行淡入，不抖动 | 提交错误密码：验证中 `state()` 的胶囊宽 < `size.auth.fieldWidth`；结束后 == `size.auth.fieldWidth`，提示行 == `lock.error.auth_failed` | `lock.nix:250–251` 的错误文案断言保留；没有读取抖动位移的断言（`lock/AuthCard.qml` 的 `shake` 随实现删除） |
| K5 | 无输入 `motion.duration.lockIdleFade` 后输入卡淡出 | 大卡一直显示（令牌删除） | 锁定 15 s 不操作：`state()` 的大卡不透明度仍为 1 | 无（没有读取 `lockIdleFade` 的断言；`lock.nix:142` 要求 `card["visible"]`，大卡一直显示时仍成立，保留） |
| K6 | 解锁：整体淡出 `handoff` | 大卡缩回方块（`drawerOut`，不加回弹），再淡出（`fast`） | 录制解锁不少于 5 次：大卡右沿减到方块右沿，按 1.8 规则 6 与 `lock/unlock` 比：t50、首次越过终点的区间分别与 47.6–191.3、169.0–245.7 ms 有交集并包含按 `drawerOut`（不加回弹）推算的值，各次不越过方块右沿超过 1 px，中段至少 2 个位置 | 无 |
| K7 | 时钟一行 `font.size.hero` | 小时 `font.size.lockHour`、分钟 `font.size.hero`，24 小时制 | `state()` 的时、分文本与 `date +%H`、`%M` 一致 | 无 |

### background（第 6 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| W1 | 首次出现：光团 0 → 目标值，`handoff`（600） | 光团淡入同时整层 102% → 100%，`motion.duration.wallpaperFade`（450） | 按 TASKS.md D27：shell 启动不少于 5 次可用的帧日志（帧间隔大于 20 ms 的排除），每帧落在 `motion.curve.standard` 上、缩放为 102% − 2% × 不透明度，在第一帧到达 `motion.duration.wallpaperFade` 时结束；可用日志对应的录屏核对日志确实画出（中间至少 2 帧变化，最后一处变化距第一处不晚于日志结束后 40 ms） | `theme.nix` 的“暂停后两张截图相同”“≥ 256 种颜色”保留 |
| W2 | 壁纸铺满全屏，上面只有顶栏 | 边框与侧栏盖在壁纸上（随 B1、B2） | 截图边框内的像素与 `background toggle` 暂停后的壁纸一致 | 无 |

### ai-panel（第 11 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| A1 | 右侧浮动面板，宽 `size.aiPanel.width`（440），离屏幕边与顶栏 `space.sm`，半透明、`radius.xl`、`shadow.floating` | 顶栏 AI 入口下的栏小窗（2.8，D22 (2)），宽 `size.aiPanel.width`（432），钉住；标题行、消息区、输入区同在一个面里，不分卡、不加分割线（第 11 节） | `bar state` 的小窗：`item` == `chat`、`shown`；上沿 == 栏下沿；宽 == `size.aiPanel.width`；左沿 == AI 入口中心减半宽，夹在边框转角之间（`popout_bounds()`）；0 < 高 ≤ 小窗界限；高随内容：一问一答后比空对话高 | `ai-panel.nix` 的 `reserved` 不变断言保留；截图（`machine.screenshot("ai-panel")`）重新核对 |
| A2 | 从右侧滑入（`slow`） | 与栏小窗同一面、同一弹簧（1.8）：从栏下沿长出、收回；悬停 AI 入口不出预览（D26） | 悬停 AI 入口 `motion.duration.tooltipDelay` + 500 ms 后小窗仍关闭；点击后只有一段一次跑完的展开（`open`，未被打断），下沿从 0 起至少经过 2 个中间位置、首次到达终值前不回头，左右沿不动；再点 AI 入口收起；弹簧的时长与过冲按 1.8 规则 6 由 `bar.nix` 的小窗录制判定 | `ai-panel.nix` 的 `settled` 等待保留 |
| A3 | 下拉菜单 `color.overlay`、`radius.lg`、`shadow.floating`；发送按钮 `color.accent` | 下拉是小抽屉（`color.bg`、`radius.xxl`）；发送按钮 `color.focus` | 截图：发送按钮像素 == `color.focus`；点开提供方选择器后：`state()` 的下拉菜单上沿 == 选择器下沿，菜单内部（离四边各 `radius.xxl` 以内的中部）像素 == `color.bg`；圆角：菜单外接矩形四角 k = 3 的像素 ≠ `color.bg`、k = 5 的像素 == `color.bg`（`radius.xxl` 16：k = 3 处 (16 − 4)·√2 = 16.97 ≥ 16，覆盖 0%；k = 5 处 (16 − 5)·√2 = 15.56 ≤ 16，覆盖 100%。原 `radius.lg` 8：k = 3 处 (8 − 3)·√2 = 7.07 ≤ 8，覆盖 100%，== `color.bg`，不通过）；录制打开不少于 5 次：下沿按 1.8 规则 6 的四项与展开组的并集比（行程小、推算过冲不足 1 px 时只要求越过终点不超过 1 px） | `ai-panel.nix` 读取 `menuOpen`、`selected` 的断言（`:514` 起）保留，只改外观 |

### greeter（第 4 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| G1 | T16b 已合入（a724828，`greeter/Greeter.qml`、`greeter/Card.qml`）：未模糊的壁纸上一列“标志、时钟（`common.format.time`）、日期、输入卡”，整列中心在屏高 3/8；输入卡是半透明 `color.surface` × `opacity.layer.panel`、`radius.xxl` 的卡，里面圆形头像、用户名、`radius.md` 的密码框；右下角重启、关机 | 锁屏大卡的中栏单独成卡（`color.bg` 不透明、`radius.lock`），标志、时钟、日期都在卡内，屏幕正中；壁纸经 `blur.lock` 模糊再压暗；六边形头像、全圆角密码胶囊 | `greeter_state()` 的卡：水平、垂直中心 == 屏幕中心（±2）；卡内顺序 标志、时钟、日期、头像、用户名、密码胶囊；截图卡内部像素 == `color.bg`；圆角：卡四角 k = 8 的像素 ≠ `color.bg`、k = 11 的像素 == `color.bg`（`radius.lock` 35：k = 8 处 (35 − 9)·√2 = 36.77 ≥ 35，覆盖 0%；k = 11 处 (35 − 11)·√2 = 33.94 ≤ 35，覆盖 100%。T16b 现有 `radius.xxl` 16：k = 8 处 (16 − 8)·√2 = 11.31 ≤ 16，覆盖 100%，不通过；`radius.frame` 25：k = 8 处 (25 − 8)·√2 = 24.04 ≤ 25，覆盖 100%，不通过） | `greeter.nix:129` 的截图（`machine.screenshot("greeter")`）重新核对；`greeter.nix:122` 的 `state["handoff"] == ["halo", "mark"]`（首帧）保留；`:123`、`:135–137` 读取 `state["card"]` 的 `maximumLength`、`hint`、`length`、`focused` 保留；登录流程各场景（`greeter.nix:233` 起的桩用例与 `tools/lib/greeter-login.test.mjs`）不变 |
| G2 | 原稿交接：标志上移缩小 | 交接后正中方块转正、展开成大卡（`cardExpand` + `motion.curve.cardExpand`，2.6 第 4 条） | 首帧仍逐项等于交接帧（2.6 的验收不变）；`greeter_state()` 报告的大卡展开时长 == `motion.duration.cardExpand`、曲线 == `motion.curve.cardExpand`；录制交接不少于 5 次：方块出现在首帧之后；之后卡右沿从方块右沿到达卡的右沿（卡宽 `size.auth.fieldWidth` + 2 × `space.xl` = 368，方块 300，行程 (368 − 300) / 2 = 34 px），各次越过终点不超过 1 px（推算过冲 (1.0169 − 1) × 34 = 0.57 px，不足 1 px，按 1.8 规则 6 不比比例），按 1.8 规则 6 判定：34 px 时 t50、首次越过终点、停稳的推算都不在 `lock/lock-super-l` 的范围内，按 ① 的例外三项只与令牌比（②），不套用 K3 的绝对时刻与比例 | 2.6 的交接帧比对保留 |
| G3 | T16b 输错时输入卡左右抖动（`greeter/Card.qml` 的 `shake`，`motion.distance.nudge`） | 胶囊收窄 + 形变图形；失败后恢复宽度、提示行淡入，不抖动（第 4 节“动效”） | 提交错误密码：验证中 `greeter_state()` 的胶囊宽 < `size.auth.fieldWidth`；回到可提交后 == `size.auth.fieldWidth`，`card.hint` == `greeter.error.auth_failed`；录制这段：卡的左右沿位置不变 | `greeter.nix:135–137`（`hint` == `greeter.error.auth_failed`、`length` == 0、`focused`、trail `["verifying", "submit"]`）保留；没有读取抖动位移的断言 |

### boot（第 3 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| P1 | 开机动画按原稿（T17） | 不变；只把与登录界面的衔接改成 G2 | 2.6 第 3 条的验收（交接顺序已由 T17 按实测改写；交接帧与首帧的比对归 T33） | 无 |

### Hyprland 窗口动效（2.9）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| H1 | `gaps_in` / `gaps_out` = `space.xs` / `space.sm`（4 / 8） | `size.window.gapsIn` / `size.window.gapsOut`（5 / 20） | `hyprctl getoption general:gaps_in` / `gaps_out` 的四边 == 5 / 20；一个平铺窗口时 `hyprctl activewindow` 的 `at` == 监视器保留区左 / 上 + `gapsOut` + `border.width.window`（`at` 在边框内侧；保留区取 `hyprctl -j monitors` 的 `reserved`） | `theme.nix:84–86` 的 `("general:gaps_in", "xs"), ("general:gaps_out", "sm")` |
| H2 | `border_size` = 2；活动边框纯 `color.focus` | 1；活动边框 `color.focus` → `color.focusSubtle` 渐变 | `getoption general:border_size` == 1；`general:col.active_border` 的渐变含两个颜色 | `theme.nix:81–82`（`border_size`、`gradient(TOKENS["color"]["focus"], 1)`） |
| H3 | `decoration:blur` 开启，`size` / `passes` 取 `blur.*`，图层规则 `ely-blur` | 关闭；删除 `ely-blur` | `getoption decoration:blur:enabled` 为假；`hyprctl configerrors` 为空 | `theme.nix:87–89` 的三条模糊断言 |
| H4 | 窗口阴影取 `shadow.floating` 最后一层（黑色、y 8、blur 24） | `color.focus` 光晕，`range` = `size.window.glow`（10），无偏移；非活动窗口无光晕 | `getoption decoration:shadow:range` == 10，`offset` == [0, 0]，`color` == `color.focus` | `theme.nix:90–93` 的 `shadow.floating` 断言 |
| H5 | `windowsIn` = `base` + `emphasized`，`popin 96%`；`windowsOut` = `fast` + `accelerate`；`workspaces` = `slow` + `standard`；`fade`、`border` | 2.9 的叶子：`popin 85%`，`windowsMove`、`borderangle`（`once`）新增，时长与曲线按 2.9 | `hyprctl -j animations` 列出各叶子的速度与曲线名，与令牌换算一致 | 无（现有测试不读动画） |
| H6 | 无 | 单击 `SUPER` 打开启动器（`release = true`） | 见 L2 | 无 |

### tokens（14 节、16 节）

| 编号 | 现状 | 目标 | 判据 | 动到的 VM 测试断言 |
| --- | --- | --- | --- | --- |
| T1 | `design/tokens.json` 为原稿取值 | 14 节“新增与修改的令牌”表：新增 36 项、修改 16 项（`size.icon.lg` 新旧同为 24；`size.osd.width/height` 随 O1 改）、删除或不再使用 15 项 | 令牌生成器输出含新路径；verify 的令牌检查通过；QML `Theme` 单例里能读到新路径 | 所有读取 `TOKENS["size"]["bar"]["height"]`、`TOKENS["blur"]`、`TOKENS["shadow"]["floating"]`、`motion.distance.dismiss` 的断言（见 B1、H3、H4、N4） |
| T2 | `zh_CN.json` 没有 16 节新增的 12 个 key | 由 lead 找 writer 补文案、改写 `launcher.search.placeholder` | 文案检查：16 节每个 key 在 `zh_CN.json` 里都有 | 无 |

条目统计：bar 14、launcher 4、notifications 7、control-center 7、osd 3、session 2、lock 7、background 2、ai-panel 3、greeter 3、boot 1、Hyprland 6、tokens 2，共 61 条。要改动现有 VM 测试断言或重新核对截图的 21 条：B1、B4、B5、B6、B7、B9、B10、N1、N2、N3、N4、C1、C6、K1、A1、G1、H1、H2、H3、H4、T1；其余各条只需新增断言。
