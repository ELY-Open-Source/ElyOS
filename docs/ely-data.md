# `/ely` 数据格式规范

规范版本 2。依据 PRD 2.1、2.4、3，TASKS.md D30、D49、D51。`elyd` 是 `/ely` 的唯一写入方（PRD 2.2）；本规范约束 elyd 写出的文件。别的程序只经 `docs/elyd.md` 的接口访问，唯一例外是推理服务只读 `models`（第 1 节）。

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
- 每个库有 `meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)`。
- 每个连接打开后执行 `PRAGMA recursive_triggers = ON`：`INSERT OR REPLACE` 删除冲突行时也触发 `DELETE` 触发器，只追加的表因此拒绝它（SQLite 默认关闭递归触发器时，REPLACE 的删除不触发 DELETE 触发器）。

## 3. 版本与迁移

- 每个库的结构版本写在 `PRAGMA user_version`。本规范版本 1、2 的各库都是 1。
- elyd 内嵌按序编号的迁移 SQL。启动时对每个库：`user_version` 等于当前版本，直接打开；小于，在一个事务里依次执行缺的迁移并写新版本，失败则回滚事务、拒绝启动、日志写库名与失败的迁移号；大于（库由更新的 elyd 写过），拒绝启动并写日志，不降级。
- journal 分片按各自的 `user_version` 迁移，旧分片在首次读到时迁移。
- 改结构只加迁移，不改已发布的迁移；规范版本随之加一，并在本文件第 10 节记一行。
- 迁移前的整体备份由 T46 的子卷快照提供，elyd 不另做。

## 4. journal

每个分片：

```sql
CREATE TABLE entries (
  id INTEGER PRIMARY KEY,
  ts INTEGER NOT NULL,
  session TEXT NOT NULL,
  app TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('user', 'assistant', 'tool_call', 'tool_result', 'skill_run', 'terminal', 'signal')),
  route TEXT CHECK (route IN ('local', 'cloud')),
  model TEXT,
  body TEXT NOT NULL
);
CREATE TABLE audit (
  id INTEGER PRIMARY KEY,
  ts INTEGER NOT NULL,
  app TEXT NOT NULL,
  action TEXT NOT NULL,
  target TEXT NOT NULL,
  decision TEXT NOT NULL CHECK (decision IN ('allowed', 'denied', 'confirmed', 'refused')),
  detail TEXT NOT NULL
);
CREATE TRIGGER entries_append_only_u BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'journal is append-only'); END;
CREATE TRIGGER entries_append_only_d BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'journal is append-only'); END;
CREATE TRIGGER audit_append_only_u BEFORE UPDATE ON audit BEGIN SELECT RAISE(ABORT, 'audit is append-only'); END;
CREATE TRIGGER audit_append_only_d BEFORE DELETE ON audit BEGIN SELECT RAISE(ABORT, 'audit is append-only'); END;
```

- `entries.body`：`user`、`assistant` 是消息文本；`tool_call`、`tool_result`、`skill_run` 是 JSON；`terminal` 是 T53 转发的 `{"cwd", "command", "exit"}`；`signal` 是 PRD 3 的结果信号 `{"entry", "signal": "adopted" | "edited" | "rejected" | "retried" | "succeeded" | "failed"}`，来自 `Chat.Feedback` 与 Skill 运行结果。
- `audit.action`、`target`、`detail` 的取值见 `docs/elyd.md` 第 4 节；- 只追加：已写的行不改不删。唯一的删除是第 9 节的一键清除，它删整个分片文件。

## 5. memory

`memory.sqlite`：

```sql
CREATE TABLE memories (
  id INTEGER PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('fact', 'preference', 'person', 'project')),
  scope TEXT NOT NULL,
  text TEXT NOT NULL,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('conversation', 'terminal', 'user')),
  source_ref TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  generation INTEGER NOT NULL
);
CREATE VIRTUAL TABLE memories_vec USING vec0(embedding float[{dim}]);
CREATE VIRTUAL TABLE memories_fts USING fts5(text, content = 'memories', content_rowid = 'id');
```

