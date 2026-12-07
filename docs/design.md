# ElyOS 桌面设计稿

本稿是 ElyOS 桌面 Shell 各界面的实现依据。实现任务（T5、T8–T18、T20）和文案任务（W1）以本稿为准；本稿与任务说明冲突时以任务说明为准，并回报 lead。

## 0. 约定

- **令牌引用**：正文里用反引号写的 `color.*`、`font.*`、`radius.*`、`space.*`、`border.*`、`shadow.*`、`blur.*`、`motion.*`、`opacity.*`、`size.*` 都是 `design/tokens.json` 里的路径，实现时只能从令牌取值，不写字面量。
- **单位**：长度是逻辑像素（Hyprland 缩放前），时长是毫秒。颜色令牌都是不透明的 `#RRGGBB`；需要半透明时另取 `opacity.*`。这样 QML（`#AARRGGBB`）、Hyprland（`rgba(RRGGBBAA)`）、GTK（`rgba()`）、Plymouth（0–1 浮点）由各自的生成器拼接，不会把通道顺序弄错。
- **曲线**：`motion.curve.*` 是三次贝塞尔的 `[x1, y1, x2, y2]`。QML 用 `Easing.BezierSpline`，`easing.bezierCurve: [x1, y1, x2, y2, 1, 1]`；Hyprland 0.57.2 只读 Lua 配置（`hyprland.lua`），曲线写成 `hl.curve("<名>", { type = "bezier", points = { {x1, y1}, {x2, y2} } })`，动画写成 `hl.animation({ leaf = "<叶子>", enabled = true, speed = <毫秒 / 100>, bezier = "<名>" })`（`speed` 单位是 100 ms）。本稿所有 Hyprland 写法都核对自锁定的 nixos-26.11 里 `hyprland` 0.57.2 的源码（`example/hyprland.lua`、`src/config/`），不用旧版 hyprlang 关键字。
- **阴影**：`shadow.*` 是图层数组，每层 `{x, y, blur, opacity}`，颜色一律是 `color.shadow`。QML 用 `MultiEffect`（`shadowEnabled`）逐层叠加；做不到多层时只取最后一层。
- **来源标注**：〔Ely〕表示取自 Ely-GPUI-Components（MIT，提交 `a1de65bd82d12376ab25300c77c4ea781b12a608`）；〔ElyOS〕表示本稿原创。具体文件见 `design/tokens.json` 的 `meta.sources`。
- **文案**：本稿不写最终文案，界面上的字都以文案 key 表示（如 `launcher.empty`），清单见第 16 节，变量写作 `{名}`。图标名（如 `wifi_off`）是 Material Symbols 的字形名，不是文案。
- **参考对象**：交互思路参考 caelestia-dots/shell，只看了它的 README（含配置项说明），未打开其任何源码文件，未使用其任何素材。每节「借鉴与原创」写明借鉴的是哪种思路。

## 1. 设计语言

### 1.1 理念：安静的外壳，看得见的 AI

1. **外壳是安静的。** 界面主体是 Ely 组件库的暖中性灰：不用彩色强调色，按钮的“主色”就是前景色（`color.accent` = `color.fg`）。用户注意力留给自己的窗口。
2. **AI 是唯一有颜色的东西。** 青绿 `color.ai.local` 代表“在本机算”，雪青 `color.ai.cloud` 代表“发到云端”。这两种颜色只用于 AI：AI 入口、模式标识、AI 面板，以及壁纸和开机动画里的两团光。用户看到颜色，就知道 AI 在哪里、数据去哪里。
3. **颜色从不单独表意。** 本地/云端标识永远是“颜色 + 图标 + 文字”三者一起出现（图标 `memory` / `cloud`，文字 `common.ai.mode.local` / `common.ai.mode.cloud`），色弱用户和截图测试都能读出模式。
4. **从哪里来，回哪里去。** 每个面板都从唤起它的位置（屏幕边或顶栏上的按钮）展开，关闭时原路收回；同一时刻右侧只有一个抽屉。
5. **一个标志贯穿开机到桌面。** ElyOS 标志（1.10）在开机动画、登录界面、顶栏 AI 入口、启动器“问 AI”一行里是同一个图形，开机到登录之间它不消失、只移动（2.6）。

### 1.2 配色（深色，默认且唯一）

| 令牌 | 值 | 用途 | 来源 |
| --- | --- | --- | --- |
| `color.bg` | #252525 | 顶栏底色、窗口背景（GTK/Qt） | 〔Ely〕dark.bg |
| `color.surface` | #2c2c2c | 面板、气泡、卡片底色 | 〔Ely〕dark.surface |
| `color.sunken` | #202020 | 输入框、滑块轨道、代码块 | 〔Ely〕dark.sunken |
| `color.overlay` | #323232 | 面板内的浮起层（菜单、下拉） | 〔Ely〕dark.overlay |
| `color.hover` / `color.active` | #383838 / #3f3f3f | 悬停、按下、启动器选中行 | 〔Ely〕 |
| `color.border` / `color.borderStrong` | #3f3f3f / #555555 | 分隔线、面板描边、非活动窗口边框 / 输入框描边 | 〔Ely〕 |
| `color.fg` / `color.fgMuted` / `color.fgSubtle` / `color.fgDisabled` | #f3f1f0 / #c4c2c0 / #acaaa8 / #5c5a58 | 正文 / 次要文字 / 说明与时间 / 禁用 | 〔Ely〕 |
| `color.accent` / `color.accentHover` / `color.onAccent` | #f3f1f0 / #d9d7d5 / #252525 | 主按钮底色 / 悬停 / 主按钮上的字 | 〔Ely〕 |
| `color.focus` | #69a1e8 | 键盘焦点环、活动窗口边框、开关打开态、滑块已填充段 | 〔Ely〕dark.focus |
| `color.link` | #7eb1f3 | AI 回复里的链接 | 〔Ely〕 |
| `color.success` / `color.warning` / `color.danger` / `color.info` | #6bbc89 / #e8b45e / #e5756e / #77abec | 状态色；`color.danger` 用于错误文案、紧急通知描边 | 〔Ely〕 |
| `color.successSubtle` / `color.warningSubtle` / `color.dangerSubtle` / `color.infoSubtle` | 见令牌 | 对应状态的浅底（错误条、警告条） | 〔Ely〕 |
| `color.shadow` / `color.scrim` | #000000 | 阴影色 / 遮罩色 | 〔Ely〕 |
| `color.tooltipBg` / `color.tooltipFg` | #4a4a4a / #f3f1f0 | 工具提示 | 〔Ely〕 |
| `color.ai.local` / `color.ai.localSubtle` | #4eb9ad / #173230 | 本地模式标识 / 其浅底 | 〔Ely〕dark.chart[1] Teal；浅底〔ElyOS〕 |
| `color.ai.cloud` / `color.ai.cloudSubtle` | #a998dd / #2a2640 | 云端模式标识 / 其浅底 | 〔Ely〕dark.chart[4] Violet；浅底〔ElyOS〕 |
| `color.wallpaper.base` | #141312 | 壁纸底色、开机动画背景、登录界面首帧背景 | 〔ElyOS〕 |
| `color.wallpaper.glowLocal` / `color.wallpaper.glowCloud` / `color.wallpaper.ring` | 同 AI 两色 / #f3f1f0 | 壁纸与开机动画的光团、细环 | 〔ElyOS〕 |

对比度（在 `color.surface` 上）：`color.fg` 12.4:1，`color.fgSubtle` 6.0:1，`color.ai.local` 5.9:1，`color.ai.cloud` 5.5:1；`color.onAccent` 在 `color.focus` 上 5.7:1；都过 WCAG AA（4.5:1）。`color.fgDisabled` 只用于禁用态，不承载必须读懂的信息。

### 1.3 不做浅色

只做深色。理由：

- 壁纸是 QML 绘制的深色生成图，AI 两色光团在深底上才成立；浅色要另做一套壁纸。
- 每多一套配色，T5、T18 的令牌断言和所有截图都要翻倍，而 PRD 和任务都没有要求浅色。
- 将来要做时，Ely 组件库已有 `Palette::light` 可作取值来源；本次不为它留任何开关或分支。

### 1.4 字体

| 令牌 | 值 | 用途 |
| --- | --- | --- |
| `font.family.sans` | Inter | 拉丁字母与数字；时钟、百分比等数字一律用它（开 `tnum` 等宽数字） 〔Ely〕 |
| `font.family.cjk` | Noto Sans CJK SC | 中文；fontconfig 把它设为 `sansSerif` 的第二项，QML 只写 `font.family.sans`，中文字形由 fontconfig 回退得到 〔ElyOS〕 |
| `font.family.mono` | JetBrains Mono | AI 回复里的代码 〔Ely〕 |
| `font.family.icon` | Material Symbols Rounded | 外壳里的所有图标；可变轴 `FILL` 0/1 区分未选中/选中，`wght` 固定 400 〔ElyOS〕 |

字号阶梯取自 Ely（`font.size.xs` 11 到 `font.size.display` 32），另加外壳专用的 `font.size.hero`（72，锁屏和登录界面的大时钟）。外壳正文用 `font.size.md`（14），因为中文在 13 px 下笔画过密；次要信息用 `font.size.sm`，时间戳用 `font.size.xs`。

字重：`font.weight.regular` 正文，`font.weight.medium` 标题与按钮，`font.weight.semibold` 只用于面板标题，`font.weight.light` 只用于 `font.size.hero` 的时钟。行高：单行控件 `font.lineHeight.tight`，多行正文（通知正文、AI 回复）`font.lineHeight.normal`。

### 1.5 圆角

阶梯取自 Ely：`radius.sm` 4（小标签、进度条端）、`radius.md` 6（按钮、输入框、启动器行）、`radius.lg` 8（卡片、气泡里的图片）、`radius.xl` 12（面板、通知气泡、Hyprland 窗口圆角）；外壳加两级：`radius.xxl` 16（启动器、会话菜单按钮、登录与锁屏的输入卡）、`radius.full`（胶囊：工作区指示、AI 入口、OSD、开关）。

### 1.6 间距

4 px 网格，取 Ely 控件内边距 8/12/16 与窗口外边距 24 的规律：`space.xxs` 2、`space.xs` 4、`space.sm` 8、`space.md` 12、`space.lg` 16、`space.xl` 24、`space.xxl` 32、`space.xxxl` 48。

- 面板离屏幕边和顶栏的距离：`space.sm`。
- 面板内边距：`space.lg`；面板内分组之间：`space.lg`；组内条目之间：`space.sm`。
- Hyprland（`hl.config({ general = { ... } })`）：`general.gaps_in` = `space.xs`，`general.gaps_out` = `space.sm`，`general.border_size` = `border.width.window`。

### 1.7 层级与阴影

| 模块 | layer-shell 层 | namespace | 键盘 | 独占区 | 阴影 | 底色与透明度 |
| --- | --- | --- | --- | --- | --- | --- |
| background | Background | `ely-background` | 无 | 无 | 无 | 不透明 |
| bar | Top | `ely-bar` | 无 | `size.bar.height` | 无 | `color.bg` × `opacity.layer.bar` |
| control-center | Top | `ely-control-center` | 按需 | 无 | `shadow.floating` | `color.surface` × `opacity.layer.panel` |
| ai-panel | Top | `ely-ai-panel` | 按需 | 无 | `shadow.floating` | `color.surface` × `opacity.layer.panel` |
| notifications | Overlay | `ely-notifications` | 无 | 无 | `shadow.floating` | `color.surface` × `opacity.layer.panel` |
| launcher | Overlay | `ely-launcher` | 独占 | 无 | `shadow.modal` | `color.surface` × `opacity.layer.panel`；全屏 `color.scrim` × `opacity.layer.dim` |
| osd | Overlay | `ely-osd` | 无 | 无 | `shadow.floating` | `color.surface` × `opacity.layer.panel` |
| session | Overlay | `ely-session` | 独占 | 无 | 按钮 `shadow.raised` | 全屏 `color.scrim` × `opacity.layer.scrim` |
| lock | ext-session-lock 表面 | （无 layer，Hyprland 里显示为锁屏表面） | 独占 | — | 输入卡 `shadow.modal` | 自绘壁纸 + `color.scrim` × `opacity.layer.lockScrim` |
| greeter | Overlay（登录用的独立 Hyprland 里） | `ely-greeter` | 独占 | 无 | 输入卡 `shadow.modal` | 自绘壁纸 |

- Hyprland 0.57.2 的图层规则写法是 `hl.layer_rule({ name = ..., match = { namespace = <正则> }, <效果> = <值> })`。ElyOS 用两条：
  - 模糊：`hl.layer_rule({ name = "ely-blur", match = { namespace = "^ely-(bar|control-center|ai-panel|notifications|launcher|osd)$" }, blur = true, ignore_alpha = <值> })`，`ignore_alpha` 取 `blur.ignoreAlpha`；模糊强度在 `hl.config({ decoration = { blur = { enabled = true, size = <值>, passes = <值> } } })`，分别取 `blur.size`、`blur.passes`。
  - 不让 Hyprland 再给外壳图层做进出场动画（进出场由 QML 按本稿自己做，避免叠两层）：`hl.layer_rule({ name = "ely-no-anim", match = { namespace = "^ely-.+$" }, no_anim = true })`。
  - namespace 正则是**整串匹配**：锁定版本 `src/desktop/rule/matchEngine/RegexMatchEngine.cpp` 的 `CRegexMatchEngine::match` 用 `re2::RE2::FullMatch`，所以正则必须覆盖整个名字（`^ely-` 匹配不到 `ely-bar`，要写 `^ely-.+$`）。本稿给 Hyprland 的正则只有上面两条，都按整串匹配写。
  - 写法来源：`hl.layer_rule` 与 `match.namespace` 见锁定版本 `example/hyprland.lua`；效果名 `blur`、`ignore_alpha`、`no_anim` 见 `src/config/lua/bindings/LuaBindingsConfigRules.cpp`。
