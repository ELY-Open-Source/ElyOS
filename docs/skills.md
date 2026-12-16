# Skill 清单规范

规范版本 1。依据 PRD 2.2、2.3、2.4、3，TASKS.md D49、D51，Agent Skills 规范（agentskills.io/specification）。接口见 `docs/elyd.md`，存放位置见 `docs/ely-data.md` 第 7 节。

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

- 运行者是主人会话里的 `ely-agent`（`docs/elyd.md` 第 1、3 节）。不变量：每个 Skill 以独立 UID 运行，bubblewrap + Landlock + seccomp，只能碰到清单允许的路径、程序与网络；一次运行绑定一份清单，Skill 对记忆与意图的访问按该次运行的清单授权，审计记 Skill 名与 `run`。具体做法由 T58 定稿并回写本节。
- `$CWD` 取 `Skills.Run` 的 `cwd` 参数。
- 运行时请求清单外的权限：`ely-agent` 带 `run` 调 `Agent.RequestPermission`，elyd 发确认请求（`docs/elyd.md` 第 3 节），用户允许只对这一次运行生效，拒绝则该操作不执行。
- 清单的 sha256 记在 `skills.sqlite` 的 `permissions_sha256`；升级后清单变了，首次运行重新确认。

## 4. 三层

| 层 | 位置 | 来源 | 校验 |
| --- | --- | --- | --- |
| 系统 | `/nix/store`，由 `ely.skills.enable = [ "<名>" ... ]` 从 `skills/<名>` 构建 | 系统构建 | fs-verity（第 5 节）；随系统代回滚 |
| 用户 | `docs/ely-data.md` 第 7 节的 `user/` | `Skills.Install` | minisign 验签（第 5 节） |
| 进化 | `docs/ely-data.md` 第 7 节的 `evolved/trial/` → `evolved/accepted/` | L3 技能合成（T63） | 试用区不签名，加载时比对 `skills.sqlite` 记的 `nar_sha256`；通过测试且用户确认后转正，用本机密钥签名，此后按第 5 节验签 |

- 同名时系统层优先，其次用户层，再次进化层；被遮蔽的 Skill 在 `Skills.List` 里照常列出。
- 进化 Skill 的权限清单在生成时取自被合成的那段重复流程在 journal 里实际用到的程序、路径与接口（最小权限）；试用中的首次执行经 `ConfirmRequested` 人工确认（PRD 3 边界），超出清单的请求同第 3 节。

## 5. 签名与完整性（D49）

- 被签内容：Skill 目录的 NAR 流（`nix-store --dump <目录>` 的字节）。签名文件 `<名>.minisig` 与目录并列，不在目录里。
- 签名的可信注释：`name=<名> version=<version> permissions=<清单 sha256>`。验签后再核对这三项与目录内 `SKILL.md` 一致。
- 信任根：官方公钥 `/etc/ely/skills/trusted/*.pub`（`ely.skills.trustedKeys`，随系统代回滚）；本机密钥对（elyd 首次启动生成，只签转正的进化 Skill）与第三方公钥（用户确认后加入），位置见 `docs/ely-data.md` 第 7 节。
- 用户层与已转正的进化层：安装与每次加载都验签；验签失败拒绝，审计记 `denied`。
- 吊销：官方公钥删选项后随下一代生效；第三方公钥删文件；本机密钥对删除后重新生成，旧密钥签的进化 Skill 验签失败，需重新转正。
- 系统层：不变量：系统 Skill 的每个文件都受 fs-verity 保护，加载前核验其摘要与构建时记录的一致，未受保护或不符都拒载。启用与核验的具体做法由 T57 定稿并回写本节。

## 6. 版本记录

| 规范版本 | 变化 |
| --- | --- |
| 1 | 初版。 |
