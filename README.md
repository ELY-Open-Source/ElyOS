# ElyOS

基于 NixOS + Hyprland + Quickshell 的系统级桌面外壳（MIT 许可），以 NixOS module（`nixosModules.default` / `ely.desktop.*`）交付，开机直接进入，不是用户级 dotfiles。

## 已实现

- **系统集成与模块（`modules/nixos/ely-desktop/`）**：单一 flake 入口锁定最新稳定版 NixOS 与 Hyprland，提供 `ely.desktop.*` 选项；主 shell 由监管脚本 `ely-shell` 托管（崩溃自动拉起）；锁屏由 `ely-lock` 作为独立 systemd 用户单元 `ely-lock-<实例>-<UUID>.service` 启动，不随主 shell 重载或崩溃解锁。
- **设计令牌与主题（`design/tokens.json`、`modules/nixos/ely-desktop/apps-theme.nix`）**：单一令牌源生成 QML `Theme` 单例、Hyprland 配置（边框、圆角、投影、窗口动效）、Plymouth 主题与 GTK3/GTK4/Qt（Kvantum）深色配色；统一 Inter + Noto Sans CJK SC + JetBrains Mono + Material Symbols Rounded 字体，以及由令牌换色的 `ely-cursors` 光标（`design/cursor.nix`，Hyprcursor 与 XCursor）、图标主题 `ely-icons`（`pkgs/ely-icons`，缺的名字回退 Adwaita）和由令牌合成的声音主题 `ely-sounds`（`design/sound.nix`，通知与音量变化时播放）。
- **开机动画（`boot/plymouth/`）**：Plymouth `ely` 主题，纯底色上呈现品牌光晕与环点循环动效；支持 LUKS 磁盘加密密码提示（锁图标与圆点、多盘切换与输错两周抖动、1x/`@2x` 缩放与窄屏动态圆点上限），并与登录界面衔接。
- **登录界面（`greeter/`）**：基于 `greetd` + 独立登录 Hyprland 会话；居中卡片（标志、时钟、日期、六边形头像、多用户切换、密码输入与胶囊校验动效）、右下角按意图显出的电源/重启按钮与错误提示。
- **锁屏（`lock/`）**：基于 `ext-session-lock` 与 PAM 的独立进程；模糊压暗壁纸、旋转展开三栏大卡（左栏媒体空态、中栏时钟/头像/密码输入、右栏仅显示未读通知数，无嵌套卡片）、空闲自动锁定。
- **桌面壁纸（`shell/modules/background/`）**：深色底色上缓慢漂移的双色品牌光团、细环与噪点颗粒，首次出现淡入；全屏、锁屏或手动切换（`background toggle`）时暂停漂移。
- **顶栏与液态弹窗（`shell/modules/bar/`）**：全宽顶栏（左：AI 入口与本地/云端模式标识、5 槽分页工作区、活动窗口标题与预览；右：系统托盘与带开启/关闭延时及安全三角区的多级菜单、天气、状态胶囊、时钟、会话按钮）；所有顶栏弹窗点击打开并钉住，采用带回弹的液态弹簧与内凹圆角动效，同屏互斥。
- **启动器（`shell/modules/launcher/`）**：底边框液态抽屉，`Super` / `Super+Space` 呼出，支持名称/`GenericName`/可执行名/`Keywords` 搜索与中文拼音排序、启动桌面与终端应用，以及 `?` / `？` 前缀或 `Ctrl+Enter` 直达 AI 面板。
- **AI 面板（`shell/modules/ai-panel/`）**：顶栏 AI 入口弹窗，经 elyd 对话（`ely-shell-bridge`，T50）；提供方为 `ely.ai.providers.<名>.kind = "local" | "cloud"` 与 elyd 自带的对话模型、系统密钥环读取云端密钥（不入 Nix store 与日志）、每条回复固定去向标签、“只用本地”一键开关与复制/重试/新对话。
- **控制中心（`shell/modules/control-center/`）**：顶栏状态胶囊弹窗，含概览（Wi-Fi/蓝牙/勿扰磁贴、音量/亮度滑块、媒体卡、时钟月历、资源环）、媒体、性能、通知 4 个标签页；次要操作按意图显出。
- **通知中心（`shell/modules/notifications/`）**：内置 `org.freedesktop.Notifications` 守护进程，右上角液态抽屉气泡（支持展开、动作、横拖关闭、勿扰与多条折叠胶囊），以及嵌入控制中心的按应用分组历史与横拖/清除全部。
- **OSD 与会话菜单（`shell/modules/osd/`、`shell/modules/session/`）**：右边框竖向音量/亮度液态抽屉（空输入区域，点击穿透到底层窗口，不抢焦点）；顶栏会话按钮下拉四枚动作（锁定、注销、关机、重启）及快捷键与失败错误条。
- **验证与预览工具（`tools/`、`checks/`）**：`node tools/verify.mjs` 串联 lint、type、build、虚拟机功能与动效测试（含 `test-e2e` 端到端全流程）、预览自检与规则检查；GitHub Actions Linux CI 同步执行验证。

