# Skill 清单规范

规范版本 6。依据 PRD 2.2、2.3、2.4、3，TASKS.md D49、D51、D60、D61、D62、D63、D67，Agent Skills 规范（agentskills.io/specification）。接口见 `docs/elyd.md`，存放位置见 `docs/ely-data.md` 第 7 节。

## 1. 目录

一个 Skill 是一个目录，目录名等于 `name`：

```
<name>/
  SKILL.md        # 必需：frontmatter + 说明
  scripts/        # 可选：可执行脚本
  references/     # 可选：说明文档
  assets/         # 可选：模板、数据
```

与 Agent Skills 规范一致，ElyOS 不加别的文件。

## 2. `SKILL.md` frontmatter

Agent Skills 规范的六个字段：`name`（必需，1–64 个字符，只含小写字母 a–z、数字、连字符，不以连字符开头或结尾，不含连续连字符，等于目录名）、`description`（必需，1–1024 字符）、`license`、`compatibility`（≤ 500 字符）、`metadata`（字符串到字符串的映射）、`allowed-tools`。该规范的参考校验器拒绝其他顶层字段，所以 ElyOS 只加一个字段：`metadata.ely`，值是一行 JSON：`{"version": "<语义化版本号>", "permissions": <权限清单>}`（第 3 节）。

没有 `metadata.ely` 的外部 Skill 按版本 `0.0.0`、空清单处理：不能读写文件、不能联网、不能访问记忆和意图，只能处理输入并输出。

示例：

```markdown
---
name: git-workflow
description: Commit, branch and summarise changes in the current Git repository.
license: MIT
metadata:
  ely: '{"version":"1.0.0","permissions":{"files":{"read":["$CWD"],"write":["$CWD"]},"programs":["git"],"network":false,"memory":{"read":["terminal"],"write":[]},"intents":{"read":true,"write":false}}}'
---
```

## 3. 权限清单

`metadata.ely` 的 `permissions`，JSON 对象，字段都可省略，省略即无此权限：

| 字段 | 类型 | 含义 | 执行方式（T58） |
| --- | --- | --- | --- |
| `files.read`、`files.write` | 路径数组 | 可读、可写的目录或文件；可用 `$HOME`、`$CWD`（调用时的工作目录） | bubblewrap 只绑定这些路径；Landlock 按读写限制 |
| `programs` | 程序名数组 | 可执行的程序，从系统 PATH 解析为存储路径 | 只绑定这些程序及其闭包 |
| `network` | 布尔 | 能否联网 | 为假时独立网络命名空间，无网卡 |
| `memory.read`、`memory.write` | 记忆分类数组 | 可读、写的记忆分类 | 经 elyd 的 D-Bus 代理按分类授权 |
| `intents.read`、`intents.write` | 布尔 | 能否读、写意图 | 同上 |

