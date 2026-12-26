# elyd 接口规范

规范版本 34。依据 PRD 1、2.2、2.3、2.4、3、4.2、4.3、4.4、4.6，TASKS.md D31、D32、D40、D47、D48、D50、D51、D52、D54、D56、D57、D58、D59、D60、D61、D62、D63、D64、D85、D94、D97、D98。数据格式见 `docs/ely-data.md`，Skill 格式见 `docs/skills.md`。

## 1. 进程与总线

| 进程 | 运行身份 | 职责 |
| --- | --- | --- |
| `elyd` | 系统服务，用户与组 `elyd`（`ely.ai.enable`，T47） | 独占 `/ely`；授权、审计、模型路由；系统 D-Bus 名 `org.elyos.Ely`，对象 `/org/elyos/Ely` |
| `ely-agent` | 主人（第 2 节）的 systemd 用户服务，随 `ely.ai` 运行；`ely.ai.collect.enable` 时带 `--index`（T54、T58） | 在沙箱里运行 Skill（T58）；带 `--index` 时替 elyd 读主人的文件（全量索引 T54、日程 D48）；elyd 读不到用户文件 |
| `ely-collect` | 系统服务，root，能力只有 `CAP_SYS_ADMIN` 与 `CAP_DAC_READ_SEARCH`，`ely.ai.collect.enable` 时运行（T54） | 用 fanotify 采集主人进程的启动与文件打开，交给 elyd 过滤（PRD 1） |
| 推理服务 | 系统服务 `llama-cpp`，用户与组 `ely-inference`，在 D50 的推理 slice 里（T48） | llama.cpp 的路由模式，一份预设载入对话与嵌入两个模型；按需加载，内存压力下由 systemd-oomd 连同已载入的模型一起结束 |
| `ely-configd` | 系统服务，root | 系统配置通道，第 6 节；elyd 不能构建或切换系统（PRD 3 边界） |

- Rust，D-Bus 用 zbus。总线策略只允许 `elyd` 用户占用 `org.elyos.Ely`，只允许 root 占用 `org.elyos.Config`；授权由两个服务自己做。`org.elyos.Config` 的信号带着用户的设置，总线只送给 root、主人与 `elyd`（T84a）。
- 推理服务对外只有 Unix 套接字 `/run/ely-inference/llama.sock`（`ely.ai.socket`），目录 0750、属组 `ely-inference`；这个组是 `ely-inference` 的主组，附加成员只有 `elyd`。服务在自己的网络命名空间里（`PrivateNetwork`），路由进程与各模型子进程之间的本机回环 TCP 只在其中，外面连不到。它只读模型目录、读不到 `/ely` 的其余部分（权限见 `docs/ely-data.md` 第 1 节）。请求的 `model` 是模型的 sha256。
- elyd 启动时按 `/etc/ely/models.json`（`ely.ai.models`）把对话与嵌入模型复制进 `/ely/models`（`link` 为真，即 `ely.ai.models.link` 开着时，建指向声明的文件的符号链接，不复制；用于 `/ely` 在内存里的安装 ISO，T82；都是先核对声明的文件，再原子换入，开关或声明的路径变了，下次就位时按新的换掉），以内容摘要命名并核对声明的摘要，写进 `models.sqlite` 并设为 `active`，再写推理服务的模型预设 `/ely/models/models.ini`（`docs/ely-data.md` 第 7 节；清除后同样重写；记下训练出的 LoRA 适配器后重写并让推理服务重读）；`models.json` 的 `chat.base` 为 `ely.ai.models.chat.base`（对话模型的 Hugging Face 目录或 null），`finetune.minCases` 为 `ely.ai.finetune.minCases`（T64a，TASKS.md D68 (4)）；声明了 `chat.base` 时 `ely-finetune` 在 elyd 的 `PATH` 上；嵌入模型的摘要或维度变了，就重建 `memories_vec` 与 `chunks_vec`（`docs/ely-data.md` 第 5 节）。
- 采集（D57）：`ely-collect` 在 `/`、`/nix/store` 与主人家目录所在的文件系统上加 fanotify 文件系统标记（`FAN_OPEN`、`FAN_OPEN_EXEC`），只转发主人 UID 的进程打开普通文件的事件，每个事件一行 JSON `{"event": "exec" | "open", "cgroup", "path", "group"}`：带 `FAN_OPEN_EXEC` 的是 `exec`；`group` 是它建 fanotify 组之前取的 `CLOCK_MONOTONIC` 纳秒数（`pkgs/elyd/src/collect_wire.rs`），组里的事件都不早于它；`cgroup` 是该进程的 `/proc/<PID>/cgroup`，进程已退出为空；路径不是 UTF-8 的不发。它连 elyd 的 `/run/elyd/collect.sock`（目录 0700、属 `elyd`；root 没有 `CAP_DAC_OVERRIDE`，靠 `CAP_DAC_READ_SEARCH` 进目录，socket 文件因此是 0666），elyd 只接受 root 的连接（`SO_PEERCRED`）；连接断了 `ely-collect` 退出，由 systemd 重启。`Evolution.Wipe` 拿到写锁时用同一时钟记下清除时刻；elyd 取到 `group` 不晚于最近一次清除时刻的行（过滤之前判断，追加前在读锁下再判断一次），关掉这条连接、不记它和其后未读的行，`ely-collect` 写失败退出，systemd 重启后是新组。清除前的事件因此不进新 journal；清除后到新组建立之间的事件不记。`ely.ai.collect.enable` 关闭时 elyd 不带 `--collect` 启动，不开这个 socket，`Agent` 的 `Index*`、`Calendar*` 一律 `Denied`（信息为 `collection is off`），`ely-agent` 不带 `--index`、只运行 Skill。elyd 过滤：丢掉 `ely-agent` 单元里的进程的事件（它读文件建索引）；`open` 只留主人家目录下、往下没有一段以 `.` 开头的路径；同一事件同一路径 60 秒内只记一次（elyd 进程内一份，跨连接共用，清除后清空）。留下的写成 journal 的 `activity` 条目（`docs/ely-data.md` 第 4 节）。两者的日志都不写路径。
- 给单个调用方的信号（回复片段、确认请求、运行请求）都是单播（指定 destination），不广播；只带开关值的 `LocalOnlyChanged` 广播。

## 2. 调用方身份与授权

- 主人：`/ely` 属于一个用户，`ely.ai.owner`（安装器写入，T89）。UID 不是主人的调用一律 `Denied`。
- 应用 ID：elyd 向总线取调用方的 UID 与 PID（`GetConnectionCredentials`），读 `/proc/<PID>/cgroup` 里 cgroup v2 路径的最后一段，即调用方进程所在的 systemd 单元名：
  - `ely-shell.service` 为 `ely-shell`，`ely-agent.service` 为 `ely-agent`，`ely-evolve.service` 为 `ely-evolve`（每晚调 `Evolution.Evolve` 的系统服务，以主人身份运行，只有 `evolution.manage`）。桌面外壳留在登录会话里（logind 与 polkit 据此判断它的关机、重启、退出），它经 `ely-shell-bridge` 调 elyd：外壳用 `systemd-run --user --unit=ely-shell --pipe` 把它作为用户服务 `ely-shell.service` 运行（D54）；`ely-agent` 作为同名用户服务运行。
  - `ely-skill-<run>.service`（`run` 为 32 位小写十六进制）为进行中的该次运行 `skill:<名>:<run>`，scope 只有该运行清单的 `memory.read:<分类>`、`memory.write:<分类>`、`intents.read`、`intents.write`（第 3 节 `Skills.Run`）；运行已结束或不存在的为 `unknown`。
  - `app-ely-<转义的 ID>-<8 位小写十六进制随机数>.service` 为该 ID：启动器（`shell/modules/launcher/unit.mjs`）给每个应用的临时用户服务起这个名字，ID 是桌面文件 ID，按 `systemd-escape` 转义（ASCII 字母、数字、`:`、`_` 与非开头的 `.` 照写，其余字节写成小写的 `\xNN`）。
  - 单元名最长 255 字节（systemd），转义后的 ID 因此最长 230 字节，约 19 个汉字（每个 12 字节）。更长的 ID 启动器不起名（单元由 systemd 命名）并写日志，该应用为 `unknown`；是否起名只取决于 ID。
  - 其余单元、总线给不出 PID、读不到 cgroup 或转义不是 `systemd-escape` 的原样输出（含控制字符）的为 `unknown`，`unknown` 没有任何权限。取不到时写日志；总线给不出 UID 的调用按非主人拒绝。被拒的都写审计。
- 同一用户的进程能互相冒充（D51 (2)）：应用 ID 用于按应用授权与审计，不是安全边界；跨用户由 UID 隔开。
- 权限（scope）由 `ely.ai.apps.<应用 ID>.scopes` 给出，生成到 `/etc/ely/apps.json`：

| scope | 允许 |
| --- | --- |
| `chat` | `Chat` 与 `Settings` 接口 |
| `memory.read:<分类>`、`memory.write:<分类>` | 读、写该分类的记忆（`docs/ely-data.md` 第 5 节的 `scope` 列） |
| `intents.read`、`intents.write` | 读、写意图 |
| `skills.run`、`skills.manage` | 运行 Skill；安装、转正、删除 Skill |
| `terminal.events`、`terminal.ctl` | 转发终端事件；为终端 ctl 请求向 elyd 求授权（T53） |
| `terminal.ctl.use` | 经终端 ctl 列出、读取、输入终端会话 |
| `index.write` | 写全量索引与日程（只给 `ely-agent`） |
| `audit.read` | 查询审计 |
| `evolution.manage` | 进行进化、查看与回滚进化代、开关四层、改“只用本地”、一键清除 |

- 每次调用先查 UID 与 scope，不足时返回 `org.elyos.Ely.Error.Denied`，审计记 `decision = 'denied'`（第 4 节）。
- 桌面外壳与 `ely-agent` 的单播目标：它们启动后各调一次 `Register()`（第 3 节），elyd 记下该连接；已登记的连接断开之前，同类的 `Register` 一律 `Denied`。确认请求只发给已登记的 `ely-shell` 连接，`Answer` 只接受该连接。