## 未实现与已延期

按项目范围决定（`TASKS.md` D9、D11、D18、D27 及已登记项）：

- **已延期，不在本次范围（D9）**：完整图形设置中心（将 `ely.*` NixOS 选项映射为图形开关）、图形安装器、首次开机向导，以及 `elyd` 守护进程与 `/ely` 记忆/技能/自进化后端。
- **未在真机硬件验证（D11、D18、D27）**：
  - 亮度与蓝牙：虚拟机无真实背光与蓝牙硬件，测试仅验证无设备时的禁用/占位呈现及模拟背光路径；真实笔记本背光调节与蓝牙设备连接未在实机验证。
  - 开机动画交接黑帧时长（D18）：VM 软件渲染下 Hyprland 首次接管帧缓冲约有 1 s 黑帧，真机 GPU 下的时长未在实机验证。
  - 壁纸首次淡入屏幕平滑度（D27）：VM 软件渲染录屏帧率受限，测试以 shell 帧日志判定，真机 GPU 下的视觉平滑度未在实机验证。
- **已知实现边界**：
  - AI 回复中的 Markdown 代码块当前使用 Qt `TextEdit.MarkdownText` 默认等宽字族，未定制代码块底色、圆角与内边距（见 `TASKS.md` T13 登记）。
  - 媒体封面仅加载本地 `file://` 地址，不拉取远程 HTTP/HTTPS 封面（`TASKS.md` D24）。

## 预览

在仓库根目录运行：

```
node tools/preview.mjs
```