- 面板一律加 `border.width.hairline` 的 `color.border` 描边，因为半透明面板叠在半透明窗口上时只靠阴影分不清边缘。
- 面板内卡片（媒体卡、日历、通知历史条目）不加阴影，用 `color.overlay` 底区分；只有离开面板浮在桌面上的东西才有阴影。

### 1.8 动效原则

| 令牌 | 值 | 用在 |
| --- | --- | --- |
| `motion.duration.fast` | 120 〔Ely〕 | 悬停、按下、开关拨动、行选中移动 |
| `motion.duration.base` | 200 〔Ely〕 | 气泡、OSD、工具提示的进出；顶栏小部件状态变化 |
| `motion.duration.slow` | 320 〔Ely〕 | 抽屉（控制中心、AI 面板）、启动器、会话菜单、锁屏输错抖动 |
| `motion.duration.handoff` | 600 〔ElyOS〕 | 开机到登录的交接、登录成功和解锁后的淡出 |
| `motion.duration.stagger` | 24 〔ElyOS〕 | 列表逐项入场的间隔（只用于前 7 项） |
| `motion.duration.caretBlink` | 530 〔ElyOS〕 | AI 流式回复末尾的光标闪烁半周期 |
| `motion.duration.osdHold` | 1500 〔ElyOS〕 | OSD 最后一次变化后停留多久 |
| `motion.duration.notificationTimeout` | 5000 〔ElyOS〕 | 通知未指定超时时气泡的停留时间 |
| `motion.duration.tooltipDelay` | 500 〔ElyOS〕 | 悬停多久出工具提示 |
| `motion.duration.errorHold` | 5000 〔ElyOS〕 | 临时错误提示（启动失败、切换失败、会话操作失败）停留多久 |
| `motion.duration.lockIdleFade` | 10000 〔ElyOS〕 | 锁屏无输入多久后隐去输入卡 |
| `motion.duration.bootLoop` | 2400 〔ElyOS〕 | 开机动画一个循环 |
| `motion.duration.wallpaperDrift` | 90000 〔ElyOS〕 | 壁纸光团漂移一个周期 |

| 令牌 | 曲线 | 用在 |
| --- | --- | --- |
| `motion.curve.decelerate` | ease-out-cubic 〔Ely〕 | 一切“进场” |
| `motion.curve.accelerate` | ease-in-cubic 〔ElyOS〕 | 一切“退场” |
| `motion.curve.standard` | ease-in-out-cubic 〔Ely〕 | 在屏幕内移动、交接、循环动画 |
| `motion.curve.emphasized` | 小幅回弹 〔ElyOS，近似 Ely 的 spring〕 | 只用于两处：Hyprland 窗口弹出、AI 入口被唤起时标志里的点 |

规则：

1. 进场用 `motion.curve.decelerate`，退场用 `motion.curve.accelerate`，退场时长取进场的同级或低一级（抽屉进 `motion.duration.slow`、出 `motion.duration.base`）。
2. 位移进场距离用 `motion.distance.slide`，缩放进场起点用 `motion.scale.enter`，二者不同时使用；轻推反馈（如输错时的抖动幅度）用 `motion.distance.nudge`。
3. 动画不阻塞输入：面板一开始进场就接收键盘，启动器打开即可打字。
4. 只动 `opacity`、`x/y`、`scale`，不动宽高，避免每帧重排。
5. 循环动画只有五处：开机动画、壁纸漂移、AI 等待首段（及面板关闭时仍在回复）的标志点脉动、AI 流式光标闪烁、加载指示。别处不出现循环动画。
6. Hyprland 窗口动画由令牌生成（写法见第 0 节“曲线”）：先为四条曲线各定义一个 `hl.curve`，名为 `ely-standard`、`ely-decelerate`、`ely-accelerate`、`ely-emphasized`；再设叶子：`windowsIn` = `motion.duration.base` + `motion.curve.emphasized`，`style = "popin 96%"`（96% 对应 `motion.scale.enter`）；`windowsOut` = `motion.duration.fast` + `motion.curve.accelerate`，`style = "popin 96%"`；`workspaces` = `motion.duration.slow` + `motion.curve.standard`，`style = "slide"`；`fade` = `motion.duration.fast` + `motion.curve.standard`；`border` = `motion.duration.base` + `motion.curve.standard`。外壳图层不由 Hyprland 做动画（1.7 的 `no_anim` 规则）。叶子名与 `style` 取值核对自锁定版本 `example/hyprland.lua` 和 `src/animation/AnimationManager.cpp`。

### 1.9 图标

外壳图标全部用 `font.family.icon` 的字形，尺寸 `size.icon.sm`（行内）、`size.icon.md`（顶栏、行首）、`size.icon.lg`（控制中心磁贴、OSD）、`size.icon.xl`（会话菜单）。应用图标从图标主题取（第 15 节），取不到时画一个 `radius.lg` 的 `color.overlay` 方块，中间写应用名首字（`font.size.lg`、`font.weight.medium`）。

本稿用到的字形名：`memory`（本地）、`cloud`（云端）、`wifi`、`wifi_off`、`signal_wifi_0_bar`、`network_wifi_1_bar`、`network_wifi_2_bar`、`network_wifi_3_bar`、`signal_wifi_4_bar`、`lan`、`volume_up`、`volume_down`、`volume_mute`、`volume_off`、`battery_0_bar` 至 `battery_full`、`battery_charging_full`、`bluetooth`、`bluetooth_disabled`、`brightness_medium`、`notifications`、`notifications_off`、`do_not_disturb_on`、`power_settings_new`、`lock`、`logout`、`restart_alt`、`search`、`arrow_forward`、`stop`、`send`、`content_copy`、`refresh`、`add_comment`、`close`、`play_arrow`、`pause`、`skip_next`、`skip_previous`、`chevron_left`、`chevron_right`、`keyboard_capslock`、`error`、`music_note`、`expand_more`、`check`。以上字形名已逐个核对锁定的 `material-symbols`（源码 google/material-design-icons@737e3324）里 `MaterialSymbolsRounded[FILL,GRAD,opsz,wght].codepoints`，全部存在；该字体没有 `signal_wifi_1_bar` 至 `signal_wifi_3_bar`，中间三档要用 `network_wifi_*`。

### 1.10 ElyOS 标志

原创图形〔ElyOS〕：**一个缺口朝右上的圆环，缺口里停着一个实心点。** 环代表系统，点代表 AI；点的颜色就是当前 AI 模式色。

几何（96 × 96 画布，角度从 3 点钟方向顺时针计，y 轴向下）：

- 圆环：圆心 (48, 48)，半径 40，描边宽 6，圆头端点；弧从 340° 顺时针画到 290°（缺口 290°–340°，宽 50°）。
- 点：圆心在 315° 方向、半径 40 处，即 (76.28, 19.72)，半径 6。
- 颜色：环用 `color.fg`。点在开机动画和登录界面里固定用 `color.ai.local`（登录前没有用户的 AI 设置，且要与 2.6 的交接帧一致）；在顶栏、启动器、AI 面板里随当前 AI 模式取 `color.ai.local` 或 `color.ai.cloud`，未配置 AI 时用 `color.fgSubtle`（`color.fgDisabled` 在顶栏底色上只有 2.2:1，不够图形的 3:1）。

缩放到 `size.mark.boot`、`size.mark.greeter`、`size.mark.bar` 时等比缩放，描边宽随之缩放，但在 `size.mark.bar` 下描边不小于 2。

T17 在 `boot/plymouth/` 里放标志的 SVG 源文件（本仓库原创，MIT）；T8、T16 在 QML 里用 `Shape` + `PathArc` 按上述几何直接画，不用位图。

## 2. 全局约定

### 2.1 模块、namespace 与 IPC

模块名固定为下表十个。layer-shell namespace 为 `ely-<模块名>`，IPC 目标名等于模块名，调用方式 `qs ipc call <模块名> <函数>`。IPC 只给进程外的调用方用（快捷键、会话菜单执行的命令、测试）；同一进程里模块之间读状态用下面“跨模块状态”的单例。下表只列面向用户的函数；测试用的读取函数由各实现任务自行登记，不在本稿约束内。

| 模块 | 函数 | 说明 |
| --- | --- | --- |
| background | `toggle()` | 暂停/继续壁纸漂移（截图测试可先暂停以得到确定的画面） |
| bar | `toggle()` | 隐藏/显示顶栏（隐藏时独占区一并取消） |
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

唯一的跨模块写入口是 `NotificationState.setDnd(on: bool)`：由 notifications 实现，控制中心的勿扰磁贴调用它（同进程，不经 IPC）。

**互斥**：control-center 和 ai-panel 同在右侧，各自监听对方的 `PanelState.*Open`：对方变为 `true` 时自己以退场动画关闭（同时对方开始进场）。launcher 和 session 打开时，其余面板保持原状但不接收键盘。

**多显示器**：background、bar 每块屏一个实例；其余面板只出现在当前聚焦的屏上；lock 每块屏一个锁屏表面，输入卡只在聚焦屏上。

### 2.2 全局快捷键

| 键 | 调用 |
| --- | --- |
| `SUPER + Space` | `qs ipc call launcher toggle` |
| `SUPER + A` | `qs ipc call ai-panel toggle` |
| `SUPER + N` | `qs ipc call control-center toggle` |
| `SUPER + SHIFT + N` | `qs ipc call notifications toggleDnd` |
| `SUPER + L` | `qs ipc call lock lock` |
| `SUPER + Escape` | `qs ipc call session toggle` |
| `CTRL + ALT + Delete` | `qs ipc call session open` |
| `XF86AudioRaiseVolume` / `XF86AudioLowerVolume` | `wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+` / `5%-`（OSD 自动出现） |
| `XF86AudioMute` | `wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle`（OSD 自动出现） |
| `XF86MonBrightnessUp` / `XF86MonBrightnessDown` | `brightnessctl set 5%+` / `5%-`，随后 `qs ipc call osd showBrightness` |

写法（Hyprland 0.57.2 Lua，核对自锁定版本 `example/hyprland.lua` 与 `src/keybinds/Resolver.cpp`）：普通键 `hl.bind("SUPER + Space", hl.dsp.exec_cmd("qs ipc call launcher toggle"))`；修饰键名用 `SUPER`、`SHIFT`、`CTRL`、`ALT`，以 ` + ` 连接。音量和亮度键加选项 `{ locked = true, repeating = true }`：`locked` 设置 `BIND_FLAG_LOCKED`，`repeating` 设置 `BIND_FLAG_REPEAT`（`src/config/lua/bindings/LuaBindingsToplevel.cpp`）；会话锁定时只执行带 `BIND_FLAG_LOCKED` 的绑定（`src/keybinds/Manager.cpp` 的 `isSessionLocked` 判断），所以这些键在锁屏时仍生效；按住连发由 T5 在虚拟机里验证，例如 `hl.bind("XF86AudioMute", hl.dsp.exec_cmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true, repeating = true })`。表外的窗口管理键位由 T5 自定，但不得占用本表的键。

### 2.3 启动器到 AI 的约定

- **前缀**：输入以半角 `?` 或全角 `？` 开头时进入“问 AI”模式：结果列表只剩一行“问 AI”，回车调用 `qs ipc call ai-panel ask '<去掉前缀和首尾空白后的文本>'`，启动器关闭。去掉前缀后为空则回车无效果。
- **不带前缀也能问**：任何非空输入，结果列表最后一行固定是“问 AI”行；选中它回车，或在任意行上按 `CTRL + Enter`，效果同上（发送的是完整输入）。
- 选全角也认，是因为中文输入法开着时打出的问号默认是全角。

### 2.4 本地/云端标识规则

- 当前模式 = AI 面板里当前选中的提供方的 `kind`（D5：`ely.desktop.ai.providers.<名>.kind`），由 `AiState.mode` 提供给其他模块；打开“只用本地”时只能选 `local`。
- 每条回复另有自己的去向标识：在发出请求的那一刻按实际请求的提供方确定，等待、流式输出、结束、出错期间一直显示，之后不随选择变化（第 11 节）。
- 标识组件 `ModeBadge`：胶囊（`radius.full`），高 20，左右内边距 `space.sm`，图标 `memory` 或 `cloud`（`size.icon.sm`）+ 文字 `common.ai.mode.local` 或 `common.ai.mode.cloud`（`font.size.sm`、`font.weight.medium`）；本地是 `color.ai.localSubtle` 底、`color.ai.local` 字，云端是 `color.ai.cloudSubtle` 底、`color.ai.cloud` 字。未配置任何提供方时显示 `common.ai.mode.none`，`color.sunken` 底、`color.fgSubtle` 字（7.0:1）。这个状态下入口仍可点（打开的面板说明如何配置），所以文字不用禁用色。
- 出现位置：顶栏 AI 入口、启动器“问 AI”行、AI 面板标题栏、AI 面板每条回复的底部（记录这一条实际用的模式，切换模式后旧回复的标识不变）。

### 2.5 共用控件