- 运行者是主人会话里的 `ely-agent`（`docs/elyd.md` 第 1、3 节）。不变量：每个 Skill 以独立 UID 运行，bubblewrap + Landlock + seccomp，只能碰到清单允许的路径、程序与网络；一次运行绑定一份清单，Skill 对记忆与意图的访问按该次运行的清单授权，审计记 Skill 名与 `run`。
- 做法（T58，TASKS.md D61）：`ely-agent` 为每次运行起用户单元 `ely-skill-<run>.service`（`systemd-run --user --pipe --wait --collect`），运行 `ely-skill`（`pkgs/elyd/src/bin/ely-skill.rs`）：
  - 清单给了记忆或意图时先起 `xdg-dbus-proxy`（`--filter --talk=org.elyos.Ely`），套接字绑到沙箱的 `/run/ely-bus`；
  - `bwrap --unshare-all --unshare-user --die-with-parent --new-session --clearenv`，`network` 为真时 `--share-net` 并只读绑定 `/etc/resolv.conf`；UID、GID 为 `100000 + sha256(名) 前 4 字节按大端 mod 900000`，`PATH=/bin`、`HOME=/tmp`；
  - `programs` 从 `/run/current-system/sw/bin` 解析为存储路径，它们与 `ely-skill` 的闭包只读绑定，程序链接放 `/bin`；Skill 目录只读绑到 `/skill`；`files.read` 只读、`files.write` 读写绑定；新的 `/dev`、`/proc`，`/tmp` 为 tmpfs；运行目录里的空文件 `started` 绑到 `/run/ely-started`；工作目录为 `$CWD`，清单没给它时为 `/tmp`；
  - 沙箱里 `ely-skill confine` 先打开 `/run/ely-started`，再设 Landlock（只读：`/nix/store`、`/skill`、`/bin`、`/proc`、`/dev`、`files.read`；读写：`files.write`、`/tmp`、`/dev/null`；这些都不能执行；执行只给 `programs` 各自所在的存储路径（包）、它们经由的解释器（脚本的 `#!`、ELF 的 `PT_INTERP`）与 `/skill/scripts`；内核须完整执行 ABI 5，否则不运行）与 seccomp（挂载、ptrace、跨进程读写内存、内核模块、kexec、bpf、perf、密钥、`unshare`、`setns`、带新命名空间标志的 `clone`、swap、reboot、`open_by_handle_at`、`userfaultfd` 返回 `EPERM`；`clone3` 的标志 seccomp 读不到，返回 `ENOSYS`，C 库改用 `clone`），向 `/run/ely-started` 写一个字节并关闭（Landlock 不给它任何权限，命令打不开它），再 exec 命令。单元结束时 `started` 仍为空，即沙箱没建好，退出码记 125。脚本的 `#!` 解释器也要在 `programs` 里。
  - 已知局限：Landlock 只管 `execve` 与解释器的打开，不管 `mmap`；动态加载器（随程序获执行权）能直接加载可读的文件来运行。所以程序清单管的是 `PATH` 与 `execve`，文件、网络、系统调用与总线的边界由绑定挂载、Landlock 的读写、网络命名空间、seccomp 与 elyd 守住，不靠程序清单。
  - `systemd-run` 带 `--expand-environment=no`，命令行原样到达沙箱；单元 `BindsTo=ely-agent.service`、`Before=ely-agent.service`，`ely-agent` 停下时运行随之停下（`ely-agent` 先停，不会在停下时补发 `RunDone`），新的 `ely-agent` 在旧运行的单元停完后才启动；单元描述为 `Skill run <run>`，不含路径。
- 沙箱在启动时定形；命令的程序不在清单里时先请求（见下），允许则只为这次运行加绑这个程序。清单外的文件与网络由沙箱拦下，不请求；清单外的记忆分类与意图由 elyd 拒绝。
- `$CWD` 取 `Skills.Run` 的 `cwd` 参数。
- 运行时请求清单外的权限：`ely-agent` 带 `run` 调 `Agent.RequestPermission`，elyd 发确认请求（`docs/elyd.md` 第 3 节），用户允许只对这一次运行生效，拒绝则该操作不执行。
- 用户层 Skill 首次运行：`Skills.Run` 先列出清单的全部权限请用户确认，允许后记入 `skills.sqlite` 的 `first_run_confirmed`，以后不再询问；拒绝则不运行（T60，D63）。
- 清单的 sha256：`permissions`（没有为 `{}`）按键排序的紧凑 JSON 的 SHA-256 小写十六进制，即 `yq --front-matter=extract '.metadata.ely' SKILL.md | jq -cjS '.permissions // {}' | sha256sum`（D62）；记在 `skills.sqlite` 的 `permissions_sha256`；升级后清单变了，首次运行重新确认。

## 4. 三层