- 这条命令启动虚拟机 `nixosConfigurations.preview`，打开一个 QEMU 窗口，进入 ElyOS 桌面。
- 在 Windows 上，虚拟机运行在 WSL 发行版 `elyos` 里，窗口经 WSLg 显示。在 Linux 上直接运行。
- 本 worktree 的 `shell/` 挂载进虚拟机，作为 Quickshell 的配置根。`Ely.Generated` 仍来自系统。
- 保存 `shell/` 下的 QML 后，改动自动生效，通常约几秒。每次启动后的第一次更慢：Quickshell 首次重载要为重载提示查找图标，虚拟机经共享目录读取 `/nix/store`，每次查找都较慢。
- 保存 worktree 里 `shell/` 以外的文件后（`.git/`、`.cindy-worktrees/`、`.env/`、`.vm/`、`.cache/` 除外），命令把整个 worktree 除这些目录外复制到 `.vm/preview/flake/`，未提交、未跟踪的文件也在内，从这份快照重建系统，再把同一台虚拟机切换过去。Nix 只读它被指到的文件，但事先不知道是哪些（例如某个模块读仓库根的另一个目录），所以任何文件的改动都会重建；与系统无关的改动建出同一个系统，切换时什么也不做。构建期间又有改动时，这次构建作废，接着再建一次。
- 切换核对三件事，只做还没达成的：新系统已激活，即本次预览里最后一次以 0 退出的 `switch-to-configuration test` 是它的，且 `/run/current-system` 是它（启动时的系统算已激活；激活有步骤失败时，`/run/current-system` 已更新但退出码非 0，不算达成；未达成就再激活一次）；Hyprland 已加载新系统的 `~/.config/hypr/hyprland.lua`（home-manager 在切换时重建该链接；未达成就重载）；本 Hyprland 实例只有一个主 shell（配置根 `/etc/ely/shell`），且由新系统的 `ely-shell` 启动（未达成就结束旧的主 shell，再启动新的；shell 从启动它的 `ely-shell` 读取 `Ely.Generated` 的 token）。配置根不同的其他 Quickshell 进程（如锁屏）不受影响。某一步失败时打印错误；下次改动或再次建出同一系统时，从未达成的那一步继续。
- 主机建出的新系统在来宾的 Nix 数据库里无效；切换前来宾先用 `nix-store --load-db` 载入它的闭包登记（`system.build.elyPreviewRegistration`），home-manager 的激活需要这些路径有效。
- 重建由持锁的监管进程在自己的进程组里运行，nix 的输出写到 `.vm/preview/rebuild.stdout` 和 `rebuild.stderr`。重建失败时，终端（stderr）打印 nix 输出的最后至多 60 行、16 KiB，虚拟机保持原来的配置。
- 以下改动在切换后不生效，要关掉预览再启动：
  - `virtualisation.*`（内存、CPU、QEMU 参数、共享目录、磁盘）：它们属于启动虚拟机的脚本，不属于运行中的系统。
  - 内核、initrd、内核参数和 `boot.*`：只在启动时加载。
  - greetd 和会话本身（会话命令、Hyprland 程序包）：NixOS 切换时不重启 greetd，以免结束正在使用的会话。Hyprland 的配置文件和 shell 会随切换更新。
  - 在 Linux 上直接运行时，worktree 里第二层及更深的目录被整体替换（移走或删除后再建同名目录，如 `modules/sub/`）后，其中的改动可能不再触发重建：目录在 Node 的递归 `fs.watch` 处理事件之前就被替换时，它仍监视旧目录。顶层目录（如 `modules/`）不受影响；Windows 上的预览由 Windows 侧监视并经 stdin 转发改动，也不受影响。
- `switch-to-configuration test` 不改变启动项；再次启动预览时，命令按 worktree 当时的内容重新构建虚拟机。
- 虚拟机启动后停在登录界面，用测试账号登录：用户名 `ely`，密码 `ely`。只用于本地虚拟机。

退出：关闭 QEMU 窗口，或在终端按 Ctrl+C。虚拟机的进程随之结束。按 Ctrl+C 后命令立即不再接收改动；监管进程给虚拟机的进程组和正在进行的重建的进程组都先发 SIGTERM，30 秒后仍有进程就发 SIGKILL，两组都清空后才释放锁；虚拟机自己退出时也一样。命令本身被强行结束（如 SIGKILL）时，监管进程照样结束这两组，清空后才释放锁。

若虚拟机或重建的进程在 SIGKILL 之后仍未退出（虚拟机已正常退出之后也一样），命令在 stderr 写 `[preview] <模式>: FAIL: <原因>; see <日志>` 并以非 0 退出，但锁会一直保留到这些进程退出为止；监管进程报告的其他失败也使命令以非 0 退出。在此期间再启动同一模式，会报 `another <模式> of this worktree is running`。查看残留进程：在 WSL 里运行 `ps -o pid,stat,etime,args -g <进程组>`，进程组号见启动时输出的 `VM process group:` 一行。

自检：`node tools/preview.mjs --selftest` 在 `shell/` 的副本上无窗口启动虚拟机，检查桌面，测两次 QML 重载的耗时；再启动一个配置根不同的 Quickshell 代替锁屏，在 `.vm/selftest/flake/`（worktree 的快照，worktree 里的文件不改）里改 `design/tokens.json` 的 `radius.xl`，测从重建到切换完成的耗时，确认切换核对的三件事都已达成、圆角和 shell 读到的 token 是新值、代替锁屏的进程仍在；然后写入语法错误，确认错误打印出来、虚拟机保持原配置；最后关机。`node tools/verify.mjs` 的 run 阶段会运行它。