- **开关**：轨道 `size.control.switchWidth` × `size.control.switchHeight`，`radius.full`；关为 `color.active` 轨道、`color.fgSubtle` 圆钮，开为 `color.focus` 轨道、`color.fg` 圆钮；拨动 `motion.duration.fast` + `motion.curve.standard`。
- **滑块**：轨道高 `size.control.sliderTrack`、`color.sunken`；已填充段 `color.focus`；圆钮直径 `size.control.sliderThumb`、`color.fg`、`shadow.raised`。拖动时数值实时生效，不等松手。
- **输入框**：高 `size.auth.fieldHeight`（登录/锁屏）或 `size.launcher.inputHeight`（启动器）；`color.sunken` 底、`radius.md`、`border.width.hairline` 的 `color.borderStrong` 描边；聚焦时描边换成 `border.width.focus` 的 `color.focus`。
- **焦点环**：键盘焦点在任何可点元素上都画 `border.width.focus` 的 `color.focus` 外描边，外扩 `space.xxs`。鼠标点击不显示焦点环。
- **工具提示**：悬停 `motion.duration.tooltipDelay` 后出现，`color.tooltipBg` 底、`color.tooltipFg` 字、`font.size.sm`、`radius.md`、内边距 `space.xs` × `space.sm`，进出 `motion.duration.fast`。
- **加载指示**：直径 `size.icon.md` 的圆弧，描边 2，`color.fgSubtle`，每圈 `motion.duration.bootLoop` 匀速旋转，只在等待时出现。

### 2.6 开机 → 登录 → 桌面的连续性

1. **交接帧**（开机动画的最后一帧 = 登录界面的第一帧，逐项相同）：
   - 背景：整屏 `color.wallpaper.base`，没有其他图层。
   - 光晕：圆心在屏幕中心，直径 `size.boot.halo`，径向渐变中心色 `color.wallpaper.glowLocal`、边缘全透明，整体不透明度 `opacity.boot.haloMin`。
   - 圆环：标志的环（1.10 的几何），圆心在屏幕中心，直径 `size.mark.boot`，`color.fg`，不透明度 1。
   - 点：在 315°（缺口正中），直径 `size.boot.dot`，`color.ai.local`，不透明度 1。
   - 没有密码输入行，没有文字。
   - 尺寸与缩放（结果要求）：同一块显示器上，开机动画和登录界面首帧里光晕、圆环、点的**物理像素**尺寸和位置完全相同。唯一依据是这块显示器当前模式的物理像素高度 H：缩放系数 S = 2（H ≥ 1440）或 1（H < 1440）；两边最终的物理尺寸都等于令牌值 × S（例如圆环直径 = `size.mark.boot` × S，点直径 = `size.boot.dot` × S，光晕直径 = `size.boot.halo` × S），圆心都在这块显示器物理像素的正中。“这块显示器”指 Plymouth 的主显示器，登录界面在同一块显示器上画首帧。
2. **开机动画一侧**：
   - 已查证的事实（Plymouth 26.134.222 源码）：脚本里 `Window.GetWidth()` / `Window.GetHeight()` 返回 `ply_pixel_display_get_width/height`（`src/plugins/splash/script/script-lib-sprite.c` 的 `sprite_window_get_width/height`），即像素缓冲区的逻辑尺寸（`src/libply-splash-core/ply-pixel-buffer.c` 的 `logical_area`），等于物理尺寸除以 Plymouth 的设备缩放；绘制时再按设备缩放放大（同文件 `ply_pixel_buffer_adjust_area_for_device_scale`）。设备缩放默认按显示器 DPI 估算，结果为 1 或 2（`src/libply/ply-utils.c` 的 `get_device_scale`），可被环境变量 `PLYMOUTH_FORCE_SCALE` 或 plymouthd 配置文件里的 `[Daemon] DeviceScale` 覆盖（`src/main.c` 的 `load_settings`）。
   - 要求（缩放）：开机动画画到屏幕上的物理尺寸必须等于第 1 条的“令牌值 × S”，计入 Plymouth 已应用的设备缩放；不能把 `Window.GetHeight()` 当作物理高度。候选做法（未验证）：用 `[Daemon] DeviceScale=1` 把设备缩放固定为 1，此时 `Window.GetHeight()` 等于物理高度，脚本据此算 S 并选用 1x 或 `@2x` 图。具体做法由 T17 实现并验证。
   - 要求（交接帧上屏）：开机动画必须在显示器仍由 Plymouth 持有时切到交接帧，并且交接帧已经画到屏幕上，然后才执行保留画面的退出（`plymouth quit --retain-splash`）。不能依赖退出回调（`Plymouth.SetQuitFunction`）来画交接帧：审查指出保留画面的退出路径在执行退出回调之前已移除显示器。候选触发方式（未验证）：退出前执行 `plymouth update --status=ely-handoff`，脚本用 `Plymouth.SetUpdateStatusFunction` 收到这个字符串后停止循环并把三个精灵设成交接帧，调用方再等待至少两个刷新周期（脚本刷新默认每秒 50 次，`src/plugins/splash/script/plugin.c` 的 `FRAMES_PER_SECOND`）后执行 `plymouth quit --retain-splash`；或改用 `plymouth display-message` 与 `Plymouth.SetDisplayMessageFunction` 做同样的事。具体触发方式由 T17 实现并验证。
3. **交接时机**：交接帧上屏并执行 `plymouth quit --retain-splash` 之后，greetd 才启动登录用的 Hyprland；画面停在交接帧，直到登录界面画出首帧。系统默认的、不带 `--retain-splash` 的 Plymouth 退出不得早于它执行。systemd 单元的写法与顺序由 T17 在锁定的 NixOS 上实现。验收（T17）：逐帧截图无纯黑帧、无控制台文字；开机动画最后一帧与登录界面首帧的截图，在以显示器中心为圆心、直径 `size.boot.halo` × S 的区域内逐像素比对一致（容差由 T17 定并写进测试）。
4. **登录界面一侧**：首帧逐项等于交接帧（登录界面用 QML 自己画同样的光晕、环、点，不读 Plymouth 的图片）。登录用的 Hyprland 给这块显示器设缩放 S（同一规则，由 H 算出），QML 里令牌值是逻辑像素，乘以 S 即第 1 条的物理尺寸；按物理高度设缩放的具体写法由 T16 实现并验证。首帧之后才开始过渡到登录界面自己的状态（第 4 节“动效”）：标志移到输入卡上方并缩到 `size.mark.greeter`，光晕淡出到 0，壁纸光团从 0 淡入，均为 `motion.duration.handoff` + `motion.curve.standard`。整个过程没有一帧是纯黑，也没有控制台文字。
5. **登录 → 桌面**：按第 4 节“登录流程”，登录界面先淡出到 `color.wallpaper.base`，再启动用户会话；用户会话的 background 以 `color.wallpaper.base` 开始、光团从 0 淡入（第 6 节“动效”），看起来是登录卡消失、壁纸重新亮起。

### 2.7 日期与时间

- 所有界面（顶栏、登录、锁屏、通知历史、控制中心月历）的日期、星期、月份一律按 zh_CN 区域格式化，与系统或进程的 `LANG` 无关（登录界面以 greeter 用户运行，不能依赖其环境的区域设置）。
- 唯一写法：`Qt.locale("zh_CN").toString(<Date>, <格式串>)`，格式串取 `common.format.*` 的文案值。QML 的 `Locale.toString(Date, string)` 自 Qt 6.5 起提供，锁定的 `qt6.qtbase` 是 6.12.0。
- 禁止用 `Qt.formatDateTime` / `Qt.formatDate` / `Qt.formatTime` 传字符串格式。在锁定的 Qt 6.12.0 上用 `qml` 运行器实测（offscreen，`LANG=C.UTF-8`，日期 2026-12-07 周一 14:32）：
  - `Qt.formatDateTime(d, "M月d日 dddd ddd")` → `12月7日 Monday Mon`（英文，不可用）
  - `Qt.locale("zh_CN").toString(d, "M月d日 dddd ddd HH:mm")` → `12月7日 星期一 周一 14:32`
- 月历的星期行用 `Qt.locale("zh_CN").dayName(<0–6>, Locale.NarrowFormat)`（0 为周日）；月历标题用 `control.calendar.title` 填 `{year}`、`{month}` 两个数字。

## 3. 开机动画（Plymouth）

### 布局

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
- 密码输入（只在 initrd 需要解锁磁盘时出现）：标志下方 `space.xxxl` 处，一个锁图标 + 一行圆点（每输入一个字符多一个），没有文字。

**实现方式**：Plymouth `script` 插件（`ModuleName=script`），主题名 `ely`。文件（T17 放在 `boot/plymouth/`）：

| 文件 | 内容 | 产生方式 |
| --- | --- | --- |
| `ely.plymouth` | 主题描述，`[script] ImageDir`、`ScriptFile` | 手写 |
| `ely.script` | 动画脚本（见“动效”） | 手写，背景色和时长在构建时从令牌代入 |
| `ring.svg` → `ring.png`、`ring@2x.png` | 标志的圆环部分，`size.mark.boot` 与其 2 倍 | 原创 SVG，构建时用 `rsvg-convert` 渲染，颜色从令牌代入 |
| `dot.svg` → `dot.png`、`dot@2x.png` | 实心圆，直径 `size.boot.dot` | 同上，颜色 `color.ai.local` |
| `halo.svg` → `halo.png`、`halo@2x.png` | 径向渐变：中心 `color.wallpaper.glowLocal` 不透明到边缘全透明，直径 `size.boot.halo` | 同上 |
| `lock.svg` → `lock.png` | 原创锁形图标，24 px，`color.fgSubtle` | 同上 |
| `bullet.svg` → `bullet.png` | 直径 8 的实心圆，`color.fg` | 同上 |

脚本按 2.6 第 1 条的 S 选 1x 或 `@2x` 图；S 怎么在脚本里得到见 2.6 第 2 条（不能直接把 `Window.GetHeight()` 当物理高度）。整套没有文字，因此 initrd 里不需要中文字体。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常启动 | 进场后进入循环，直到 Plymouth 退出 |
| 需要磁盘密码 | 动画继续；标志下方出现锁图标和圆点行；输错时圆点行清空并左右抖动一次 |
| 显示消息（`Plymouth.SetDisplayMessageFunction`） | 不显示任何文字（避免出现英文和控制台风格文字）；若 T17 用它做交接触发，只认交接字符串 |
| 关机/重启（`Plymouth.GetMode()` 为 `shutdown` 或 `reboot`） | 同一画面，但点不沿环运动，只做光晕呼吸，表示“正在结束” |
| 主题加载失败 | 本稿不为它设计呈现；T17 的测试断言主题名为 `ely`，加载失败会让该测试失败 |

### 动效

所有时间由脚本里的帧计数换算（脚本刷新函数默认每秒调用 50 次，Plymouth 26.134.222 `src/plugins/splash/script/plugin.c` 的 `FRAMES_PER_SECOND`）。

1. **进场**（0 → `motion.duration.handoff`）：光晕不透明度 0 → `opacity.boot.haloMin`，圆环 0 → 1，曲线 `motion.curve.decelerate`；点在进场末尾出现在 315° 位置（缺口正中）。
2. **循环**（周期 `motion.duration.bootLoop`）：点从缺口出发沿圆环顺时针绕一圈回到缺口，角度随时间按 `motion.curve.standard` 变化（慢起、快过底部、慢回缺口）；光晕不透明度在 `opacity.boot.haloMin` 与 `opacity.boot.haloMax` 之间按正弦呼吸，同一周期，相位让点经过缺口时光晕最亮。
3. **交接**：收到 2.6 第 2 条的交接触发后停止循环，不做过渡，三个精灵直接设成交接帧（点回到 315°、光晕 `opacity.boot.haloMin`、圆环不透明度 1），之后画面不再变化，直到保留画面的退出。

脚本里的三次贝塞尔用 `motion.curve.standard` 的四个数在构建时代入，按牛顿迭代求 t，写成一个 `fun ease(x)`。

### 操作

- 只有输入磁盘密码时接受键盘：字符输入、`Backspace` 删一个、`Enter` 提交。
- `Esc`：本主题不处理；Plymouth 守护进程自身对 Esc 的处理（`src/main.c` 的 `on_escape_pressed`）不改。
- 无鼠标操作。

### 借鉴与原创

- 借鉴：caelestia 的 README 不涉及开机动画，无借鉴。
- 原创：标志（环 + 点）是 ElyOS 自己的图形；“点绕环一周回到缺口”表示系统正在把 AI 装进来；背景色、标志位置与登录界面首帧完全一致，开机到登录看起来是一个连续镜头（2.6）。

## 4. 登录界面（greeter）