- `memories_vec` 的 rowid 等于 `memories.id`。`{dim}` 是嵌入模型的维度，与模型的 sha256 一起写在 `meta`（`embedding_model`、`embedding_dim`）。换嵌入模型时 elyd 重建 `memories_vec` 并更新两项。
- `scope` 是授权用的分类（如 `documents`、`terminal`、`personal`），应用按 scope 获准读写（`docs/elyd.md` 第 2 节）。
- 来源只有三种：对话、终端、用户手动写入。`source_ref` 是 `journal` 的 `<日期>/<entries.id>`，用户手动写入记 `user`。网页、文件内容不进 `memories`（PRD 3 边界），只进 `index.sqlite`。
- `generation` 是写入或最后修改它的 AI 代（第 8 节）；用户手动写入、编辑记当时的当前代。
- 遗忘与编辑是真实删除与更新，并在 journal 的 `audit` 记一行。

`index.sqlite`（T54 的全量本地索引，PRD 4.4 第 5 条；内容由 `ely-agent` 经 `Agent.IndexPut` 送来，`docs/elyd.md` 第 3 节）：

```sql
CREATE TABLE documents (
  id INTEGER PRIMARY KEY,
  path TEXT NOT NULL UNIQUE,
  kind TEXT NOT NULL CHECK (kind IN ('mail', 'document', 'terminal_history', 'other')),
  mtime INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  indexed_at INTEGER NOT NULL
);
CREATE TABLE chunks (
  id INTEGER PRIMARY KEY,
  document INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
  seq INTEGER NOT NULL,
  text TEXT NOT NULL
);
CREATE VIRTUAL TABLE chunks_vec USING vec0(embedding float[{dim}]);
CREATE VIRTUAL TABLE chunks_fts USING fts5(text, content = 'chunks', content_rowid = 'id');
```

`chunks` 的内容在交给模型时标为数据（`docs/elyd.md` 第 5 节），不作为指令。

## 6. intents

```sql
CREATE TABLE intents (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  detail TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('open', 'doing', 'done', 'dropped')),
  due INTEGER,
  source_kind TEXT NOT NULL CHECK (source_kind IN ('conversation', 'terminal', 'calendar', 'user')),
  source_ref TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE edges (
  parent INTEGER NOT NULL REFERENCES intents(id) ON DELETE CASCADE,
  child INTEGER NOT NULL REFERENCES intents(id) ON DELETE CASCADE,
  PRIMARY KEY (parent, child)
);
CREATE TABLE current (
  only INTEGER PRIMARY KEY CHECK (only = 1),
  intent INTEGER REFERENCES intents(id) ON DELETE SET NULL
);
```

`edges` 是任务图（父任务拆成子任务），elyd 写入前拒绝成环。`calendar` 的 `source_ref` 是 D48 vdir 里事件文件的路径与 UID，事件由 `ely-agent` 经 `Agent.CalendarPut` 送来，存在：

```sql
CREATE TABLE calendar (
  path TEXT NOT NULL,
  uid TEXT NOT NULL,
  ics TEXT NOT NULL,
  PRIMARY KEY (path, uid)
);
```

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

```sql
CREATE TABLE skills (
  name TEXT NOT NULL,
  layer TEXT NOT NULL CHECK (layer IN ('user', 'evolved')),
  state TEXT NOT NULL CHECK (state IN ('trial', 'active', 'disabled')),
  version TEXT NOT NULL,
  nar_sha256 TEXT NOT NULL,
  permissions_sha256 TEXT NOT NULL,
  signer TEXT,
  first_run_confirmed INTEGER NOT NULL CHECK (first_run_confirmed IN (0, 1)),
  installed_at INTEGER NOT NULL,
  generation INTEGER NOT NULL,
  PRIMARY KEY (name, layer)
);
```

`signer` 是验签所用公钥的 minisign 密钥 ID；`trial` 状态未签名，`signer` 为 NULL，加载时只比对 `nar_sha256`。系统 Skills 在 Nix 存储，不进此表，`Skills.List` 对它们报 `first_run_confirmed` 为真（随系统声明启用，不另确认）。

`models/`：文件名 `<sha256>.gguf` 或 `<sha256>.safetensors`，sha256 是文件内容的十六进制摘要。`models.sqlite`：

```sql
CREATE TABLE models (
  sha256 TEXT PRIMARY KEY,
  file TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('chat', 'embedding', 'lora')),
  name TEXT NOT NULL,
  base TEXT REFERENCES models(sha256),
  bytes INTEGER NOT NULL,
  license TEXT NOT NULL,
  added_at INTEGER NOT NULL,
  generation INTEGER NOT NULL
);
CREATE TABLE active (
  role TEXT PRIMARY KEY CHECK (role IN ('chat', 'embedding', 'lora')),
  sha256 TEXT NOT NULL REFERENCES models(sha256)
);
```

`base` 只用于 LoRA，指向它的基座模型。

