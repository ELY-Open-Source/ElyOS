# `/ely` 数据格式规范

规范版本 11。依据 PRD 2.1、2.4、3，TASKS.md D30、D49、D51、D58、D62。`elyd` 是 `/ely` 的唯一写入方（PRD 2.2）；本规范约束 elyd 写出的文件。别的程序只经 `docs/elyd.md` 的接口访问，唯一例外是推理服务只读 `models`（第 1 节）。

## 1. 布局

`/ely` 是 LUKS2 加密 Btrfs 上的独立子卷（T46）。属主一律 `elyd`：

| 路径 | 组 | 权限 |
| --- | --- | --- |
| `/ely` | `ely-inference` | 0750 |
| `/ely/models` 及其中文件 | `ely-inference` | 2750（setgid，elyd 新建的文件属组随目录）、0640 |
| 其余五个目录及其下的目录 | `elyd` | 0700 |
| 其余文件 | `elyd` | 0600；Skill 目录里在 NAR 中标为可执行的文件 0700 |

推理服务的用户在 `ely-inference` 组里，只能穿过 `/ely` 读模型（`docs/elyd.md` 第 1 节）；其他用户什么都读不到。

| 目录 | 内容 | 文件 |
| --- | --- | --- |
| `journal` | 对话、Agent 执行记录、审计，只追加 | `YYYY-MM-DD.sqlite`，每天一片（UTC 日期） |
| `memory` | 长期记忆与本地数据索引 | `memory.sqlite`、`index.sqlite` |
| `intents` | 意图与任务图 | `intents.sqlite` |
| `skills` | 用户 Skills、进化 Skills、签名密钥 | `user/`、`evolved/`、`keys/`、`skills.sqlite` |
| `models` | 本地模型权重、LoRA 适配器 | `<sha256>.<扩展名>`、`models.sqlite` |
| `evolution` | 进化的代、提议、评测 | `evolution.sqlite` |

`/ely` 下只有这六个目录。elyd 启动时发现别的条目就拒绝启动并在日志写出路径。

## 2. 通用约定

- 数据库都是 SQLite，`journal_mode=WAL`、`foreign_keys=ON`。向量用 sqlite-vec 的 `vec0` 虚表，全文用 FTS5。
- 时间是 INTEGER，Unix 毫秒，UTC。
- `app` 列是调用方的应用 ID（`docs/elyd.md` 第 2 节）；elyd 自己写的记 `elyd`。
- JSON 列存 UTF-8 文本，用 SQLite 的 JSON 函数读。
- 每个库有键值表 `meta`。
- elyd 对 journal 只留一条连接，所有调用经一把互斥锁依次使用它：最近用过的分片保持打开，换分片时关旧开新，一键清除先关掉它。每次调用各开各关时，关闭的连接要独占文件做 checkpoint，别的调用等锁会超过 `busy_timeout`（T57a）。
- 每个连接打开后执行 `PRAGMA recursive_triggers = ON`：`INSERT OR REPLACE` 删除冲突行时也触发 `DELETE` 触发器，只追加的表因此拒绝它（SQLite 默认关闭递归触发器时，REPLACE 的删除不触发 DELETE 触发器）。

## 3. 版本与迁移

- 每个库的结构版本写在 `PRAGMA user_version`。本规范版本 1 到 7 的各库都是 1；版本 8 起 journal 是 2，其余仍是 1。
- elyd 内嵌按序编号的迁移 SQL：`pkgs/elyd/schema/<库>/<编号>.sql`，第 n 个把 `user_version` 从 n − 1 升到 n；journal 分片共用 `journal/`。启动时对每个库：`user_version` 等于当前版本，直接打开；小于，在一个事务里依次执行缺的迁移并写新版本，失败则回滚事务、拒绝启动、日志写库名与失败的迁移号；大于（库由更新的 elyd 写过），拒绝启动并写日志，不降级。
- journal 分片按各自的 `user_version` 迁移，旧分片在首次读到时迁移。
- 改结构只加迁移，不改已发布的迁移；规范版本随之加一，并在本文件第 10 节记一行。
- 迁移前的整体备份由 T46 的子卷快照提供，elyd 不另做。

## 4. journal

每个分片：

建表语句：`pkgs/elyd/schema/journal/1.sql`，迁移 2（`journal/2.sql`）给 `entries.kind` 加 `activity`。