### 布局

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                       ◜‾‾◝●                              │ 标志 size.mark.greeter
│                                                          │
│                       14:32                              │ font.size.hero, light
│                   12月7日 星期一                          │ font.size.lg, color.fgMuted
│                                                          │
│              ┌──────────────────────────┐                │
│              │        ( 头像 )           │                │ 输入卡，宽 size.auth.fieldWidth
│         ‹    │        用户名            │    ›           │   + 2×space.xl，radius.xxl
│              │  ┌────────────────────┐  │                │
│              │  │ ••••••        [→]  │  │                │ 密码框 + 提交按钮
│              │  └────────────────────┘  │                │
│              │   错误/大写锁定提示       │                │
│              └──────────────────────────┘                │
│                                                          │
│                                                [⟲] [⏻]   │ 重启、关机，右下角
└──────────────────────────────────────────────────────────┘
背景：壁纸（第 6 节同一组件）
```

- 竖直方向：标志、时钟、日期、输入卡组成一列，整列在屏幕中线上方 1/8 处居中（视觉重心偏上）。时钟与日期间距 `space.xs`，日期与输入卡间距 `space.xxxl`，标志与时钟间距 `space.xl`。
- 输入卡：`color.surface` × `opacity.layer.panel` 底、`radius.xxl`、内边距 `space.xl`、`shadow.modal`。头像直径 `size.auth.avatar`，圆形；用户没有 `~/.face` 时画 `color.overlay` 圆加用户名首字（`font.size.xl`）。用户名 `font.size.lg`、`font.weight.medium`，与头像间距 `space.sm`。
- 密码框宽 `size.auth.fieldWidth`、高 `size.auth.fieldHeight`，右端内嵌提交按钮（`arrow_forward`，`size.icon.md`，`color.accent` 圆形底）。占位文字 `greeter.password.placeholder`。
- 提示行在密码框下 `space.sm`，`font.size.sm`：错误用 `color.danger`，大写锁定用 `color.warning` + `keyboard_capslock` 图标。
- 多于一个可登录用户时，输入卡左右两侧 `space.lg` 处出现 `chevron_left` / `chevron_right` 按钮；只有一个时不显示。默认选上次登录的用户。
- 右下角距屏幕边 `space.xl`：重启、关机两个圆形图标按钮（`restart_alt`、`power_settings_new`，直径 `size.control.height` + `space.sm`）。
- 不显示会话选择（只有 Hyprland 一个会话）。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 交接中 | 首帧是 2.6 的交接帧，随后按 2.6 第 4 条过渡；过渡期间已可打字 |
| 加载用户 | 输入卡位置显示加载指示，不显示输入框 |
| 正常 | 如布局 |
| 验证中 | 密码框只读、`opacity.disabled`；提交按钮变成加载指示；提示行 `greeter.verifying`（`color.fgSubtle`）。进入与退出见下面“登录流程” |
| 密码错误 | 清空密码框并保持焦点，输入卡抖动；提示行 `greeter.error.auth_failed`。何时可再提交见下面“登录流程” |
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
| 连不上 | 与 greetd 无法建立或保持连接 | 不显示 | 否 | 错误条 `greeter.error.greetd_unavailable` |

要求：

1. **每个等待状态都有出口。** “验证中”“要求回应”之后的等待、“淡出中”“启动会话”都必须在下列情况退出等待，不得停留：
   - 认证失败 → 回到“可提交”：密码框清空，输入卡抖动，提示行 `greeter.error.auth_failed`。
   - 会话启动失败 → 若界面已淡出，先以 `motion.duration.base` + `motion.curve.decelerate` 淡回；然后回到“可提交”，提示行 `greeter.error.session_failed`（`{detail}` 填能取得的失败描述，取不到时为空字符串）。
   - 与 greetd 的连接失败（启动时连不上，或提交时才发现连不上）或中途断开 → 若界面已淡出先淡回；然后进入“连不上”。连接恢复后回到“可提交”；是否自动重连、怎样重连由 T16 定。
   - 长时间无响应（“验证中”或“启动会话”超过超时仍无结果）→ 按会话启动失败处理，提示行 `greeter.error.session_failed`（`{detail}` 为空字符串）。超时时长由 T16 定并写进测试，本稿不设令牌（合适的时长取决于 PAM 的失败延迟配置）。
2. **界面状态与实际认证状态一致。**
   - 后台仍有进行中的认证时，界面不得处于“可提交”；只有确认上一次认证已结束（成功、失败或已取消）后才开放提交。
   - 不得清空用户正在输入的内容后又继续旧的认证；“要求回应”状态下用户输入的内容只交给当前这次认证。
   - 认证在后台被自动重建时（例如 greetd 返回“a session is already being configured”的情形），界面保持“验证中”，不经过“可提交”，也不清空密码框。
   - 因超时退出等待时，先确保旧的认证已取消，再开放提交。
3. **只输一次密码。** 用户在“可提交”状态输入并提交的密码，就是这次认证第一次要求的密码，不需要再输入一次。认证过程中不要求回应的消息（含可恢复的错误消息）不改变界面状态，原文只写日志，不上屏（没有对应文案 key）。
4. **淡出在启动会话之前完成。** 淡出（`motion.duration.handoff` + `motion.curve.accelerate`，整个界面淡到 `color.wallpaper.base`）结束后才请求启动用户会话。依据：Quickshell 0.3.2 `Greetd` 文档（https://quickshell.org/docs/v0.3.2/types/Quickshell.Services.Greetd/Greetd/）写明 “Performing animations and such should be done before calling launch”。会话启动成功后登录界面不再绘制，衔接见 2.6 第 5 条。

T16 必须以测试覆盖的场景：

- 输错密码：读到 `greeter.error.auth_failed`，之后输对能登录。
- 连接失败（greetd 套接字连不上）：进入“连不上”，不停在“验证中”。
- 认证中途断开：退出“验证中”，进入“连不上”。
- 启动会话失败后再次登录成功。
- 认证在后台被自动重建（greetd 返回“a session is already being configured”）：界面始终是“验证中”，结束后状态正确。
- 长时间无响应：超时后退出等待，旧认证已取消，可再次提交。

给 T16 的线索（读 quickshell v0.3.2 源码与审查意见所得，未验证，不作为设计依据）：

- `authFailure`、`error` 信号发出时，`Greetd.state` 可能还没变为 `Inactive`。
- `authMessage` 且 `error` 为真的消息是可恢复的，库会自动应答，认证继续。
- 收到 “a session is already being configured” 时，库会先取消再重建会话，中间会出现一次 `Inactive`，所以不能把每次进入 `Inactive` 都当成认证结束。
- 审查指出：0.3.2 没有把套接字的 `errorOccurred` 接到出错处理，QML 的 `Greetd.available` 是常量；`GREETD_SOCK` 非空但连不上时，`createSession()` 可能不发请求、状态也不变。所以“连不上”不能只靠 `available` 或状态变化判断，超时是兜底出口之一。

### 动效

- 交接（2.6）：从交接帧开始，标志位移和缩放 `motion.duration.handoff` + `motion.curve.standard`；光晕不透明度 `opacity.boot.haloMin` → 0、壁纸光团不透明度 0 → 目标值，同时长同曲线；时钟、日期、输入卡在标志移动后半程（延迟 `motion.duration.slow`）依次以 `motion.duration.stagger` 间隔从下方 `motion.distance.slide` 处淡入上移，单项 `motion.duration.slow` + `motion.curve.decelerate`。
- 切换用户：输入卡内容向被点方向反侧滑出 `motion.distance.slide` 并淡出（`motion.duration.base` + `motion.curve.accelerate`），新用户从另一侧滑入（`motion.duration.base` + `motion.curve.decelerate`）。
- 输错抖动：输入卡水平位移 0 → +`motion.distance.nudge` → −`motion.distance.nudge` → 0，往返两次，总时长 `motion.duration.slow`，`motion.curve.standard`。
- 提示行出现：`motion.duration.base` 淡入。
- 时钟每分钟跳变不做动画。

### 操作

| 输入 | 行为 |
| --- | --- |
| 任意字符 | 直接输入到密码框（打开即聚焦） |
| `Enter` / 点提交按钮 | 提交 |
| `Esc` | 清空密码框 |
| `Left` / `Right`（密码框为空时）、点左右箭头 | 切换用户 |
| `Tab` / `SHIFT + Tab` | 在密码框、用户切换按钮、重启、关机之间移动焦点 |
| 点重启 / 关机 | 直接执行 `systemctl reboot` / `systemctl poweroff`（登录前没有未保存的工作，不确认） |

### 借鉴与原创

- 借鉴：caelestia 的 README 不含登录界面。借用的只是它“锁屏是 Shell 自己的模块、和桌面同一套视觉”的思路，延伸到登录界面：登录界面复用 Shell 的 Theme、Strings 和壁纸组件。
- 原创：开机标志在登录界面上方“落位”的交接动画；把用户切换做成左右翻页而不是列表；视觉重心偏上的单列布局。

## 5. 锁屏（lock）

### 布局

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                         14:32                            │ font.size.hero, light
│                     12月7日 星期一                         │
│                                                          │
│                                                          │
│                                                          │
│                                                          │
│                   ┌──────────────────┐                   │
│                   │ (头像) 用户名     │                   │ 输入卡，底部
│                   │ ┌──────────────┐ │                   │
│                   │ │ ••••     [→] │ │                   │
│                   │ └──────────────┘ │                   │
│                   │   提示行          │                   │
│                   └──────────────────┘                   │
│  [🔔 3]                                                  │ 未读通知数（有才显示）
└──────────────────────────────────────────────────────────┘
背景：壁纸 + color.scrim × opacity.layer.lockScrim
```

- 用 ext-session-lock 协议（Quickshell `WlSessionLock`），每块屏一个表面；每个表面都画壁纸组件 + 遮罩、时钟和日期；输入卡只在聚焦屏上。
- 时钟和日期在上部，时钟顶边距屏幕顶 1/6 屏高。
- 输入卡在下部，底边距屏幕底 `space.xxxl` × 2。和登录卡的区别：头像（直径 `size.auth.avatar` 的 3/4，即 48）与用户名横排，卡片更矮，宽 `size.auth.fieldWidth` + 2 × `space.lg`，内边距 `space.lg`，`radius.xxl`，`shadow.modal`。
- 左下角距屏幕边 `space.xl`：`NotificationState.unreadCount`（2.1）大于 0 时显示 `notifications` 图标 + 该数量（`font.size.sm`、`color.fgMuted`），不显示通知内容；为 0 时不显示。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 如布局，密码框已聚焦 |
| 验证中 | 同登录界面：密码框只读、`opacity.disabled`，提示行 `lock.verifying` |
| 密码错误 | 清空、抖动，提示行 `lock.error.auth_failed`；锁仍在，键盘输入不会到达任何窗口或全局快捷键（音量、亮度键除外） |
| 尝试过多（PAM 拒绝） | 提示行 `lock.error.too_many`；密码框保持可输入，由 PAM 决定何时再放行 |
| PAM 不可用 | 输入卡换成错误条：`color.dangerSubtle` 底，`lock.error.pam_unavailable`，`{detail}` 为 PAM 返回的消息；锁不解除 |
| 大写锁定 | 提示行 `lock.caps_lock` |
| 空闲自动锁定 | 与手动锁定完全相同 |
| 解锁成功 | 输入卡、时钟、遮罩在 `motion.duration.handoff` 内淡出，然后释放锁 |

### 动效

- 入场：遮罩从 0 到 `opacity.layer.lockScrim`、时钟从上方 `motion.distance.slide` 处落下、输入卡从下方 `motion.distance.slide` 处升起，均 `motion.duration.slow` + `motion.curve.decelerate`。
- 鼠标或键盘有输入后，输入卡不动；无输入 `motion.duration.lockIdleFade` 后输入卡淡出到 0（时钟保留），再有输入时 `motion.duration.base` 淡回。
- 输错抖动、提示行出现同登录界面。
- 解锁：`motion.duration.handoff` + `motion.curve.accelerate` 淡出。

### 操作

| 输入 | 行为 |
| --- | --- |
| 任意字符 | 输入密码（输入卡已淡出时先淡回，这次按键不丢） |
| `Enter` / 点提交 | 提交 |
| `Esc` | 清空密码框 |
| 鼠标移动 | 唤回输入卡 |
| 音量键、亮度键 | 照常生效（2.2 里这些键带 `locked = true`） |

锁屏上没有关机、注销按钮：避免不知道密码的人结束别人的会话。

### 借鉴与原创

- 借鉴：caelestia 的配置项里锁屏是 Shell 的一个模块（`lock`），与桌面同一套视觉。ElyOS 同样把锁屏做成 Shell 模块并复用壁纸组件。其 README 示例配置的 `lock` 段有 `hideNotifs`（锁屏隐藏通知）和 `enableSessionControls`（锁屏上的会话控制）两个开关；ElyOS 取前者的思路但固定为“只显示数量”，不在锁屏上放会话控制。
- 原创：上时钟、下输入卡的上下分离布局；无操作时输入卡自动隐去只留时钟；只显示未读数不显示内容的隐私处理。

## 6. 壁纸（background）

### 布局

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

### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 两团光漂移 |
| 暂停（`background toggle` 或有全屏窗口覆盖时） | 光团停在当前位置；全屏窗口覆盖时暂停是为了省 GPU，窗口离开全屏后继续 |
| 着色器加载失败 | 第 4 层不显示，其余照常；错误写入 Quickshell 日志（不吞错，但壁纸不因此变成纯色） |
| 在登录界面、锁屏中复用 | 同一组件；锁屏时光团暂停 |

### 动效

- 漂移：光团 A 的中心沿一个小椭圆轨迹（横向振幅 6% 宽、纵向 4% 高）运动，周期 `motion.duration.wallpaperDrift`；光团 B 同轨迹但相位相反、半径各乘 0.8。用正弦驱动，匀速循环，不用缓动曲线。
- 首次出现：光团不透明度从 0 到目标值，`motion.duration.handoff` + `motion.curve.standard`（与 2.6 的交接一致）。
- 细环和颗粒不动。

### 操作

无。壁纸层不接收鼠标和键盘。`qs ipc call background toggle` 暂停/继续漂移。

### 借鉴与原创

- 借鉴：caelestia 的配置把壁纸放在 `background` 模块里，由 Shell 自己管理，还带桌面时钟。ElyOS 同样由 Shell 的 background 模块负责壁纸；不放桌面时钟（时钟在顶栏）。caelestia 用外部图片并可按图片取色，ElyOS 不用图片。
- 原创：壁纸完全由代码生成，两团光就是 AI 的两种模式色，细环呼应标志；颜色全部来自令牌，换令牌即换壁纸。