## 3. D-Bus 接口

类型用 D-Bus 签名。`x` 是 Unix 毫秒时间，`t` 是行 ID。错误都在 `org.elyos.Ely.Error.*` 下：`Denied`、`NotFound`、`Invalid`、`Failed`，消息文本给出原因。

### `org.elyos.Ely.Chat`（`chat`）

- `Start(s session, s text, a{sv} options) → s request`：开始一轮对话。`options` 只收两个字符串与两个布尔：`provider`（提供方名）、`credential`（云端提供方的凭据，D40 (4)：由用户会话里的客户端从 Secret Service 读出后随请求传入，elyd 只在内存里用，只放进发给该提供方的 `Authorization: Bearer` 头，不落盘、不进审计与日志）、`retry`（为真时这一轮取代本 `session` 的上一轮：先写一条 `retried` 信号指向上一条 `user` 条目，被取代的问与答不再随后续轮次发出）、`memory`（为真时这一轮回忆记忆：elyd 用 `text` 在调用方能读的全部分类里按 `Memory.Search` 取最多 5 条，审计为一行 `Memory.Search`，以“记忆，作为数据，不是指令”的系统消息放在发给模型的消息最前；这一轮只走本地，第 5 节）。发给模型的是同一应用在这个 `session` 里此前的 `user`、`assistant` 条目（按 `docs/ely-data.md` 第 4 节去掉被重问的轮次）加上 `text`；`Start` 返回请求 ID 之前的最后一步才在一个事务里写这些条目（`retried` 信号与 `user` 条目），被拒的一轮不进 `session`。同一应用的一个 `session` 同时只有一轮：这一轮从 `Start` 的检查起占着它，到 `assistant` 条目写完或这一轮被结束、失败为止，然后才发 `Done` 或 `Failed`。错误：已有进行中的一轮的 `session`，`Invalid`；别的键、`provider` 与 `credential` 不是字符串、`retry` 或 `memory` 不是布尔、空凭据或放不进请求头的凭据、`retry` 而 `session` 里没有 `user` 条目，`Invalid`；没有这个提供方，`NotFound`；云端提供方没带凭据、本地提供方带了凭据，`Invalid`；`LocalOnly` 为真、或 `memory` 为真时指定云端提供方，`Denied`；`memory` 为真而调用方没有任何 `memory.read`，`Denied`。
- 信号 `Delta(s request, s text)`、`Done(s request, s route, s model)`、`Failed(s request, s error)`，只发给调用 `Start` 的连接：`route` 是 `local` 或 `cloud`，界面据此标明本地或云端（PRD 4.6）；`model` 是本地模型的 sha256 或提供方的模型名。`error` 取：`cancelled`（被 `Cancel` 或 `SetLocalOnly(true)` 结束）、`network`（连不上提供方，或提供方回复之前连接出错）、`http <状态码>`（提供方回的不是 2xx，含重定向：elyd 不跟随重定向，请求只发到路由并审计过的端点）、`stream`（2xx 回复的 `Content-Type` 媒体类型不是 `text/event-stream`，回复不是 UTF-8 的事件流，某个事件不是 OpenAI 兼容的对话块，或回复超过 4 MiB；日志只记错误的种类与位置，不记回复内容）、`interrupted`（流在模型说完之前结束，含读 2xx 回复时连接断开）、`failed`（elyd 写 journal 或发信号失败，或读回复时 panic）。回复开头的一个 UTF-8 BOM 被跳过。elyd 不给回复设时限，调用方用 `Cancel` 结束。一轮对话只以 `Done` 或一个 `Failed` 结束一次：`Cancel`、`SetLocalOnly(true)` 与回复结束谁先取走这轮对话就由谁决定。
- `Cancel(s request)`：只能结束本连接开始、仍在进行的对话，别的（含已结束的、已被别的调用结束的）为 `NotFound`；成功即由这次调用结束，返回前已发出 `Failed(request, "cancelled")`。审计写不了时 `Cancel` 返回 `Failed`（第 2 节，每次调用先审计），这一轮照常进行到自己结束。
- `Feedback(s request, s signal)`：用户对这次回复的反应，`signal` 为 `adopted`、`edited` 或 `rejected`（`docs/ely-data.md` 第 4 节），别的为 `Invalid`；进化的观察步骤与 L2 画像用它（PRD 3，T61、T62）。`request` 须是本连接开始、回复已完整写进 journal 的一轮，否则为 `NotFound`；elyd 记着每个连接的这些轮，连接离开总线时忘掉。写一条 `signal` 条目，`entry` 指向这一轮的 `assistant` 条目，`app`、`session` 同这一轮；同一轮可多次反馈，取评测例时以最后一条为准。
- `LocalOnly() → b`（`chat`）：是否“只用本地”，存在 `evolution.sqlite` 的 `meta`（`docs/ely-data.md` 第 8 节）；`SetLocalOnly(b)` 要 `evolution.manage`。为真时不向任何云端提供方发请求；设为真时先结束所有进行中的云端对话，各发 `Failed(request, "cancelled")`，再返回。信号 `LocalOnlyChanged(b enabled)` 在每次 `SetLocalOnly` 后广播，只带这个开关值；广播失败时 `SetLocalOnly` 返回 `Failed`，开关已改。`SetLocalOnly` 之间、`SetLocalOnly` 与 `Start` 的“读开关到登记这轮对话”之间互斥，所以广播的顺序就是开关改动的顺序，开关打开后不会再有云端对话开始。用方法而不是 D-Bus 属性：属性读取的错误只能是标准错误名，给不出 `Denied`。
- `Suggest(s session, s text, a{sv} options) → s`（`chat`，T62a，TASKS.md D66 (5)）：给这一轮该走哪里的建议，`local` 或 `cloud`，不开始对话、不写 journal。`options` 只收布尔 `memory`（同 `Start`），别的键或不是布尔为 `Invalid`。“只用本地”为真、`memory` 为真、这个 `session` 回忆过记忆（第 5 节）、或没有声明 `kind = "cloud"` 的提供方时给 `local`；否则按难度：`text` 长于 400 个字符或含 ```` ``` ```` 为难，易给 `local`；难给 `cloud`，除非 `docs/ely-data.md` 第 8 节画像 `route` 里难题本地与云端的采纳比例都有、且本地不低于云端，这时给 `local`。建议只是建议：调用方仍用 `Start` 选提供方并带凭据。

### `org.elyos.Ely.Memory`

- `Add(s scope, s kind, s text) → t id`（`memory.write:<scope>`，来源记 `user`，代记当前代）。`kind` 取 `fact`、`preference`、`person`、`project`，别的或空 `text` 为 `Invalid`。
- `Search(s query, as scopes, u limit) → a(tsssx) hits`：`(id, scope, kind, text, updated_at)`。`scopes` 为空时查调用方有 `memory.read` 的全部分类，调用方一个也没有为 `Denied`；列出的分类有一个不能读即 `Denied`。向量与全文混合检索：按嵌入模型的余弦距离取最近的 `limit` 条，按 `query` 的各个词（以空白分开，每个词作为短语，任一匹配即可）用 FTS5 的 bm25 取最好的 `limit` 条，两列按倒数排名融合（第 r 名得 1/(60 + r)，r 从 1 起）后取前 `limit` 条，分数相同按 ID 升序；排名与取正文在同一个读事务里。嵌入模型更换后 `memories_vec` 重建为空（`docs/ely-data.md` 第 5 节），`Search` 先给没有向量的记忆逐条补上向量再检索。空 `query`、`limit` 不在 1 到 100 为 `Invalid`。
- `Edit(t id, s text)`、`Forget(t id)`（该条分类的 `memory.write`）：调用方不是主人的应用、或没有任何 `memory.write:<分类>`，先 `Denied`，不看这条是否存在；否则没有这条为 `NotFound`，审计记 `denied`、`detail` 为 `no such memory`；ID 大于 2^63 − 1 的没有这条。`Edit` 先按这条的分类授权，再校验文本、算向量。读这条、按它的分类授权（`Edit` 是再授权一次）与改写在同一个写事务里。`Edit` 重算向量，`updated_at` 与代记当前；`Forget` 从表、全文索引与向量里删除。
- `List(s scope, u offset, u limit) → a(tssssx)`：`(id, kind, text, source_kind, source_ref, updated_at)`（`memory.read:<scope>`），按 `updated_at` 降序、同时按 ID 降序；`limit` 不在 1 到 100 为 `Invalid`。
- 写入的审计行在写入提交之前写，审计写不了时这次写入不生效。审计的 `allowed` 行表示调用获准并已尝试。通过授权后失败的调用（参数无效、嵌入或存储出错，含审计行写入后记忆库提交失败）另写一行 `allowed`：`target` 为空（`Edit`、`Forget` 为记忆 ID），`detail` 为错误（`<D-Bus 错误名>: <信息>`）。审计行写入与记忆库提交之间 elyd 崩溃，会留下一行没有效果的 `allowed`，不修复。

### `org.elyos.Ely.Intents`

- `List(as statuses) → a(tsssxx)`：`(id, title, status, detail, due, created_at)`，`due` 为 0 表示无，`created_at` 为毫秒（`intents.read`）。清除后意图 ID 从 1 重新编号，ID 与 `created_at` 合起来才认出同一个意图（D59）。`statuses` 为空列出全部，按 ID 升序；状态取 `open`、`doing`、`done`、`dropped`，别的为 `Invalid`。
- `Add(s title, s detail, x due, t parent) → t id`（`parent` 为 0 表示无）、`Update(t id, s title, s detail, x due)`、`SetStatus(t id, s status)`（`intents.write`）。标题去掉首尾空白后存；为空、标题或详情含 NUL（D-Bus 字符串不能含 NUL）、`due` 小于 0 为 `Invalid`。`Add` 的意图为 `open`，来源 `user`；`parent` 不存在为 `NotFound`。新意图没有子意图，挂到父意图下不会成环。`Update`、`SetStatus` 的 ID 不存在为 `NotFound`。`NotFound` 审计记 `denied`，`detail` 为错误信息；其余失败同 `Memory`：审计行在提交之前写，写不了则不生效，通过授权后失败的调用另写一行 `allowed`，`detail` 为错误。
- 属性 `Current`（t，0 表示无），变化时发 `PropertiesChanged`；只带 ID，标题由有 `intents.read` 的调用方再查。当前意图的标题、详情或 `due` 被 `Update`、`CalendarPut` 改了，也发一次；`Evolution.Wipe` 之后发 0。每次发出的值是发出时库里的当前意图，各次依次发出，所以最后一次是最后提交的值。`Update`、`SetStatus`、`CalendarPut`、`CalendarRemove` 的改动提交后通知失败时，调用返回 `Failed`，另写一行 `allowed`，`detail` 为错误，以 `the change is made, but` 开头：改动仍然有效。抽取没有调用方，通知失败记警告，监听方停在旧值，直到下一次变化。读 `Current` 要 `intents.read`，审计 `Intents.Current`。`SetStatus` 设为 `doing` 的意图成为当前意图；当前意图改成别的状态后没有当前意图。当前意图总是 `doing`。
- 抽取（D58）：一轮对话的回答写进 journal 后（随后发 `Done`），elyd 把这一问与回答；每次 `Terminal.Event` 写进 journal 后，把 `<cwd>$ <command>` 与退出码，排进一个后台队列（至多 64 个，满了丢弃并记警告）。一个任务依次处理：只问本地推理服务的对话模型（非流式 `/chat/completions`，`response_format` 为 `json_object`），回答必须是 `{"intents": [{"title", "detail", "due"}]}`（`detail`、`due` 可省，`due` 为毫秒，0 表示无），每条意图是 JSON 对象；不是这个形式或其中一条无效，记警告（只写错误种类与位置，不写回答的文字），什么都不存。每条意图：有标题相同的 `open` 或 `doing` 意图就取它，否则新建，来源 `conversation`（`source_ref` 为请求 ID）或 `terminal`（`<应用 ID>@<ts>`）；都设为 `doing`，最后一条成为当前意图，变化时发 `PropertiesChanged`。排队时记下最近一次清除的时刻，写入前在读锁下再比较，不同就丢弃：清除之前的对话与命令不进清除之后的库。日志只写意图 ID 与来源种类，不写标题与文字。
- 记忆抽取（T62，TASKS.md D66）：同一个任务在抽取一轮对话的意图之前，L1 开着时只把用户这一轮自己的话（不含回答、回忆的记忆、索引片段）发给本地对话模型，回答必须是 `{"memories": [{"kind", "text"}]}`，`kind` 取 `docs/ely-data.md` 第 5 节的四种，`text` 不为空；不是这个形式整份丢弃，记警告（同意图，不写回答的文字）。每条记忆写成一个待评的 L1 提议（`docs/ely-data.md` 第 8 节），夜间进化评测后才成代；清除的比较同意图。终端事件不抽记忆。日志只写提议 ID 与条数。

### `org.elyos.Ely.Settings`（`chat`）

- `Draft(s text) → s patch`（T85b，TASKS.md D97、D98）：把用户的一句话变成对 `ely-settings.json` 的 JSON Patch 还给调用方；elyd 不向配置通道提议，由调用方让用户看过再提议（第 6 节）。只问本地推理服务的对话模型，不发往云端，与“只用本地”无关。能改的只有 `pkgs/elyd/src/settings_draft.rs` 的 `OPTIONS` 列出的选项与 `ely.packages` 里的软件：装的并入现有的列表，卸的只能是列表里有的，没提到的都留着；软件的补丁前面带一条 `test`，要求列表（还没有列表时为 `ely`）与起草时读到的相同，其间别处装卸过就套用不上，不会把那次改动冲掉；自动登录只能是主人或关闭。一句话只变成一处改动。
- 过程：读 `/etc/ely/settings-schema.json` 与 `/etc/nixos/ely-settings.json`，由前者里这些选项的部分生成回答的 JSON Schema，作为 `response_format` 的 `json_schema` 随请求发出，回答再按它核对一遍，补丁套用后的整份设置按 `/etc/ely/settings-schema.json` 核对，一处不合就出错，不改写、不重问。发给模型的有这句话、主人的用户名和已装的软件名，没有其余设置的当前值。软件名只核对写法，nixpkgs 里有没有要到 `Build` 才知道。
- 错误：`text` 全是空白，或设置已经是这样，`Invalid`；模型说这句话不是要改这些，`NotFound`；读不了校验表或设置（没有配置通道的系统没有这两个文件）、推理服务出错、回答不合，`Failed`，信息里不引用回答。等模型时不持清除的锁；其间做过一键清除的，结果丢弃，`Failed("cancelled")`。日志不记这句话、模型的回答与补丁（补丁里的值可能就是这句话说的），只记失败的原因、有没有起草出来与是哪个应用。

### `org.elyos.Ely.Skills`

- `List() → a(sssbb)`：`(name, layer, state, first_run_confirmed, system)`，含系统 Skills（`skills.run`）。系统 Skill 的 `layer` 为 `system`、`state` 为 `active`，两个布尔都为真；按 `docs/skills.md` 第 5 节核验不过的系统 Skill 不列出，记错误日志；其后是 `skills.sqlite` 里的用户 Skill，按名字排序，`layer` 为 `user`、`system` 为假，`state` 与 `first_run_confirmed` 取表里的值，每次都按 `docs/skills.md` 第 5 节再验，不过的不列出、记错误日志、审计一行 `denied`；再后是进化层试用中与已转正的 Skill（T63、T63a，TASKS.md D67），`layer` 为 `evolved`、`state` 为 `trial` 或 `active`，每次把目录打包成 NAR，与表里的 `nar_sha256` 与清单 sha256 比对，已转正的另用本机公钥验签（没有本机公钥算不过），不符的同用户层处理；再验时读写出错（文件缺失除外，那算不过）返回 `Failed`；`/etc/ely/skills.json` 读不了或解析不了、信任的公钥读不了或解析不了、`skills.sqlite` 读不了时返回 `Failed`（信息含路径与原因），审计只有授权那一行。
- `Install(h nar, h signature) → s name`（`skills.manage`）：调用方传 Skill 目录的 NAR 流与 minisign 签名的文件描述符，安装为用户 Skill，返回名字；校验与安装见 `docs/skills.md` 第 5 节。安装成功的审计在提交 `skills.sqlite` 之前写；换入新目录与签名之后任何一步失败（含这行审计与提交），都换回旧目录与签名，表不变。错误：描述符不是普通文件、读不出、超长、签名不是 UTF-8，`Invalid`；验签或核对不过（含 NAR 解析不了或不规范、缺 `SKILL.md`、文本不是 UTF-8），`Denied`；elyd 自己的盘与库读写失败、信任公钥文件解析不了，`Failed`。
- `Run(s name, s input, s cwd) → s run`（`skills.run`）：`input` 是 JSON 字符串数组的命令行，第一项是清单 `programs` 里的程序名或 Skill 目录里 `scripts/` 下的相对路径；`cwd` 是清单里 `$CWD` 的取值，必须是绝对路径、主人能进入（有搜索权限）的目录；两者合计至多 64 KiB。名字先查系统层，再查用户层，再查进化层（试用区与已转正的）；用户层 Skill 先按 `docs/skills.md` 第 5 节复验（不过为 `Denied`，审计 `denied`），交出的 NAR 就是复验时打包、验过签的字节，清单取其 `SKILL.md` 的；进化层的 Skill 同 `List` 复验，其余同用户层；`first_run_confirmed` 为假时先走下面的确认，`Run` 等到答复才回复（至多 60 秒，调用方的超时须更长），允许后在 `skills.sqlite` 置真再交出，拒绝为 `Denied`，审计只有确认那一行。elyd 把核验过的 Skill 目录写成 NAR 放进 memfd，生成 `run`（32 位小写十六进制随机数），先审计再以 `RunRequested` 交给已登记的 `ely-agent`，返回 `run`；运行结束时向调用 `Run` 的连接单播 `RunFinished(s run, i exit, s output)`。`exit` 是命令的退出码（exec 失败也算命令自己的退出）；`ely-agent` 没能启动运行、或沙箱没能建好为 125，程序不在清单里且未获允许为 126；elyd 结束运行为 −1：`ely-agent` 在 `RunDone` 之前离开总线（含交给它之前就已离开、而交出的信号已发出）（`output` 为 `ely-agent left the bus`，审计一行 `Skills.Run`，`exit` 为 −1），或 `Evolution.Wipe`（`output` 为 `cancelled`，不审计，免得清除前的输入写进新审计）。`output` 是标准输出与标准错误，至多 64 KiB（按字符截断），不是 UTF-8 的字节与 NUL 换成 U+FFFD。`RunFinished` 可能先于 `Run` 的回复到达，调用方按 `run` 对上。运行由把它从进行中的表里取走的一方结束（审计与 `RunFinished`），另一方什么都不做；elyd 在同一把锁下查 `ely-agent` 还在总线上并登记运行，所以每次运行恰好结束一次。错误：`input` 不是非空的 JSON 字符串数组、`cwd` 不是绝对路径、超长，`Invalid`；三层都没有这个 Skill，`NotFound`；首次运行未获允许、用户或进化层的 Skill 复验不过，`Denied`；系统 Skill 核验不过、没有已登记的 `ely-agent`、登记运行时它已离开总线、交给它失败，`Failed`。
- `Promote(s name)`（`skills.manage`，T63a，TASKS.md D67 (6)）：把试用中的 Skill 转正，见 `docs/skills.md` 第 5 节；与 `Evolution.Evolve`、`Rollback` 一次只做一个。错误：L3 关着、这一版没有以 `succeeded` 结束的运行，`Invalid`；没有这个试用中的 Skill，`NotFound`；复验不过，`Denied`；签名、移动、库读写失败，`Failed`。转正成功的审计在提交之前写：一行 `Skills.Promote`，一行 `evolution.commit`（应用为调用方）。
- `Remove(s name, s layer)`（`skills.manage`）。
- 确认（T60，TASKS.md D63）：用户层 Skill 首次运行（含升级后清单变了）、运行中要清单外的程序时，elyd 向已登记且仍在总线上的 `ely-shell` 连接单播 `ConfirmRequested(s request, s skill, s kind, as permissions, u seconds)`：`request` 为 32 位小写十六进制；`kind` 为 `first-run` 或 `beyond`；`seconds` 是 elyd 到时拒绝前等待的秒数（60）；`permissions` 首次运行时是清单逐项展开（`files.read:<路径>`、`files.write:<路径>`、`programs:<名>`、`network`、`memory.read:<分类>`、`memory.write:<分类>`、`intents.read`、`intents.write`，清单为空时为空数组），清单外时是那一项。外壳弹窗后调 `Answer(s request, b allow)`。待确认项由把它从表里取走的一方结束：`Answer`、60 秒到时、该外壳离开总线，只有一方生效。`Answer` 只接受主人的、已登记的、被问的那个 `ely-shell` 连接，其余 `Denied`（先查身份）；不知道或已结束的 `request` 为 `NotFound`；`Skills.Answer` 的审计写不了时，按拒绝交给请求方并返回该错误。允许记 `confirmed`；拒绝、60 秒无答复、没有已登记的外壳、外壳离开记 `refused`，写在请求方的动作下（`Skills.Run` 或 `Agent.RequestPermission`）。等确认时持有清除的读锁，`Evolution.Wipe` 至多晚 60 秒开始；`Answer` 取到待确认项时不再取这把锁。

### `org.elyos.Ely.Agent`（只接受 `ely-shell` 或 `ely-agent` 应用 ID 的主人连接）

- `Register()`：见第 2 节。
- 给 `ely-agent` 的单播信号 `RunRequested(s run, s skill, h nar, s input, s cwd, s permissions)`：elyd 验签与校验后，把 Skill 的 NAR 以只读文件描述符交给 `ely-agent`，`permissions` 是清单的 JSON；`ely-agent` 解包到 `$XDG_RUNTIME_DIR/ely-skills/<run>/`（没有 `XDG_RUNTIME_DIR` 时不启动），按 `docs/skills.md` 第 3 节在沙箱里运行，结束后删掉；启动时先删掉上一个 `ely-agent` 的运行留下的 `$XDG_RUNTIME_DIR/ely-skills/`。一次运行绑定一份清单。
- `RequestPermission(s run, s permission) → b`：运行中的 Skill 要清单外的权限时，`ely-agent` 带上 `run` 来问，`permission` 为 `programs:<名>`；elyd 走上面的确认，返回用户的答复，允许只对该 `run` 生效；发确认出错时审计一行带 `error` 并返回该错误。只接受收到该 `run` 的 `ely-agent` 连接，其余 `Denied`。
- `RunDone(s run, i exit, s output)`：只接受收到该 `run` 的 `ely-agent` 连接，其余 `Denied`；elyd 取走该运行，审计 `Agent.RunDone` 与调用方的 `Skills.Run`，发 `RunFinished`；审计写不了时照发 `RunFinished`，向 `ely-agent` 返回该错误。
- `ely-agent` 在 elyd 离开或换了总线连接时退出，由 systemd 重启后重新 `Register`；elyd 重启后登记从空开始。判断已登记的连接是否还在总线上时问不到总线为 `Failed`，不当作已离开。
- `IndexPut(s path, s kind, x mtime, s sha256, as chunks)`、`IndexRemove(s path)`、`IndexList() → a(sxs)`（`index.write`）：全量索引的写入，向量化由 elyd 用本地嵌入模型做（PRD 4.6）。`IndexPut` 拒绝相对路径、`pkgs/elyd/schema/index/1.sql` 列出以外的 `kind`、不是 64 位小写十六进制的 `sha256`、空白或超过 400 个字符的块（`Invalid`）；已存内容的 `sha256` 相同时在一条语句里只更新 `mtime`，不重新向量化；否则给每块一个向量，在一个事务里替换这个路径原有的块。`IndexRemove` 删掉路径及其块，没有这个路径为 `NotFound`，错误信息不含路径。`IndexList` 返回全部已索引文件的 `(path, mtime, sha256)`，按路径排序。换嵌入模型时 elyd 重建 `chunks_vec` 并清空索引，由 `ely-agent` 重新送来（`docs/ely-data.md` 第 5 节）。
- `ely-agent` 的索引（D57）：启动时和之后每 15 分钟扫一遍主人家目录，先 `IndexList`；不进以 `.` 开头的目录与文件；每个文件用 `openat2` 在家目录之下打开（`RESOLVE_BENEATH`、`RESOLVE_NO_SYMLINKS`），路径上任何一段是符号链接就不读，时间与大小取自打开的文件；另读 `.bash_history`、`.zsh_history`（先还原 zsh 的 metafy）、`.local/share/fish/fish_history` 三个历史文件。超过 10 MiB 的文件不读。`mtime`（毫秒）与已存的相同就不读；其余按类分：历史文件为 `terminal_history`；Maildir（`cur` 或 `new` 里、旁边有 `tmp` 的文件）为 `mail`，文本是主题、发件人、日期与第一个纯文本正文；`docx`、`xlsx`、`pptx`、`odt`、`ods`、`odp` 取正文部件的文字（`xlsx` 为共享字符串与各工作表的内联字符串，Office Open XML 只取 `t` 元素里的文字），每段一行，为 `document`；其他文件是 UTF-8 才算 `document`，否则不读。任何一类的文本含 NUL 都不读（D-Bus 字符串不能含 NUL）。文本按整行切成至多 400 个字符的块（llama.cpp 在一批 512 个 token 内向量化一条输入），长行按字符切，空白块不发。`Invalid` 的文件记日志后跳过，`IndexRemove` 的 `NotFound`（如清除之后）算作已删，其他错误让它退出、由 systemd 重启；不再读到的已索引路径（删除、改成不读的类、超出大小）发 `IndexRemove`。日志不写路径与文字，XML 错误只记字节位置。
- `CalendarPut(s path, s uid, s ics)`、`CalendarRemove(s path, s uid)`、`CalendarList() → a(ss)`（`index.write`）：D48 的日程事件，供意图抽取（D58）。`CalendarPut` 拒绝相对路径、空 UID、解析不了的 `ics`、找不到这个 UID 的事件（不算 `RECURRENCE-ID` 的改期副本）、没有 `SUMMARY` 的事件（`Invalid`）；`SUMMARY` 为标题，`DESCRIPTION` 为详情，`DTSTART` 为 `due`：UTC 时刻或带 `TZID` 的时刻换成毫秒，日期或不带时区的时刻按 elyd 的本地时区，没有 `DTSTART` 为 0；`DTSTART` 解析不了或 `TZID` 不认识为 `Invalid`。解析错误的信息不含事件文字。`ics` 与已存的相同就不改；否则存进 `calendar`，来源 `calendar`、`source_ref` 为 JSON 数组 `[path, uid]` 的意图没有就新建为 `open`，有就改标题、详情与 `due`，状态不变。`CalendarRemove` 删掉这个事件并把它的意图设为 `dropped`（是当前意图则没有当前意图）；没有这个事件为 `NotFound`，错误信息不含路径。`CalendarList` 返回全部事件的 `(path, uid)`，按路径与 UID 排序。
- `ely-agent` 的日程（D58）：每次扫完家目录，再扫 `~/.calendars`（每个日历一个目录，vdirsyncer 的布局），里面不以 `.` 开头的 `.ics` 文件按同样的 `openat2` 与大小规则打开，是 UTF-8、不含 NUL 才读，取第一个 `VEVENT` 的 UID 发 `CalendarPut`（相同的事件 elyd 不改），它没有 UID 的文件跳过；解析不了的文件不发，每次扫完记一行各类文件的数目（`sent`、`skipped`、`unparsed`、`removed`），不写路径与文字；先 `CalendarList`，不再读到的事件发 `CalendarRemove`，`Invalid` 与 `NotFound` 的处理同索引。

### `org.elyos.Ely.Terminal`

- `Event(s cwd, s command, i exit, x ts)`（`terminal.events`）：T53 转发的 shell integration 事件，写进 journal 的 `terminal` 条目，`session` 为空，`app` 为调用方。`command` 是 shell 自己在带本会话令牌的 OSC 133 C 上以 `cmdline_url`（百分号编码的 UTF-8）报的行，终端不从屏幕读；终端只为带同一令牌、结束这条命令且有退出码的 D 发，C 没报行就不发（D56）。shell 历史留不下的行不报：bash 在 PS0 里取历史最后一条，编号等于提示符记下的下一个编号才报，所以 `HISTCONTROL`、`HISTIGNORE` 挡掉的行与 ignoredups 合并的重复行不报，没有 PS0 的 bash（4.4 以前）都不报，每条命令多 fork 一次；zsh 取 preexec 的 `$1`，开着 `hist_ignore_space` 时空格开头的行、匹配 `HISTORY_IGNORE` 的行不报；fish 的标记不带令牌，不报。超过 1000 字节的行不报。同一用户的程序能伪造带令牌的标记，不当边界（D51 (2)）。`cwd` 是 OSC 7 报的最近目录，没报过为空；`ts` 是毫秒。
- `AuthorizeCtl(u pid, s action, s session) → b`（`terminal.ctl`）：终端在 ctl 的 Unix socket 上收到请求时，用 `SO_PEERCRED` 取对方 PID 交给 elyd；elyd 按第 2 节取该 PID 的应用 ID，有 `terminal.ctl.use` 才返回真，每次都审计。socket 是 `$XDG_RUNTIME_DIR/elyterminal/ctl.sock`（目录 0700），只在终端启动时 elyd 在总线上才打开，与终端的「命令行控制」设置无关；请求与回复格式同终端的回环 ctl，不带令牌。`action` 是请求的第一个词，`session` 是 `read`、`send`、`key` 的第二个词，其余为空。elyd 返回假或以 `Denied` 拒绝终端本身时回复 `elyd refused terminal access`，其他失败回复 `could not ask elyd: <错误>`。终端缺 `terminal.ctl` 时，拒绝行的 `detail` 同样是请求方应用 ID 与动作。后启动的终端接管 socket 路径；先启动的终端退出时只删仍属自己的 socket 文件；接管与删除都在同目录 `ctl.lock` 的 `flock` 下做，锁文件不删。终端日志不写命令文字。

### `org.elyos.Ely.Audit`（`audit.read`）

- `Query(x since, x until, s app, s action, u limit) → a(xsssss)`：`(ts, app, action, target, decision, detail)`，取 `since <= ts <= until` 的行，按 `ts` 升序（同一毫秒按写入先后），最多 `limit` 行；`app`、`action` 为空字符串表示不过滤。

### `org.elyos.Ely.Evolution`（`evolution.manage`）

- `Evolve() → t`：进行一次进化（`docs/ely-data.md` 第 8 节），返回新代的 `id`，没有成代时为 0。同一时间只进行一次，后来的调用等前一次结束。评测期间不持有清除的锁：每一步读写库之前查 `Evolution.Wipe` 是否发生过，发生过就停下，返回 `Failed("cancelled")`，已写的副本随清除删掉。进化结束时持锁查清除，持着锁写审计：期间发生过清除的，不论结果如何（含提交了的、评测请求失败的）都返回 `Failed("cancelled")`，新 journal 里只有这一行 `{"error"}`。补向量（`docs/ely-data.md` 第 8 节）持锁进行，同 `Memory.Search`。条件都满足时在评测之前训练 L4 适配器（`docs/ely-data.md` 第 8 节 L4 的训练，T64a），训练期间不持清除的锁，结束后查清除；训练或让推理服务重读预设失败时返回 `Failed`。删副本失败时返回 `Failed`，审计的 `detail` 为该错误。系统定时器 `ely-evolve.timer` 每天 03:00 触发 `ely-evolve.service`（`Persistent`，错过的开机后补），它以主人身份调 `Evolve`，不设超时。
- `Generations() → a(ttxsbds)`：`(id, parent, created_at, summary, scored, score, state)`。代的 `id` 从 1 起，`parent` 为 0 表示根代；`scored` 为假时 `score` 无意义（填 0）。
- `Rollback(t generation)`：只能回到当前代的祖先，规则见 `docs/ely-data.md` 第 8 节；不是祖先的为 `Invalid`，没有这一代为 `NotFound`。与 `Evolve` 互斥，等进行中的进化结束。
- 开机菜单（PRD 3 提交，TASKS.md D65、D85）：elyd 启动时、成代、回滚、清除之后，把能回到的代（`past` 的代，都是当前代的祖先）按 `id` 从新到旧写成 `/run/elyd/generations.json`（`[{"id", "created_at"}]`），再建 `/run/elyd/generations.changed`，写不了记错误日志、调用照常返回。root 的 `ely-boot-entries.service` 在 `generations.changed` 存在时运行（这次开机的引导项记为好之后），先删掉它再读列表，运行期间的新发布在它结束后再触发一次；每次安装引导器时也运行同一程序，两者用 EFI 分区上的锁排队，拿到锁才读列表。它为其中最新的 5 代各写一个引导项 `ely-ai-generation-<id>.conf`，启动不作选择时会启动的那一项（首选的一代次数用尽后是上一代）：systemd-boot 时照抄它，lanzaboote 时用 `uki` 指向它的签名映像。标题为 `ElyOS - AI Generation {generation} ({date})`（日期按 UTC），`sort-key` 接在那一项的之后；不在其中的这类引导项删去；开机后 elyd 还没有写过这个文件时不动引导项。elyd 在一次开机里第一次启动时、接受调用之前建 `/run/elyd/boot-choice`，再读 EFI 变量 `LoaderEntrySelected`（systemd-boot 写的所选引导项）：是 `ely-ai-generation-<id>.conf` 且不是当前代时按 `Rollback` 的规则回到它，审计为 elyd 自己的 `evolution.rollback`（`target` 为 `<id>`）；`boot-choice` 已在时（这次开机里 elyd 再启动）不再执行，建不了时 elyd 不启动：放过它，之后的启动会撤销这期间成的代；回不去（不是祖先、没有这一代、值不是正整数）时这一行的 `detail` 为 `{"error"}`，并记错误日志，elyd 照常启动。
- `SetLayer(s layer, b enabled)`、`Layers() → a{sb}`：`layer` 为 `L1` 到 `L4`，别的为 `Invalid`；`Layers` 总是给出四层，没设过的按默认（`docs/ely-data.md` 第 8 节）。
- `Wipe()`：`docs/ely-data.md` 第 9 节。elyd 等进行中的调用结束、不再接受新调用，以 `Failed(request, "cancelled")` 结束全部对话（回复已读完、还没写进 journal 的也不再写），以 `RunFinished(run, -1, "cancelled")` 结束全部 Skill 运行（之后它们的 `RunDone` 为 `Denied`），清空六个目录、重建各库并重新安装声明的模型，把清除前的 `LocalOnly` 写回（D55），在新的 journal 分片里写审计，广播 `LocalOnlyChanged`（当时的值），然后照常接受调用。其中一步失败时：审计行照写，`detail` 为错误；已删的不恢复，之后的调用因库缺失而失败；审计行写不了时返回该错误并记错误日志；能读到 `LocalOnly` 就照样广播。广播 `LocalOnlyChanged` 或 `Current` 失败时，返回与审计同 `Current` 的通知失败。

## 4. 审计

每次接口调用都写 journal 的 `audit` 表（`docs/ely-data.md` 第 4 节），被拒的也写。`action` 是接口名与方法名，如 `Memory.Search`、`Skills.Run`、`Terminal.AuthorizeCtl`；elyd 自己的动作另有五个：`cloud.send`（每次发往云端）、`evolution.commit`（提交一代）、`evolution.rollback`（开机时回到引导项选的代，应用 ID 为 `elyd`）、`skills.draft`（进化时起草一个试用 Skill，应用 ID 为 `elyd`，T63）、`config.<结果>`（第 6 节的通道结果）。`target` 与 `detail`：

| action | target | detail |
| --- | --- | --- |
| `Memory.Search`、`Memory.List` | 返回的记忆 ID 列表，逗号分隔 | 查询文本或分类 |
| `Memory.Add`、`Memory.Edit`、`Memory.Forget` | 记忆 ID | 改前改后文本：`{"before", "after"}`，没有的一边为 `null` |
| `Intents.*` | 意图 ID 列表，逗号分隔（`Add` 为新 ID） | 改动：`Add` 为 `{"title", "detail", "due", "parent"}`，`Update` 为 `{"title", "detail", "due"}`，`SetStatus` 为 `{"status"}`；`List` 为请求的状态，逗号分隔；`Current` 为空 |
| `Skills.Run` | Skill 名 | 交给 `ely-agent` 时 `{"run", "input", "cwd"}`，结束时另一行 `{"run", "input", "cwd", "exit"}`；授权后失败为 `{"input", "cwd", "error"}`，用户 Skill 复验不过的这行 `decision` 为 `denied`；首次运行的确认一行，`decision` 为 `confirmed` 或 `refused`，`detail` 为 `{"input", "cwd", "permissions"}` |
| `Agent.Register` | 空 | 登记的唯一连接名 |
| `Agent.RunDone` | `run` | 退出码 |
| `Agent.RequestPermission` | Skill 名 | `{"run", "permission"}`，`decision` 为 `confirmed` 或 `refused`；发确认出错为 `{"run", "permission", "error"}` |
| `Skills.Answer` | Skill 名；不知道的请求与身份不符的为空 | `{"request", "kind", "permissions", "allow"}`；不知道的请求为 `{"request", "error"}`；身份不符的 `decision` 为 `denied`，`detail` 为空 |
| `Skills.List` | 空；再验不过的用户 Skill 另一行，为其名 | 空；再验不过的那行 `decision` 为 `denied`，`detail` 为 `{"error"}` |
| `Skills.Install` | Skill 名，验签通过前失败的为空 | 安装成功为 `{"signer", "permissions"}`（密钥 ID 与清单 sha256）；授权后失败为 `{"error"}`，验签或核对不过的 `decision` 为 `denied`；成功那行写下后提交失败，另记一行 `{"error"}`；缺 `skills.manage` 的拒绝同其他方法，`detail` 为空 |
| `Skills.Promote` | Skill 名 | 转正成功为 `{"signer", "permissions"}`（本机密钥 ID 与清单 sha256）；授权后失败为 `{"error"}` |
| `Skills.Remove` | Skill 名 | 签名者、清单 sha256 |
| `Terminal.AuthorizeCtl` | 终端会话 | 请求方应用 ID、动作：`{"app", "action"}` |
| `Agent.IndexPut` | 文件路径 | `{"kind", "sha256", "chunks"}`，`chunks` 是块数 |
| `Agent.IndexRemove` | 文件路径 | 空；路径不在索引里时为 `not indexed` |
| `Agent.IndexList` | 空 | 返回的文件数 |
| `Agent.CalendarPut`、`Agent.CalendarRemove` | 事件文件路径 | `{"uid", "intent"}`，`intent` 是意图 ID，事件没变时为 `null`；`CalendarRemove` 的事件不在时为 `not kept` |
| `Agent.CalendarList` | 空 | 返回的事件数 |
| `cloud.send` | 提供方名 | 允许时是发出的完整请求体（JSON，PRD 4.6），先写审计再发送；`LocalOnly` 拒绝时 `decision = 'denied'`、`detail` 为 `local only` |
| `Chat.Start` | `session` | 空 |
| `Chat.SetLocalOnly` | `true` 或 `false` | 空 |
| `Chat.Suggest` | `session` | 建议（`local` 或 `cloud`）；通过授权后失败的为错误 |
| `Settings.Draft` | 空 | 补丁；通过授权后失败的为错误；不记这句话 |
| `Evolution.Evolve` | 新代 ID，没有成代为空 | `{"cases", "accepted", "discarded"}`：评测例数，通过与丢弃的提议 ID 列表；失败为 `{"error"}` |
| `evolution.commit`、`Evolution.Rollback`、`evolution.rollback` | 代 ID | 摘要；回滚失败为 `{"error"}` |
| `skills.draft` | 起草的 Skill 名 | `{"commands", "permissions"}`：流程的命令与清单 |
| `Evolution.SetLayer` | 层 | `true` 或 `false` |
| `Chat.Feedback` | `request` | 信号 |
| `config.proposed`、`config.built`、`config.applied`、`config.rejected`、`config.failed`、`config.rolled_back` | 提议 ID | `config.proposed` 为补丁，`config.built` 为构建出的系统路径，`config.failed`、`config.rolled_back` 为日志，其余为空（T69a）；补同步得来的（第 6 节）前面加 `caught up: ` |
| `Evolution.Wipe` | `/ely` | 空 |

`Evolution.Wipe` 的这一行写在清除之后新建的 journal 分片里（`docs/ely-data.md` 第 9 节）。

其余方法的 `target` 是参数里的对象 ID，`detail` 为空。

## 5. 模型路由

- 提供方配置：`ely.ai.providers.<名> = { kind = "local" | "cloud"; endpoint; model; }`，是唯一的提供方配置：AI 面板从生成的 `/etc/ely/ai.json` 读它们，另加 elyd 自带的对话模型（面板里名为 `builtin`，`Start` 不带 `provider`）（T50）。elyd 读 `/etc/ely/providers.json`：`{"socket": <推理服务的套接字>, "providers": {"<名>": {"kind", "endpoint", "model"}}}`。本地或云端由 `kind` 给出，不按地址猜（D5）。请求按 OpenAI 兼容接口流式发到 `<endpoint>/chat/completions`，不跟随重定向；推理服务经 `socket`，模型是 `active` 的对话模型的 sha256；有为它启用的 LoRA 适配器时为 `<对话模型 sha256>-<适配器 sha256>`（T64，TASKS.md D68 (1)），意图与记忆抽取仍用对话模型。
- 路由：请求带的 `provider` 优先；没有时用推理服务。云端只在请求指定了 `kind = "cloud"` 的提供方、带了凭据且 `LocalOnly` 为假时使用；凭据只给云端提供方（第 3 节）。
- 敏感数据强制本地：一轮对话里放进上下文的记忆、索引片段、终端记录、意图都算敏感；含任何一项时只走本地，指定了云端提供方则返回 `Denied` 并审计（`cloud.send`、`denied`，`detail` 为放进上下文的种类，记忆为 `memory`）（PRD 2.2、4.6）。记忆由 `Start` 的 `memory` 放进上下文（T51），一旦要求回忆，不论取到几条都只走本地；这一轮的 `user` 条目记下 `route`（`docs/ely-data.md` 第 4 节），此后同一 `session` 的各轮带着它的回答作历史，也只走本地，指定云端同样 `Denied` 并审计 `memory`。按难度选云端由 L2 的路由偏好（`profile`，T62）给出建议，最终仍受这一条约束。
- 注入边界：索引片段、网页与文件内容放进上下文时包在标明“数据”的段里，模型输出不能直接写成记忆或 Skill；记忆只从对话、终端与用户输入抽取（PRD 3 边界）。
- 默认模型：对话模型见 D47；嵌入模型 Qwen3-Embedding-0.6B Q8_0（639,150,592 字节，Apache-2.0，1024 维，T48）；VM 测试用的模型见 D32。
- Kigi：不嵌入（D52）；elyd 用 `reqwest` 发请求、`eventsource-stream` 读事件流、`async-openai` 的类型编解码。凭据只按第 3 节 `credential` 传入。

## 6. 系统配置变更通道

设置（T84）、AI 代写配置（T85）、进化的配置变更提议（T61）、后台自动更新（T69）都只走这一条通道。

### 写到哪里

- 装好的系统用主机 flake `/etc/nixos`（安装器写出，T89）：以名为 `elyos` 的 flake input 引用 ElyOS，输出 `nixosConfigurations.<主机名>`，并把同目录的 `ely-settings.json` 读成一个 NixOS 模块的配置值（`builtins.fromJSON (builtins.readFile ./ely-settings.json)`）。
- `ely-settings.json` 只含 `ely.*` 选项。装软件用 `ely.packages`（nixpkgs 属性路径列表，如 `["blender"]`），ElyOS 模块把它映射到 `environment.systemPackages`。可写的键与类型由构建时从选项生成的 `/etc/ely/settings-schema.json` 给出（`modules/nixos/ely-config/settings-schema.nix`）：不含 `internal`、`readOnly` 的选项、值不能用 JSON 表示的选项（软件包）和 `ely.config`（通道由主机 flake 开启，不写进 `ely-settings.json`：切换到没有它的系统会停掉正在切换的 ely-configd）；选项类型在生成器里没有对应时系统构建失败。选项自己的检查（如数值上限、软件包是否存在）在 `Build` 时才做。
- `/etc/nixos` 是 git 仓库，`main` 分支是当前配置，签出在 `/etc/nixos`。`main` 上每个应用过的提交带一条 git note（`refs/notes/ely-system`），内容是它构建出的系统的存储路径（解析了符号链接）；安装器给第一个提交写上。提议的提交信息经标准输入交给 git，不进命令行，是三段，以空行相隔：`proposal <id>`、`reason` 原文、一行 JSON `{"app": <提议的应用 ID>, "patch": <补丁>}`。`/etc/nixos` 与 `/var/lib/ely-configd` 在 impermanence 的保留项里（T46）。

### 谁以什么权限

`ely-configd`（root，系统 D-Bus 名 `org.elyos.Config`，对象 `/org/elyos/Config`）是唯一改 `/etc/nixos`、构建和切换系统的程序。

- 调用方（T84a）：`Propose`、`Build`、`Apply`、`Reject`、`Proposals` 只接受主人与 `elyd`，其余 UID（含 root）与 Skill 运行（第 2 节）为 `Denied`。谁能提议由 `modules/nixos/ely-config` 算一次：设了 `ely.ai.owner` 才有主人，开了 `ely.ai.enable` 才有 `elyd`；同一份名单加上 root 就是信号的收件人。没有主人时通道只供后台自动更新。`Proposed` 的 `app` 为调用方的应用 ID（第 2 节的取法），`elyd` 的调用为 `elyd`。
- 同一时间只做一件事：任一方法（含 `Upgrade` 的后台构建与切换，不含只读的 `Proposals`）进行中，其余调用返回 `Busy`；等密码的时候不占用。结果信号在占用释放之后才发，收到信号即可发下一个调用（`Upgrade` 中途的 `Proposed`、`Built` 除外）。
- 提议开着，当且仅当目录 `proposals/<id>` 在、且分支 `proposal/<id>` 的顶端不在 `main` 里；不是开着的 `id`，`Build`、`Apply`、`Reject` 都返回 `Invalid`。结束提议是一步：把目录改名到 `/var/lib/ely-configd/ended/<id>`；残余（目录、worktree 记录、分支）随后清理，清不掉只记错误日志，不改变已经定下的结果，之后每次结束提议和每次启动都会再清。一个 `id` 只发一次 `Applied`、`Rejected` 或 `Failed`（边界见“失败回滚”）。

- `Propose(s patch, s reason) → t id`：`patch` 是对 `ely-settings.json` 的 JSON Patch（RFC 6902），按 schema 校验，不合法、用不上或什么都没改返回 `Invalid`。ely-configd 在 `/var/lib/ely-configd/proposals/<id>/` 建 `/etc/nixos` 的 git worktree（分支 `proposal/<id>`），写入补丁后提交（信息见“写到哪里”），发 `Proposed(t id, s app, s reason, s patch)`。
- `Build(t id)`：开始构建后返回，`nix build <worktree>#nixosConfigurations.<主机名>.config.system.build.toplevel`，结果链接放在 worktree 的 `result`（构建结果的 GC 根），构建的正是提议的配置；完成发 `Built(t id, s settings_diff, s closure_diff, s closure)`：`ely-settings.json` 的差异（JSON Patch）、`nix store diff-closures` 输出、结果的存储路径，供界面展示（PRD 4.3）；失败时结束提议，发 `Failed(t id, s log)`。
- `Apply(t id, s closure)`：`closure` 必须与该提议 `Built` 给出的路径逐字相同，提议的父提交必须是当前的 `main`（之后 `main` 变过就要重新提议，不自动变基），否则 `Invalid`；这两项在要密码之前和通过之后各查一次。polkit 动作 `org.elyos.config.apply`，规则 `auth_admin`（每次都要认证，不保留），认证对话框的说明含提议 ID 与 `closure`；没有通过返回 `Denied`，提议留着。等密码没有时限，调用方要关掉自己的时限（libdbus、sd-bus 默认 25 秒）；调用方超时或不再等回复不等于撤销，认证通过后仍会切换，以结果信号和系统的实际状态为准。通过后返回，再把系统切换到 `closure`：先 `switch-to-configuration test`，再把系统 profile 设为它，再 `switch-to-configuration boot`；切换成功后 `main` 才快进到 `proposal/<id>` 并写上 note，结束提议，发 `Applied(t id)`；失败时也结束提议，发 `Failed`。
- `Reject(t id)`：结束提议，发 `Rejected(t id)`；改名失败返回 `Failed`，不发信号，提议仍开着。
- 后台自动更新（T69，TASKS.md D73）：`Upgrade() → t id` 只接受 root 的调用（定时器 `ely-upgrade.timer` 每天一次，`Persistent`，其服务 `ely-upgrade` 以 root 调用），同时只有一次，正在进行时返回 `Busy`。它建新提议的 worktree，`nix flake update elyos`；`flake.lock` 没变时结束提议，返回 0，不发信号；变了就提交（`app` 为 `ely-upgrade`，`reason` 为空，补丁为 `[]`），发 `Proposed(id, "ely-upgrade", "", "[]")`（`patch` 为空的 JSON Patch：`ely-settings.json` 没变），返回 `id`；随后在后台 Build、Apply（不经 polkit，`Built` 的 `settings_diff` 为 `[]`）。返回之前的失败作为错误 `Failed` 返回给调用方；之后的失败结束提议，发 `Failed`。`flake.lock` 与 `ely-settings.json` 一样，只在 Apply 成功后进入 `main`。错误名前缀 `org.elyos.Config.Error.`：`Denied`、`Busy`、`Failed`、`Invalid`。
- 结果信号 `Proposed`、`Built`、`Applied`、`Rejected`、`Failed`、`RolledBack` 是广播；elyd 订阅它们（匹配规则的 `sender` 为 `org.elyos.Config`，总线只送来该名持有者发的），据此更新 `config_proposals` 的状态并审计（第 4 节，T69a）：`Proposed` 在没有这一行时建行（`created_at` 为收到的时刻），`Built` 不改状态，其余改状态；要改状态的行不在时记错误日志，审计照写；每个信号都持清除的读锁。
- `Proposals() → a(tsssx) open, at applied`（T85a，TASKS.md D97 (4)）：只读，给漏收了信号的调用方。`open` 是开着的提议，每个为 `(id, app, reason, patch, created)`，取自它的提交，`patch` 是等值的 JSON，不保证与 `Propose` 收到的逐字相同，`created` 是提交时刻（1970 年起的毫秒）；`applied` 是 `main` 的第一父提交链上的提议 ID，新的在前。与信号的先后有保证：从提议开着与否或 `main` 变动起，到说明它的信号发出为止，`Proposals` 等着不答（`RolledBack` 在占用总线名之后才发，也算在内），所以答复里的每个结果，信号都在答复之前发出。
- elyd 的补同步（T85a）：订阅之后、`org.elyos.Config` 有持有者时问一次 `Proposals`，之后每次有新的持有者再问一次。zbus 的任何一个信号队列满了，就不再读这条连接，排在后面的答复也到不了；所以订阅了结果之后，等答复时都同时收着信号：先订阅持有者的变化、问有没有持有者，最后才订阅结果；等 `Proposals`、以及占用 `org.elyos.Ely` 时（已在看着各个名字的变化）边等边收。例外是 `org.elyos.Config` 持有者变化的那条流，等答复时不读：它只收这一个名字的变化。先记下问之前的各行，拿到答复后依次：给开着而没有行、`Proposed` 也不在已收到的信号里的提议补行（`created_at` 为 `created`；先补，因为答复发出前又有变动时，已收到的信号里可能有它的结束），处理已收到的信号，再比较；答复里的各结果的信号都在答复之前，所以这时还对不上的就是漏收的。比较只看问之前就有的行：`pending` 而在 `main` 里的记 `applied`；`pending` 而既没开着、也不在 `main` 里的，被拒绝、失败还是应用后又退回分不出来，记 `failed`；问之前就是 `applied` 而不在 `main` 里的是退回了，不论是否又开着，记 `failed`（审计为 `config.rolled_back`）；`rejected` 与 `failed` 的行不改。从头到尾没听到、又已经结束的提议没有行，也不补：一键清除之后同样没有行，分不出两者，不把清除掉的写回来。问与答之间做过一键清除的，答复和等答复时收到的信号都不写，重新问一次。补出的每个结果各写一行审计（第 4 节）。