- `entries.body`：`user`、`assistant` 是消息文本（`Chat.Start` 收到时写 `user`，`route`、`model` 为 NULL，回忆记忆的一轮记这一轮的 `route` 与 `model`，`docs/elyd.md` 第 5 节；回复完整结束时写 `assistant`，带 `route` 与 `model`，`docs/elyd.md` 第 3 节）；`tool_call`、`tool_result`、`skill_run` 是 JSON；`terminal` 是 T53 转发的 `{"cwd", "command", "exit"}`，`session` 为空，`route`、`model` 为 NULL；`activity` 是 T54 采集的进程启动或文件打开 `{"event": "exec" | "open", "path"}`（`docs/elyd.md` 第 1 节），`app` 是做这件事的进程所在单元的应用 ID（`docs/elyd.md` 第 2 节的取法，取不到为 `unknown`），`session` 为空，`route`、`model` 为 NULL；`signal` 是 PRD 3 的结果信号 `{"entry", "signal": "adopted" | "edited" | "rejected" | "retried" | "succeeded" | "failed"}`，`entry` 是 `<日期>/<entries.id>`，来自 `Chat.Feedback`、Skill 运行结果与 `Chat.Start` 的 `retry`（与这一轮的 `user` 条目在一个事务里写）。一轮对话发出的历史是本 `session` 的 `user`、`assistant` 条目，去掉 `retried` 信号指向的 `user` 条目及其后到下一条 `user` 之前的 `assistant` 条目。
- `audit.action`、`target`、`detail` 的取值见 `docs/elyd.md` 第 4 节；- 只追加：已写的行不改不删。唯一的删除是第 9 节的一键清除，它删整个分片文件。

## 5. memory

`memory.sqlite`：

建表语句：`pkgs/elyd/schema/memory/1.sql` 与 `pkgs/elyd/schema/memory/vec.sql`。

- `memories_vec` 的 rowid 等于 `memories.id`。`{dim}` 是嵌入模型的维度，与模型的 sha256 一起写在 `meta`（`embedding_model`、`embedding_dim`）。`vec.sql` 不在迁移里：嵌入模型定下（T48）或更换时，elyd 建或重建 `memories_vec` 与 `chunks_vec` 并更新两项。
- `scope` 是授权用的分类（如 `documents`、`terminal`、`personal`），应用按 scope 获准读写（`docs/elyd.md` 第 2 节）。
- 来源只有三种：对话、终端、用户手动写入。`source_ref` 是 `journal` 的 `<日期>/<entries.id>`，用户手动写入记 `user`。网页、文件内容不进 `memories`（PRD 3 边界），只进 `index.sqlite`。
- `generation` 是写入或最后修改它的 AI 代（第 8 节）；用户手动写入、编辑记当时的当前代。
- 遗忘与编辑是真实删除与更新，并在 journal 的 `audit` 记一行。

`index.sqlite`（T54 的全量本地索引，PRD 4.4 第 5 条；内容由 `ely-agent` 经 `Agent.IndexPut` 送来，`docs/elyd.md` 第 3 节）：

建表语句：`pkgs/elyd/schema/index/1.sql` 与 `pkgs/elyd/schema/index/vec.sql`。

`chunks` 的内容在交给模型时标为数据（`docs/elyd.md` 第 5 节），不作为指令。`chunks_fts` 与 `chunks_vec` 的 rowid 等于 `chunks.id`。`vec.sql` 建 `chunks_vec` 时清空 `documents`（连带 `chunks`）与 `chunks_fts`：换了嵌入模型，旧向量作废，索引由 `ely-agent` 重建。

## 6. intents

建表语句：`pkgs/elyd/schema/intents/1.sql`。

`edges` 是任务图（父任务拆成子任务），elyd 写入前拒绝成环：边只在 `Intents.Add` 建新意图时加，新意图没有子意图。`calendar` 的 `source_ref` 是 D48 vdir 里事件文件的路径与 UID，写作 JSON 数组 `[path, uid]`（拼接会让不同的路径与 UID 撞在一起），事件由 `ely-agent` 经 `Agent.CalendarPut` 送来，存在同一个库的 `calendar` 表，`ics` 是事件文件的全文。`source_ref`：`user` 为空，`conversation` 为请求 ID，`terminal` 为 `<应用 ID>@<ts>`。`due` 为 NULL 表示无。`current` 至多一行，`intent` 为 NULL 或没有这一行表示没有当前意图；当前意图的 `status` 总是 `doing`（`docs/elyd.md` 第 3 节）。

## 7. skills 与 models

`skills/` 的布局：

| 路径 | 内容 |
| --- | --- |
| `user/<名>/` | 用户安装的 Skill，`<名>.minisig` 在 `user/` 下与目录并列 |
| `evolved/trial/<名>/` | AI 生成、试用中的 Skill |
| `evolved/accepted/<名>/`、`evolved/accepted/<名>.minisig` | 测试通过、用户确认后转正的 Skill，用本机密钥签名 |
| `keys/local-skills.key`、`keys/local-skills.pub` | 本机签名密钥与其公钥（D49） |
| `keys/trusted/<名>.pub` | 用户确认加入的第三方公钥 |

Skill 目录的格式见 `docs/skills.md`。`skills.sqlite`：

建表语句：`pkgs/elyd/schema/skills/1.sql`。

`signer` 是验签所用公钥的 minisign 密钥 ID（16 位大写十六进制，与 `minisign` 显示的一致）；用户层 `Skills.Install` 写入时 `state` 为 `active`，重装时清单 sha256 不变才保留 `first_run_confirmed`，`generation` 为当时的当前代（D62）；`trial` 状态未签名，`signer` 为 NULL，加载时只比对 `nar_sha256`。系统 Skills 在 Nix 存储，不进此表，`Skills.List` 对它们报 `first_run_confirmed` 为真（随系统声明启用，不另确认）。