## 7. 顶栏（bar）

### 布局

高 `size.bar.height`，贴屏幕顶边，横跨全宽，独占区等于高度。底色 `color.bg` × `opacity.layer.bar`，底边 `border.width.hairline` 的 `color.border`。左右内边距 `space.sm`，元素间距 `space.sm`。

```
┌───────────────────────────────────────────────────────────────────────────────┐
│ [◜◝● 本地] ● ━━ ● ●   Firefox — 新标签页        14:32 周一        [≋ 🔊 🔋] [⏻] │
└───────────────────────────────────────────────────────────────────────────────┘
  └AI 入口┘ └工作区┘    └窗口标题┘                 └时钟┘           └状态区┘ └会话┘
```

左区（左对齐）：

1. **AI 入口**：胶囊按钮（`radius.full`，高 `size.bar.height` − 2 × `space.xs`）。内容：标志（`size.mark.bar`，点为当前模式色）+ `ModeBadge` 的文字部分（不另加底色，文字用模式色）。悬停底色 `color.hover`。这是顶栏第一个元素：ElyOS 的“开始按钮”就是 AI。
2. **工作区指示**：每个存在的工作区一个点，直径 `size.bar.workspaceDot`，间距 `space.xs`；有窗口的点 `color.fgMuted`，空的 `color.fgDisabled`；当前工作区变成宽 `size.bar.workspaceActive` 的胶囊，`color.fg`。
3. **窗口标题**：当前聚焦窗口的标题，`font.size.md`、`color.fgMuted`，最大宽 `size.bar.titleMaxWidth`，超出部分末尾省略。

中区（绝对居中于屏幕，不受左右区宽度影响）：

4. **时钟**：时间 + 空格 + 星期简写（格式串取 `common.format.time` 和 `common.format.weekday_short`，按 2.7 格式化），`font.size.md`、`font.weight.medium`、`color.fg`、等宽数字。

右区（右对齐）：

5. **状态区**：一个胶囊按钮，内含网络、勿扰（仅开启时）、音量、电量（仅有电池时）图标，`size.icon.md`，`color.fg`，图标间距 `space.xs`。这是控制中心入口。
6. **会话按钮**：`power_settings_new` 图标按钮，打开会话菜单。

图标选择：网络按信号强度 0–4 档依次为 `signal_wifi_0_bar`、`network_wifi_1_bar`、`network_wifi_2_bar`、`network_wifi_3_bar`、`signal_wifi_4_bar`/ `lan`（有线）/ `wifi_off`（无连接）；音量 `volume_off`（静音）/ `volume_mute`（0）/ `volume_down`（≤50%）/ `volume_up`；电量 `battery_0_bar`–`battery_full`（按 1/7 分档）/ `battery_charging_full`；勿扰 `notifications_off`。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 无聚焦窗口 | 标题处显示 `bar.window.empty`（`color.fgSubtle`） |
| 无电池 | 电量图标不显示（不占位） |
| 无网络设备 / 断开 | `wifi_off`，`color.fgSubtle` |
| 音频服务未就绪 | 音量图标 `volume_off`，`opacity.disabled` |
| 勿扰开启 | 状态区多一个 `notifications_off` |
| 未配置 AI 提供方（`AiState.mode` 为 `"none"`） | AI 入口仍可点；点和文字 `common.ai.mode.none` 都用 `color.fgSubtle`（在顶栏底色上 6.6:1） |
| AI 正在回复（`AiState.busy` 且 `PanelState.aiPanelOpen` 为假） | AI 入口的点做脉动：缩放 1 → 1.3 → 1，周期 `motion.duration.bootLoop`；点色为 `AiState.mode` 的模式色，回复进行中它不会变 |
| AI 回复出错（`AiState.unseenError`） | AI 入口的点变成 `color.danger`，直到下次打开 AI 面板 |
| 对应面板已打开 | 该按钮保持 `color.active` 底 |
| 电量 ≤ 10% 且未充电 | 电量图标 `color.danger` |

### 动效

- 顶栏随会话出现：从上方 `size.bar.height` 处滑入，`motion.duration.slow` + `motion.curve.decelerate`；`bar toggle` 隐藏/显示同此动画反向。
- 工作区切换：活动胶囊的位置和宽度用 `motion.duration.base` + `motion.curve.standard` 从旧点移到新点（这里允许动宽度：它不触发其他元素重排，因为点的槽位固定宽 `size.bar.workspaceActive`）。
- 窗口标题变化：旧标题淡出、新标题淡入，`motion.duration.fast`。
- 图标切换：交叉淡变 `motion.duration.fast`。
- AI 模式切换：点的颜色在 `motion.duration.base` 内过渡，同时点按 `motion.curve.emphasized` 做一次 1 → 1.3 → 1 的弹跳。
- 悬停：底色 `motion.duration.fast`。

### 操作

| 位置 | 鼠标 | 键盘 |
| --- | --- | --- |
| AI 入口 | 左键：`ai-panel toggle` | `SUPER + A` |
| 工作区点 | 左键：切到该工作区；在工作区区域滚轮：切到上/下一个工作区 | Hyprland 工作区键 |
| 窗口标题 | 悬停：工具提示显示完整标题 | — |
| 时钟 | 左键：`control-center toggle`；悬停：工具提示显示完整日期（`common.format.date_long`） | — |
| 状态区 | 左键：`control-center toggle`；在音量图标上滚轮：音量 ±5%（触发 OSD） | `SUPER + N` |
| 会话按钮 | 左键：`session toggle` | `SUPER + Escape` |

各按钮悬停时显示工具提示：`bar.ai.tooltip`、`bar.control_center.tooltip`、`bar.session.tooltip`、`bar.workspace.tooltip`，状态区按项显示 `bar.network.*`、`bar.volume.*`、`bar.battery.*`、`bar.dnd.tooltip`（鼠标在哪个图标上显示哪个）。顶栏本身不接收键盘焦点。

### 借鉴与原创

- 借鉴：caelestia 的顶栏常驻（`persistent`），在工作区区域滚轮切工作区、在音量图标上滚轮调音量（其配置项里的 scroll 动作）。ElyOS 保留这两个滚轮手势和常驻顶栏。
- 不借鉴：caelestia 的状态图标悬停弹出小窗（popout）。ElyOS 悬停只出工具提示，所有详细内容集中在点击打开的控制中心，减少误触。
- 原创：横向顶栏，AI 入口放在最左（开始按钮的位置）且始终显示本地/云端；工作区用点和胶囊；状态区整体是一个按钮。

## 8. 启动器（launcher）

### 布局

宽 `size.launcher.width`，水平居中；顶边在屏高 × `size.launcher.topRatio` 处（列表向下生长，输入框位置固定不跳）。全屏 `color.scrim` × `opacity.layer.dim` 遮罩在其下。卡片 `color.surface` × `opacity.layer.panel`、`radius.xxl`、`shadow.modal`、`border.width.hairline` 的 `color.border` 描边，内边距 `space.sm`。

```
┌──────────────────────────────────────────────────────────────┐
│ 🔍  firef▏                                                    │ 输入框，高 size.launcher.inputHeight
├──────────────────────────────────────────────────────────────┤
│ ▌[图] Firefox                        网页浏览器               │ ← 选中行：color.active 底
│  [图] Firefox 隐私窗口                                          │
│  ...（最多 size.launcher.maxRows 行，含“问 AI”行）              │
│  [◜◝●] 问 AI：“firef”                          [本地]          │ ← 问 AI 行，固定最后
├──────────────────────────────────────────────────────────────┤
│ Enter 打开 · Ctrl+Enter 问 AI · 输入 ? 直接问 AI · Esc 关闭      │ 提示行
└──────────────────────────────────────────────────────────────┘
```

- 输入框：`search` 图标 + 文本，`font.size.lg`，占位文字 `launcher.search.placeholder`。输入框这里不加描边和底色，与卡片融为一体，下方一条 `color.border` 分隔线。
- 结果行：高 `size.launcher.rowHeight`，`radius.md`，左内边距 `space.md`；应用图标 `size.icon.xl`；应用名 `font.size.md`、`color.fg`；右侧说明（desktop 文件的 `GenericName` 或 `Comment`）`font.size.sm`、`color.fgSubtle`。选中行 `color.active` 底，左边缘一条 3 px 宽、`radius.full` 的 `color.focus` 竖条。
- 列表最多 `size.launcher.maxRows` 行（含“问 AI”行），超出部分滚动。
- **“问 AI”行**：输入非空时固定在列表最后（前缀模式下是唯一一行）。图标位置画标志（点为当前模式色）；标题 `launcher.ask_ai`（`{query}` 为将发送的文本，超长省略）；右侧一个 `ModeBadge`。这是启动器里通向 AI 面板的入口。
- 提示行：`font.size.xs`、`color.fgSubtle`，内容为 `launcher.hint.open`、`launcher.hint.ask_ai`、`launcher.hint.prefix`、`launcher.hint.close` 用 `·` 连接；前缀模式下只显示 `launcher.hint.ask_ai_prefix_mode` 和 `launcher.hint.close`。

匹配与排序：对应用名、`GenericName`、`Keywords`、可执行名做不区分大小写的子串匹配；名称前缀匹配排在前，其余按名称 `localeCompare`（zh_CN）。空输入时显示全部应用按同一规则排序。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 空输入 | 全部应用列表；不显示“问 AI”行 |
| 有匹配 | 匹配的应用 + 最后的“问 AI”行；默认选中第一行 |
| 无匹配 | 列表区显示一行 `launcher.empty`（`color.fgSubtle`，居中）+ “问 AI”行，默认选中“问 AI”行 |
| 前缀模式（`?` / `？`） | 只有“问 AI”行，已选中；前缀后为空时该行 `opacity.disabled` 且回车无效果 |
| 系统里没有任何应用 | 列表区显示 `launcher.no_apps` |
| AI 未配置 | “问 AI”行仍显示但 `opacity.disabled`，标题换为 `launcher.ai_unavailable`，回车无效果 |
| 启动失败 | 启动器不关；卡片底部提示行位置换成 `color.danger` 的 `launcher.error.launch_failed`（`{app}` 为应用名），`motion.duration.errorHold` 后恢复 |

### 动效

- 打开：遮罩 0 → `opacity.layer.dim`；卡片从 `motion.scale.enter` 放大到 1 并淡入，`motion.duration.slow` + `motion.curve.decelerate`，缩放原点在卡片上边中点。打开即可输入。
- 关闭：反向，`motion.duration.base` + `motion.curve.accelerate`。
- 结果首次出现：前 7 行以 `motion.duration.stagger` 间隔从上方 `motion.distance.nudge` 处淡入，单行 `motion.duration.base`。之后随输入变化不再逐行入场，直接替换。
- 选中行移动：`color.active` 底块和竖条从旧行滑到新行，`motion.duration.fast` + `motion.curve.standard`。
- 进入前缀模式：其他行在 `motion.duration.fast` 内淡出，“问 AI”行移到第一行位置。

### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + Space` | 打开/关闭 |
| 打字 | 过滤；以 `?` / `？` 开头进入前缀模式 |
| `Up` / `Down`、`CTRL + P` / `CTRL + N` | 移动选中行（到头不循环） |
| `Enter` | 启动选中应用并关闭启动器；选中“问 AI”行时调用 `ai-panel ask` 并关闭 |
| `CTRL + Enter` | 不论选中哪行，把完整输入发给 `ai-panel ask` 并关闭 |
| `Esc` | 关闭（不论输入是否为空；与提示行 `launcher.hint.close` 一致） |
| 鼠标悬停 | 选中该行 |
| 单击行 | 等同 `Enter` |
| 点卡片外（遮罩） | 关闭 |

### 借鉴与原创

- 借鉴：caelestia 启动器一次最多显示 7 项（`maxShown: 7`），并用输入前缀（`>` 动作、`@` 特殊）切换到非应用功能。ElyOS 同样最多 7 行，并用前缀 `?` 切换到 AI。
- 不借鉴：caelestia 的 `>` 动作（换壁纸、配色、计算器、关机等），本次不做。
- 原创：不带前缀时“问 AI”也始终在列表末尾，搜不到应用时自动选中它——没用过 AI 的人也会顺手问一次；`CTRL + Enter` 直接问；全角问号也认；行里带本地/云端标识。

## 9. 通知（notifications）

### 布局

**气泡**：贴屏幕右上，右边距 `space.sm`，顶边在顶栏下 `space.sm`。宽 `size.notification.width`。最多同时显示 `size.notification.maxVisible` 个，新的在最上，间距 `space.sm`；更多时最下方显示一个小胶囊 `notifications.more`（`{count}` 为未显示的数量）。

```
┌──────────────────────────────────────┐
│ [图] 应用名 · 刚刚                [×] │  头部：size.icon.sm 应用图标，font.size.xs，color.fgSubtle
│ ┌────┐ 标题（font.weight.medium）     │
│ │ 图 │ 正文最多 3 行，font.size.md，   │  图：size.notification.image，radius.lg（有才显示）
│ └────┘ color.fgMuted …               │
│ [ 动作 1 ] [ 动作 2 ]                 │  有动作时显示，次按钮样式
└──────────────────────────────────────┘
```

- 气泡 `color.surface` × `opacity.layer.panel`、`radius.xl`、`shadow.floating`、`border.width.hairline` 的 `color.border` 描边、内边距 `space.md`。
- 关闭按钮（`close`）只在悬停时显示。
- 紧急通知（urgency = critical）：描边换成 `border.width.focus` 的 `color.danger`，不自动消失。

