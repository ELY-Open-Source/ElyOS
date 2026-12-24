## 门禁

完成的唯一证据是 verify 通过。命令：`node tools/verify.mjs`

verify 在开发机（Windows + WSL）和 Linux 上是同一条命令：用项目自己的语言或任务运行器写，不用 shell 脚本，不写死路径分隔符和系统命令。CI 只在 Linux 上跑 verify。

verify 的完整形态依次跑：格式和 lint、类型检查、构建、测试、一次真实运行（启动应用或示例，走通主流程后关掉，只连本地或测试资源）、本仓库的机械规则；不适用的环节跳过。退出码非 0 就是没完成。它要能在多个 worktree 里同时跑：端口和数据目录不写死，不扫描 `.cindy-worktrees/`。

机械规则用现成的 lint、工具和测试来查，不自己写解析器；这样查不了的，留在下面当文字规则。由 verify 检查的有：手写的源码单文件不超过 1000 行；没有未使用的代码；测试驱动脚本只经 `elapse` 等待时间流逝，不另调 sleep；`fail`、`wait_until_fails` 的命令不经管道（非字面量的命令、引号里嵌套的 shell 查不了）；规范（`docs/`）头部的版本号等于版本表最后一行。

## 技术栈

- 系统：NixOS 26.11 flake，Hyprland 0.57.2；一方包在 `pkgs/`，NixOS 选项在 `modules/nixos/`（`ely.*`），用户层在 `modules/home/`（home-manager）。
- 桌面外壳：Quickshell（QML），见 `shell/`。
- Hyprland 插件：C++（`pkgs/ely-hyprland`，对系统的 Hyprland 构建，D59）。
- 显卡驱动：有 NVIDIA 显卡的机器默认用官方驱动，不用 nouveau（D90）；其余用内核自带的。
- 系统程序与自研应用：Rust（rust-overlay 按 `rust-toolchain.toml`，crane 构建）；有界面的用 GPUI + Ely-GPUI-Components。
- 二进制缓存：Cachix（D34、D92），`.github/workflows/cache.yml` 推送，`ely.cache` 取用。
- 日常应用不自研：Omarchy 的应用（C++/Qt，自己打包）与 Google Chrome（D84）。
- AI 层：elyd 系统服务独占 `/ely`，接口为 D-Bus 与 MCP（`docs/elyd.md`）。
- SDK：`pkgs/ely-sdk`，Rust（zbus）、Python（jeepney）、TypeScript（Node，dbus-next，npm 依赖经 `buildNpmPackage` 锁定）三种，都从同一份 D-Bus 内省 XML 生成（`docs/elyd.md` 第 8 节）。

## 规则

只写机器查不了的，最多 12 条。

1. 不猜。API、接口、需求先查代码和文档；能复用就不新建。
2. 只做要求的。不加抽象层，不留扩展点，不改无关代码。
3. 错误必须暴露。不吞错，不兜底，修根因；定位不到就补日志并回报 BLOCKED。关键路径留日志。
4. 修 bug 先写一个会失败的测试，优先写成属性测试，再改代码。
5. 不放宽检查。不跳过测试，不加重试，不删断言。
6. 不在项目目录外写任何东西，工具链自己的缓存除外。
7. 用户可见文案用任务说明里的原文；缺了就回报 BLOCKED，不自己写。
8. 注释最多 1 行，非必要不写；文档注释除外。
9. 主 agent 在主分支上逐条实现（TASKS.md D16）；Worker 只读，不改文件。
10. 名字、数值、口径只在一处写明，别处引用其出处；改它时全仓搜旧值，引用处在同一次提交里改完。

## 自进化

同一类问题出现两次，由 lead 另开一条任务：把它写成 verify 里的一项检查，同时删掉它取代的文字。查不了的，才加一行文字：写的人要守的加进「规则」，审的人要查的加进 REVIEW.md「项目专属」，各满 12 条先删再加。放宽或删除检查、改 REVIEW.md 的其他部分，只能在回报里提案，由人决定。