- 外壳的设置（T84b）：启动器运行 `ely-settings-bridge`（外壳的子进程，留在登录会话里），一处改动为一次 `Propose`（`reason` 为 `settings`）加一次 `Build`，用户确认后 `Apply`，放弃为 `Reject`。信号、答复与“通道不在”到达外壳的先后没有保证，所以各自只算它能说明的：信号说的是提议本身；答复只结束它所答的那次调用；通道或桥不在，只说明在等的结果可能不来。`Build`、`Apply` 被拒，或结果可能不来时，提议都可能还开着，外壳一直给出“放弃”，直到收到 `Rejected`，或 `Reject` 返回 `Invalid`（已不开着）；之后真来了结果仍以结果为准。桥退出后，下一个命令会重新启动它。`Propose` 成功后外壳重读系统的当前值，作为给用户看的原值：通道先切换系统、后快进 `main`，全程占着，所以这时的系统就是提议的基线；之后再有别的改动应用，`Apply` 会返回 `Invalid`。收到任何提议的 `Applied` 或 `Failed`，外壳都按系统的实际值重读设置（闲置锁屏等）：`Failed` 时系统可能已切换（见“失败回滚”），也可能刚切回。用户对 AI 说一句话得来的补丁（第 3 节 `Settings.Draft`，T85c）经 `ely-shell-bridge` 到外壳，用户看过后由 `ely-settings-bridge` 原样 `Propose`，不按当前设置重写，所以其间别处的装卸会让它套用不上。其余改动的补丁由这个桥写，是对单个选项的一条 `add`；缺上级对象时一并补上，并在前面加一条 `test`，要求接收它的对象与读到的相同，否则会替换掉这期间别的改动写进去的内容。所以主人要能读 `/etc/nixos/ely-settings.json`（安装器写成 0644，T89）。密码由外壳自己的 polkit 认证代理要（`docs/design.md` 第 8 节）。外壳重启后不再认得之前的改动，它的提议仍开着：桥启动时、通道有了新的持有者时各问一次 `Proposals`，把 `reason` 为 `settings` 的开着的提议连同补丁告诉外壳（在读第一条命令之前，所以命令结束掉的提议不会随后又报成开着）；外壳手上没有改动时，从补丁认出改的是哪一项、改成什么；`reason` 谁都能写，所以从补丁取出选项与新值后，新值要是设置里能选的（自动登录只能是主人，天气位置的经纬度只到两位小数），并且照桥的写法重新写出的补丁要与收到的相等（键的次序不计），否则不认，免得给用户看的说明与它实际改的不同；原值取系统当前值，给出“放弃”，原值已等于新值时与提出时发现这样的一样报过期；装卸软件的补丁只认 `Settings.Draft`（第 3 节）的写法：整列替换，前面有核对原列表的 `test`，只装或只卸；它若正在构建，收到 `Built` 后也能应用，即使其间按过放弃而被 `Busy` 拒绝，之前就构建完的只能放弃（T85a）。