**历史**：一个可复用组件（T10 实现，T12 嵌进控制中心底部），不单独成窗。

```
 通知                               [清除全部]
 ┌────────────────────────────────────────┐
 │ [图] 应用名 · 5 分钟前             [×] │  条目：color.overlay 底，radius.lg，
 │ 标题                                    │  内边距 space.sm，正文最多 2 行
 │ 正文…                                   │
 └────────────────────────────────────────┘
 （按时间倒序；同一应用连续多条不合并）
```

- 标题行：`notifications.history.title`（`font.weight.semibold`、`font.size.md`）+ 右侧文字按钮 `notifications.clear_all`。
- 时间：`notifications.time.just_now`（1 分钟内）、`notifications.time.minutes_ago`、`notifications.time.hours_ago`（今天内）、`notifications.time.yesterday`，更早用 `common.format.date_short`。
- 历史只保存在内存里，注销后清空；上限 100 条，超出丢最旧的。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 普通通知 | 气泡显示 `expire_timeout`，未指定或为 −1 时 `motion.duration.notificationTimeout`；悬停时暂停计时 |
| 紧急通知 | 不自动消失；勿扰开启时也弹出 |
| 勿扰开启 | 普通和低优先级通知不弹气泡，只进历史；顶栏状态区显示 `notifications_off` |
| 无应用名 | 头部显示 `notifications.app.unknown` |
| 无图标 | 头部不显示图标（不占位） |
| 带图片 | 显示在左侧，裁成正方形 |
| 正文含链接/标记 | 只渲染纯文本（声明的能力里不含 body-markup） |
| 历史为空 | 历史区显示 `notifications_off` 图标 + `notifications.empty`（`color.fgSubtle`，居中），“清除全部”隐藏 |
| 通知服务名已被占用（另有通知守护进程） | 模块写错误日志并在历史区顶部显示错误条 `notifications.error.service_taken` |

### 动效

- 气泡进场：从右侧 `motion.distance.slide` 处滑入并淡入，`motion.duration.base` + `motion.curve.decelerate`；下面已有的气泡下移让位，`motion.duration.base` + `motion.curve.standard`。
- 气泡退场（超时、点击、关闭）：向右滑出 `motion.distance.slide` 并淡出，`motion.duration.base` + `motion.curve.accelerate`；下方气泡上移补位。
- 拖动关闭：拖动时气泡跟手横移，不透明度随距离线性降低；松手时超过 `motion.distance.dismiss` 就继续滑出关闭，否则 `motion.duration.base` 弹回。
- 历史条目删除：高度收起 + 淡出，`motion.duration.base`。清除全部：条目以 `motion.duration.stagger` 间隔依次淡出（最多前 7 条有间隔，其余同时）。

### 操作

| 输入 | 行为 |
| --- | --- |
| 单击气泡正文 | 触发 `default` 动作（若有）并关闭气泡，通知仍在历史里 |
| 单击动作按钮 | 触发该动作并关闭 |
| 悬停气泡 | 暂停超时，显示关闭按钮 |
| 点关闭 / 中键单击 | 关闭气泡（仍在历史） |
| 向右拖动超过 `motion.distance.dismiss` | 关闭气泡 |
| 历史条目上点关闭 | 从历史删除 |
| 历史“清除全部” | `notifications clearAll` |
| `SUPER + SHIFT + N` | 切换勿扰 |

气泡不接收键盘焦点（不打断用户正在打字的窗口）。

### 借鉴与原创

- 借鉴：caelestia 有独立的通知模块（`notifs`），弹出气泡、历史放在可展开的面板里，可拖动关闭（其配置有拖动阈值的概念）。ElyOS 同样“气泡 + 历史在控制中心”，并采用拖动超过阈值关闭。
- 原创：通知历史是可嵌入组件而不是独立面板；紧急通知用红色描边且穿透勿扰；锁屏只显示数量不显示内容。

## 10. 控制中心（control-center）

### 布局

右侧抽屉：宽 `size.controlCenter.width`，右边距 `space.sm`，顶边在顶栏下 `space.sm`，高度随内容，最大到屏幕底边上方 `space.sm`，超出时内容区滚动。`color.surface` × `opacity.layer.panel`、`radius.xl`、`shadow.floating`、`border.width.hairline` 的 `color.border` 描边，内边距 `space.lg`，分组间距 `space.lg`。

```
┌────────────────────────────────────────┐
│ ┌────────────────┐ ┌────────────────┐  │
│ │ ≋  无线网络     │ │ ᛒ  蓝牙         │  │ 快捷磁贴 2 列，高 size.controlCenter.tileHeight
│ │    MyWiFi      │ │    无设备       │  │
│ └────────────────┘ └────────────────┘  │
│ ┌────────────────┐                     │
│ │ ⊖  勿扰         │                     │
│ │    已关闭       │                     │
│ └────────────────┘                     │
│                                        │
│ 🔊 ━━━━━━━━━━━━━━○─────────  62%        │ 音量滑块
│ ☀  ───────────────────────  不可用      │ 亮度滑块（无设备）
│                                        │
│ ┌────────────────────────────────────┐ │
│ │ [封面] 曲名                         │ │ 媒体卡（有播放器才显示完整内容）
│ │        艺术家                       │ │
│ │        ⏮   ⏯   ⏭                   │ │
│ └────────────────────────────────────┘ │
│                                        │
│  ‹      2026 年 12 月        ›         │ 月历
│  一  二  三  四  五  六  日             │
│   1   2   3   4   5   6  (7)           │
│  …                                     │
│                                        │
│ 通知                       [清除全部]  │ 通知历史（第 9 节的组件）
│ ┌────────────────────────────────────┐ │
│ │ …                                  │ │
└────────────────────────────────────────┘
```

1. **快捷磁贴**（2 列网格，间距 `space.sm`）：无线网络、蓝牙、勿扰。磁贴 `radius.lg`，关为 `color.overlay` 底，开为 `color.focus` 底、`color.onAccent` 字（这里用 `color.onAccent` 是因为 `color.focus` 是亮色底）。图标 `size.icon.lg`，主标签 `font.size.md`、`font.weight.medium`，副标签 `font.size.sm`。点磁贴主体切换开关。
   - 无线网络：主标签 `control.wifi.label`；副标签 `control.wifi.connected`（`{ssid}`）/ `control.wifi.disconnected` / `control.wifi.off`。
   - 蓝牙：主标签 `control.bluetooth.label`；副标签 `control.bluetooth.on` / `control.bluetooth.off` / `control.bluetooth.unavailable`。
   - 勿扰：主标签 `control.dnd.label`；副标签 `control.dnd.on` / `control.dnd.off`。
2. **滑块**（每行高 `size.control.height`）：左图标 `size.icon.md`、中滑块、右数值（`common.percent`，等宽数字，`font.size.sm`）。音量行点图标切换静音。亮度行同样结构。
3. **媒体卡**：`color.overlay` 底、`radius.lg`、内边距 `space.md`；封面 `size.controlCenter.mediaArt`、`radius.md`（无封面时画 `color.sunken` 方块 + `music_note`）；曲名 `font.size.md`、`font.weight.medium`；艺术家 `font.size.sm`、`color.fgMuted`；三个按钮 `skip_previous` / `play_arrow` 或 `pause` / `skip_next`。多个播放器时取最近一个改变播放状态的。
4. **月历**：标题 `control.calendar.title`（`{year}`、`{month}`），左右 `chevron_left` / `chevron_right` 翻月；星期行用 `Qt.locale("zh_CN")` 的窄格式星期名，周一开头；日期格 `size.controlCenter.calendarCell` 见方，今天用 `color.accent` 圆底、`color.onAccent` 字；非本月日期 `color.fgDisabled`。翻到别的月时标题右侧出现文字按钮 `control.calendar.today`。
5. **通知历史**：第 9 节的组件，最多显示 5 条高度，超出在组件内滚动。

### 状态（含虚拟机无设备）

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

### 动效

- 打开：从右侧滑入（位移等于自身宽度 + `space.sm`）并淡入，`motion.duration.slow` + `motion.curve.decelerate`；内部各组以 `motion.duration.stagger` 间隔从 `motion.distance.nudge` 下方淡入。
- 关闭：向右滑出，`motion.duration.base` + `motion.curve.accelerate`。
- 与 AI 面板互换：一个用关闭动画退出的同时另一个开始进场。
- 磁贴开关：底色 `motion.duration.fast`。
- 滑块：拖动时圆钮跟手无动画；外部改变（如按音量键）时圆钮以 `motion.duration.base` + `motion.curve.standard` 移到新值。
- 翻月：日期格整体向翻页方向滑出 `motion.distance.slide`、新月从另一侧滑入，`motion.duration.base`。
- 错误条：从顶部 `motion.distance.nudge` 处淡入 `motion.duration.base`。

### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + N`、点顶栏时钟或状态区 | 打开/关闭 |
| `Esc`、点面板外 | 关闭 |
| `Tab` / `SHIFT + Tab` | 在磁贴、滑块、媒体按钮、月历箭头、通知条目间移动焦点 |
| `Space` / `Enter` | 切换聚焦的磁贴，按下聚焦的按钮 |
| `Left` / `Right`（滑块聚焦时） | ±5% |
| `Page Up` / `Page Down`（月历聚焦时） | 上/下一月 |
| 滑块上滚轮 | ±5% |
| 拖动滑块、点轨道 | 设为对应值 |
| 点音量图标 | 切换静音 |
| 点媒体按钮 | 上一首/播放暂停/下一首 |

### 借鉴与原创

- 借鉴：caelestia 的 dashboard 把媒体、系统状态等集中在一个从顶栏边缘展开的面板里（其配置可悬停展开、有拖动阈值）。ElyOS 同样把媒体、日历、通知历史集中到一个依附顶栏的面板。
- 不借鉴：悬停展开。ElyOS 只在点击或快捷键时打开，避免鼠标掠过屏幕顶部时误开。也不放性能监视和天气（不在本次范围）。
- 原创：右上角抽屉、快捷磁贴 + 滑块 + 媒体 + 月历 + 通知历史的竖排结构；无设备时“保留位置、明确不可用”的统一呈现；与 AI 面板互斥共用右侧。

## 11. AI 面板（ai-panel）

### 布局

右侧全高抽屉：宽 `size.aiPanel.width`，右边距 `space.sm`，顶边在顶栏下 `space.sm`，底边在屏幕底上方 `space.sm`。`color.surface` × `opacity.layer.panel`、`radius.xl`、`shadow.floating`、`border.width.hairline` 的 `color.border` 描边。

```
┌──────────────────────────────────────────────┐
│ ◜◝● AI     [本地 ▾ qwen2.5]    只用本地 [◯━] [+] [×]│ 标题栏，高 size.control.height + 2×space.sm
├──────────────────────────────────────────────┤
│                                              │
│                        ┌──────────────────┐  │
│                        │ 帮我总结这段话…   │  │ 用户消息：右对齐气泡
│                        └──────────────────┘  │
│                                              │
│ 这段话的要点有三个：                          │ 助手回复：左对齐，无气泡
│ 1. …                                         │
│ 2. …▍                                        │ 流式：末尾光标
│ [本地 · qwen2.5]                 [⧉] [⟳]      │ 回复底部：模式标识 + 复制、重试
│                                              │
├──────────────────────────────────────────────┤
│ ┌──────────────────────────────────────┐     │
│ │ 输入消息…                            │ [➤] │ 输入区：多行，高 size.aiPanel.inputMinHeight
│ └──────────────────────────────────────┘     │   到 size.aiPanel.inputMaxHeight
└──────────────────────────────────────────────┘
```

**标题栏**（左右内边距 `space.lg`，底部一条 `color.border` 分隔线）：

- 左：标志（`size.mark.bar`，点为当前模式色）+ 标题 `ai.title`（`font.size.md`、`font.weight.semibold`）。
- 中：提供方选择器：一个 `ModeBadge` + 提供方名 + 模型名（`font.size.sm`、`color.fgMuted`）+ `expand_more`；点开是下拉菜单（`color.overlay`、`radius.lg`、`shadow.floating`），分两组 `ai.provider.group.local`、`ai.provider.group.cloud`，每项前有该组的模式图标。“只用本地”开启时云端组整组 `opacity.disabled` 不可选，组标题旁显示 `ai.provider.disabled_local_only`。
- 右：“只用本地”开关（标签 `ai.local_only.label`，悬停工具提示 `ai.local_only.hint`）；新对话按钮 `add_comment`（工具提示 `ai.new_chat`）；关闭按钮 `close`（工具提示 `common.close`）。
- 宽度不够时（提供方名加模型名过长），模型名先省略，再省略提供方名；`ModeBadge` 永不省略。

**消息区**（内边距 `space.lg`，消息间距 `space.lg`，自动滚到底；用户向上滚动后停止自动滚动，底部出现一个 `expand_more` 圆形按钮，点击回到底部并恢复自动滚动）：