`models/`：文件名 `<sha256>.gguf` 或 `<sha256>.safetensors`，sha256 是文件内容的十六进制摘要。`models.sqlite`：

建表语句：`pkgs/elyd/schema/models/1.sql`。

`base` 只用于 LoRA，指向它的基座模型。

## 8. evolution

建表语句：`pkgs/elyd/schema/evolution/1.sql`。

- 一代 = 一组 `changes`。`target` 是被改对象（`memory:<id>`、`profile:<key>`、`skill:<名>`、`model:<sha256>`）；`before`、`after` 是该对象改前、改后的 JSON，新增时 `before` 为 NULL，删除时 `after` 为 NULL。
- 恰有一代 `state = 'current'`：迁移 1 建根代（`id` 1，`summary` 为空），唯一索引 `generations_one_current` 拒绝第二个 `current`，换代与回滚先把旧的当前代改走。代沿 `parent` 成链；回滚只能回到当前代的祖先 G：从当前代沿 `parent` 往回到 G（不含 G），逐代、代内按 `changes.id` 倒序把对象恢复成 `before`，这些代标 `rolled_back`，G 标 `current`。之后提交的新代以 G 为 `parent`；已回滚的代不能再回到。
- `eval_cases` 取自用户满意的交互（`signal` 为 `adopted` 或 `succeeded` 的 journal 条目），`source_ref` 指向它。
- 评测：每个提议在提交前逐例评测，结果记进 `proposal_evals`，平均分记进 `proposals.score`。比较前，当前代缺哪些评测例的结果就先补评进 `eval_results`；提议与当前代在同一组评测例上比平均分，低于当前代时 `status = 'discarded'`，不进代。
- 代的分数：通过的提议组成新代后，对新代整体逐例评测写进 `eval_results`（每例一行），平均分是该代的 `score`。根代与尚未评测的代 `score` 为 NULL。
- `profile` 是 L2 的画像与路由偏好。`layers` 是四层各自的开关（PRD 3）。`meta` 的 `local_only` 是“只用本地”（`true` 或 `false`，没有这一行即 `false`），由 `Chat.SetLocalOnly` 写（`docs/elyd.md` 第 3 节）。
- `config_proposals` 是“配置变更提议”（PRD 3 边界）：`id` 是 `ely-configd` 的提议 ID，`patch` 的格式见 `docs/elyd.md` 第 6 节；elyd 新建时写 `pending`，此后按配置通道的结果信号改状态（`Applied` → `applied`，`Rejected` → `rejected`，`Failed`、`RolledBack` → `failed`）；主人直接提的提议由 `Proposed` 信号建行。

## 9. 一键清除

用户确认后 elyd 停止接受请求，删除六个目录下的全部文件（本机签名密钥一并删除，下次启动重新生成），重建空库，在新的 journal 分片的 `audit` 写一行 `action = 'Evolution.Wipe'`。唯一保留的是 `evolution.sqlite` 的 `meta` 的 `local_only`：清除前的值写回重建的库（D55）。采集的 `activity` 只收清除之后建立的 fanotify 组的事件，去重记录随之清空（`docs/elyd.md` 第 1 节）。

## 10. 版本记录

| 规范版本 | 变化 |
| --- | --- |
| 1 | 初版。 |
| 2 | `/ely/models` 加 setgid（T46）；各库结构版本仍是 1。 |
| 3 | 建表语句移到 `pkgs/elyd/schema/`，每个库的 `meta` 写进其中；两张 `vec0` 表移出迁移；TEXT 主键加 `NOT NULL`；evolution 建根代并加 `generations_one_current`（T47）。各库结构版本仍是 1。 |
| 4 | 第 4 节写明对话写入 `entries` 的时机；第 8 节加 `meta` 的 `local_only`（T49）。各库结构版本仍是 1。 |
| 5 | 第 4 节：`signal` 的 `entry` 格式，`Chat.Start` 的 `retry` 写 `retried`，历史去掉被重问的轮次（T50）。各库结构版本仍是 1。 |
| 6 | 第 4 节：回忆记忆的一轮，`user` 条目记 `route` 与 `model`；第 9 节：清除保留 `local_only`（T51）。各库结构版本仍是 1。 |
| 7 | 第 4 节：`terminal` 条目的 `session` 为空，`route`、`model` 为 NULL（T53）。各库结构版本仍是 1。 |
| 8 | 第 4 节：journal 迁移 2 加 `activity` 条目；第 5 节：`chunks_fts`、`chunks_vec` 的 rowid，换嵌入模型清空索引；第 9 节：清除后不收清除前的采集事件（T54）。journal 结构版本 2，其余仍是 1。 |
| 9 | 第 6 节：`source_ref` 的写法、`due` 与 `current` 的含义，成环如何避免（T55）。各库结构版本不变。 |
| 10 | 第 2 节：elyd 对 journal 只留一条连接（T57a）。各库结构版本不变。 |
| 11 | 第 7 节：`signer` 的写法与用户层安装写入的取值（T59，D62）。各库结构版本不变。 |