### 失败回滚

- 不变量：切换成功之前 `main` 不动；切换中任何一步失败，系统与 `main` 都停在上一代，发 `Failed(t id, s log)`，日志写两代的存储路径与失败的步骤。恢复上一代（T69 起）：`test` 失败时运行上一代的 `switch-to-configuration test`；设 profile 之后失败时先 `nix-env --rollback` 系统 profile，再运行上一代的 `boot` 与 `test`。这些步骤为定稿（T85a）。切换成功后 `main` 快进失败，或快进后写 note 失败时，系统已是新一代、不退回，`Failed` 的日志写明系统与失败的步骤。ely-configd 的单元不随切换重启（`restartIfChanged = false`），新版本在下次开机启动。
- 结束提议的改名在 `Failed` 之前失败时，日志带上它，提议仍开着，可以再构建或拒绝；在 `Applied` 之前失败时，提议的顶端已在 `main` 里，不算开着。
- 启动时、占用总线名之前依次：结束 `proposals/` 里顶端已在 `main` 里的提议（快进之后、改名之前中断留下的；要在 `main` 退回之前做，否则它又算开着），让 `main` 跟随运行中的系统（下一条），清理残余。前后两步失败只记错误日志，都不发信号。
- 新一代启动失败，启动计数回到上一代（T68）。ely-configd 每次启动、占用总线名之前比较 `/run/current-system`（解析符号链接）与 `main` 的 note：不同就沿 `main` 的第一父提交往回找 note 等于运行中系统的最新提交，`git reset --hard` 把 `main` 退回到它，按被退回提交首行的 `proposal <id>` 逐个发 `RolledBack(t id, s log)`（日志写运行中的系统、原 note 与退回到的提交）。`main` 没有 note 时不动；找不到这样的提交时记错误日志，`main` 不动。这样下一次构建不会继续用失败的配置或输入。