- 用户消息：右对齐，最大宽 80%，`color.overlay` 底、`radius.lg`，内边距 `space.sm` × `space.md`，`font.size.md`、`font.lineHeight.normal`。
- 助手回复：左对齐、全宽、无底色，`font.size.md`、`font.lineHeight.normal`、`color.fg`。支持 Markdown 的段落、列表、粗体、行内代码、代码块和链接：代码用 `font.family.mono`、`font.size.base`，代码块 `color.sunken` 底、`radius.md`、内边距 `space.sm`；链接 `color.link`，点击用默认浏览器打开。
- 去向标签：每条助手回复（含等待首段、流式输出、完成、停止、错误块）从发出请求的那一刻起就在回复底部左侧显示小号 `ModeBadge` 风格的标签 `ai.message.via`（`{mode}` 填 `common.ai.mode.local` 或 `common.ai.mode.cloud` 的文案，`{model}` 为模型名），颜色按这次请求实际发往的提供方的 `kind`。它在请求发出时确定，之后不随标题栏的选择变化。
- 回复结束后，同一行右侧出现复制（`content_copy`，工具提示 `ai.copy`）、重试（`refresh`，工具提示 `ai.retry`，只在最后一条回复上）。

**输入区**（内边距 `space.md`，顶部一条 `color.border` 分隔线）：多行输入框（共用输入框样式），占位 `ai.input.placeholder`；右侧圆形发送按钮（`send`，`color.accent` 底、`color.onAccent` 图标，工具提示 `ai.send`）；回复进行中按钮变为停止（`stop`，工具提示 `ai.stop`）。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 空对话（欢迎） | 消息区垂直居中：标志（`size.mark.greeter`）、`ai.welcome.title`（`font.size.xl`、`font.weight.medium`）、`ai.welcome.body`（`color.fgMuted`）；下面三个建议胶囊按钮 `ai.suggestion.1`–`ai.suggestion.3`（`color.overlay` 底、`radius.full`），点击即发送其文案 |
| 等待首段 | 回复位置显示标志的点（这次请求的模式色）做脉动 + `ai.thinking`（`color.fgSubtle`），下方已有去向标签；按钮为停止；提供方选择器不可点 |
| 流式输出 | 文字随到随显；末尾光标（宽 2、高一行、`color.fg`）按 `motion.duration.caretBlink` 闪烁；用户未上滚时自动滚到底 |
| 完成 | 光标消失，去向标签右侧出现复制、重试按钮；提供方选择器恢复可点 |
| 用户停止 | 保留已收到的文字，末尾加一行 `ai.stopped`（`color.fgSubtle`、`font.size.sm`）；可重试 |
| 未配置任何提供方 | 整个消息区换成不可用页：`memory` 和 `cloud` 两个图标 + `ai.unavailable.no_provider`；输入框禁用；标题栏 `ModeBadge` 显示 `common.ai.mode.none` |
| 只用本地但没有本地提供方 | 不可用页换为 `ai.error.no_local_provider`；“只用本地”开关仍可关 |
| 云端密钥缺失 | 发送后在回复位置显示错误块：`ai.error.no_key`（`{provider}`） |
| 认证失败（401/403） | 错误块 `ai.error.auth`（`{provider}`） |
| 其他 HTTP 错误 | 错误块 `ai.error.http`（`{status}`） |
| 连接失败 | 错误块 `ai.error.network`（`{detail}`） |
| 超时（60 秒内无首段） | 错误块 `ai.error.timeout` |
| 流中途断开 | 保留已收到的文字，下面接错误块 `ai.error.interrupted` |
| 面板关闭时仍在回复 | 继续接收；顶栏 AI 入口的点脉动（第 7 节） |

**错误块**：`color.dangerSubtle` 底、`radius.lg`、内边距 `space.sm` × `space.md`，`error` 图标（`color.danger`）+ 错误文案（`color.fg`）+ 右侧文字按钮 `ai.retry`。错误块也带模式标识（这次请求本来要发往本地还是云端）。错误块不会被当作对话内容发给模型。

**隐私规则**：

- “只用本地”开启时，任何路径（发送、重试、建议按钮、`ai-panel ask`）都不向 `kind = "cloud"` 的提供方发请求。
- 回复进行中（等待首段或流式输出）提供方选择器不可点（`opacity.disabled`），因此标题栏、顶栏、启动器显示的模式始终等于正在进行的这条回复的去向。
- 打开“只用本地”时，按顺序：① 若有云端回复正在进行，立即中止这次请求（关闭连接，不再发送也不再接收），这条回复保留已收到的文字和它的云端去向标签，末尾加 `ai.stopped`；② 再把标题栏的选择切到第一个本地提供方（没有本地提供方则进入上表对应的不可用状态）。这样打开开关之后没有数据发往云端，界面上任何时刻都不会把云端内容标成本地。

### 动效

- 打开：从右侧滑入（位移等于自身宽度 + `space.sm`）并淡入，`motion.duration.slow` + `motion.curve.decelerate`；输入框立即获得焦点。
- 关闭：向右滑出，`motion.duration.base` + `motion.curve.accelerate`。
- 新消息：用户消息从下方 `motion.distance.nudge` 处淡入上移，`motion.duration.base` + `motion.curve.decelerate`；助手回复的占位同样。
- 流式文字：不逐字动画，直接追加；光标闪烁按 `motion.duration.caretBlink`（亮、灭各一个周期，硬切换）。
- 等待脉动：点缩放 1 → 1.3 → 1，周期 `motion.duration.bootLoop`，`motion.curve.standard`。
- 模式切换：所有当前模式色（标题栏标志的点、`ModeBadge`）在 `motion.duration.base` 内交叉过渡；标志的点按 `motion.curve.emphasized` 弹一下。
- 下拉菜单：从 `motion.scale.enter` 放大淡入，`motion.duration.base`；收起 `motion.duration.fast`。
- 输入框增高：随行数变化，不做动画。

### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + A`、点顶栏 AI 入口 | 打开/关闭 |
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

### 借鉴与原创

- 借鉴：caelestia 的 README 没有 AI 面板。只借用了它“面板从屏幕边缘的固定位置展开、可用 IPC 从外部打开”的通用思路（其 `caelestia shell <target> <function>` 调用方式），对应 ElyOS 的 `qs ipc call ai-panel ask`。
- 原创：整块是 ElyOS 的核心差异——顶栏最左的 AI 入口、启动器里的“问 AI”行和 `?` 前缀三条路径汇到同一个面板；本地/云端在标题栏、每条回复、顶栏、启动器四处同时可见；“只用本地”是标题栏上随手可点的开关；错误就地显示在回复位置并带重试，面板关闭时出错由顶栏标志的点变红提醒。

## 12. OSD（osd）

### 布局

屏幕水平居中，底边距屏幕底 `size.osd.bottomOffset`；宽 `size.osd.width`、高 `size.osd.height`，`radius.full`，`color.surface` × `opacity.layer.panel`，`shadow.floating`，`border.width.hairline` 的 `color.border` 描边，左右内边距 `space.lg`。

```
        ╭──────────────────────────────────────╮
        │ 🔊  ━━━━━━━━━━━━━━━━━━──────────  62  │
        ╰──────────────────────────────────────╯
          图标  进度条（size.control.sliderTrack 高）  数值
```

- 图标 `size.icon.lg`（音量同顶栏规则；亮度 `brightness_medium`）。
- 进度条：轨道 `color.sunken`，填充 `color.fg`，高 `size.control.sliderTrack` × 2，`radius.full`，占满中间。
- 数值：`font.size.md`、`font.weight.medium`、等宽数字，不带百分号（屏幕阅读器名称用 `osd.volume.label` / `osd.brightness.label`，带 `{percent}`）。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 音量变化 | 显示音量 OSD |
| 静音 | 图标 `volume_off`，填充段 `color.fgDisabled`，数值换成 `osd.volume.muted` |
| 音量超过 100% | 数值照实显示（如 120），填充段到满后超出部分不画 |
| 亮度变化（`osd showBrightness`） | 显示亮度 OSD；读不到背光设备时不显示，并在日志记录一次 |
| 连续变化 | 不重新入场，只更新数值并重置停留计时 |
| 音量与亮度交替 | 同一个浮层切换内容（图标交叉淡变 `motion.duration.fast`），不叠两个 |

### 动效

- 进场：从下方 `motion.distance.slide` 处上移并淡入，`motion.duration.base` + `motion.curve.decelerate`。
- 停留：最后一次变化后 `motion.duration.osdHold`。
- 退场：下移 `motion.distance.slide` 并淡出，`motion.duration.base` + `motion.curve.accelerate`。
- 填充段长度变化：`motion.duration.fast` + `motion.curve.standard`。

### 操作

OSD 不接收鼠标和键盘（输入区域为空，点击穿透到下面的窗口）。由音量键、亮度键、顶栏音量滚轮、控制中心滑块触发；`PanelState.controlCenterOpen` 为真时不出现（控制中心自己的滑块已显示数值）。

### 借鉴与原创

- 借鉴：caelestia README 的示例配置有独立的 `osd` 段：`enabled: true`、`hideDelay: 2000`（最后一次变化后多久隐藏）、`enableBrightness: true`（亮度也出浮层）、`enableMicrophone: false`。ElyOS 借用其中两点：停留一段时间后自动隐藏（时长用自己的 `motion.duration.osdHold`），音量和亮度都出浮层；不做麦克风浮层。
- 原创：屏幕下方居中的胶囊（避开右上角的通知和右侧抽屉，不与它们重叠）；音量和亮度共用一个浮层切换内容；控制中心打开时不重复显示。

## 13. 会话菜单（session）

### 布局

全屏遮罩 `color.scrim` × `opacity.layer.scrim`，内容在屏幕正中：

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                   要做什么，用户名？                       │ session.greeting，font.size.xl
│                                                          │
│     ┌────────┐  ┌────────┐  ┌────────┐  ┌────────┐       │
│     │   🔒   │  │   ⇥    │  │   ⟲    │  │   ⏻    │       │ 四个按钮，size.session.button 见方
│     │  锁定  │  │  注销  │  │  重启  │  │  关机  │       │
│     └────────┘  └────────┘  └────────┘  └────────┘       │
│                                                          │
│                      Esc 取消                            │ session.hint，font.size.sm，color.fgSubtle
└──────────────────────────────────────────────────────────┘
```

- 问候语在按钮上方 `space.xxl`；提示行在按钮下方 `space.xl`。
- 按钮 `size.session.button` 见方，间距 `space.lg`，`radius.xxl`，`color.surface` 底，`shadow.raised`；图标 `size.icon.xl`（`lock`、`logout`、`restart_alt`、`power_settings_new`），标签 `font.size.md`（`session.lock`、`session.logout`、`session.reboot`、`session.poweroff`），图标与标签间距 `space.sm`。
- 悬停 `color.hover`，键盘焦点有焦点环；关机按钮在悬停或聚焦时图标变 `color.danger`。
- 打开时默认聚焦“锁定”（最无害的一项）。

### 状态

| 状态 | 呈现 |
| --- | --- |
| 正常 | 如布局 |
| 执行中 | 被点按钮的图标换成加载指示，四个按钮都不可点 |
| 执行失败 | 按钮恢复；提示行位置换成 `color.danger` 的 `session.error.action_failed`（`{action}` 为按钮标签文案，`{detail}` 为命令的错误输出），`motion.duration.errorHold` 后恢复为 `session.hint` |

执行的命令：锁定 = `qs ipc call lock lock`（随后菜单关闭）；注销 = `hyprctl dispatch 'hl.dsp.exit()'`（锁定版本 `example/hyprland.lua` 里的写法）；重启 = `systemctl reboot`；关机 = `systemctl poweroff`。不再弹确认框：菜单本身就是一次确认，且默认焦点在锁定。

### 动效

- 打开：遮罩 0 → `opacity.layer.scrim`，`motion.duration.slow` + `motion.curve.decelerate`；问候语淡入；四个按钮以 `motion.duration.stagger` 间隔从 `motion.scale.enter` 放大淡入，单个 `motion.duration.slow` + `motion.curve.decelerate`。
- 关闭：全部一起淡出，`motion.duration.base` + `motion.curve.accelerate`。
- 焦点移动：焦点环在 `motion.duration.fast` 内从旧按钮滑到新按钮。
- 选中锁定：菜单关闭动画与锁屏入场同时开始。

### 操作

| 输入 | 行为 |
| --- | --- |
| `SUPER + Escape`、点顶栏会话按钮 | 打开/关闭 |
| `CTRL + ALT + Delete` | 打开 |
| `Left` / `Right`、`Tab` / `SHIFT + Tab` | 移动焦点 |
| `Enter` / `Space` | 执行聚焦的项 |
| `L` / `O` / `R` / `P` | 直接执行锁定 / 注销 / 重启 / 关机（按钮上不标字母；`session.hint` 可提及） |
| 单击按钮 | 执行 |
| `Esc`、点遮罩空白处 | 关闭 |

### 借鉴与原创

- 借鉴：caelestia 有会话菜单，提供注销、锁定、睡眠、重启、关机等全屏选项。ElyOS 同样做全屏会话菜单。
- 不借鉴：睡眠（虚拟机里不可靠、本次不验证），因此只有四项。
- 原创：带用户名的问候语；默认焦点在锁定；关机项悬停才变红；锁定与锁屏入场的衔接；单字母快捷键。

## 14. 令牌到各层的映射（给 T5、T17、T18）

| 层 | 用到的令牌 |
| --- | --- |
| QML `Theme` 单例（T5） | 全部令牌，按 JSON 路径生成同名属性（如 `Theme.color.surface`、`Theme.motion.duration.fast`） |
| Hyprland 0.57.2（T5，Lua：`hl.config`、`hl.curve`、`hl.animation`、`hl.layer_rule`、`hl.bind`） | `border.width.window` → `general.border_size`；`color.focus` → `general.col.active_border`；`color.border` → `general.col.inactive_border`；`radius.xl` → `decoration.rounding`；`space.xs` / `space.sm` → `general.gaps_in` / `general.gaps_out`；`blur.size` / `blur.passes` → `decoration.blur.size` / `decoration.blur.passes`；`blur.ignoreAlpha` → 图层规则的 `ignore_alpha`；`shadow.floating` 的最后一层 → `decoration.shadow`（`range` = 该层 `blur`，`offset` = (0, 该层 `y`)，`color` = `color.shadow` 以该层 `opacity` 为 alpha）；`motion.duration.*` 与 `motion.curve.*` → 1.8 第 6 条。选项名核对自锁定版本 `src/config/values/ConfigValues.cpp`（该文件里的选项名是冒号形式，如 `decoration:rounding`、`general:col.active_border`；T5 的 test-theme 用 `hyprctl getoption` 按这个名字读回验证） |
| Plymouth（T17） | `color.wallpaper.base`、`color.fg`、`color.fgSubtle`、`color.ai.local`、`color.wallpaper.glowLocal`、`size.mark.boot`、`size.boot.dot`、`size.boot.halo`、`opacity.boot.haloMin`、`opacity.boot.haloMax`、`motion.duration.bootLoop`、`motion.duration.handoff`、`motion.curve.standard`、`motion.curve.decelerate`、`motion.distance.nudge`、`space.xxxl` |
| GTK3/GTK4/Qt（T18） | `color.bg`（窗口背景）、`color.surface`（视图、卡片）、`color.sunken`（输入框）、`color.fg`、`color.fgMuted`、`color.fgDisabled`、`color.border`、`color.focus`（选中与焦点）、`color.onAccent`、`color.danger`、`color.warning`、`color.success`、`radius.md`、`font.family.sans`、`font.size.md` |

## 15. 素材清单

只用 nixpkgs 里已有、许可证可随 MIT 项目一同分发的包。许可证以 `node tools/nix.mjs eval --raw nixpkgs#<包>.meta.license.spdxId` 的输出为准（2026-12-07 用本仓库 `flake.lock` 锁定的 nixos-26.11，nixpkgs `26.11.20261203.dd3cfca`，以 `node tools/nix.mjs eval --raw --inputs-from . nixpkgs#<包>.meta.license.spdxId` 查证；`qt6.qtshadertools` 是多许可证列表，用 `--json ... meta.license --apply` 列出）。