| 层 | 位置 | 来源 | 校验 |
| --- | --- | --- | --- |
| 系统 | `/nix/store`，由 `ely.skills.enable = [ "<名>" ... ]` 从 `skills/<名>` 构建 | 系统构建 | fs-verity（第 5 节）；随系统代回滚 |
| 用户 | `docs/ely-data.md` 第 7 节的 `user/` | `Skills.Install` | minisign 验签（第 5 节） |
| 进化 | `docs/ely-data.md` 第 7 节的 `evolved/trial/` → `evolved/accepted/` | L3 技能合成（T63） | 试用区不签名，加载时比对 `skills.sqlite` 记的 `nar_sha256` 与清单 sha256；通过测试且用户确认后转正，用本机密钥签名，此后按第 5 节验签 |

- 同名时系统层优先，其次用户层，再次进化层；被遮蔽的 Skill 在 `Skills.List` 里照常列出。
- 进化 Skill 的权限清单在生成时取自被合成的那段重复流程在 journal 里实际用到的程序、路径与接口（最小权限）；试用中的首次执行经 `ConfirmRequested` 人工确认（PRD 3 边界），超出清单的请求同第 3 节。
- 起草（T63，TASKS.md D67）：重复流程是同一应用的连续 2 到 5 条 `terminal` 条目，退出码都是 0、`cwd` 相同、相邻相隔不超过 10 分钟，命令文字相同的不重叠地出现至少 3 次；长的先取，已取流程里的一段不单独起草。Skill 名 `flow-<命令以换行连接的 SHA-256 前 8 位>`，`description` 为命令以 `; ` 连接，版本 `0.1.0`，`scripts/run` 为 `#!/bin/sh`、`set -e` 加各条命令，用 `Skills.Run(<名>, '["scripts/run"]', <目录>)` 在给的目录里执行。清单：`programs` 为 `sh` 与每条命令按 `|`、`;`、`&&`、`||` 分开后各段的第一个词（去掉路径），`files.read`、`files.write` 为 `["$CWD"]`，其余没有。

## 5. 签名与完整性（D49）