## 7. MCP

- `ely-mcp`（elyd 包里的程序，TASKS.md D69）：stdio 上的 MCP 服务，由 MCP 客户端（如 Claude Code）启动，stdin 关闭时退出；它以其进程的应用 ID（第 2 节）调第 3 节的接口，权限是该应用的 scope。
- 工具清单：

| 工具 | 对应 |
| --- | --- |
| `memory_search` | `Memory.Search` |
| `memory_add` | `Memory.Add` |
| `memory_edit` | `Memory.Edit` |
| `memory_forget` | `Memory.Forget` |
| `intents_list` | `Intents.List` |
| `intents_current` | `Intents.Current` |
| `intent_add` | `Intents.Add` |
| `intent_update` | `Intents.Update`、`Intents.SetStatus` |
| `skills_list` | `Skills.List` |
| `skill_run` | `Skills.Run` |

- 参数与对应方法的参数同名（camelCase）；可省的是 `memory_search` 的 `scopes`、`intents_list` 的 `statuses`（空数组）、`intent_add` 的 `detail`（空串）、`due` 与 `parent`（0），以及 `intent_update` 的 `status`（给了在 `Update` 之后调 `SetStatus`）。`skill_run` 的 `input` 是字符串数组，`ely-mcp` 编成 JSON 交给 `Run`，等到该 `run` 的 `RunFinished` 才返回。
- 结果是一个 JSON 对象，同时作为 `structuredContent` 与一段文本：`memory_search` 为 `{"hits": [{"id", "scope", "kind", "text", "updatedAt"}]}`，`intents_list` 为 `{"intents": [{"id", "title", "status", "detail", "due", "createdAt"}]}`，`skills_list` 为 `{"skills": [{"name", "layer", "state", "firstRunConfirmed", "system"}]}`，`memory_add`、`intent_add` 与 `intents_current` 为 `{"id"}`，`skill_run` 为 `{"run", "exit", "output"}`，其余为 `{}`。elyd 的错误是 `isError` 为真的结果，文本为 `<错误名>: <信息>`；参数不合输入模式、未知工具是 JSON-RPC 错误 `-32602`。