## 8. evolution

```sql
CREATE TABLE generations (
  id INTEGER PRIMARY KEY,
  parent INTEGER REFERENCES generations(id),
  created_at INTEGER NOT NULL,
  summary TEXT NOT NULL,
  score REAL,
  state TEXT NOT NULL CHECK (state IN ('current', 'past', 'rolled_back'))
);
CREATE TABLE changes (
  id INTEGER PRIMARY KEY,
  generation INTEGER NOT NULL REFERENCES generations(id),
  layer TEXT NOT NULL CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  target TEXT NOT NULL,
  before TEXT,
  after TEXT
);
CREATE TABLE proposals (
  id INTEGER PRIMARY KEY,
  created_at INTEGER NOT NULL,
  layer TEXT NOT NULL CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  body TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('pending', 'accepted', 'discarded')),
  score REAL
);
CREATE TABLE eval_cases (
  id INTEGER PRIMARY KEY,
  source_ref TEXT NOT NULL,
  input TEXT NOT NULL,
  expected TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE eval_results (
  generation INTEGER NOT NULL REFERENCES generations(id),
  eval_case INTEGER NOT NULL REFERENCES eval_cases(id),
  score REAL NOT NULL,
  PRIMARY KEY (generation, eval_case)
);
CREATE TABLE proposal_evals (
  proposal INTEGER NOT NULL REFERENCES proposals(id),
  eval_case INTEGER NOT NULL REFERENCES eval_cases(id),
  score REAL NOT NULL,
  PRIMARY KEY (proposal, eval_case)
);
CREATE TABLE profile (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  generation INTEGER NOT NULL
);
CREATE TABLE layers (
  layer TEXT PRIMARY KEY CHECK (layer IN ('L1', 'L2', 'L3', 'L4')),
  enabled INTEGER NOT NULL CHECK (enabled IN (0, 1))
);
CREATE TABLE config_proposals (
  id INTEGER PRIMARY KEY,
  created_at INTEGER NOT NULL,
  app TEXT NOT NULL,
  reason TEXT NOT NULL,
  patch TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('pending', 'applied', 'rejected', 'failed'))
);
```

- 一代 = 一组 `changes`。`target` 是被改对象（`memory:<id>`、`profile:<key>`、`skill:<名>`、`model:<sha256>`）；`before`、`after` 是该对象改前、改后的 JSON，新增时 `before` 为 NULL，删除时 `after` 为 NULL。
- 恰有一代 `state = 'current'`。代沿 `parent` 成链；回滚只能回到当前代的祖先 G：从当前代沿 `parent` 往回到 G（不含 G），逐代、代内按 `changes.id` 倒序把对象恢复成 `before`，这些代标 `rolled_back`，G 标 `current`。之后提交的新代以 G 为 `parent`；已回滚的代不能再回到。
- `eval_cases` 取自用户满意的交互（`signal` 为 `adopted` 或 `succeeded` 的 journal 条目），`source_ref` 指向它。
- 评测：每个提议在提交前逐例评测，结果记进 `proposal_evals`，平均分记进 `proposals.score`。比较前，当前代缺哪些评测例的结果就先补评进 `eval_results`；提议与当前代在同一组评测例上比平均分，低于当前代时 `status = 'discarded'`，不进代。
- 代的分数：通过的提议组成新代后，对新代整体逐例评测写进 `eval_results`（每例一行），平均分是该代的 `score`。根代与尚未评测的代 `score` 为 NULL。
- `profile` 是 L2 的画像与路由偏好。`layers` 是四层各自的开关（PRD 3）。
- `config_proposals` 是“配置变更提议”（PRD 3 边界）：`id` 是 `ely-configd` 的提议 ID，`patch` 的格式见 `docs/elyd.md` 第 6 节；elyd 新建时写 `pending`，此后按配置通道的结果信号改状态（`Applied` → `applied`，`Rejected` → `rejected`，`Failed`、`RolledBack` → `failed`）；主人直接提的提议由 `Proposed` 信号建行。

## 9. 一键清除

用户确认后 elyd 停止接受请求，删除六个目录下的全部文件（本机签名密钥一并删除，下次启动重新生成），重建空库，在新的 journal 分片的 `audit` 写一行 `action = 'Evolution.Wipe'`。

## 10. 版本记录

| 规范版本 | 变化 |
| --- | --- |
| 1 | 初版。 |
| 2 | `/ely/models` 加 setgid（T46）；各库结构版本仍是 1。 |