- 被签内容：Skill 目录的 NAR 流（`nix-store --dump <目录>` 的字节）。签名文件 `<名>.minisig` 与目录并列，不在目录里。
- 签名的可信注释：`name=<名> version=<version> permissions=<清单 sha256>`。验签后再核对这三项与目录内 `SKILL.md` 一致。
- 信任根：官方公钥 `/etc/ely/skills/trusted/*.pub`（`ely.skills.trustedKeys = { <名> = <公钥文件>; }`，随系统代回滚）；本机密钥对（第一次转正时生成，只签转正的进化 Skill）与第三方公钥（用户确认后加入），位置见 `docs/ely-data.md` 第 7 节。
- 用户层与已转正的进化层：安装与每次加载都验签；验签失败拒绝，审计记 `denied`。
- 用户层的安装（`Skills.Install`，D62）：NAR 与签名须是普通文件的描述符，至多 16 MiB 与 64 KiB；用信任根的公钥验签（只认预哈希签名，`minisign` 0.11 起的默认）；可信注释恰为上面三项、名字合第 2 节；NAR 的顶层是目录、不含符号链接，条目的父目录是前面的目录条目、路径不重复、每段非空且不是 `.`、`..`、至多 255 字节；解包到 `user/` 下的暂存目录，目录与可执行文件设为 0700、其余文件 0600（`docs/ely-data.md` 第 1 节），打包回 NAR 须与收到的逐字节相同；`SKILL.md` 合第 2 节（只有那六个字段，`name`、`description` 必有且不超长，`metadata` 的值都是字符串，`metadata.ely` 只有 `version` 与 `permissions`，版本是语义化版本号，清单与其中的 `files`、`memory`、`intents` 是对象），名字、版本、清单 sha256 与可信注释一致。通过后在一个 `skills.sqlite` 事务里记下，把目录与签名换入（与旧的原子交换），写审计，再提交；换入后任何一步失败都换回旧的，事务回滚；换回失败时暂存路径留下不删，日志写明，下次加载拒载。签名用不同算法或不同密钥 ID 的信任公钥跳过，换下一把。
- 用户层的加载：每次 `Skills.List` 把目录打包成 NAR，用当时的信任根验 `<名>.minisig`，核对 `SKILL.md` 与 `skills.sqlite` 记的 `nar_sha256`、`permissions_sha256`；不过的不列出，记错误日志（Skill 名与原因），审计 `denied`。
- 进化层的转正（`Skills.Promote`，T63a，D67 (6)）：L3 开着、试用中的这一版 Skill 复验通过、journal 里至少有一次它以 `succeeded` 结束的运行时，elyd 在 `keys/` 下没有完整的本机密钥对就生成一对（Ed25519、不加密、0600），用本机私钥对目录的 NAR 签名（可信注释同上），把签名写成 `evolved/accepted/<名>.minisig`（0600），把目录移到 `evolved/accepted/<名>/`，作为一代提交（`docs/ely-data.md` 第 8 节）；任何一步失败都把目录移回试用区、删去签名。已转正的加载：打包成 NAR，用本机公钥验签，核对 `SKILL.md` 与 `skills.sqlite` 记的 `nar_sha256`、`permissions_sha256`，同用户层。
- 吊销：官方公钥删选项后随下一代生效；第三方公钥删文件；本机密钥对删除后重新生成，旧密钥签的进化 Skill 验签失败，需重新转正。
- 系统层（D60）：`ely.skills.enable` 的每个 Skill 从 `skills/<名>` 复制进 Nix 存储；构建时对目录里每个文件算 fs-verity 摘要（`fsverity digest`，SHA-256，块大小 4096，无盐），连同存储路径与清单的 `permissions`（第 3 节，没有为 `{}`）写进 `/etc/ely/skills.json`：`{"<名>": {"path": "<存储路径>", "files": {"<相对路径>": "<小写十六进制摘要>"}, "permissions": {...}}}`。`skills/` 下没有这个名字的目录、或目录里有文件与目录以外的东西（如符号链接），构建失败；不依赖 `ely.ai.enable`。没有启用系统 Skill 时清单为 `{}`，也没有下面的启用服务。
- 启用：root 的 `ely-skills-verity.service` 在开机与每次切换配置（清单变了）时，对清单里每个还没受保护的文件 `fsverity enable`（同样的算法与块大小）；启用要可写的挂载，它只在自己的挂载命名空间里把文件所在的只读绑定挂载（NixOS 的 `/nix/store`）重新挂成可写；存储所在文件系统不支持 fs-verity 时它失败。ElyOS 的磁盘布局里 `/nix` 是 Btrfs 子卷，支持 fs-verity。
- 核验：elyd 每次列出或加载系统 Skill 时读 `/etc/ely/skills.json`，在存储路径下逐个列出条目：有文件与目录以外的条目、文件集合与清单不同、某个文件未受保护（`FS_IOC_MEASURE_VERITY` 报无）、算法不是 SHA-256、摘要与清单不符，都拒载并记错误日志（Skill 名与原因）。运行时 elyd 从核验时打开、量过摘要的文件描述符读内容写 NAR，受保护的文件不变，交出的就是核验过的内容。
- 随系统代回滚：清单在系统代里，回滚后用旧代的清单；旧代 Skill 的文件在它所在的代启用时已受保护，fs-verity 不会撤销。

## 6. 版本记录

| 规范版本 | 变化 |
| --- | --- |
| 1 | 初版。 |
| 2 | 第 5 节：系统层的启用与核验定稿（D60）。 |
| 3 | 第 3 节：沙箱的做法定稿（T58，D61）。 |
| 4 | 第 3 节：清单 sha256 的算法；第 5 节：用户层的安装与加载核验定稿（T59，D62）。 |
| 5 | 第 3 节：用户层 Skill 首次运行先确认（T60，D63）。 |
| 6 | 第 4 节：进化层的起草（T63，D67）。 |
| 7 | 第 5 节：进化层的转正与加载，本机密钥对在第一次转正时生成（T63a，D67 (6)）。 |