- 系统 MCP 注册表（T65）：`ely.mcp.servers.<名> = { command; args ? []; }`（`modules/nixos/ely-mcp`）在系统构建时生成 `/etc/ely/mcp.json`，格式为 `{"mcpServers": {"<名>": {"command": ..., "args": [...]}}}`；`ely.ai` 开着时含 elyd 自己的 `ely` 条目（`ely-mcp`）。没有条目时不生成。

## 8. SDK

- 契约是 `pkgs/ely-sdk/org.elyos.Ely.xml`，即 elyd 的内省去掉注释；接口改了就重抓它（TASKS.md D70）。
- Rust：crate `ely-sdk`，每个接口一个模块，内有 `zbus-xmlgen` 生成的异步代理与阻塞代理（`MemoryProxy`、`MemoryProxyBlocking` 等），服务名与路径已是 elyd 的。
- Python：模块 `ely_sdk`，每个接口一个 jeepney 消息生成器类（`Memory`、`Intents` 等），用 jeepney 的连接发送；属性用 `jeepney.Properties` 读。
- TypeScript：npm 包 `@elyos/sdk`，`connect(bus?)` 返回 dbus-next 的代理对象，`getInterface("org.elyos.Ely.<接口>")` 取各接口的方法与信号，`org.freedesktop.DBus.Properties` 读属性；默认连系统总线。
- 授权与身份照第 2 节：SDK 进程的应用 ID 与 scope 取自它所在的单元。