| 名称 | nixpkgs 包名 | 许可证 | 用途 |
| --- | --- | --- | --- |
| Inter | `inter` | OFL-1.1 | 界面拉丁字母与数字（`font.family.sans`）；Ely 组件库同款 |
| Noto Sans CJK SC | `noto-fonts-cjk-sans` | OFL-1.1 | 界面中文（`font.family.cjk`） |
| JetBrains Mono | `jetbrains-mono` | OFL-1.1 | AI 回复中的代码（`font.family.mono`）；Ely 组件库同款 |
| Material Symbols Rounded | `material-symbols` | Apache-2.0 | 外壳图标字形（`font.family.icon`），包内文件 `MaterialSymbolsRounded[FILL,GRAD,opsz,wght].ttf` |
| phinger-cursors（`phinger-cursors-dark`） | `phinger-cursors` | CC-BY-SA-4.0 | 光标主题（T18）；深色变体与外壳一致 |
| Adwaita 图标主题 | `adwaita-icon-theme` | CC-BY-SA-3.0 | 应用与文件类型图标主题（T18），也是 GTK 的默认回退主题 |
| Plymouth（`script` 插件） | `plymouth` | GPL-2.0-or-later | 运行开机动画的程序；ElyOS 只提供主题文件（MIT，原创），不修改、不链接 Plymouth |
| rsvg-convert | `librsvg` | LGPL-2.0-or-later | 构建时把开机动画的原创 SVG 渲染成 PNG；只在构建时运行，不随系统分发其产物以外的东西 |
| qsb | `qt6.qtshadertools` | GPL-2.0-or-later / LGPL-3.0-or-later 等（多许可证） | 构建时把壁纸颗粒着色器编译成 `.qsb`；只在构建时运行 |

许可证说明：

已查证的事实：

- **再分发条件**：OFL-1.1 允许字体与任何软件一同再分发，条件是每份副本带版权声明和许可证文本（第 2 条），字体不得单独出售（第 1 条）；Apache-2.0 要求再分发时附许可证副本（第 4(a) 条）；CC-BY-SA-3.0 / 4.0 要求署名并附许可证或其链接，修改版以相同许可证发布；GPL-2.0 发布二进制时须按第 3 节随附对应源码或书面要约，GNU 的 GPL FAQ 说明“源码在别处能下载”不等于履行了这一义务。
- **包内是否带许可证文本**（在锁定版本上对各包输出执行 `find <输出> -iname '*licen*' -o -iname 'OFL*' -o -iname 'copying*'`）：只有 `adwaita-icon-theme` 带，路径 `share/licenses/adwaita-icon-theme/COPYING`、`COPYING_CCBYSA3`、`COPYING_LGPL`。`inter`、`noto-fonts-cjk-sans`、`jetbrains-mono`、`material-symbols`、`phinger-cursors` 的输出里没有许可证文件（字体包由 nixpkgs 的 `installFonts` 只安装字体文件）。
- **许可证文本在哪里**：上游源码（`<包>.src`）里有：`inter` 的 `LICENSE.txt`、`noto-fonts-cjk-sans` 的 `LICENSE`、`jetbrains-mono` 的 `OFL.txt`、`material-symbols` 的 `LICENSE`。`phinger-cursors.src` 是发布压缩包，其中没有许可证文件；其上游主页（`meta.homepage`）为 https://github.com/phisch/phinger-cursors 。nixpkgs 的 `spdx-license-list-data`（CC0-1.0）的 `text` 输出含各 SPDX 许可证标准文本，如 `text/CC-BY-SA-4.0.txt`、`text/Apache-2.0.txt`、`text/OFL-1.1.txt`。
- **ElyOS 与这些包的关系**：ElyOS 不修改上述字体和主题，只按名字引用；Plymouth 主题文件和 QML 是 ElyOS 自己的文件（MIT），由 Plymouth、Quickshell 读取；ElyOS 不修改、不链接 Plymouth、librsvg、qtshadertools。

对实现任务的要求：

- **T5（字体）与 T18（光标、图标）**：系统里随包装入许可证文本，放在 `share/licenses/<包名>/`；模块须把 `/share/licenses` 加进 `environment.pathsToLink`（系统环境按 `environment.pathsToLink` 生成链接，见 nixpkgs `nixos/modules/config/system-path.nix`；对锁定 nixpkgs 的最小 NixOS 配置求值，`environment.pathsToLink` 里既没有 `/share/licenses` 也没有 `/share`），并把装有这些文件的包放进 `environment.systemPackages`。验收：在虚拟机里 `/run/current-system/sw/share/licenses/<包名>/` 下能读到对应文件（T5 断言字体的，T18 断言光标的）。来源：`inter`、`noto-fonts-cjk-sans`、`jetbrains-mono`、`material-symbols` 用上面列出的 `<包>.src` 里的文件；`phinger-cursors` 用 `spdx-license-list-data.text` 的 `text/CC-BY-SA-4.0.txt`，并附一个署名文件写明主题名、作者与上游主页（取自上游主页）；`adwaita-icon-theme` 已自带，不重复。
- **对外发布二进制时（ISO、二进制缓存；不在本次任务范围）**：发布方须为其中 GPL/LGPL 的包（含 Plymouth、librsvg、qtshadertools）按各自许可证提供对应源码，不能只依赖“nixpkgs 上可以找到”。本次任务只在本机构建和运行虚拟机，不对外发布。

**考虑过但不选的 GPL 图标与光标主题**：`papirus-icon-theme`（GPL-3.0-only）、`morewaita-icon-theme`（GPL-3.0-only）、`tela-icon-theme`（GPL-3.0-only）、`fluent-icon-theme`（GPL-3.0-or-later）、`bibata-cursors`（GPL-3.0-only）。不选的理由：它们会让对外发布时多出一批需要提供源码的包；PRD 计划自研 `ely-icons` 并用 `Inherits` 回退到一个开源主题，回退主题用 CC-BY-SA 的 Adwaita 许可证边界更简单。
- `hicolor-icon-theme`（GPL-2.0-only）是 freedesktop 规定的基础回退目录，NixOS 默认就装，只含索引文件，不在本稿额外引入。

## 16. 文案 key 清单

规则：key 用 `<分组>.<名称>`，小写和下划线；变量写 `{名}`；同一含义只有一个 key，多处复用。开机动画（第 3 节）和壁纸（第 6 节）没有文字，不占 key。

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

### greeter（登录界面）

| key | 用途 |
| --- | --- |
| `greeter.password.placeholder` | 密码框占位 |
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
| `lock.unlock` | 提交按钮的工具提示和屏幕阅读器名称 |
| `lock.verifying` | 验证中提示 |
| `lock.caps_lock` | 大写锁定已打开的提示 |
| `lock.notifications.count` | 左下角未读通知数的屏幕阅读器名称；变量 `{count}` |
| `lock.error.auth_failed` | 密码错误 |
| `lock.error.too_many` | 尝试次数过多，暂时被拒绝 |
| `lock.error.pam_unavailable` | 无法验证密码（PAM 出错）；变量 `{detail}` |

### bar（顶栏）

| key | 用途 |
| --- | --- |
| `bar.ai.tooltip` | AI 入口的工具提示 |
| `bar.control_center.tooltip` | 状态区（控制中心入口）的工具提示 |
| `bar.session.tooltip` | 会话按钮的工具提示 |
| `bar.workspace.tooltip` | 工作区点的工具提示；变量 `{index}` |
| `bar.window.empty` | 没有聚焦窗口时标题处的文字 |
| `bar.network.wifi.tooltip` | 已连无线网络；变量 `{ssid}`、`{strength}`（0–100） |
| `bar.network.ethernet.tooltip` | 已连有线网络 |
| `bar.network.disconnected.tooltip` | 未连接网络 |
| `bar.volume.tooltip` | 当前音量；变量 `{percent}` |
| `bar.volume.muted.tooltip` | 已静音 |
| `bar.battery.tooltip` | 电量（放电中）；变量 `{percent}` |
| `bar.battery.charging.tooltip` | 电量（充电中）；变量 `{percent}` |
| `bar.dnd.tooltip` | 勿扰已开启 |

### launcher（启动器）

| key | 用途 |
| --- | --- |
| `launcher.search.placeholder` | 输入框占位 |
| `launcher.empty` | 没有匹配的应用 |
| `launcher.no_apps` | 系统里没有任何应用 |
| `launcher.ask_ai` | “问 AI”行标题；变量 `{query}` |
| `launcher.ai_unavailable` | 未配置 AI 时“问 AI”行的标题 |
| `launcher.hint.open` | 提示行：回车打开 |
| `launcher.hint.ask_ai` | 提示行：Ctrl+Enter 问 AI |
| `launcher.hint.prefix` | 提示行：输入问号直接问 AI |
| `launcher.hint.ask_ai_prefix_mode` | 前缀模式下的提示行：回车发给 AI |
| `launcher.hint.close` | 提示行：Esc 关闭 |
| `launcher.error.launch_failed` | 应用启动失败；变量 `{app}` |

### notifications（通知）

| key | 用途 |
| --- | --- |
| `notifications.close` | 气泡和历史条目关闭按钮的工具提示 |
| `notifications.more` | 气泡超出可见数量时的胶囊；变量 `{count}` |
| `notifications.app.unknown` | 通知没有应用名时的替代 |
| `notifications.history.title` | 历史区标题 |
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
| `ai.thinking` | 等待首段时的提示 |
| `ai.stopped` | 用户停止后回复末尾的标记 |
| `ai.message.via` | 回复底部的来源标签；变量 `{mode}`（填 `common.ai.mode.*` 的文案）、`{model}` |
| `ai.welcome.title` | 空对话欢迎标题 |
| `ai.welcome.body` | 空对话欢迎说明 |
| `ai.suggestion.1` | 建议问题一（点击即发送） |
| `ai.suggestion.2` | 建议问题二 |
| `ai.suggestion.3` | 建议问题三 |
| `ai.unavailable.no_provider` | 未配置任何提供方 |
| `ai.error.no_local_provider` | 只用本地开启但没有本地提供方 |
| `ai.error.no_key` | 云端提供方的密钥在密钥环里找不到；变量 `{provider}` |
| `ai.error.auth` | 认证失败；变量 `{provider}` |
| `ai.error.http` | 服务返回错误状态；变量 `{status}` |
| `ai.error.network` | 连接失败；变量 `{detail}` |
| `ai.error.timeout` | 长时间没有响应 |
| `ai.error.interrupted` | 回复中途断开 |

### osd

| key | 用途 |
| --- | --- |
| `osd.volume.label` | 音量浮层的屏幕阅读器名称；变量 `{percent}` |
| `osd.volume.muted` | 静音时数值位置的文字 |
| `osd.brightness.label` | 亮度浮层的屏幕阅读器名称；变量 `{percent}` |

### session（会话菜单）

| key | 用途 |
| --- | --- |
| `session.greeting` | 菜单上方问候语；变量 `{user}` |
| `session.lock` | 锁定按钮标签 |
| `session.logout` | 注销按钮标签 |
| `session.reboot` | 重启按钮标签 |
| `session.poweroff` | 关机按钮标签 |
| `session.hint` | 底部提示（Esc 取消，可提及单字母快捷键） |
| `session.error.action_failed` | 操作失败；变量 `{action}`、`{detail}` |
