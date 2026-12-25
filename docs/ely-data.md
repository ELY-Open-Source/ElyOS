# `/ely` 数据格式规范

规范版本 22。依据 PRD 2.1、2.4、3，TASKS.md D30、D49、D51、D58、D62、D64。`elyd` 是 `/ely` 的唯一写入方（PRD 2.2）；本规范约束 elyd 写出的文件。别的程序只经 `docs/elyd.md` 的接口访问，唯一例外是推理服务只读 `models`（第 1 节）。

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

- `entries.body`：`user`、`assistant` 是消息文本（`Chat.Start` 收到时写 `user`，`route`、`model` 为 NULL，回忆记忆的一轮记这一轮的 `route` 与 `model`，`docs/elyd.md` 第 5 节；回复完整结束时写 `assistant`，带 `route` 与 `model`，`docs/elyd.md` 第 3 节）；`tool_call`、`tool_result` 是 JSON；`skill_run` 是一次 Skill 运行的结束 `{"run", "skill", "input", "cwd", "exit"}`，`app` 是请求运行的应用，`session` 为空，`route`、`model` 为 NULL，与指向它的 `succeeded`（`exit` 为 0）或 `failed` 信号在一个事务里写（`ely-agent` 报告结束或离开总线时，清除取消的不写）；`terminal` 是 T53 转发的 `{"cwd", "command", "exit"}`，`session` 为空，`route`、`model` 为 NULL；`activity` 是 T54 采集的进程启动或文件打开 `{"event": "exec" | "open", "path"}`（`docs/elyd.md` 第 1 节），`app` 是做这件事的进程所在单元的应用 ID（`docs/elyd.md` 第 2 节的取法，取不到为 `unknown`），`session` 为空，`route`、`model` 为 NULL；`signal` 是 PRD 3 的结果信号 `{"entry", "signal": "adopted" | "edited" | "rejected" | "retried" | "succeeded" | "failed"}`，`entry` 是 `<日期>/<entries.id>`，来自 `Chat.Feedback`（指向这一轮的 `assistant` 条目，`adopted`、`edited`、`rejected`）、Skill 运行结果与 `Chat.Start` 的 `retry`（与这一轮的 `user` 条目在一个事务里写）。一轮对话发出的历史是本 `session` 的 `user`、`assistant` 条目，去掉 `retried` 信号指向的 `user` 条目及其后到下一条 `user` 之前的 `assistant` 条目。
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

`signer` 是验签所用公钥的 minisign 密钥 ID（16 位大写十六进制，与 `minisign` 显示的一致）；用户层 `Skills.Install` 写入时 `state` 为 `active`，重装时清单 sha256 不变才保留 `first_run_confirmed`，`generation` 为当时的当前代（D62）；`trial` 状态未签名，`signer` 为 NULL，`first_run_confirmed` 起草时为 0，`generation` 为起草时的当前代，加载时比对 `nar_sha256` 与 `permissions_sha256`（T63，D67 (4)）；转正后 `state` 为 `active`，`signer` 为本机密钥 ID，`generation` 为转正的代，回滚那一代时改回 `trial`、`signer` 为 NULL、`generation` 为回到的代（T63a，D67 (6)）。系统 Skills 在 Nix 存储，不进此表，`Skills.List` 对它们报 `first_run_confirmed` 为真（随系统声明启用，不另确认）。

`models/`：文件名 `<sha256>.gguf` 或 `<sha256>.safetensors`，sha256 是文件内容的十六进制摘要；`ely.ai.models.link` 开着时声明的模型是符号链接（`docs/elyd.md` 第 1 节）。`models.sqlite`：

建表语句：`pkgs/elyd/schema/models/1.sql`。

`base` 只用于 LoRA，指向它的基座模型。`active` 的 `lora` 行是启用的适配器，只认 `base` 为当前对话模型的（T64，TASKS.md D68 (1)）。L4 训练出的适配器（第 8 节，T64a）：`role` 为 `lora`，`name` 为 `LoRA on <对话模型的 name>`，`license` 同对话模型，`generation` 为训练结束时的当前代，记下时不启用；同一摘要已有记录时不再记。

`models.ini` 是推理服务（llama-server）的模型预设，由 elyd 在启动、清除后与记下训练出的适配器后写（记下适配器后让推理服务 `GET /models?reload=1` 重读；启动时推理服务在 elyd 之后才启动；清除后不重读，推理服务留着的旧节不再有请求指名，下次重读时去掉），0640，先写 `.models.ini.partial` 再换入：`version = 1`；各模型共用的一节 `[*]`（`threads` 为写它时本机 CPU 数的一半，向上取整，T82b）；对话模型一节 `[<sha256>]`（`model`）；嵌入模型一节（`model`、`embeddings = true`）；每个 `base` 为当前对话模型的适配器一节 `[<对话模型 sha256>-<适配器 sha256>]`（`model` 为对话模型、`lora` 为适配器），按适配器 sha256 排序。节名就是请求里的模型名。