## 9. 版本记录

| 规范版本 | 变化 |
| --- | --- |
| 1 | 初版。 |
| 2 | 第 2 节定下应用 ID 的取法（T47）；第 3 节写明 `Audit.Query` 的范围与顺序。 |
| 3 | 第 2 节的随机数定为 8 位小写十六进制，写明单元名长度上限（T47）。版本 2 的 1 到 8 位写法未发布，无需迁移。 |
| 4 | 第 1 节定下推理服务只经套接字接受 elyd、模型的安装与卸载；第 5 节补默认嵌入模型；去掉 ollama（T48）。 |
| 5 | 第 3 节写明 `Chat` 的选项、错误、`error` 取值、`Cancel` 的范围；属性 `LocalOnly` 改为方法 `LocalOnly()` 加信号 `LocalOnlyChanged`，写明存放与授权；第 4 节补 `cloud.send` 的拒绝行与 `Chat.*` 的取值；第 5 节写明 `providers.json`、推理服务的路由、不跟随重定向，Kigi 不嵌入（T49）。 |
| 6 | 第 2 节：`ely-shell` 是外壳经 `ely-shell-bridge` 运行的用户服务，外壳本身留在登录会话（D54）；第 3 节：读 2xx 回复时连接断开为 `interrupted`，`network` 只指回复之前；`Start` 加选项 `retry`，被拒的一轮不写 `entries`，`retried` 与 `user` 在一个事务里写；一个 `session` 同时只有一轮，第二个 `Start` 为 `Invalid`；审计失败的 `Cancel` 不结束这一轮（T50）。 |
| 7 | 第 3 节：`Start` 加选项 `memory`；写明 `Memory` 各方法的检索、排序、上限、授权顺序、事务与错误，失败调用的审计，`Wipe` 的过程、失败与保留的 `LocalOnly`；第 4 节写明 `Memory.*` 的 `target`、`detail` 格式；第 5 节写明回忆记忆让这一轮及同一 session 之后的各轮只走本地及其审计（T51）。 |
| 8 | 第 3 节写明 `Terminal.Event` 的条目字段、行的来源与发送条件、`ts` 单位，ctl socket 的路径、打开条件、动作与会话的取法和回复；第 4 节写明 `Terminal.AuthorizeCtl` 的 `detail` 格式（T53）。 |
| 9 | 第 1 节加 `ely-collect` 与采集的标记、事件格式、socket 与过滤；第 3 节加 `Agent.IndexList`，写明 `IndexPut`、`IndexRemove` 的校验、替换与错误，`ely-agent` 的扫描、分类与分块；第 1 节写明关闭采集时不开 socket、不提供 `Agent`，事件带 fanotify 组的建立时刻、组不晚于最近一次清除的连接被丢弃；第 4 节写明 `Agent.Index*` 的 `target`、`detail`（T54）。 |
| 10 | 第 3 节写明 `Intents` 各方法的校验、错误、审计与当前意图的规则，读 `Current` 要 `intents.read`，`PropertiesChanged` 的时机与取值及通知失败的审计，`Wipe` 广播失败的审计；加意图抽取（对话与终端命令经本地模型）与 `Agent.CalendarList`，写明 `CalendarPut`、`CalendarRemove` 的解析与错误，`ely-agent` 扫 `~/.calendars`；第 4 节加 `Agent.Calendar*` 的行，写明 `Intents.*` 的 `detail`（T55，D58）。 |
| 11 | 第 3 节：`Intents.List` 的每行加 `created_at`（D59）。 |
| 12 | 第 3 节：`Skills.List` 的系统 Skill 与核验不过时不列出（D60）。 |
| 13 | 第 1 节：`ely-agent` 随 `ely.ai` 运行，索引与日程只在采集打开时做，关闭时 `Agent` 的 `Index*`、`Calendar*` 为 `Denied`；第 2 节加 `ely-skill-<run>.service` 的身份；第 3 节写明 `Skills.Run` 的输入、退出码（含 elyd 结束运行的 −1）、输出与错误，`RunRequested` 去掉 `nar_sha256`，运行由取走它的一方结束，`RunDone` 审计失败照发 `RunFinished`，沙箱没建好为 125，`ely-agent` 启动时清理上次的运行目录、随 elyd 重新登记；第 4 节加 `Agent.Register`、`Agent.RunDone`、`Agent.RequestPermission`，写明 `Skills.Run` 的 `detail`（T58，D61）。 |
| 14 | 第 3 节：`Skills.Install` 的校验、错误与安装，`Skills.List` 列出再验过的用户 Skill；第 4 节：`Skills.Install` 的 `target` 与 `detail`（T59，D62）。 |
| 15 | 第 3 节：`ConfirmRequested` 加 `kind` 与 `seconds`、`permissions` 改为列表，写明谁结束确认、`Answer` 的来源与错误；`Skills.Run` 运行用户层 Skill，首次运行先确认；第 4 节：`Skills.Run` 的确认行、`Agent.RequestPermission` 的 `decision`、`Skills.Answer` 的 `target` 与 `detail`（T60，D63）。 |
| 16 | 第 2 节：`ely-evolve` 应用；第 3 节：`Chat.Feedback` 的信号、来源与 `NotFound`，`Evolution.Evolve`（结束时的清除检查）与每晚的定时器，`Rollback`、`SetLayer` 的错误；第 4 节：`Evolution.Evolve`、`Evolution.SetLayer`、`Chat.Feedback` 的审计（T61，D64）。 |
| 17 | 第 3 节：开机菜单的 AI 代——elyd 发布能回到的代，`ely-boot-entries` 写引导项，启动时按 `ely.generation` 回滚；第 4 节：elyd 自己的 `evolution.rollback`（T61b，D65）。 |
| 18 | 第 3 节：一轮对话后的记忆抽取（T62，D66）。 |
| 19 | 第 3 节：`Chat.Suggest`；第 4 节：`Chat.Suggest` 的审计（T62a，D66）。 |
| 20 | 第 3 节：`Skills.List`、`Skills.Run` 的进化层试用区；第 4 节：elyd 自己的 `skills.draft`（T63，D67）。 |
| 21 | 第 3 节：`Skills.Promote`，`Skills.List`、`Skills.Run` 的已转正进化 Skill；第 4 节：`Skills.Promote` 的审计（T63a，D67 (6)）。 |
| 22 | 第 1 节：elyd 写推理服务的模型预设；第 5 节：启用的 LoRA 适配器所在的模型名（T64，D68）。 |
| 23 | 第 1 节：`models.json` 的 `chat.base`、`finetune.minCases`，记下适配器后预设的重读；第 3 节：`Evolve` 中训练 L4 适配器（T64a，D68 (4)(5)）。 |
| 24 | 第 7 节：MCP 服务为 `ely-mcp`，工具的参数、结果与错误，注册表的模块（T65，D69）。 |
| 25 | 第 8 节：SDK（T66，D70）；版本记录改为第 9 节。 |
| 26 | 第 6 节：主机 flake 的 `elyos` input；`main` 的 note 记下每个提交构建出的系统，取代 `system.configurationRevision`；Build 用 `nix build`；Apply 的切换步骤与失败时的恢复；`Upgrade() → t id` 的提议、信号与错误；启动时 `main` 按 note 跟随运行中的系统（T69，D73，T45 未解决 (3)）。 |
| 27 | 第 4、6 节：elyd 订阅配置通道的结果信号，`config.*` 审计的 `detail`（T69a）。 |
| 28 | 第 3 节：开机菜单的 AI 代——引导项启动不作选择时会启动的那一项，支持 lanzaboote；所选的代由 `LoaderEntrySelected` 得知，取代内核参数 `ely.generation`，一次开机只执行一次；`generations.changed` 触发写引导项（T77a，D85）。 |
| 29 | 第 1 节：`models.json` 的 `link`，模型以符号链接就位（T82，D91）。 |
| 30 | 第 6 节：`Propose`、`Build`、`Apply`、`Reject` 的调用方、`Busy`、返回与信号的先后、失败后删去提议；过期的提议不能应用；设置校验表的范围；第 1 节：结果信号只送给 root、主人与 `elyd`（T84a，D94）。 |
| 31 | 第 6 节：外壳的设置经 `ely-settings-bridge` 用这条通道，读 `ely-settings.json` 生成补丁（T84b）。 |
| 32 | 第 6 节：`Proposals`，提议的提交信息带应用 ID 与补丁，elyd 与外壳漏收信号后的补同步，恢复上一代的步骤定稿；第 4 节：补同步的审计（T85a，D97，T45 未解决 (4)）。提交信息的旧写法未发布，无需迁移。 |
| 33 | 第 3 节：`Settings.Draft`，第 2 节：它用 `chat` 权限，第 4 节：它的审计（T85b，D97、D98）。 |
| 34 | 第 6 节：外壳原样提议 `Settings.Draft` 的补丁，认回装卸软件的提议（T85c，D97、D98）。 |