对照：`node tools/reference.mjs` 启动只用于对照的虚拟机（独立的 flake `reference/`，NixOS + Hyprland 里运行 caelestia shell，开机进入桌面），在窗口里查看；加 `--capture` 时无窗口启动，自动走一遍各界面，把静态截图和逐帧序列（带时间戳的 PNG 与 `index.json`）写到 `.cache/reference/<界面>/`，然后关机。它的文件在 `.vm/reference/`，不进 verify，不占用 TCP 端口，可以和预览同时运行；截图与帧不入库，用法见 `docs/design.md` 第 0 节。

## 虚拟机文件的位置

- 预览：`<worktree>/.vm/preview/`，其中 `disk.qcow2` 是磁盘，`tmp/` 放套接字和临时文件。磁盘在两次预览之间保留。
- 自检：`<worktree>/.vm/selftest/`，每次自检重新创建。
- 输出：虚拟机和监管进程的 stdout/stderr 在日志文件 `<worktree>/.vm/<模式>.log` 里，不进终端；最近一次重建的输出在 `<worktree>/.vm/<模式>/rebuild.stdout` 和 `rebuild.stderr` 里；启动时打印其路径。下一次同模式运行取得锁后会清空它。失败时，命令在 stderr 写失败原因和这个路径。
- 这些文件都在 worktree 所在的盘上（例如 E:）；在 Windows 上由 WSL 经 `/mnt/e/...` 访问。
- 不占用 TCP 端口。宿主只通过 `.vm/<模式>/tmp/qga.sock` 与虚拟机通信。多个 worktree 可以同时运行预览和自检。

## 锁屏

锁屏是独立进程：`ely-lock` 把它作为用户单元 `ely-lock-<Hyprland 实例>-<UUID>.service` 启动（`modules/nixos/ely-desktop/lock.nix`，配置根 `lock/`），主 shell 崩溃、重启或热重载都不影响已持有的锁。

锁屏进程自身崩溃时会话保持锁定，不自动恢复，需从其他 TTY 处理：Hyprland 进入 lockdead 状态，输入不会到达桌面；从其他 TTY 登录后结束该会话（例如 `loginctl terminate-session <会话>`），再重新登录。

放弃的验证尝试（超时、PAM 再次要求回答或报错）若留下 PAM 模块派生的外部进程（例如 `pam_exec` 运行的程序），锁屏不逐个清理它们：它们留在锁屏单元的 cgroup 里，解锁时锁屏单元结束，由 systemd 一并清理。

## 天气

顶栏的天气项默认不联网，只显示未设置状态。启用了系统设置修改功能时，可在启动器的“设置 → 天气位置”里按地名选择；也可在主机配置里写明位置（未启用时用此方式）：

```nix
ely.desktop.weather.location = {
  latitude = 31.23;
  longitude = 121.47;
  name = "上海";
};
```

- 设置后，shell 启动时和之后每 30 分钟向 Open-Meteo（https://open-meteo.com/ ，免费档，无需密钥）请求一次当前天气和 5 天预报。
- Open-Meteo 看得到经纬度（取 2 位小数）和本机 IP 地址；位置名不发出。
- 按 Enter 查找时，地名和本机 IP 地址会发给 Open-Meteo 地名接口；不按 Enter 不发送。
- 在设置里应用更改后天气立即更新，无需重新登录；直接改主机配置的，仍需重新登录或重启 shell 才会生效。
- 免费档只用于非商业用途。

Weather data by Open-Meteo.com（https://open-meteo.com/ ），按 CC BY 4.0 许可（https://creativecommons.org/licenses/by/4.0/ ）。地名数据来自 GeoNames（https://www.geonames.org ）。