## 8. evolution

建表语句：`pkgs/elyd/schema/evolution/1.sql`。

- 一代 = 一组 `changes`。`target` 是被改对象（`memory:<id>`、`profile:<key>`、`skill:<名>`、`model:<sha256>`）；`before`、`after` 是该对象改前、改后的 JSON，新增时 `before` 为 NULL，删除时 `after` 为 NULL。
- 恰有一代 `state = 'current'`：迁移 1 建根代（`id` 1，`summary` 为空），唯一索引 `generations_one_current` 拒绝第二个 `current`，换代与回滚先把旧的当前代改走。代沿 `parent` 成链；回滚只能回到当前代的祖先 G：从当前代沿 `parent` 往回到 G（不含 G），逐代、代内按 `changes.id` 倒序把对象恢复成 `before`，这些代标 `rolled_back`，G 标 `current`。之后提交的新代以 G 为 `parent`；已回滚的代不能再回到。
- `proposals.body` 是 JSON `{"summary", "changes": [{"target", "after"}]}`，由各层写进 `pending`（T62、T63、T64）：`target` 为 `memory`（新增一条）、`memory:<id>`、`profile:<key>`，`after` 是改后的对象，删除为 `null`；记忆的对象为 `{"kind", "scope", "text", "source_kind", "source_ref"}`，画像的为 `{"value"}`。`skill:` 只由转正写（下文），不是提议；`model:<sha256>`（64 位小写十六进制）的 `after` 为 `{"active": true | false}`（T64）。正文、每个改动与 `after` 的对象都须是 JSON 对象，`after` 不可省；记忆的 `kind`、`source_kind` 取第 5 节的值，`text` 不为空，来源同第 5 节：对话的 `source_ref` 是 journal 里的 `user` 或 `assistant` 条目，终端的是 `terminal` 条目，用户手动的为 `user`。不合这些的提议评测时标 `discarded`。`changes.before`、`after` 另带被改对象的时间与代：记忆为 `{"kind", "scope", "text", "source_kind", "source_ref", "created_at", "updated_at", "generation"}`，画像为 `{"value", "generation"}`；新增记忆的 `target` 记为写入后的 `memory:<id>`。
- L1 的提议（T62，TASKS.md D66）：一轮对话后从用户这一轮自己的话里抽取的记忆，每条一个提议，`summary` 为记忆文字，`target` 为 `memory`，对象的 `scope` 为 `personal`、`source_kind` 为 `conversation`、`source_ref` 为这一轮的 `user` 条目；与已有记忆或待评提议里新增记忆的文字相同（去掉首尾空白、不分大小写）的不提。合并去重：两条记忆文字相同（同上），或向量余弦距离不大于 0.05（相似度不低于 0.95）时，提一个删去较新那条（按 `created_at`，相同按 ID）的提议，`summary` 为被删的文字，`target` 为 `memory:<id>`、`after` 为 `null`；已有待评提议改它的不再提。L1 关着时都不提。
- L2 的提议（T62a，TASKS.md D66）：进化读全部 journal，为与已提交的值不同、且没有待评提议改它的画像键各提一个提议，`summary` 为 `<键>: <值>`，`target` 为 `profile:<键>`；L2 关着时不提。`route`：每个被信号标过 `adopted`、`edited` 或 `rejected` 的 `assistant` 条目（取最后一个信号），按它之前同一应用同一 `session` 最近的 `user` 条目分难易（`docs/elyd.md` 第 3 节 `Chat.Suggest`）、按条目的 `route` 分本地云端，值为 JSON `{"easy"|"hard": {"local"|"cloud": 采纳的比例}}`，比例保留两位小数，没有样本的组不写。`style`：被采纳与被拒绝的回答都有时，被采纳的平均字符数较少为 `short`，否则 `long`。`tools`：`terminal` 条目命令的第一个词（去掉路径）中最常用的 5 个，次数相同按名字，逗号连接。`hours`：`user` 条目在 elyd 本地时区里最多的 3 个小时，次数相同按小时，逗号连接。
- 一次进化（`docs/elyd.md` 第 3 节 `Evolution.Evolve`）依次：像 `Memory.Search` 一样给没有向量的记忆补上向量、提出重复记忆的删除（上条）、提出画像（上条）、起草试用 Skill（`docs/skills.md` 第 4 节，T63）、取评测例、训练 L4 适配器（下面 L4 的训练）、评测当前代、逐个评测提议、组代。
- 取评测例：读 `meta` 的 `eval_scanned`（读到的最后一条信号的引用，没有这一行即从头读）之后的 `signal` 条目，按分片日期与 `id` 先后；指向 `assistant` 条目的信号为 `adopted` 时取一例（已有同一 `source_ref` 的不再取），为 `edited` 或 `rejected` 时删去这一例及其 `eval_results`、`proposal_evals`。一例的 `source_ref` 是该 `assistant` 条目的引用，`input` 是同一应用同一 `session` 里它之前最近的 `user` 条目的文本，`expected` 是它的文本；取完把 `eval_scanned` 记为读到的最后一条信号的引用。`succeeded` 的 Skill 运行由 T63 取例。
- 评测一例：用本地对话模型（不发往云端，`temperature` 为 0），消息与带 `memory` 的 `Chat.Start` 相同：先是从被评测的记忆库按该例来源应用现在能读的分类回忆的记忆（`docs/elyd.md` 第 3 节、第 5 节），再是 `input`，不带会话历史。得分是回答与 `expected` 经本地嵌入模型所得向量的余弦相似度。被评测的记忆库是 `memory.sqlite` 当时的副本（`VACUUM INTO` `/ely/evolution/eval.sqlite`），提议的改动只写进副本，评完删除副本；复制时每条记忆都有向量（上条第一步）。
- 评测：没有评测例时不评测，提议留在 `pending`。当前代缺哪些例的结果就先补评进 `eval_results`；每个提议逐例评测，结果记进 `proposal_evals`，平均分记进 `proposals.score`；提议与当前代在同一组例上比平均分，低于当前代时 `status = 'discarded'`。关着的层（`layers`）的提议不评测，留在 `pending`；层在进化中途可能被关掉，评测一个提议前、记下它的分数前、组代写库时各在 `evolution.sqlite` 里再读一次，那时关着的不评测、不记分、不定去留，留在 `pending`；组代时有一个提议的层关了，这组都留在 `pending`，不成代。
- 组代：没被丢弃的提议按 `id` 顺序合在一个副本上整体逐例评测；平均分低于当前代（同一组例）时这些提议都标 `discarded`，不成代；不低于时成为新代：`parent` 是当前代，`summary` 是各提议的 `summary` 以换行连接，`score` 是这次的平均分，每例一行写进 `eval_results`；改动在一个事务里写进 `memory.sqlite`（记忆的 `generation` 为新代），`generations`、`changes`、`eval_results` 在 `evolution.sqlite` 的一个事务里写，把原当前代标 `past`、这些提议标 `accepted`；两个事务都写完才依次提交，先 `memory.sqlite`（`models.sqlite` 的事务夹在中间，见下面 L4 的提议）。写记忆的事务里记忆库已不同于整体评测所复制的（评测期间有记忆被增、改、删）时不成代，提议留在 `pending`，`Evolve` 返回 `Failed`。两次提交之间 elyd 中断时，记忆库里留下没有代记录的改动，elyd 启动时不修复（D64）。
- 回滚时记忆按 `before` 写回原 ID，不带向量，下次检索或进化前补上（同换嵌入模型后），所以回滚不用推理服务、elyd 启动时就能做（`docs/elyd.md` 第 3 节开机菜单）；`before` 为 NULL 的删除；画像同理。原 ID 上已是另一条记忆（`created_at` 与该改动 `after` 的不同，或 `after` 为 NULL 而 ID 上有记忆）时不动它，`before` 写成一条新 ID 的记忆，新 ID 大于现有记忆和 `changes` 里出现过的全部 ID（同一批写入的记忆 `created_at` 相同，沿用其中一条用过的 ID 会认错）；同一条记忆（原 ID 且 `created_at` 相同）在这次回滚里之后的改动跟到新 ID，没被回滚的代里它的 `changes.target` 改指新 ID。
- L4 的提议（T64，TASKS.md D68 (2)(3)）：`model:` 指向的须是第 7 节里 `role = 'lora'`、`base` 为当前对话模型的记录，否则标 `discarded`。评测同其他提议，模型用这一提议之后启用的适配器那一节（基线与补评用当前启用的；只停用则用对话模型）；组代时按提议顺序依次应用各自的 `model:` 改动来定。成代时在 `models.sqlite` 的一个事务里改 `active`：启用一个而原先启用的是另一个时，先记一条 `model:<原先的>` 由 `{"active":true}` 改为 `{"active":false}`，再记这一条，`before` 为它原先是否启用；三个事务都写完才依次提交：`memory.sqlite`、`models.sqlite`、`evolution.sqlite`。回滚按 `before` 改回 `active`，`models.sqlite` 在记忆之后、进化之前提交。
- L3 的转正（T63a，TASKS.md D67 (6)，`docs/skills.md` 第 5 节）：不经评测，直接成为新代：`parent` 是当前代，`summary` 为 `skill <名>`，`score` 为 NULL，没有 `eval_results`；一条改动 `layer` 为 `L3`、`target` 为 `skill:<名>`，`before`、`after` 为 `{"state", "nar_sha256"}`（`trial` 与 `active`）。`generations`、`changes` 在 `evolution.sqlite` 的一个事务里写，`skills` 的那行在 `skills.sqlite` 的一个事务里改，都写完才依次提交，先 `skills.sqlite`；`evolution.sqlite` 提交失败时把那行改回 `trial`、`signer` 为 NULL、`generation` 为起草时的代，再把目录移回试用区、删去签名。回滚这一代时把目录移回 `evolved/trial/<名>/`、删去签名，`skills` 那行同第 7 节。
- L4 的训练（T64a，TASKS.md D68 (4)(5)）：依次要 L4 开、声明了 `ely.ai.models.chat.base`、插电（`/sys/class/power_supply` 下有 `type` 为 `Mains` 且 `online` 为 1 的，或一个 `Mains` 都没有）、logind 的 `Manager.IdleHint` 为真、评测例不少于 `ely.ai.finetune.minCases`、没有 `pending` 的 L4 提议；第一条不满足的写进日志，不训练。训练不持清除的锁：elyd 在自己的临时目录里把每个评测例写成一行 `{"prompt": <输入>, "reply": <期望的回复>}`，运行 `ely-finetune <Hugging Face 目录> <数据> <输出>`，产出 f16 GGUF 适配器；结束后持锁查清除，再复制进 `models/`、记进 `models.sqlite`（第 7 节）、重写 `models.ini`，写一个 `pending` 的 L4 提议 `{"summary": "lora <sha256>", "changes": [{"target": "model:<sha256>", "after": {"active": true}}]}`，随后让推理服务重读预设；这一提议在同一次进化里评测。临时目录不论成败都删去；训练失败时 `Evolve` 返回 `Failed`。
- `profile` 是 L2 的画像与路由偏好。`layers` 是四层各自的开关（PRD 3），没有行时 L1、L2、L3 开，L4 关。`meta` 的 `local_only` 是“只用本地”（`true` 或 `false`，没有这一行即 `false`），由 `Chat.SetLocalOnly` 写（`docs/elyd.md` 第 3 节）。
- `config_proposals` 是“配置变更提议”（PRD 3 边界）：`id` 是 `ely-configd` 的提议 ID，`patch` 的格式见 `docs/elyd.md` 第 6 节；elyd 新建时写 `pending`，此后按配置通道的结果信号改状态（`Applied` → `applied`，`Rejected` → `rejected`，`Failed`、`RolledBack` → `failed`）；主人直接提的提议由 `Proposed` 信号建行。漏收了信号的，elyd 启动时与通道重启时补上（`docs/elyd.md` 第 6 节）。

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
| 12 | 第 4 节：`skill_run` 条目与运行结果信号，`Chat.Feedback` 的信号指向 `assistant` 条目；第 8 节：提议与改动的格式、取评测例、评测一例的做法、提议的校验、新代整体评测不低于当前代才成代（T45 未解决 (1)）、评测期间记忆库有改动或层被关掉不成代、组代的两个事务、回滚写回记忆与 ID 被占用时的改指、`layers` 的默认值（T61，D64）。各库结构版本不变。 |
| 13 | 第 8 节：回滚写回的记忆不带向量，之后补上（T61b，D65）。各库结构版本不变。 |
| 14 | 第 8 节：L1 抽取的记忆与合并去重的提议，进化先补向量、再提去重（T62，D66）。各库结构版本不变。 |
| 15 | 第 8 节：L2 画像四个键与它们的提议（T62a，D66）。各库结构版本不变。 |
| 16 | 第 8 节：进化中起草试用 Skill（T63，D67）。各库结构版本不变。 |
| 17 | 第 7 节：转正后的 `skills` 行；第 8 节：L3 转正成代与回滚（T63a，D67 (6)）。各库结构版本不变。 |
| 18 | 第 7 节：启用的 LoRA 适配器与 elyd 写的 `models.ini`；第 8 节：`model:` 改动、L4 提议的评测、成代与回滚（T64，D68）。各库结构版本不变。 |
| 19 | 第 7 节：训练出的适配器的记录，`models.ini` 的重读；第 8 节：L4 的训练（T64a，D68 (4)(5)）。各库结构版本不变。 |
| 20 | 第 8 节：回滚给记忆的新 ID 避开 `changes` 里出现过的（T79a）。各库结构版本不变。 |
| 21 | 第 7 节：`models.ini` 的 `[*]` 一节，推理用一半的 CPU（T82b）；模型文件可以是符号链接（T82）。各库结构版本不变。 |
| 22 | 第 8 节：`config_proposals` 漏收信号后的补同步（T85a）。各库结构版本不变。 |
