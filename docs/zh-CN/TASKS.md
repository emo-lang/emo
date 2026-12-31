# 开发任务清单

> 中文版，与英文版 [docs/TASKS.md](../TASKS.md) 内容一一对应;更新英文版时请同步更新本文件。

从 `plan/step-01-project-scaffold.md` 起汇总而成的编号任务清单。plan 文件仍是规格说明——下面每个任务所属的步骤文件里有完整的目标、范围与验收标准。本文件是进度追踪表。

## 使用说明

- **编号规则：** `T<步骤>.<序号>` —— 步骤号对应 `plan/step-NN-*.md`。
- **利用闲余时间推进：** 步骤内的任务按顺序排列;完成任意前缀任务后，代码树都处于一致状态。步骤边界是检查点，此时仓库必须能构建且 `dune test` 全绿。
- **开工前先写小节：** 步骤开始时就把该步骤的小节写进本文件，每个任务以一次闲余时间能完成为尺寸。
- **基本规则**(来自 `plan/README.md`)：
  - 构建不红才开下一步，绝不在红构建上开始下一个步骤。
  - 根目录 `README.md` 是设计的唯一权威来源。下文标注了临时决定;依赖它的任务开工前，先在 `CHECK.md` / `README.md` 里落定。
  - 严格优先：尽早拒绝并给出清晰的诊断。不做自动修复、不做隐式补充、不做静默回退。
- **进度追踪：** 完成一个任务就在此勾选;步骤完成时同步更新 `plan/README.md` 的状态表。

## 里程碑

| 里程碑 | 步骤 | 完成标准 |
| --- | --- | --- |
| M1 — MVP 解释器 | 01–08 | 单文件 Emo 程序(函数、类、枚举、异常)可通过 `emo run` / `emo repl` 运行，错误信息可读。 |
| M2 — 编译期体验 | 09–11 | 渐进类型检查器、结构化模块系统、基于 MVS 的包解析;多包项目可构建、可运行。 |
| M3 — 并发与网络 | 12–13 | 基于效果(effect)调度器的进程与消息传递;直风格(direct style)网络 API。 |
| M4 — 编译目标 | 14–19 | 通过 `emo build` 生成原生代码;随后是 wasm / TypeScript / BEAM / riscv64。 |
| M5 — Wasm 运行时 | 20–22 | 用 Emo 编写的 WebAssembly 运行时：共享系统层，随后是二进制解码器/验证器，再是解释器与 spec 套件金测。 |
| M6 — 自包含托管后端 | 23 | `emo build --target c` 发射 C、自带运行时、直接 C ABI——hosted-native-FFI 评估已排期;解锁自包含工具分发(CHECK.md)。 |
| M7 — 工具链 | 24 | 工具链发布：GitHub Releases 上的按平台签名 `emo` 二进制(brew/opam 作为源码构建渠道);仅有二进制的机器即可运行并构建 Emo 程序;`emo new` / `emo deps` / `emo doctor` 补齐命令集。 |
| M8 — Target 独立 | 25 | 每个 target 的运行时都活在 target 自己的生态里——以内嵌生成数据(c、ocaml、typescript)或编译进发射模块(wasm、beam)的形态存在——绝不在二进制旁、也绝不在宿主构建树里;宿主只贡献发射器。 |
| M9 — For / While 循环 | 26–27 | 已定案的循环面在解释器与全部六个 target 上逐字节运行：`for`(三子句，头部 `var` 作用域限定在循环)与 `while`，搭配裸 `break`/`continue`;循环在任何栈上都不增长;尾调用保证不变。 |
| M10 — 错误处理 | 28–30 | Erlang 式分界落地：预期内的失败返回 `(R.ok, value)` / `(R.error, reason)`，用 `case` 匹配或用绑定模式断言绑定;违例抛出唯一的 `Exception` 类;stdlib 的 raise 点逐包迁移到新约定——所有 target 逐字节一致，`R` 一并抵达 freestanding 层。 |
| M11 — 标准库 | 31–38 | 随编译器交付的 stdlib 各包——`json`、`yaml`、`xml`、`os`、`base64`、`slog`、`bufio`，以及首个原生绑定包 `sqlite3`——逐一按 manifest 的 `targets` 解析，在它声明的每个 target 上逐字节一致，并各自附完整 API 参考与可运行金测。 |
| M12 — 可视化(`plot`) | 39–45 | `plot` 包补齐其 T0 表面(连续轴;line / scatter / area / histogram mark;对数标度、域、图例、网格、主题、调色板、分面)与 T1 数据集图表，随后加入终端与 PNG 渲染器——SVG 输出在全部五个宿主 target 上逐字节一致。 |
| M13 — 单元测试 | 46 | `emo test` 发现项目的 `test/` 目录并逐个运行其中的顶层 `def test_*`，带逐测试隔离、报告与退出码族;`expect_*` 断言内建失败时抛出唯一的 `Exception` 类(解释器内;编译 target 诚实地拒绝);脚手架、示例、测试与文档一同落地。 |
| M14 — CSV 读写 | 47 | 随编译器交付的 `csv` 包——RFC 4180 记录，只认 UTF-8——像其他 stdlib 包一样解析，在全部五个 target 上逐字节一致，并附 API 参考与可运行金测。 |
| M15 — EmoUI | 48 | 一套声明式 EmoUI 树渲染到终端、服务端页面、macOS/AppKit 窗口与 GTK 4 窗口(浏览器 DOM 随后按其运行时路径接入)，各自只落在一个薄薄的每平台入口后面;共享 app 模块是可移植的 Emo，组合语法处处一致，各平台组件库共享收敛命名。EmoUI 各包活在本仓库的 `projects/emo-ui/` 下，编译器侧关口与终端输入包也落在本仓库(`CHECK.md`，in-tree 项目布局)。 |
| M16 — 值语义家族的回收 | 49 | `c` 目标回收值语义的那些种类，而不只是身份格：长跑程序每次渲染的 arena 字节与身份存活数保持平坦，而不是随事件上涨;数组增长是线性而非二次;每个 target 上既有的金测逐字节不变(`spike/arena-scope`、`CHECK.md`)。 |
| M17 — 跨 target 一致性 | 50 | 兑现已经做出的承诺，而不是新设计：`c` 目标里子进程 raise 只结束子进程、`send` 送的是快照，`foreign def` 在 `wasm` 与 `beam` 上按名拒绝;每个 target 上既有的金测逐字节不变(`CHECK.md`)。 |
| M18 — `c` 目标上的 TLS | 51 | 既有三个 `net` TLS 内建在默认 target 上运行：C 运行时以手写原型与按 IR 判定的条件链接落在系统 OpenSSL/LibreSSL 上(不用 TLS 的构建绝不链接 OpenSSL)，ocaml 调度器的语义与 reason 约定保持一致，`http` 的 `https://` 在 `c` 上端到端可用(`CHECK.md`)。 |
| M19 — `wasm` 与 `beam` 上的 Map | 52 | 最后两个宿主 target 用各自既有的可变种类机制实现 `Map` 内建——插入序、六种键类型、结构化 `==`、`{key: value}` 渲染与已有实现的四个 target 逐字节一致——`send` 在 `wasm` 上送快照(新可变性使之可达的那条记录在案的遗留)，`slog` 加宽到这两个 target，`Exception.new(data:)` 在除 `riscv64` 外的每个 target 上都能携带崩溃上下文，`plot` 包的 Map 形状 `Table` 与通道(Step 42)由此解除阻塞(`CHECK.md`)。 |
| M20 — 数值库 | 53–54 | `math` 包长成 netlib 评估(`docs/math-netlib.md`)分阶段规划的「正确性优先」数值表面：完整的初等函数集、复数算术与 radix-2 FFT、BLAS1、LU 求解器、误差函数与伽马函数——纯 Emo，在全部五个宿主 target 上逐字节一致，以源自 ELEFUNT 的测试电池作精度记录;随后是原生快速通道——在 `c`/`ocaml` 上把 `math` 的标量表面直接绑到宿主 libm 的 `fastmath` 包，以及经现有「标量 + 回调」FFI 在 `c` 上绑定 QUADPACK 的 `quad` 包。数组级性能(BLAS2/3、LAPACK)继续挂在数组 FFI 之门后。 |
| M21 — crypto 包 | 55 | 可移植的原语层作为一个纯 Emo 包 `crypto`——SHA-2、SHA-3 与 SHAKE、HMAC、HKDF 与 PBKDF2、常量时间比较、ChaCha20-Poly1305、AES 连同 CTR、CBC、GCM、Ed25519 与 X25519、收在 `crypto.legacy` 后的 SHA-1 与 MD5——在全部五个宿主 target 上逐字节一致，每个 golden 都是对 RFC 与 NIST 向量、对 Go 自家答案的一次 diff;旁边的 `rand` 包逐 target 绑定熵源并承载确定性的 HMAC-DRBG 流;错误二分沿 house 规则，Bytes 是载体，文档把常量时间写成源码级纪律并逐 target 给出诚实状态。RSA 等 bignum 地基;TLS、x509 与后量子集合不在其内。 |
| M22 — `wasm` 上的文件 IO | 56 | wasm target 的宿主边界长出文件系统 syscall，规范宿主随编译器走：`file`、`os`(fd/目录半边——进程半边在调用点拒绝并点名能力)与 `bufio` 在 `wasm` 上可解析、逐字节一致;`emo run --target wasm` 用随编译器走的宿主在 Node 下运行产物;`emo build --target wasm` 仍只产出 `.wasm` + `.wat`;一切既有 golden 在一切 target 上逐字节不变(`CHECK.md`)。 |
| M23 — httpd 服务器 | 57 | HTTP 的服务端半边从 `http` 迁入 `httpd`，成为骑在 `net` 上的纯 Emo HTTP/1.1 服务器——一个请求进、一个 `Response` 值出，每连接一进程，keep-alive、chunked 请求体、`100-continue`、带 405+`Allow` 与路径清理重定向的模式路由、每请求超时与尺寸限额、优雅关闭——在它声明的三个宿主 target 上逐字节一致，客户端包瘦身回原形，一切既有 golden 全绿(`CHECK.md`)。 |
| M24 — 宏 | 58–61 | 编译期宏作为唯一的元编程机制：保留的 `// #macro` / `// @name` 指令命名空间(未知名拒绝)，宏模型——标量参数加尾随的 `Syntax` 树、运行前先过检查、构造上确定(一切副作用与触碰宿主的内建拒绝)、展开后擦除、拼接的代码随模块一起检查——引用表面与编译期应用参数静态检查，派生应用于类(`Syntax.fields` / `with_methods`)，跨模块宏经程序的宏表带限定应用与本地遮蔽——四个试点(`trace`、`memoize`、`derive_eq`、`derive_shared`)在解释器与 c、TypeScript 二进制间逐字节一致，展开骑在 codegen 之前所以每个 target 构造上继承;运行时 `eval`、开放类、`method_missing` 永久拒绝(`CHECK.md`)。 |
| M25 — postgres 客户端 | 62 | 标准库的第二个原生绑定包、第一个走线协议的数据库客户端：对包内携带的 C shim 的 `foreign def`，libpq 经 manifest 的 `pkg_config` 字段解析;`$1` 风格的 `Param` 参数(text/i64/f64/bool/none)、带类型化受检访问器与按名查找的 `Rows`、`net` 错误二分(宕掉的服务器与被数据破坏的约束以 `(R.error, reason)` 回答、携带服务器消息与 SQLSTATE，违约才 raise);`postgres_demo` 对活服务器骑临时表、三遍逐字节，随 `postgres_available` 探针加入 `c_goldens`;文档 EN+zh，含顺手补上的 `sqlite3` 表行(`CHECK.md`)。 |
| M26 — Emo shell | 63 | `emosh`，用 Emo 写在 `os` 表面上的通用命令解释器：环境、信号与接线调用(`dup2`/`execvp`/`isatty`/`argv`)落进 `os`，与 fork 纪律并肩;shell 本体把词切成字面与可扩展部件，扩展 `$var`/`$?`/波浪号，逐段 fork 管道并用 `dup2` 接线，把 `<`/`>`/`>>` 开到子进程上，带着承接状态走 `;`/`&&`/`||`，应答八件内建，靠「忽略中断」的纪律活着——shell 忽略，fork 子进程在 exec 前恢复默认——行输入走终端自己的 cooked 模式;fixture 脚本在 ocaml 与 c 双 target 上逐字节一致，退出状态一并钉死(`CHECK.md`)。 |
| M27 — `websocket` 与 `playwright` 包 | 64 | 用 Emo 做浏览器自动化：RFC 6455 的两端作为骑 `net` 的标准库包(客户端拨号并验证握手、服务端 accept 检查 upgrade/version/key、每轮交换一条文本消息、按角色掩码、ping 有应答、close 有应答、分片接收拼接过 4096 片)，然后 `playwright` 客户端穿这些帧对官方 `playwright run-server` 说驱动的 channel 协议——pre-launched-browser 形态、根 channel 上的 initialize 握手、核心门集(goto/click/fill/press/title/content/text_content/screenshot/close)走 `net` 错误二分;两个 demo 各自带对手方(回声服务器;一个以真线格式应答、带分片消息、一个 ping 与八字节长度形态的迷你驱动)，金测因此既不需要浏览器也不需要 Node，解释器与 `c` target 逐字节一致(`CHECK.md`)。 |
| M28 — EmoDB | 65–74 | 数据库这条线，从 KV 半边到线协议：`projects/emo-db/` 脚手架与项目本地的 `emo/rocksdb` 绑定(官方 C API 之上的批写、迭代器、快照、column family)，C ABI 的借用 `Bytes` 视图;记录层的目录、v0 类型子集上的行编码、rowid 分配、每个二级索引一个 column family;`sql` 包在 SELECT 之外长出 CREATE TABLE、多行 INSERT、UPDATE、DELETE;`emo/engine` 的计划器与执行器——计划节点、带 SQL 三值 NULL 逻辑的类型化表达式、PG 形状的错误码;BEGIN/COMMIT/ROLLBACK 与每条语句的快照、读己所写的叠加层，以及 Emo 写的锁管理器进程(死锁以 `40P01` 中止请求者);`emo/wire` 里的 PostgreSQL 线协议 v3(启动、简单查询路径、文本格式 DataRow)由每连接一个会话 actor 承载;SQLLogicTest 精神的语料与 bench 的实测账目;`STORE = COLUMN` 格式(1024 行块、每列一个 column family)与其批量执行器上的全局聚合;以及双引擎证明——同一数据库、同一会话、同一事务里跨行表与列表——全部金测在 `c` 上经 `projects/emo-db/check.sh` 逐字节一致(`CHECK.md`、`docs/emo-db.md`)。 |
| M29 — Wasm 能力 | 75–77 | 用 Emo 写的 wasm 运行时(步骤 20–22)成为可消费的能力：包搬进 bundled registry 成为 `wasm` 标准库包，执行面落在包根——`load`/`instantiate`/`call`/`get_global`/内存访问骑 R 错误拆分，`(kind, bits)` 值模型带构造器，宿主 import 表收 Emo 闭包——与其他 bundled 包同路解析;随后 `emo wasm run` 让 CLI 经解释器执行 `.wasm` 工件，编译器永不链接运行时;再往后 `emo` 宿主模块(及其牵出的 WASI 表面)跑其他工具链出的模块;一致性别名(`wasm_spec`/`wasm_runs`)随包同迁(`CHECK.md`)。 |
| M30 — 文本模板 | 78 | `template` 包——从 `json` 上下文渲染带洞的文本，Go `text/template` 的机制、Emo 自己的表面，纯 Emo 写在共享运行时之上，五个托管目标逐字节一致：一次成型的 `render` 与解析一次渲染多次的 `Set`(new/with/render)，`{{ }}` 数据洞配裸点分路径与七个 ASCII 安全的过滤器管道，`if`/`else if`/`else`/`end` 配"不是零值"的真值，数组与对象上的 `for` 带 `else`，`template` 引用(绑定不过边，深度上限点名链条)，`{{- `-` -}}` 修剪标记与 `{{! }}` 注释;解析与渲染都从严，每次失败都是带字节位置的理由。两个 golden 冲出来的后端 bug:IR 的模块级 def mangle 漏了 `sanitize_ident`(`?` 后缀漏进 TS/OCaml 标识符)，BEAM 发射器的 threaded-chain case 在 per-branch save 之前注册模式绑定——兄弟分支的绑定泄漏进后继 continuation 的 live 集，erlc 报 unbound variable。 |
| M31 — repl 的行编辑器 | 79 | 交互会话迎来真正的编辑器：vendored 的上游 linenoise(BSD-2，钉在 `a473823d`，两处显式补丁——临时历史条目在 Ctrl-C 与输入结束时按 ENTER 的方式弹栈，阻塞读的判定 errno 越过 stop 的终端探测存活)经 dune 的 `foreign_stubs` 编进 CLI——OCaml CLI 链接的第一份 C——藏在一个绑定模块后面，其桩把库的 errno 判定映射为 OCaml 变体;输入 seam 携带提示文本，并把完成的一行、Ctrl-C 的放弃、输入的结束区分开;编辑器只在 stdin 与 stdout 都是终端时入座，管道与重定向保持普通路径逐字节不变;历史按行存储，会话结束存入 state 文件(`EMO_STATE_DIR` → `XDG_STATE_HOME` → `$HOME/.local/state/emo`)，读不动写不进在 stderr 上警告、文件缺失沉默;Ctrl-C 放弃当前待输入而非杀死进程;续行提示按每个未闭合括号缩进两个空格;测试经上游的 `LINENOISE_ASSUME_TTY` 钩子用管道驱动真实的 C 编辑器——敲入的行、上箭头召回、不漏空条目的打断、以及两会话的持久化往返(`CHECK.md`)。 |
| M32 — 标准库：`uuid` | 80 | `uuid` 包：RFC 9562 的标识符是一个不可变的 16 字节 `Uuid` 值，经 `to_string` 协议方法自我渲染，回答 `to_bytes`/`version`/`variant`/`is_nil?`/`is_max?`，并按 RFC 6.11 的大端 `compare` 排序;`v4` 经 `rand.bytes` 抽 122 个随机位，`v7(now_ms)` 从调用方自己的时钟取 Unix 毫秒时间骑 74 个随机位(负数或超出 48 位的时间戳 raise)，`v3`/`v5` 是骑 `crypto.legacy` 的确定性 name-based 门，表 3 的四个 IANA namespace ID 在旁;`parse` 恰好接受规范的 36 字符形式，数字不区分大小写，每次拒绝点名第一个出错的字节，`from_bytes` 拒绝非 16 的长度;作用域对齐 Go 标准 `uuid` 的骨架，v1/v2/v6 与 v8 构造器点名不在包内;`uuid_demo` 骑 RFC 的向量、随机的门只打印结构，五个 target 名单逐字节一致(`CHECK.md`)。 |
| M33 — 时钟与心跳 | 81 | `time` 包：墙钟与单调时钟经三个运行时门(`time_now_ms`、`time_mono_ns`、`time_sleep_ms`)，其余一切是门上的纯 Emo——UTC 纪元毫秒的 `Time`，日历字段用纯 Emo 计算(Hinnant 的民用历算术)，`mono()` 是显式的单调仪器，时长是普通 Int64 毫秒、转换家族(`time.seconds(n)` ……)扮演常量的角色，严格的九记号排版格式化(永远 UTC，`format_iso`/`format_http` 是预设，畸形记号点名字节抛出)，以及说秒的定时家族——`sleep` 是精确的泊车(消息只排队，不唤醒)，`after` 是自己进程里的排定单发，`tick` 是调用进程永不返回的心跳、块自己的 `halt()` 是停止;wasm 上时钟半经两个宿主导入，定时半在调用处抛出点名能力(os 进程半的先例);golden 冲出一个编译器结构缺口与四个发射器 bug——IR 的 Void 函数体出口位置的裸尾调用被降成 Effect，对每个后端的尾调用机器都不可见(现在降成本来的 Return,C 发射器的 Void return 路径发射它携带的表达式、不再把答案自己的声明重复入池，解释器的帧把 tailness 穿过语句走查)，c 后端的 Void return 弃用路径把声明两次入池(emosh 因重复释放的 builder 单元段错误)，c 后端的闭包捕获从没走过 `Send` 语句的操作数(只把要发送的 pid 当捕获的块现在能捕获了)，TS 发射器的 `receive` 语句没带结尾 `;`(后面一个以 `(` 开头的语句被解析成调用)，以及 BEAM 的通配符(一个模式里的两个 `_` 现在降成不同的新变量)(`CHECK.md`)。 |
| M34 — 锁刷新 | 82 | `emo deps resolve` 按项目自己声明的 targets(或显式 `--target`)解析，并与其他命令一样尊重 `EMO_REGISTRY`;家族 staging 清单收敛到 `scripts/stage-registry.sh`，八个门禁逐字节消费它;`just lock-refresh` 遍历每个被跟踪锁的目录，一条命令重钉全树(118 个锁，零 diff);`test/emo_cli` 的 `resolve_targets` 组五个用例;CHECK.md 的 c-target-only 注记退役(`CHECK.md`)。 |
| M35 — 严格性收口 | 83 | 四个在案 checker 缺口都在检查期拒绝：块内绑定不得遮蔽外层绑定(E4029)、同一枚举成员的各臂元组 payload 类型必须一致(E4030，`:chain` 经其重写继承)，以及 Bytes 规则 Unknown 容忍之后的 `Bytes.new` 构造规则——旁边是记录时一并发现的运行期寿命 bug(链式内建形态 `b.to_bytes().length()` 现在在解释器与每个编译目标上答出 receiver 的真实值，钉进 `examples/builtin_names`);负例金测在 `test/emo_cli` 的 `strictness_refusal` 组，语料扫干净，规则落进 `docs/intro/type-system.md` 与 `docs/intro/syntax.md`(`CHECK.md`)。 |
| M36 — 配置格式 | 84 | `toml` 包：TOML 1.1.0 解码进与 json、yaml 同构设计的 `Toml` 值树——七个类别、没有 null(TOML 没有)、四种日期时间形式共用一个 `TomlDateTime` 类(`datetime_kind()` 点名形式，`to_text()` 渲染规范文本)——float 包的精确十进制构造器托着每个数字的纯 Emo;decode 覆盖 1.1 全部表面(`\e` 与 `\xHH` 转义、秒可省略、小写 `t`/`z`、空格分隔符试错回退、多行 inline table 与尾逗号)与严格的重复定义规则，边解析边装配 origin 标签节点(点分键把表关上不让 header 打开、inline table 在闭括号处关死、`[[x]]` 只向数组追加、更深的 header 下钻最新元素、隐式超表最多声明一次);`inf`/`nan` 与越界整数像一切畸形输入一样以 `(R.error, reason)` 加字节偏移拒绝;encode 是文档形式、标量先行、`decode(encode(v)) == v`;edge 电池冲出七个包内 bug——字符串 fill 在该答下一个下标处答了写入长度、十六进制转义数字位权算错、浮点缓冲把下划线数进去、指数值把下划线当数字、`doc_inline?` 对全表数组答 true、段内行渲染完整点分路径、日期时间类缺接口——编译 golden 又冲出三个后端 bug，都是树上既有的：TS 的 Void 尾调用 driver 没有出口(每个 Void 尾递归在 TS 上永远旋转，整条 ts_golden 名单空烧 CPU)、BEAM 的运行时分派把 builtin 臂绑在可被覆盖的 map 上(两层接口深即被 erlc 拒绝)、wasm 的 `deep_eq` 没有 tuple 臂(任何 `Array[(A, B)]` 类字段的类与自己的孪生比都不相等，直到有 golden 比较解码树才现形)(`CHECK.md`)。 |
| M37 — wasm target 说 WASI 0.3 | 85 | `emo build --target wasm --wasi` 把 WasmGC 模块包进 WASI 0.3 command component(`wasi:cli/run@0.3.0`)，wasmtime 46+(`-S cli`)执行：stdout/stderr 走原生 stream 循环经 `wasi:cli/stdout`+`stderr`，退出码走 `wasi:cli/exit`，导入表从二十个 `emo.*` 门重映射为三十个标准门——`wasi:filesystem`(descriptor 以 `(sub resource)` export 声明，open-at、目录项流、单字符串变更)，`wasi:filesystem/preopens`(路径解析所锚定的表)，`wasi:random/random`，`wasi:cli/environment`，以及时钟(T85.9：`wasi:clocks` system/monotonic `now`——time 包的时钟半读取 `instant` 记录与平铺 mark);provider 模块加了宿主写回列表所依赖的 canonical realloc，与 guest 共享 bump cursor cell;五处 store 操作数序(value 先于 address)修复;文件链最后一层于 T85.7 修复、guest 侧 `%g` 浮点格式化器(fixed 与 exp 形式)于 T85.8 修复(provider realloc 的 cursor store 操作数序反了、两个裸循环从外层块的标签退出、写循环在 ok 分支读 error-code 单元、`os_write` 的 fd 分派读了恒假合取、目录门缺 `read-dir-entries` 导入、冒泡排序在降序时交换);`wasi_examples`——67 个金测与 Node 清单逐字节一致——与 wasmtime-smoke 的执行 rung 钉住各门(`CHECK.md`)。 |
| M38 — 库的手册 | 86 | `emo man` 从二进制内部读取标准库的参考页：`emo man` 列出各包，`emo man <package>` 把一页渲染成 man page——NAME 取自总览表格，SYNOPSIS 取自内嵌 manifest 的版本钉与 `require`，DESCRIPTION 带着文档自己的各小节与示例，外加 SEE ALSO——`emo man stdlib` 渲染总览。文档仍是唯一权威来源：`docs/stdlib.md` 与 `docs/stdlib/*.md` 在构建时生成进 CLI 的页面数据(与标准库源码相同的内嵌路线)，所以装好的二进制旁边不需要任何文件;渲染器读取文档所用的 Markdown 子集——正文折行到 `COLUMNS`，代码不折行，过宽表格逐单元格折行——`MANPAGER`/`PAGER` 只在能运行时使用，未知名字以 65 拒绝，`test/emo_cli` 的 `man` 组钉住列表、一个页面与拒绝(`plan/step-86-emo-man.md`);2026-12-06 扩展为手册的唯一入口——介绍页与核心结构页也归 `emo man`，走管道时按原样输出页面的 Markdown。 |
| M39 — WASI 宿主的文件半边 | 87 | `emo wasm run` 的 preview1 宿主能在被授予的目录里读写文件：preopen 表就是授予(`wasm.set_wasi_preopens`、CLI 的 `--dir HOST[::GUEST]`)，默认为空——不授予就没有文件系统——`fd_prestat_get`/`fd_prestat_dir_name` 走发现环，`path_open` 在 preopen 根内做词法解析(越出根即 ENOTCAPABLE)，每个打开都骑一扇 os 门——读、写(建+截断，即 stdio 的 "w" 形状)、追加——`fd_read`/`fd_write`/`fd_seek`/`fd_close`/`fd_fdstat_get` 长出文件 fd。基座是 os 包自己的 POSIX 语义，不是第二套文件故事;本环还冲出三处既有漂移：errno 表的 ENOSYS 与 ESPIPE 对 wasip1.h 偏了一位(51/69 → 52/70)，fd_seek 的导入形状把 i64 偏移钉成了 i32(真模块的导入会被拒)，fixture 的链接拒绝探针换名 `fd_readdir`(`CHECK.md`)。 |
| M40 — 文件半边的第二环 | 88 | 目录可列、路径可 stat、突变落地：DIRECTORY oflag 打开目录(开前一次 stat，对文件答 ENOTDIR)，fd 表长出宿主路径与授予根使每次解析都被围住，`fd_readdir` 无状态列出(调用者的 cookie 即位置，整条目入缓冲，d_type UNKNOWN、类型通道交给 `path_filestat_get`)，`fd_filestat_get`/`path_filestat_get` 经新的路径形 `os_stat` 门取 stat(毫秒时间放大到纳秒;stdio 答字符设备;开后被删的文件如实答 miss)，四个路径突变(建目录/删目录/解链/改名)骑既有的 os 门，errno 文本通道补 EEXIST/ENOTEMPTY/EXDEV/EPERM;lookupflags 的 symlink-follow 位必带，fixture 的链接拒绝探针换名 `fd_pread`(`CHECK.md`)。 |
| M41 — GC 自举 | 89 | 解释器运行承载的机器对象模型，与 Emo 写的收集器：十六个裸名门——定长 `struct` 块、带计数的 `array` 块、有根的 `ref`，以及行走所需(`ref_roots`/`heap_blocks`/`heap_free`/`heap_words`)——只由解释器运行准入(以 target `interpreter` 检查;所有 build target 按名拒绝，E4032)，词靠奇偶自描述(偶数为移位标量，奇数为引用，`0` 为 null)，每块的槽 0 是收集器的头词;`gc` 包用纯 Emo 实现 mark-sweep——打标访问器、工作栈排空、标记位切环——应答收回的词数;弱注册的根表让宿主收集器当活性 oracle，根立起变异者纪律(要被收集尊重的句柄放进 `ref`);金测：`examples/gc_demo` 的九行只在解释器运行上(有根的链与被穿透标记的 array 活过四千个无根节点的清除;环在根松手的瞬间死去——引用计数永远收不回的形状)、`gc_heap_tests`，以及在每个拒绝 target 上逐门点名的 `gc_refusal` 负向金测(`CHECK.md`、`docs/gc-heap.md`)。 |
| M42 — GC 阶梯 | 90 | 堆长出自己的分配器与翅膀：step 90 落地 arena——`heap_new` 造它，裸 `heap_load`/`heap_store` 通道搬词，`heap_carve`/`heap_release` 绑定与解绑区间——`gc` 包的自由表(两张 Map 上的首适配、切分、邻合并)成为唯一分配器，`struct_new`/`array_new`/`heap_free` 随门退休;句柄携带 offset+代数，陈旧句柄无需墓碑即响亮死去;头词打包 magic/kind/代数/标记/尺寸;demo 的第二代落进 sweep 自己的词里，arena 从不增长(`CHECK.md`)。 |
| M43 — GC 堆的 riscv64 宿主 | 91 | 金属加入堆的宿主环：镜像在自己的 `.bss` 里给收集器授予一个区域(一 MiB arena、绑定表、根表、slide 暂存)，二十四扇门落成随程序编译的运行时助手，`Ref` 以 kind 12、金属的 Map 以 kind 13 加入 tagged 值模型(运行时引用计数之下的 identity kind，归零的释放从根表摘链)，hash 孪生以来本宿主背负的 raise 缺口就此关上(`Raise` 降为 `emo_raise`，异常值按 `c` 宿主的方式渲染)，模块级 `var` 也就位(静态内存里的格、序言初始化)，`gc` 包自己的几何骑进镜像;demo 的 24 行金测在解释器、`c` 宿主与金属上逐字节一致——三 boot 稳定，经 EmoOS 内核与直跑皆然——调试轮的六面墙记录在 `CHECK.md`(序言的双重入池、Map 只落一半的 +8 平移、slide 的裸数组对、前向表的分裂键形状、只拷 `next` 的 rehash、不圆整的 arena 游标)，金测腿骑 `@emo_os` 的 `gc_metal` 组(`CHECK.md`、`docs/gc-heap.md`、`plan/step-91-riscv64-gc-host.md`)。 |
| M44 — shell 的日用表面 | 92–95 | `emosh` 在已有的 `os`+`bufio` 面上长成日常驱动的 shell：脚本文件与 `-c` 调用及位置参数、花括号 `${…}` 形态、stderr 重定向与裸写 glob;基于 `os.waitpid_nohang` 的 `&` 后台作业——每个作业一个进程组、作业表、`jobs`/`fg`/`bg`/`wait`/`kill` 与 `$!`/`$$`;Emo 自己的控制流——大括号复合命令、`const`/`var`、带函数表的 `def`、break/continue/return 信号;以及写在 `os` 终端层之上的 Emo 行编辑器——raw 模式、1000 行历史、Tab 补全。全部 fixture 在 ocaml 与 c 两个 target 上逐字节一致(`CHECK.md`、`docs/emosh-guide.md`、`plan/step-92-emosh-everyday.md`、`plan/step-93-emosh-jobs.md`、`plan/step-94-emosh-control-flow.md`、`plan/step-95-emosh-line-editor.md`)。 |
| M45 — EmoUI v2：可交互的绘制表面 | 96–103 | EmoUI 从一个表单框架长成能承载复杂、长时间运行的 GUI 的框架：每个后端都会绘制的数据式画布(`scene` + `ui.canvas`，即共享的矢量画布契约);带局部坐标的指针(悬停、拖拽、滚轮)，随后是核心 focus 模型;让定时器、动画帧与实时数据通道能进入纯循环的 effects/subscriptions;`Style` 里的颜色、排版、边框与文本测量;叠加布局、滚动视口与可拖分割;以及真实应用所需的控件词汇(标签页、下拉、虚拟化表格、对话框、菜单、tooltip)。里程碑的验收是一个应用——带平移、缩放、十字线与实时行情的 K 线图——由每个后端渲染，文本腿逐字节一致，每个光栅后端各自的金标摘要固定(`plan/step-96-scene-canvas.md`、`plan/step-97-pointer.md`)。 |
| M46 — EmoUI v3：可生产表面 | 104–106 | 让 EmoUI 已被证明的表面真正能干实事，分三步，不改语言：窗口是可读的 `ui.Window`(宽、高、scale)，由后端经 `Screen` 提供，resize 作为 `Effects` 订阅进入同一个 sink(`Clock` 改名);`Scroll` 的偏移只有一个归属——模型，Web 后端不再自己滚动;文本按每个后端自己执行的 `Style` 值换行与省略，`ui.text_width` 仍只作为文档化的估算;`Theme` 值在 `view` 中合并一次，`radius`/`opacity`/`visible`/`float` 是 `Style` 属性，于是调色板说一次，显式定位是样式而非节点。文本腿在解释器与全部五个编译 target 上逐字节一致，每个光栅后端固定自己的金标。明确不做：多行编辑、选择、剪贴板与输入法;右键菜单、无障碍、打包、Windows 与移动端;以及语言级事项(checked `Block`、事件级错误隔离、两个事件循环、targeted refresh、虚拟化列表)(`plan/step-104-window-and-viewport.md` 至 `plan/step-106-theme-and-placement.md`)。 |
| M47 — wasm 运行时说 WasmGC | 107 | 用 Emo 写的 `wasm` 包按并入 Wasm 3.0 的垃圾回收与类型化函数引用两个 proposal 生长——递归组收进规范类型注册表(类型即其闭合递归组)，子类型按同一性或声明的父类型链，struct、array 与 `i31` 住在一片只增不减的字节 arena 里，`call_ref` 与三种 `return_call` 形式，常量表达式经机器求值——并把 `emo` 宿主内建进包，于是 `projects/emo-wasm` 跑得了 `emo build --target wasm` 发射的工件，打印的就是编译器 Node 宿主打印的东西。不做：回收、异常处理、SIMD、线程、memory64、多内存(`plan/step-107-wasm-gc.md`)。 |

## 设计闸门

`CHECK.md` 中记录、并阻塞下述任务的未落定决策。开始被闸门挡住的工作之前，先落定它们：

| 决策 | 阻塞的任务 | 落定前的临时方案 |
| --- | --- | --- |
| CLI 命令名 | T01.3、T08.1–T08.2 | 已在 M1 落定——`run` / `repl` / `check` / `version` 已随 M1 交付 |
| 字符串转义规则 | T02.3、T02.4 | 最小集合 `\n \t \\ \' \"` |
| 进程获取自身 pid 的机制 | T12.1 | 已落定——`self_pid()` 内置、`Pid` 类型渲染为 `<pid N>`、`halt()`;核心不提供用户态 kill/wait |
| 错误处理模型(原：异常捕获语法) | T13.5、M10 | 已定案 2026-10-11——无 catch;`(R.ok, value)` / `(R.error, reason)` 元组 + 唯一的 `Exception` 类(`CHECK.md`);步骤 28–29 落地 |
| 清单/锁文件文件名、scope 前缀格式、版本区间、deps CLI 命令名 | T11.2、T11.5–T11.6、T11.8–T11.9 | `package.emo`、`package.lock`、`owner/name`、仅精确版本、`emo deps *`;deps 的键是字符串字面量(T11.9) |
| C FFI 绑定表面语法 | T14.6 | 已落定——`foreign def name(params) Ret = "c_symbol"`，仅 `Float`/`String`/`Bool`，经生成的 C 包装器编组 |
| 动态世界的回收模型(无追踪 GC) | T23.5 | 已落定——身份对象用引用计数、值语义数据走 arena(`CHECK.md`，T23.5 落定) |
| `emo build` 默认 target | T24.1 | 由 `ocaml` 翻转为 `c`：分发的二进制不携带 OCaml 工具链;`ocaml` target 保留给源码构建安装 |
| 标准库：内嵌 vs 旁挂目录 | T24.2 | 内嵌为编译器内的生成数据(C 运行时的同一机制);`EMO_REGISTRY` 覆盖保留 |
| `emo install` 语义 | T24.4 | 已落定后被取代(2026-10-17)——该命令已移除;resolve/fetch/lock 由 `emo deps` 与构建路径承担，全局可执行文件安装仍不进 1.0 范围 |
| 运行时独立原则 | T25.1 | target 的运行时用 target 的语言写，以生成数据随编译器内嵌;宿主只贡献发射器 |
| ocaml 运行时的依赖策略 | T25.4 | 核心用 OCaml 标准库加 `unix`;`ssl` 是唯一的 opam 依赖，缺失时以清晰消息拒绝;不用 eio |
| EmoUI 原生 UI 打包(per-package 原生字段) | T48.7–T48.9 | 已定(2026-10-14)——manifest 长出 per-package 原生字段，原生后端不再以应用级构建脚本发布(`CHECK.md`、`docs/emo-ui.md`)。**已于 2026-10-18 落地(T48.7)**：`pkg_config`(裸模块名;`--cflags` 进编译、`--libs` 进链接)、`frameworks`(裸名;`-framework NAME`)，`.m` 与 `.c`/`.h` 一起收集并在 ARC 下编译 |
| `c` 目标的长跑内存(值语义家族的回收) | T48.8–T48.9(demo 尺度)、step 49 | 已定(2026-10-14)——region 回收不可行;值语义家族需要引用计数，作为 step 49 排期(`CHECK.md`、`spike/arena-scope/`)。**已于 2026-10-17 落地(T49.1–T49.4)**：工作集平坦，demo 尺度注记退役 |
| EmoUI 浏览器运行时路径 | T48.10–T48.11 | 已定(2026-10-15)——走拆分路线：把 TypeScript 运行时拆出浏览器安全子集、加 `dom_*` 家族，再配一个打包步骤，而不是新增 wasm 宿主 import(`CHECK.md`、`docs/emo-ui.md`)。**已于 2026-10-18 落地(T48.10–T48.11)**：打包步骤是一个构建 target(`emo build --target browser`)，拆分是无宿主的 core 加 Node 与页面两个 host，`dom_*` 家族是十三个基于 Int64 句柄的调用，`emo/ui_browser` 是压在其上的 DOM 后端，一致性语料在 stub 页面里跑通 |
| 跨 target 一致性(`c` 的 raise、`c` 的 send、`foreign def` 在 `wasm`/`beam` 上) | step 50 | 已定(2026-10-15)——这是对已经做出的承诺的一致性修复，不是新设计：子进程 raise 只结束子进程、`send` 送快照、两个 emitter 按名拒绝 `foreign def`(`CHECK.md`)。T39.3 进一步细化：在非原生目标上声明是惰性的，拒绝发生在调用处。`typescript` 目标 send 仍共享这一项保持开放 |
| 数组增长(O(1) 的 append 还是一个 builder) | T48.1、T49.4 | 已定(2026-10-15，T49.3)——走 builder，并且是语言层的新类型 `ArrayBuilder`，而不是 `Array` 的表示层改动(`CHECK.md`、`docs/intro/syntax.md`);从 `List` 转回 `Array` 那一半刻意不做 |
| in-tree 项目布局(`projects/`) | M15 全部 | 已定(2026-10-15)——仓库根的 `projects/<仓库名>/` 存放每个具名 Emo 项目(EmoUI、EmoOS、EmoShell)，以它将来可拆分出去的仓库命名;EmoUI 仍不是标准库包(`CHECK.md`) |
| 终端输入的位置(T48.5) | T48.5 | 已定(2026-10-15)——raw mode 是一个标准库包，形状同 `sqlite3`(包自带 `.c`/`.h`，经 `foreign def` 调用，由 `targets` 把关)，不是 UI 框架侧或编译器侧的产物(`CHECK.md`、`docs/emo-ui.md`) |
| `c` 目标上的 TLS(链接判定、原型、Windows) | step 51 | 已定(2026-10-17)——既有三个 `net` TLS 内建落在 C 运行时、链系统 OpenSSL/LibreSSL：`c` emitter 的 IR 走查闸住 `EMO_HAS_TLS` + `-lssl -lcrypto`，原型全部手写(不依赖任何 OpenSSL 头文件)，下限是 API 子集(OpenSSL ≥ 1.1.1 / LibreSSL ≥ 3.5.0)，Windows 保持拒绝(`CHECK.md`、`plan/step-51-tls-c-target.md`) |

---

## M1 — MVP 解释器

### 步骤 01 — 项目脚手架与 CLI 骨架 · `plan/step-01-project-scaffold.md`

**前置：** 无。
**完成标准：** 干净检出后 `dune build` 和 `dune test` 通过;`emo version` 输出 `emo 0.0.1`;占位子命令以非零码退出;CI 在 Linux 和 macOS 上全绿。

- [x] **T01.1** — 创建 `dune-project` 和 `src/` 各库骨架(`emo_support`、`emo_lexer`、`emo_parser`、`emo_ast`、`emo_eval`、`emo_check`、`emo_cli`)，用能编译的占位模块填充。
- [x] **T01.2** — 实现 `emo_support`：span、severity、diagnostic、渲染器;为渲染器写单元测试。
- [x] **T01.3** — 用 cmdliner 实现 `emo_cli`;把四个子命令接到占位动作上。
- [x] **T01.4** — 为每个库添加 alcotest 冒烟测试和 CI 工作流(setup-ocaml、`dune build`、`dune test`，Linux + macOS)。
- [x] **T01.5** — 添加 `.ocamlformat`(conventional profile);整体格式化一次(`dune build @fmt` 通过)。

### 步骤 02 — 词法分析器 · `plan/step-02-lexer.md`

**前置：** 步骤 01。
**完成标准：** 测试覆盖所有 token 类别、插值嵌套(`"a ${ "b ${x}" } c"`)、多行输入的位置精度，以及每个错误用例;`dune test` 全绿。

- [x] **T02.1** — `emo_lexer` 中的 token 类型与带位置的 token 流。
- [x] **T02.2** — 两类标识符(`LOWER_IDENT` / `UPPER_IDENT`)、关键字、运算符。
- [x] **T02.3** — 数字与字符字面量，含转义处理。
- [x] **T02.4** — 插值字符串的 token 方案，带嵌套测试。
- [x] **T02.5** — 保留换行信息的流式 API。
- [x] **T02.6** — 错误用例：每个都经 `emo_support` 以正确的行列号拒绝。

### 步骤 03 — 解析器：表达式 · `plan/step-03-parser-expressions.md`

**前置：** 步骤 02。
**完成标准：** README 中的每个表达式片段都解析为预期 AST(金测/golden 测试);优先级被固定(`1 + 2 * 3`、`a && b || !c`、`x.foo(1)[i].bar?()`);`dune test` 全绿。

- [x] **T03.1** — `emo_ast` 的表达式/语句类型，每个节点都带 span。
- [x] **T03.2** — 按优先级表实现的 Pratt 式表达式解析器。
- [x] **T03.3** — 调用解析：位置参数 + 具名参数、尾随块语法糖。
- [x] **T03.4** — 箭头块;`if` / `else`(单一形态，无链式)。
- [x] **T03.5** — 带深度追踪的换行终止规则。
- [x] **T03.6** — 从词法部分重组插值字符串。
- [x] **T03.7** — 解析器测试：优先级表、行尾悬空运算符的续行、非法输入报错。

范围说明：按内容规则解析的元组字面量、元组模式、`case` / `receive` / `do` / 发送语法都在本步骤内完成解析(语义在步骤 05 / 11 之前保持"尚未实现"错误)。

### 步骤 04 — 解析器：声明 · `plan/step-04-parser-declarations.md`

**前置：** 步骤 03。
**完成标准：** README 中的 `User`、`Greeter` / `English`、`welcome`、`Color` 片段解析为金测 AST;反向测试(camelCase `def`、`UPPER` 变量、枚举载荷、重复 `init`、给 `init` 标返回类型)以正确的消息和 span 拒绝;`dune test` 全绿。

- [x] **T04.1** — 声明 AST 节点;顶层项序列。
- [x] **T04.2** — `def` 解析，含 `init` 豁免与 `?` 命名规则。
- [x] **T04.3** — `class`(单一 `init` 规则，从 `self.x =` 收集字段)。
- [x] **T04.4** — `interface` 仅签名的类体。
- [x] **T04.5** — `enum` 成员列表。
- [x] **T04.6** — `raise` 语句。
- [x] **T04.7** — 带 span 的命名规范检查;多错误恢复。
- [x] **T04.8** — 金测：README 示例干净解析;违反命名规范产生预期错误。

### 步骤 05 — 解释器：核心值与求值 · `plan/step-05-interpreter-core.md`

**前置：** 步骤 04。
**完成标准：** 验收程序可运行(`fib(20)` → 6765、插值问候语、`count_down(1000000)` 且栈保持平坦);`dune test` 全绿，含深递归用例。

- [x] **T05.1** — 值 ADT + 相等性;环境链。
- [x] **T05.2** — 带 tag 检查运算符的表达式求值。
- [x] **T05.3** — 插值;`print` 内建;`.to_string()`。
- [x] **T05.4** — 闭包捕获(词法作用域，按引用指向环境)。
- [x] **T05.5** — 求值器中的尾调用循环;深递归测试。
- [x] **T05.6** — `if` / `return` 语义;带 span 的运行时类型错误。
- [x] **T05.7** — 端到端运行真实程序的 alcotest 测试(断言捕获到的 stdout)。

范围说明：数组、元组和 `Box`(三个操作构成的完整操作集)都属于本步骤的值模型。`print` 是临时名字——I/O 表面设计落定后提升进 README。

### 步骤 06 — 解释器：类、枚举、接口 · `plan/step-06-interpreter-objects.md`

**前置：** 步骤 05。
**完成标准：** README 的对象示例原样可跑(值语义的 `User`、`Color`、鸭子类型的 `welcome`、结构化的 `is()`);反向测试(在 `init` 之外 `self.x =`、调用缺失方法、未捕获 raise)按规格报错;`dune test` 全绿。

- [x] **T06.1** — `ClassDef` / `Instance` 值;`init` 窗口标记;字段冻结。
- [x] **T06.2** — 方法分派 + `self`;`NoMethodError`。
- [x] **T06.3** — 实例的深 `==`;共享结构的不可变性测试。
- [x] **T06.4** — 枚举单例;`TypeValue`;带结构化接口检查的 `is()`。
- [x] **T06.5** — `raise`;内建 `Exception`;未捕获异常终止。
- [x] **T06.6** — 实例、枚举、异常的 `.to_string()`。

### Step 07 — 函数组(`emo` 关键字)· `plan/step-07-function-group.md`

**前置：** Steps 01–06。
**完成标准：** `emo Foo { def ... const ... }` 声明函数组，`Foo.hello()` / `Config.version` 在解释器与四个后端上解析并运行(金测进 CI)，README 记录该语法。

- [x] **T07.1** — 解析器(`emo` 关键字 + 组成员)、检查器(组符号、命名与参数规则)、IR 降级为带前缀的函数;`examples/function_group/` 金测走 `emo run`。
- [x] **T07.2** — 该示例的 TypeScript、wasm、beam 金测;README(英文 + 中文)记录该语法。

收尾：两个任务随同一提交(`bd2f4c7`)落地：组成员降级为带前缀的函数，符号双键注册(组限定键 `Foo.hello` 与组内裸引用键)，四个后端无需任何组相关代码。展示用例(`examples/showcase/`，连带其拉出的 TypeScript 进程支持)在四个目标上演练跨文件组调用。它还暴露并修复了 `emo_project` 的一个缺陷：以相对路径启动的 manifest 项目注册的是相对文件串，绝对路径的入口查找落空，入口被降级两次——一次作为根模块，一次以自身模块名。决策见 `plan/step-07-function-group.md`(Close-out)。**Step 07 验收达成。**

### 步骤 08 — CLI 与诊断 · `plan/step-08-cli-diagnostics.md`

**前置：** 步骤 01–07。
**完成标准：** 每个 `examples/*.emo` 在 CI 中以预期输出运行;含三个解析错误的文件一次报告全部三个、行列号正确、`--no-color` 下稳定;REPL 可交互运行步骤 06 的验收块。**达成 M1 完成标准。**

- [x] **T08.1** — `run` 命令，含阶段流水线与退出码(词法/解析 65，求值 70，未捕获异常 1)。
- [x] **T08.2** — REPL：多行读取、持久环境、值回显。
- [x] **T08.3** — 诊断渲染器完善(源码摘录、错误码、提示、颜色、错误上限);基于金测渲染的单元测试。
- [x] **T08.4** — 求值器中的未捕获异常追踪管道。
- [x] **T08.5** — `examples/` 金测接入 CI。
- [x] **T08.6** — 人工过一遍：运行每个示例，交互使用 REPL。

收尾说明：把 M1 验证过的临时决定(`print`、尾随块语法糖)提升进 README。

---

## M2 — 编译期体验

### 步骤 09 — 渐进类型检查器 · `plan/step-09-type-checker.md`

**前置：** 步骤 01–08。
**完成标准：** 每个 README 示例类型检查干净;带类型声明的错误语料(错误返回类型、非法具名参数、`var` 逃逸、收窄误用)以正确 span 拒绝;零误报纸料通过且无任何诊断;`emo check` 可用，且 `emo run` 先跑同一检查。

- [x] **T09.1** — 类型表示 + 类型声明收集 pass。
- [x] **T09.2** — 在 `Unknown` 纪律下的语句/表达式检查。
- [x] **T09.3** — 签名检查;箭头块推断。
- [x] **T09.4** — 基于 `is()` 收窄的流敏感环境。
- [x] **T09.5** — 结构化接口一致性。
- [x] **T09.6** — `var` 逃逸检测。
- [x] **T09.7** — 调用点检查;具名参数校验。
- [x] **T09.8** — `case` 检查：模式类型化、`when` 守卫须为 `Bool`、可判定枚举的穷尽性，以及可判定 `(Enum, ...)` 元组的首元素穷尽性(带守卫的分支不计入覆盖)。
- [x] **T09.9** — `emo check` 命令;接入 `emo run`。
- [x] **T09.10** — 测试类别：严格类型声明拒绝、推断成功、零误报纸料。

后续：选定的 `var` 逃逸分析近似方案已记于 `docs/var-escape.md`。

### 步骤 10 — 结构化模块系统 · `plan/step-10-modules.md`

**前置：** 步骤 01–09。
**完成标准：** README 的 `shop/` 目录树原样可跑(路径即模块、`const` 别名);从 `shop` 之外引用 `shop.internal.discounts` 报错并同时点名两个模块;两模块循环被拒绝并给出完整链路;多文件测试全绿。

- [x] **T10.1** — 模块路径解析(文件 ↔ 模块名;冲突即错误)。
- [x] **T10.2** — 惰性 `Module` 值接入求值器的成员访问。
- [x] **T10.3** — 加载顺序编排;仅加载一次语义。
- [x] **T10.4** — 检查期间提取引用图。
- [x] **T10.5** — `internal/` 子树私有检查。
- [x] **T10.6** — 带链路报告的循环检测。
- [x] **T10.7** — 按内容哈希的进程内缓存。
- [x] **T10.8** — `examples/` 下镜像 README `shop/` 树的多文件测试项目。

注意：已在步骤 11 解决——项目以工作目录为根，该目录必须放着 `package.emo`(T11.10);它之上的目录永不查找。

### 步骤 11 — 包与版本解析 · `plan/step-11-packages.md`

**前置：** 步骤 01–10。
**完成标准：** README 的 `require "acme/json_tools"` 场景对固定注册表(fixture registry)可跑通;从 `deps` 移除依赖但 `require` 仍在是编译错误;冲突的精确版本解析为最高版本且第二次运行校验锁文件校验和;`targets` 不含当前目标的依赖在解析期报错。**达成 M2 完成标准。**

- [x] **T11.1** — `require` 解析 + 作用域规则。
- [x] **T11.2** — 清单阶段 A：严格 schema 解析器，带 span 报错。
- [x] **T11.3** — 严格的 require/deps 配对检查。
- [x] **T11.4** — 带目标兼容性闸门的 MVS 解析器;针对版本格(unit lattice)的单元测试。
- [x] **T11.5** — 锁文件读/写/校验;不匹配报错。
- [x] **T11.6** — 注册表客户端 + 内容寻址缓存 + 供测试的目录注册表。
- [x] **T11.7** — 清单阶段 B：带步数预算的受限 profile 求值。
- [x] **T11.8** — 端到端 fixture：两个本地包，其一依赖另一，解析、锁定、构建、运行。
- [x] **T11.9** — `deps` 的键是字符串字面量：deps 块唯一的写法，于是包名不再是词法层面必须接受的东西。**2026-10-15 落地**，横跨解析器、清单求值器与 `emo_pkg`。清单现在有自己的解析 profile(`parse_program_in ~manifest:true`，唯一调用方是 `Emo_pkg.parse_manifest`)：在这个 profile 里，以字符串为赋值目标的就是依赖名，以标识符为目标的仍是包字段;把带 scope 的名字折成 `Ident` 的那个 `a / b` 折叠被删掉，它喂养的那条已不可达的 `E4015` 带 scope 包名检查一并删除。以字符串为键的字段是 `E5102`，所以打错的字段不会再被静默丢弃;依赖名为空是 `E5102`;`deps` 里出现的杂散语句是 `E5104`。理由是：`emo` 是保留字，于是本仓库自己的包没法把 scope 写成 `emo/ui` ——而名字在其它地方本来就是数据(`name` 字段、`require`、锁文件、注册表)，键是它唯一一处伪装成代码的地方。29 份清单完成迁移(`examples/**`、`benchmarks/http_echo`、五个标准库包、emo-ui 的 golden)，所有已提交的锁文件重新解析，`projects/emo-ui/` 的包名现在是 `emo/ui`。同一天，`emo check <FILE>` 补上了编辑器早已采用的规则：`package.emo` 按清单读取而不是按模块读取，两者对清单的说法因此一致(规则只有一处，在 `Emo_pkg.is_manifest_file`)，T11.7 取代掉的 token 级 phase-A 清单辅助代码也一并清除。`emo run` 与 `emo build` 把清单当入口时直接拒绝(退出码 66)，不再把它当程序读——清单在任何读取方那里都是数据，需要程序的命令会告诉你该写哪个模块。

- [x] **T11.10** — 根就是你站的地方：项目就是工作目录，而它必须放着 `package.emo`。**2026-10-16 落地。** 沿入口文件向上找最近清单的那套查找已删除——当天定下的规则只看 cwd，于是缺 `./package.emo` 是 **E5010**(``run `emo new <name>` to scaffold a project here``，span 落在该目录上)，不属于那里所扎根的包的入口是 **E5011**(span 落在入口上)，两者都经 `Static_errors` → 65。理由是：旧查找让无清单的目录树悄悄变成一个以 cwd 为根的项目——在仓库根跑 `emo check examples/alias_demo/main.emo` 会检查整个仓库并报出别的示例的错误——也让同一个文件随命令敲在哪里而指不同的事。每个缺清单的可运行目录树各补了一份(16 个 `examples/`、7 个 `benchmarks/`、6 个 `spike/`，以及发布 workflow 的 smoke 项目)，每个测试调用现在都站在它所扎根的目录里。LSP 同样收紧：只有当交给它的根放着 `package.emo` 时才索引该项目，每个 workspace 只说一次，并且 `scan` 像编译器 `walk` 那样跳过嵌套的包。同时这里：foreign 参数的约束现在按限定名解析，于是 `c` 目标上指向入口模块内声明的类型的 `foreign def` 能解析了——这是被旧的独立入口构建掩盖住的一个潜在 bug。

同时：把步骤 10 的过渡性根规则换成基于清单的根规则——已完成;根就是工作目录，而它必须放着 `package.emo`。

---

## M3 — 并发与网络

### 步骤 12 — 进程与消息传递 · `plan/step-12-concurrency.md`

**前置：** 步骤 01–11。
**完成标准：** 乒乓(100 万条消息)与扇出/扇入(1000 个 worker)在 Eio 版和自研 effects 调度器下都正确;消息处理中途 raise 的进程独自死亡、父进程继续;发送 `Box` 送达快照;递归数百万次的 receive 循环保持原生栈平坦;确定性调度器下 `dune test` 全绿。

- [x] **T12.1** — 设计 pass：在 `CHECK.md` / README 中落定自 pid 机制(`do`、`<-`、`receive { ... }` 与 `Box` 操作集均已决定)。本步骤其余任务的前置闸门。
- [x] **T12.2** — 基于 Eio 的进程/邮箱抽象;spawn/send/receive。
- [x] **T12.3** — 崩溃隔离;供未来监督者使用的进程退出信号。
- [x] **T12.4** — 快照随发送语义的 `Box`。
- [x] **T12.5** — 供测试用的确定性调度器日志。
- [x] **T12.6** — 阶段 B：同一接口之下的自研 effects 调度器。
- [x] **T12.7** — 压力测试：乒乓、扇出/扇入、深 receive 循环递归。

### 步骤 13 — 网络库 · `plan/step-13-networking.md`

**前置：** 步骤 01–12。
**完成标准：** 一个 Emo HTTP 服务器 + 客户端在 localhost 上于单个 `emo run` 程序内完成往返，全程直风格;超时与连接被拒各自以精确消息抛出 Emo 异常;对测试证书的 TLS 握手在校验失败时拒绝连接。**达成 M3 完成标准。**

- [x] **T13.1** — 调度器之上的 TCP socket 表面;优雅关闭语义。
- [x] **T13.2** — UDP + Unix 域套接字。
- [x] **T13.3** — 走同一挂起路径的 DNS 解析。
- [x] **T13.4** — OpenSSL TLS 绑定;证书校验错误以 Emo 异常呈现。
- [x] **T13.5** — HTTP 客户端;带每连接一进程辅助器的 HTTP 服务器。
- [x] **T13.6** — 带目标元数据的标准库打包;fixture 式集成测试(回环监听、顺序确定)。

收尾说明：`net.*` / `http.*` 的确切名称已写入 README(Networking 一节);标准库以 `stdlib/registry` 下的目录注册表包形式发布，当时为 `targets = ["native"]`(现为 `["ocaml", "c"]`);验收示例为 `examples/http_roundtrip`。步骤决策见 `plan/step-13-networking.md`(Close-out)。**M3 退出标准已达成。**

后续：本步骤落定后，把标准库的准确模块/方法名(`net.*`、`http.*`)写进 README。

---

## M4 — 编译目标

### 步骤 14 — 原生后端 · `plan/step-14-native-backend.md`

**前置：** 步骤 01–13。
**完成标准：** 每个 `examples/*.emo` 都编译为输出与 `emo run` 完全一致的原生二进制(CI 中金测对比);特化后的数值代码在基准测试中显著优于未特化构建;`emo build` 构建的每连接一进程 HTTP 服务器通过负载测试;基准结果被记录。

- [x] **T14.1** — IR 定义 + 已检查 AST 的 lowering。
- [x] **T14.2** — 阶段 A:OCaml 发射、运行时链接、单二进制输出。
- [x] **T14.3** — 带增量缓存的 `emo build`。
- [x] **T14.4** — 接入 CI 的基准集(记录数字，而非只记通过/失败)。
- [x] **T14.5** — 阶段 B：以步骤 09 完整性检查为前置的类型驱动特化 pass(去装箱、直接分派)。
- [x] **T14.6** — C FFI 链接路径，待绑定表面语法落定后进行(被阻塞——先在 `CHECK.md` 落定)。
- [x] **T14.7** — 引导测试：`examples/` 全套编译出的二进制与解释器输出逐字节一致。

收尾：阶段 A 发射 OCaml 源码(权衡记录在 `docs/zh-CN/ocaml-backend.md`);IR 位于 `src/emo_ir`，含阶段 B 的 `specialize` 不动点，T14.5 的特化随 T14.1/T14.2 提交交付。`foreign def` 按上表落定，经生成的 C 包装器编组(`emo build` 用 `cc` 编译它们);`Float`/`String`/`Bool` 可跨边界，其余类型以 E4200 拒绝。基准：`benchmarks/results.md` 记录 fib(30) 未特化 345ms 对特化 212ms(约 1.6 倍)、ping-pong、JSON 扫描，以及 HTTP echo 负载测试 112 req/s。引导：全部五个示例构建的二进制与 `emo run` 逐字节一致(`test/emo_project` 的 `bootstrap` 套件)。决策见 `plan/step-14-native-backend.md`(收尾)。**步骤 14 验收达成。**

### 步骤 15 — 其余目标：wasm、TypeScript、BEAM、riscv64 裸机 · `plan/step-15-other-targets.md`

**前置：** 步骤 01–14(按目标)。这些最初是路线条目，不是可直接执行的计划;四个目标现在都已拆成独立步骤文件——TypeScript 最先(工具链风险最低，2026-10-02)，然后是 Wasm、BEAM 和 riscv64。

- [x] **T15.1** — 某目标排期时，把它拆成完整标准格式(目标 / 范围 / 任务 / 验收)的 `step-NN-<target>.md`，并更新 `plan/README.md` 的状态表;其任务延续编号(`T17.*`，……)。
- [x] **T15.2** — 记录每个目标落定了哪些关键决策、落定在哪(README / `CHECK.md` / docs)——保留轨迹。(2026-10-17 完成：下面的晋升轨迹已覆盖全部四个目标，并指向各步骤文件的「Decisions settled here」小节以及 `README.md` / `CHECK.md` / `docs/numeric-width.md` 中的跨目标记录。)

各目标落定的关键决策：Wasm —— **WasmGC**(结构体与数组 + RTT 分派，无自定义堆;自定义 GC 分支已排除)，Int 装箱为 i64;TypeScript —— 从 IR 降级，统一 `async`/`await` 映射、不做着色分析，协作式任务而非 workers;BEAM —— 类实例为带标签的 map(map 相等即 Emo 的内容相等)，Core Erlang 文本由 `erlc` 汇编，进程原生映射;riscv64 —— 启动剖面 A，标签字动态值、`Int64`/`Float64` 装箱，psABI 作为 Emo 的内部约定，整程序单一产物。

晋升轨迹：**TypeScript → `plan/step-17-typescript.md`**(2026-10-02，首个目标;其关键决策——IR 降级、统一 async、协作式任务、Node 网络——已在那个文件落定)。**Wasm → `plan/step-16-wasm.md`**(2026-10-02，第二个目标;GC 已落定为 WasmGC，结构体与数组 + RTT 分派，无自定义堆;T16.5 的 WASI/IO 审计以拒绝 `net`/`http` 收尾——参考宿主上没有可用的 socket 路径)。**BEAM → `plan/step-18-beam.md`**(Core Erlang 发射、值模型、原生进程映射;net/http 与 FFI 明确排除)。**riscv64 → `plan/step-19-riscv64.md`**(2026-10-05，最后一个;逐任务决策轨迹与收尾已记录，`%g` 浮点转字符串后续项已于 2026-10-17 落地)。完整指针(含 `CHECK.md` 的跨目标条目)在 `plan/step-15-other-targets.md`。

### 步骤 16 — Wasm 目标(WasmGC)· `plan/step-16-wasm.md`

**前置：** 步骤 01–15。
**完成标准：** `emo build --target wasm` 产出可运行于 Node WasmGC 的 `.wasm`(附带 `.wat` 可读形式)，核心子集(hello_world、fib、objects、language_tour、shop)输出与 `emo run` 逐字节一致(CI 金测)，且依赖缺少该 target 的包在发射前就被解析门拒绝。

- [x] **T16.1** — 后端骨架：`--target wasm` 管线(解析门读取 target);WAT 中间形式;二进制编码器;装箱结构体值模型 + RTT 分派。金测：hello_world、fib、objects。
- [x] **T16.2** — 完整核心语义：模式与守卫、元组、数组、Box、插值、内容相等、接口窄化、跨文件模块引用。金测：language_tour、shop。
- [x] **T16.3** — 引导：CI 中的 wasm 子集金测，以及缺 `"wasm"` 包的解析门拒绝测试。
- [x] **T16.4** — 并发：模块内协作式驱动实现 `do` / `<-` / `receive`，宿主定时器抢占点。金测：pipeline。(以 T16.2 为前置。)
- [x] **T16.5** — WASI 与 IO 审计：标准库 `"wasm"` 元数据，以及宿主支持范围内的 io 金测。(2026-10-17 完成：宿主不支持任何网络金测。Node 的 preview1 WASI 没有可用的 socket 调用，而可用的 socket API——preview2 的 `wasi:sockets`——是组件模型形态，当前核心 WasmGC 模块无法触及;wasmtime 的 preview1 对旧式调用返回 `notsock`。`net`/`http` 因此不声明 `wasm`，在解析期拒绝;纯标准库包已声明 `"wasm"` 并跑在 golden 组里，现由两侧的解析测试钉住。)

**步骤 16 验收达成。** `emo build --target wasm` 产出 `.wasm` 及其 `.wat` 兄弟文件，在 Node 的 WasmGC 下运行;核心子集与纯标准库示例的输出与 `emo run` 逐字节一致;未声明 `"wasm"` 的包在发射前被解析拒绝。WASI/IO 审计以诚实拒绝收尾：参考宿主上无法进行网络金测，IO 包的元数据如实反映了这一点。

### 步骤 17 — TypeScript 目标 · `plan/step-17-typescript.md`

**前置：** 步骤 01–16。
**完成标准：** `emo build --target typescript` 发射的 TypeScript 在 Node 上运行，示例子集(hello_world、fib、objects、language_tour、shop、pipeline、tcp_echo、http_roundtrip)的输出与 `emo run` 逐字节一致(CI 金测)，且依赖缺少该 target 的包在发射前就被解析门拒绝。

- [x] **T17.1** — 目标管线与核心发射器：`--target` 贯穿 CLI、项目与解析门;IR → TypeScript 核心子集发射器;带标签值的运行时。金测：hello_world、fib、objects。
- [x] **T17.2** — 完整核心语义：模式与守卫、元组、数组、Box、插值、内容相等、跨文件模块引用。金测：language_tour、shop。(2026-10-17 完成：两个示例加入 `ts_golden_tests`，其 manifest 声明 `"typescript"`。emitter 本身已覆盖这些语义，缺的是金测钉住，因此没有后端改动。)
- [x] **T17.3** — 并发：协作式任务、邮箱、选择性 receive、`self_pid`、`halt`。金测：pipeline。
- [x] **T17.4** — 直风格 IO:socket 与 HTTP 经 Node API 包装为 await 的 promise;标准库 target 元数据加 `"typescript"`。金测：tcp_echo、http_roundtrip。(2026-10-12 完成：`net` 的全部能力经 `E.builtin` 搭在 `node:net`/`node:dgram`/`node:tls`/`node:dns` 上，每连接一个常驻 reader。root 进程结束时释放存活的 handle，让事件循环自然排空，与原生规则一致。`net`、`http` 声明 `"typescript"`;tcp_echo 与 http_roundtrip 进入该目标的金测。`c` 目标仍只覆盖 TCP;`http` 服务端块重复关闭连接的问题——原生调度器掩盖、TypeScript 目标暴露——已修复。)
- [x] **T17.5** — 引导：CI 中的按 target 金测套件，以及缺 target 包的解析门测试。(2026-10-17 完成：`pipeline` 加入 `ts_golden` 组，补全上述子集;解析门补齐拒绝与接受两个测试，与 `wasm` 的那一对同形。)

收尾：按 target 的金测组(`ts_golden`)钉住了上述子集——共 25 个示例——解析门的拒绝与接受两种情况都有测试。决策见 `plan/step-17-typescript.md`(决策轨迹)。**Step 17 验收达成。**

### Step 18 — BEAM 目标(Core Erlang)· `plan/step-18-beam.md`

**前置：** Steps 01–17。
**完成标准：** `emo build --target beam` 发射 Core Erlang 文本并由 `erlc` 汇编为 `.beam`，核心子集(hello_world、fib、objects、language_tour、shop、pipeline)与 `emo run` 输出逐字节一致(CI 金测)，解析门读取 `"beam"`。

- [x] **T18.1** — 后端骨架：`--target beam` 管线;Core Erlang 发射器(模块、定义、字面量、call/apply、序列化)，对照已探明的 OTP 29 文法。金测：hello_world。
- [x] **T18.2** — 值模型与算术：掩码 i64 回绕 Int64、binary 字符串与插值、元组、数组、枚举、深内容相等。金测：fib。
- [x] **T18.3** — 类/实例(带标签 map)、Box 持有进程、闭包即 fun、case 模式与守卫。金测：objects、language_tour。
- [x] **T18.4** — 进程(`do` / `<-` / `receive` 走编译器同款 receive primop)、shop 多模块、pipeline 金测;CI `beam_examples` 组与 `"beam"` 解析门测试。

### Step 19 — RISC-V 目标(裸机 RV64)· `plan/step-19-riscv64.md`

**前置：** 步骤 01–14(特化 pass);step-15 的 RISC-V 参考笔记是设计记录。
**完成标准：** `emo build --target riscv64` 产出可在 `qemu-system-riscv64 -machine virt` 下引导的裸机 ELF;核心子集中每个示例的输出与 `emo run` 完全一致(CI 金测);`spawn`/`send`/`receive` 与 `foreign def` 以清晰诊断拒绝;缺 `"riscv64"` 的包在解析门被拒;`dune test` 全绿。

- [x] **T19.1** — 后端骨架：`--target riscv64` 管线(发射器模块;CLI 分支写出 `main.s`、调 `as`/`ld` 并附生成的链接脚本;`emo run` 在 QEMU 下引导该 ELF);入口桩、BSS 清零、SBI 控制台。金测：hello_world(串口输出与 `emo run` 逐字节一致)。
- [x] **T19.2** — 值模型与算术：带标签字的动态表示(`Int64`/`Float64` 装箱单元，Bool/Char 立即数)与 bump 分配器;回绕算术、比较、`if`、整数格式化(`INT64_MIN` 正确);有保证的尾调用编译为 `tail`。金测：fib。
- [x] **T19.3** — 动态世界数据结构：元组、数组、Box、枚举、实例 + vtable 分派、闭包与一等函数;带守卫的模式;按 `%g` 浮点规则的插值。金测：objects、language_tour、floats。
- [x] **T19.4** — 引导：CI `riscv64_examples` 组(运行器装 QEMU + cross-binutils)、缺 `"riscv64"` 包的解析门拒绝测试、发射期拒绝诊断、收尾。

**Step 19 验收达成。** freestanding RV64 后端交付——hello_world、fib、objects、language_tour、floats 在 QEMU 下以逐字节一致的 golden 引导，拒绝响亮，解析门约束包。`%g` 浮点 to_string 后续项已于 2026-10-17 落地(plan/step-19 收尾)。

## M5 — Wasm 运行时

该层是用 Emo 编写的 WebAssembly 解码器、验证器与解释器。它在统一闸门下一次设计成型——原语只有在能点名一个具体的近期需求时才准入;`plan/step-20-wasm-runtime.md` 记录项目决策、机制矩阵与阶梯。

### Step 20 — 系统层(wasm 运行时)· `plan/step-20-wasm-runtime.md`

**前置：** Steps 01–19。
**完成标准：** `& | ^ << >> ~` 在整数类型上于解释器与四个后端工作;带小端访问器的 `Bytes` 核心类型可用;`file.read` 在调度器下从磁盘读入文件;`Int64` 与 `Byte` 算术在各目标上回绕(金测进 CI);`runtime/wasm/` 成为真实存在的包。

- [x] **T20.1** — 整数类型上的位运算符(`& | ^ << >> ~`)：词法、语法、检查器、解释器与四个后端;`examples/bit_ops/` 金测走 `emo run` 与各目标 CI 组。
- [x] **T20.2** — `Bytes` 核心类型：构造、越界检查的 get/set、小端访问器、String 互转;四个后端;金测示例。(u64 访问器已随 T20.4 的 Int64 落地;wasm 上打印裸 `Bytes` 值输出的是缓冲区字节而非 `Bytes[n]` 标签——已知缺口。)
- [x] **T20.3** — `file.read` 标准库包(native，调度器直风格);从磁盘读文件的金测示例。附带 `file.write`(示例自行写入数据文件，金测与工作目录无关);写句柄在恢复进程前关闭，保证读己之写;测试经 EMO_REGISTRY 解析注册表。
- [x] **T20.4** — `Int64` 与 `Byte`：字面量、回绕算术、比较、显式转换;四个后端;金测示例。`runtime/wasm/` 包骨架在此任务创建。

小结：`Int64` 与 `Byte` 直接复用各目标已有的整数表示——OCaml 的 `int64`/`int`、Erlang 按 64 位有符号掩码的整数、wasm 的 `$vint`、TS 的 `BigInt`/`number`——没有哪个后端新增第二套值模型;各自补的是回绕规则(Byte 在 add、sub、mul、shl、bnot 之后掩到 256)与显式转换，`examples/fixed_width/` 在四个目标上全部跑通。T20.2 缓办的 `Bytes` u64 访问器在本任务落地，因为它等的载体正是 `Int64`，金测在每个目标上都覆盖了它们。两条后端备注：OTP 29 的 `erlc` 无法编译浮点位串模式，`Float.from_bits` 只能走 ETF 浮点头的 `binary_to_term`;Emo 按 OCaml 的 `%g` 规则打印浮点，Erlang 与 JavaScript 的原生格式化都不匹配，BEAM 运行时与 wasm 宿主各自实现了这条规则。wasm 金测还冲出两个此前示例够不到的运行时缺陷：`bytes_from_mem` 在线性内存里读的是 `i` 而不是 `ptr + i`，`int_str` 用有符号除法取位，把 `INT64_MIN` 弄花了。决策记录在 `plan/step-20-wasm-runtime.md`(Close-out)。**步骤 20 验收达成。**

### Step 21 — wasm 运行时：解码器与验证器 · `plan/step-21-wasm-decoder.md`

**前置：** 步骤 20。
**完成标准：** `runtime/wasm/` 能解码并验证 vendored spec 套件的二进制形式用例——每个合法模块被接受，每个 `assert_malformed` 用例在解码阶段被拒，每个 `assert_invalid` 用例在验证阶段被拒;默认 `dune test` 用 Emo 写的运行时跑一个冒烟子集，`wasm_spec` alias 跑全量清单且无 pending。

- [x] **T21.1** — 冒烟规则：`runtime/wasm/main.emo`、其金测文件，以及一条在沙箱里跑 `emo run main.emo` 的 `runtest` 规则。包不再空转;无需注册表也无需 native 工具链(deps 为 `{}`)。
- [x] **T21.2** — 用例清单格式与其十六进制编解码、语料运行器、`main.emo` / `spec.emo` 两个驱动，以及 `wasm_spec` alias。两个清单起始为空;汇总行报 `pending 0`。
- [x] **T21.3** — `devtools/vendor-wasm-spec`(把固定版本的 wasm spec 检出过一遍 `wast2json --no-check`)与首批语料：`binary.wast` 的二进制形式用例，以 `pending` 入库。与后续所有解码任务相互独立。
- [x] **T21.4** — 带诊断的失败值与 `Bytes` 读取器，每次访问前先做边界检查;截断读取类用例。
- [x] **T21.5** — LEB128(`u32`/`u64`/`s32`/`s64`)与 spec 的长度上限;`binary-leb128.wast` 加手写边界向量。
- [x] **T21.6** — 文件头与 section 遍历：magic、version、section id 与长度、顺序、自定义 section、未知 id、尾部多余字节。
- [x] **T21.7** — 类型 section，以及模块模型其余部分照抄的标签元组 / cons 链形状。
- [x] **T21.8** — 声明类 section:function、table、memory、global、import、export。
- [x] **T21.9** — element、data 与常量表达式。
- [x] **T21.10** — 操作码表与数值指令。
- [x] **T21.11** — 参数指令、变量指令与内存指令。
- [x] **T21.12** — 结构化指令：block/loop/if/else/end、br/br_if/br_table，以及 `end` 配对记账。
- [x] **T21.13** — 包表面的 `decode(bytes)`，以及合法模块语料。
- [x] **T21.14** — 验证上下文、各索引空间与函数签名检查。
- [x] **T21.15** — 普通指令的操作数类型栈。
- [x] **T21.16** — 控制帧：标签深度、分支操作数类型，以及分支之后的多态栈。
- [x] **T21.17** — 跨 section 规则：start 函数、element/data 偏移、limits、全局初始化器。
- [x] **T21.18** — 全量语料跑通且无 pending、冒烟子集、`runtime/wasm/README.md`、收尾。

小结：清仓收官——`wasm_spec` 报 3456 认领、0 pending、0 失败，冒烟子集(四十例，覆盖每个解码器与验证器族)随默认 `dune test` 运行。过程中冲出的缺陷比验证器本身更老：br_table 的立即数从未消费过 default 索引(T21.12 起就存在——漏出的字节被当作指令，整段函数体错位)，0xfc 批量内存/表操作的编号也换成了最终规范版(而非合并前的提案编号)。验证器的帧栈改为带逻辑栈顶(逐弹重建在深层嵌套下是指数级)，压栈前先截断到活跃前缀;块参数按 push_ctrl 语义活在帧内;unreachable 帧内压栈仍是具体类型，`type-num-vs-num` 一族照旧被拒。解释器的一条限制塑造了代码形状：对递归结果调用方法(`f(n-1).append(x)`)在约 25 层嵌套后会卡死，所有返回数组的递归都改成了尾累加——已记为语言压力。datacount 规则按相位拆分：有 data 段时，缺 datacount 的 bulk-memory 使用是 malformed;没有 data 段时，验证器的未知段检查使其为 invalid——两种都被语料钉住。声明引用集(全局、导出、elem 段——不含 start 函数)为 `ref.func` 定型。**步骤 21 验收达成。**


防止"仓内运行时"演变成"仓内语言"的三条边界——包边界、spec 数据不占默认测试路径、运行时离开本仓的条件——记录在计划文件中，连同运行时撞上的语言表面压力，以及让这份清单能在零散时间推进的任务粒度。

### Step 22 — wasm 运行时：解释器内核与 spec 套件金测 · `plan/step-22-wasm-interpreter.md`

**前置：** 步骤 21。
**完成标准：** `runtime/wasm/` 执行一个通过验证的模块——实例化(导入经注册命名空间与 `spectest` 宿主模块解析、各段按规范的越界即陷阱规则布局、运行 start 函数)，调用导出函数，报告结果值或首个陷阱。`wasm_runs` alias 运行 vendored 运行语料(每条 `assert_return` 按位精确匹配、含 NaN 载荷类别;每条 `assert_trap` 与实例化失败都落在规范指定处)且无 pending;默认 `dune test` 跑双语料冒烟切片。

- [x] **T22.1** — 运行清单格式与其编解码(带类型标签的位模式字、NaN 记号、判定前缀)、步骤 21 旁的运行运行器、`runs.emo` 驱动、`wasm_runs` dune 规则，以及 `vendor-wasm-spec runs` 把命令语料整表落为 `pending`。独立于所有执行类任务。
- [x] **T22.2** — 实例模型：通过验证的模块固化为冻结记录——函数为签名加函数体字节区间、各索引空间、各段、导入、导出、start、声明引用集——包表面提供 `wasm.load(bytes)` 返回"模块或判定"。
- [x] **T22.3** — 值模型：i32/i64 为掩码位模式，f32/f64 为位模式、仅在运算点转换到 `Float64`，引用为带标签的对;NaN 载荷纪律与比较编解码。夹具先行——尚无执行。
- [x] **T22.4** — 整数族(纯函数)：回绕算术、移位与旋转、clz/ctz/popcnt、带陷阱的除法与余数、符号扩展、饱和截断、wrap 与 extend。取自规范边界案例的夹具。
- [x] **T22.5** — 浮点族：经桥接的算术与比较;含截断陷阱的类型转换、promote/demote 用位手术实现正确舍入(语言无 `Float32`)、reinterpret 视为位模式搬运。类型转换边界夹具，含 NaN 类别。
- [x] **T22.6** — 存储：`Bytes` 上的线性内存(按页增长、访问前查界、小端各宽度)，带 grow/size/fill/copy/init 的表，可变全局;陷阱皆为值。OOB 边缘夹具。
- [x] **T22.7** — 帧机器：u64 槽的操作数竞技场、局部与变量指令、以递归实现结构化控制且分支为解栈信号、带陷阱的 `call`/`call_indirect`、`return`、`unreachable`。`fac` 夹具证明尾调用链。
- [x] **T22.8** — 实例化与链接：经注册命名空间与宿主解析导入、全局初始化器、按越界即陷阱布局各段(`assert_uninstantiable` 在此失败，存储丢弃)、start 函数、`register`。缺失或失配的导入为链接失败。
- [x] **T22.9** — `spectest` 宿主模块：print 函数族、带类型的全局、表与内存，躲在同一个导入接口后面。
- [x] **T22.10** — 清仓 I：按序认领运行语料各族——整数、浮点、类型转换、控制流、调用——每族一次独立提交，残余保持 pending。
- [x] **T22.11** — 清仓 II：寻址与端序、内存与表操作、段初始化、经注册命名空间的链接、经 spectest 的导入、陷阱案例与收尾残余——运行清单终态零 pending 零失败。
- [x] **T22.12** — 收官：运行清单冒烟切片随 `dune test`，`runtime/wasm/README.md` 补执行表面，验收记录于此与 `docs/TASKS.md`(双语)。

收官：全量运行语料以 **25135 claimed、0 pending、0 failed** 收尾——每条 `assert_return` 按位精确匹配(NaN 载荷类别按记号)，每条 `assert_trap` 与实例化失败都落在规范指定处，`register` 与链接行为正确——默认 `dune test` 跑双语料冒烟切片。统一闸门产出一项语言新增：浮点原语 `Float64.sqrt`/`floor`/`ceil`/`trunc`、`Float64.to_int64`、`Int64.to_float64`(`CHECK.md`)。运行驱动改为编译执行：求值器正确但无法把循环密集的内存测试带过自身递归上限，而原生编译需要装箱 `Int64` 路线与模块级 `var` 支持，二者均在此落地。**步骤 22 验收达成。**

步骤 21 记录的三条边界原样生效(包边界、spec 数据不进默认测试路径、拆分条件)，清仓中发现并立为成规的"不得对递归结果调用方法"在计划中正式化。压力记录(`Int32`/`Float32` 掩码、可增长缓冲的竞技场、递归上限、argv)是统一闸门的原始素材，不是任务。

## M6 — 自包含托管后端

自包含故事的托管半边：Emo 自己的运行时、以 C ABI 作为 FFI 表面、产物二进制不依赖 OCaml 工具链——本里程碑交付后，构建 Emo 程序也不再需要 OCaml 工具链(CHECK.md，工具分发)。hosted-native-FFI 评估(`plan/hosted-native-ffi.md`)是本里程碑的设计记录——它是评估而非承载任务的步骤，因此本文件没有对应段落。Step 19 的研究共享标签字值模型。

### Step 23 — C 目标(发射 C 代码)· `plan/step-23-c-target.md`

**前置：** 步骤 01–14(IR);设计记录为 `plan/hosted-native-ffi.md`，本步骤将其排期。
**完成标准：** `emo build --target c` 发射 C 代码、经系统 `cc` 编译链接为不依赖 OCaml 运行时的独立二进制;金测子集(hello_world、fib、objects、language_tour、shop、pipeline、function_group、bit_ops、bytes、fixed_width、file_read)的输出与 `emo run` 逐字节一致(CI 金测);`foreign def` 经直接 C ABI 跨界;缺 `"c"` 的包在解析门被拒;`dune test` 全绿。

- [x] **T23.1** — 设计闸门关闭(CHECK.md：路线确认发射 C、蹦床方案落定、arena 临时化)与后端骨架：`src/emo_codegen` 中的发射器模块 + 调 `cc` 的 `--target c` CLI 分支;入口桩、托管启动、`println`;`"c"` 进入 `known_targets`，附缺 target 解析门拒绝测试。金测：hello_world。
- [x] **T23.2** — 尾调用与整数核心：蹦床(自/互尾调用，`return` 编译为跳往 epilogue 的分支——顺带修复现有后端循环基准慢约 4 倍的缺陷);`uint64_t` 上的回绕 `Int64`;比较、`if`、`INT64_MIN` 格式化正确。金测：fib;100 万层 `count_down` 在 C 栈上保持平坦;`loops_tail` 数字记入 `benchmarks/results.md`(4 ms——OCaml 后端特化构建为 1910 ms)。examples/fib 的完整金测等闭包落地(T23.5，其 `greeting` 依赖闭包);`c_integer` 夹具覆盖 fib、count_down、互尾簇与回绕，在 1MB C 栈下运行。同时修复 checker 的 span 类型表(原先仅按起始偏移做键，后检查的嵌套表达式类型覆盖先检查的)以及该修复暴露出的 wasm/beam 后端 ClassType 分派缺陷。
- [x] **T23.3** — 标量运行时：长度前缀字符串(仅在 FFI 边界 NUL 结尾)、`%g` 浮点规则、`Bool`/`Char`、插值、标量内容相等。金测：numerics、if_expr。(2026-10-06 完成：if_expr 是首个完整例子金测;numerics 本身等 `foreign def`(T23.8)与元组(T23.4)——`c_scalar` 夹具改为与解释器自身的渲染交叉对拍打印规则。字符串布局与运行时用 C 写两项决策已记入 CHECK.md。)
- [x] **T23.4** — 动态值模型：Step 19 的标签字(8 字节对齐堆块、3 个低位标签位;`Int64`/`Float64` 装箱双字单元;不做 NaN-boxing);bump/arena 分配器(临时画像);元组、值语义数组、`Box`。金测：objects。(2026-10-06 完成：标签字已落地——一个 `emo_value` 字，低位 000/001/011 区分指针/Bool/Char，堆块种类记在头字——bump 分配、malloc 泄漏按 CHECK.md 临时画像记录。regime 转换(`emo_box_*`/`emo_unbox_*`)在每个调用、绑定、返回与运算符处桥接本地与动态代码;动态 `+`/比较/相等按解释器规则在运行时分派;`to_string` 渲染元组 `(a, b)`、数组 `[a, b]`、Box 为 `<box>`。objects 金测等 classes(T23.5)——`c_dynamic` 夹具改为与解释器自身的渲染交叉对拍动态世界。)
- [x] **T23.5** — 类、枚举、接口、闭包：编译期 vtable 的实例、枚举单例、结构化 `is()`、带守卫的模式;合并前回收模型决策须已落在 CHECK.md。金测：language_tour。(2026-10-06 完成：language_tour 与 objects 双双成为完整例子金测，逐字节一致。vtable 携带方法签名与动态约定 thunk——类类型接收者直接分派，接口/Unknown 接收者经 `emo_send`;`is()` 按 vtable 身份(类)或形状(接口)比较;闭包采用规范动态约定 `[header][fn][captured...]`，创建点做捕获分析，直接动态返回;`case` 降为顺序的测试/绑定/守卫块，以 goto 链落空下落。回收模型决策已在 CHECK.md 落定：身份对象用引用计数、值语义数据走 arena——retain/release 发射工作在 T23.9 让长驻程序成真之前落地。)
- [x] **T23.6** — 模块与异常：跨文件模块引用、`raise`、未捕获异常退出码(`begin`/`catch`/`ensure` 仍未排期——不在范围内)。金测：shop、function_group(经 IR 降级免费获得——认领金测)。(2026-10-06 完成：两个金测逐字节认领。跨文件引用需要两处调用点修复——funsigs 现在携带被调方的声明结果，checker 定型为 Unknown 的跨模块调用仍能转换;IR 不再把模块别名 const 绑定降为 thunk(它们绑定的是路径而非值);组常量 thunk 返回 Unknown 而非 Void。`raise` 在根进程向 stderr 渲染解释器的 E3010 消息并以 1 退出——`begin`/`catch` 落地前无展开器;派生的进程 raise 只结束它自己，见 step 50。)
- [x] **T23.7** — 系统层表面：带小端访问器的 `Bytes`、位运算符、`Byte`、`Int64`/`Float64` 位转换。金测：bit_ops、bytes、fixed_width。(2026-10-06 完成：三个完整例子金测逐字节通过。`&`/`|`/`^` 在 int64_t 上精确二补码;`<<`/`>>` 在运行时守卫计数(负数报错、≥64 得 0/符号填充);Byte 是 uint8_t，截断回绕，复用 Int64 的除法/移位守卫;动态世界中的 Byte 物化为存 0-255 的 Int64 单元。Bytes 是新的堆块种类，存储在单元内，`to_bytes`/`to_string` 互操作，运行时 `to_string` 方法分派(Bytes 出内容、其他值出渲染)——对应解释器的运行时分派。checker 现把 `Unknown + Unknown` 定型为 Unknown(运行时按值分派 `+`——两个结果都不可证明);Emo 定义名撞 C 保留字时加 `_c` 后缀。)
- [x] **T23.8** — 直接 C ABI 上的 C FFI 第 1–3 级(不再需要包装器生成器)：标量、随语言落地的宽度类型、不透明句柄 + 拷贝缓冲区;能力表中 `c` 翻转为支持 `foreign def`。金测：libm `sqrt` fixture 与一个小型 C 不透明句柄 fixture。(2026-10-06 完成：c 后端发射 `extern` 声明并直调符号——无包装。字符串跨界带 NUL 终止(出经 `emo_str_cstr`、入经 `emo_str_from_cstr`，按 CHECK.md 的布局决策);Int64 以 `int64_t` 直过——能力表在 checker 中目标感知(`c` 接纳 Int64，OCaml 后端保持 Float64/String/Bool);不透明句柄以指针尺寸的 Int64 承载，在 `c_foreign` 测试组中与 libm 夹具并列，配一个外部所有的计数器库、显式关闭。)
- [x] **T23.9** — 进程与协作式调度器：`do` / `<-` / `receive`、邮箱、选择性 receive、`self_pid`、`halt`;单线程协作循环;执行轨迹与 `emo_sched_det` 做 diff。金测：pipeline、showcase。(2026-10-06 完成：两个完整例子金测逐字节通过。每个 Emo 进程是一个 ucontext 纤维，拥有独立栈;调度器沿用 emo_sched_det 的策略——FIFO 运行队列，spawn 入队子进程而不挂起父进程，send 投递 + 唤醒 + 把发送者重新排在队尾，receive 在生成代码中扫描邮箱取第一条被某分支接受的消息(守卫失败的消息留在队中)，无匹配时停靠纤维;运行队列空而有纤维停靠即报告死锁。Pid 是 EMO_PID 单元(渲染 `<pid N>`);`EMO_TRACE=1` 打印 spawn/send/park/dispatch/exit/reap 事件供 diff。顺带修复：入口文件被双发现(根副本 + 树副本，键上带 `/.` 路径)导致每个符号按两种 mangling 降级——walk 现规范化文件路径，IR 按 parsed items 的物理同一性去重模块副本。)
- [x] **T23.10** — 托管 IO 与标准库元数据：`file.read`/`file.write`、TCP/UDP socket、HTTP 客户端/服务器;标准库 `targets` 加 `"c"`。金测：file_read、tcp_echo、http_roundtrip。(2026-10-06 完成：三个完整例子金测逐字节通过，包括 stdlib 的 http/net 包在 c 目标上编译。socket 是非阻塞 fd,would-block 读取停靠纤维——运行队列空时调度器轮询停靠的描述符;根进程结束即程序结束。跨模块 Unknown 接收者按方法/字段名分派(全局运行时独有的名称，运行时助手;实例字段按 vtable 名)。Unix socket、TLS、DNS 解析、UDP 编译为诚实的运行时拒绝。stdlib 的 file/net/http 包与三个示例已声明 `"c"`，lockfile 重新生成。)
- [x] **T23.11** — 引导、基准、收尾：CI `c_examples` 组;特化(去装箱、直接分派)，热循环加 `restrict`;`benchmarks/results.md` 增加 `c` 列;`native` → `ocaml` 改名在此或紧随其后的独立步骤落地;收尾记录决策。(2026-10-06 完成：六个基准的 c 目标数字全部落档——fib 7 ms、tail loop 4 ms(比 OCaml 后端的特化构建快 470 倍，距 C 基线 1.3 倍)、ffi 46 ms、bytes 43 ms、json 3 ms、http 83 req/s。特化在本目标上是结构性的：双 regime 发射器已对已知类型去装箱并直接分派;`restrict` 等待指针参数的热循环(缓冲区 rung)。改名作为紧随其后的独立步骤。)

## M7 — 工具链

自包含故事的最后一公里，也是工具链发布——正式的 1.0 随后。M6 把 OCaml 工具链从*程序*里移除了;M7 把安装负担从*工具*身上移除——`CHECK.md` 中"发布工具链本身未排期"的部分就此排期，按已定的方向(`docs/toolchain-distribution.md` 是设计记录)：GitHub Releases 上的按平台预编译二进制为主渠道，`opam` 与 Homebrew formula 作为源码构建渠道，并补齐产品所需的命令集——`emo new`、`emo deps`、`emo doctor` 加入 `run`/`repl`/`check`/`build`/`publish`——让一台只有二进制的机器就能运行、检查、构建(经 `c` target)、钉住并解析依赖、发布包。

边界，明说：公共 registry *服务*是另一个里程碑——工具随包发布时只讲文件系统 registry 加内置标准库(`publish` 已经讲 HTTP;HTTP 拉取与它对话的服务一起落地);原生 Windows 不在本次发布内——WSL2 是受支持的 Windows 路径，C 运行时的 ucontext/socket 移植是记录在案的阻塞点(Microsoft Trusted Signing 仍是它落地时的既定签名路线);c 后端的记录在案的后续工作(retain/release 发射、零拷贝缓冲区 rung、跨模块类型传播)属于后端线，不随本里程碑。

### Step 24 — 工具链分发与发布 · `plan/step-24-toolchain.md`

**前置：** 步骤 23(`c` target;`native` → `ocaml` 改名已随其落地)。
**完成标准：** 发布工作流在版本 tag 上运行，产出经签名的按平台归档(Linux x86_64/aarch64、macOS x86_64/arm64)，其制品在每个平台都通过端到端验收;一台只有安装好的二进制的机器——无 OCaml、无 opam、无仓库——就能经 `c` target 运行、检查、构建 Emo 程序，用 `emo new` 脚手架、`emo deps add` 钉住依赖、`emo doctor` 诊断环境;`dune test` 全绿。

- [x] **T24.1** — 设计闸门关闭与默认 target：四项落定记入 `CHECK.md`——构建默认由 `ocaml` 翻转为 `c`;标准库内嵌为生成数据(C 运行时的机制)，不做旁挂目录;`emo install` 是项目依赖前端(全局可执行文件安装不进 1.0);依赖缓存离开临时目录，换持久的用户缓存。翻转在此落地，解析门测试与 CI 组随之改指——c 金测已覆盖该 target，移动的只是默认值。 (2026-10-07 完成：四项全部落定 CHECK.md;翻转把每条默认路径移到 c，并暴露出内容哈希缓存原本只在 ocaml 分支实现——c 分支补齐;ocaml 后端测试夹具与基准脚本钉住 --target ocaml;树级 @fmt 漂移一并晋升。2026-10-17 修订：`emo install` 命令已移除;resolve/fetch/lock 由 `emo deps` 与构建路径承担。)
- [x] **T24.2** — 自包含二进制：内置标准库作为编译器内的生成数据;registry endpoint 成为文件系统目录或内嵌标准库二者之一;`EMO_REGISTRY` 仍可覆盖。验证：一个孤零零的 `emo` 拷进空目录，即可运行、检查、构建带标准库导入的程序——`publish` 的内嵌上传器也能从它工作。 (2026-10-07 完成：经 devtools/gen-stdlib-data.sh 生成数据;macOS 沙箱把 source_tree 依赖物化为符号链接——生成器以 -type f -o -type l 遍历，靠探针发现而非猜测;endpoint 为 Fs_dir 或 Embedded;孤二进制验证通过(run/check/build/publish);内嵌与文件系统的校验和对拍由测试钉住。)
- [x] **T24.3** — `emo new <name>`：脚手架——`package.emo`(名称、版本、targets)与 hello-world `main.emo`，外加 `.gitignore`。严格性保持：目录已存在或文件冲突一律以清晰错误拒绝，不设 `--force`。脚手架生成的瞬间就是绿的——CI 创建、检查、运行并构建一个。 (2026-10-07 完成：CI 脚手架、检查、构建并运行一个;owner/name 在相对单斜杠参数下按原样采用;拒绝以 65 退出。)
- [x] **T24.4** — `emo install`：读 manifest，对 registry 解析，取入用户缓存，写 `package.lock`;重复执行幂等不变;每种失败形态——未配置 registry、无法满足的 pin、依赖缺所请求的 target——各有清晰报错。`emo deps` 保留 resolve/update/list 作为显式路径。 (2026-10-07 完成：幂等;lockfile 仅在会变化时写入;缓存默认迁往 ~/。cache/emo(尊重 XDG,EMO_CACHE_DIR 覆盖)。2026-10-17 修订：`emo install` 命令已移除，它承载的 resolve/fetch/lock 现由 `emo deps resolve` 与构建路径自身的解析承担。)
- [x] **T24.5** — `emo doctor`：target 感知的环境检查，取代 `CHECK.md` 中过渡期的仅 ocaml 形态。按 target：`c`——cc 编译并运行的冒烟;`ocaml`——运行时 `.cmxa` 在 switch 中找到，或诚实的"预编译安装：ocaml target 需要源码构建安装(`opam install emo`)";`typescript`——node;`beam`——erlc;`wasm`——无需任何。外加安装形态(预编译 vs 源码)、标准库在位、版本号。只在真正损坏处才以非零退出。 (2026-10-07 完成：源码 vs 预编译以二进制旁的运行时 。cmxa 集探测;c 冒烟决定退出码;ocaml 不可用时报告 opam 安装修复。)
- [x] **T24.6** — 发布打包与 CI：现有 CI 旁的 tag 触发工作流——按平台矩阵构建(Linux x86_64/aarch64、macOS x86_64/arm64)，经 dune 产出发布二进制，T24.1 落定的归档布局、`SHA256SUMS`、GitHub Release 草稿。Linux 二进制可移植——静态或最旧的可用 glibc——在干净容器中验证，而非构建机上。 (2026-10-07 完成：package-release.sh 本机端到端验证;矩阵 = linux x86_64/aarch64(ubuntu-22.04，glibc 2.35)+ macOS x86_64/arm64，打包前先跑测试套件，Linux 在干净 ubuntu:22.04 容器中验证。)
- [x] **T24.7** — 签名与平台闸门：macOS codesign(hardened runtime)→ notarytool → staple，凭据在 CI secrets——`CHECK.md` 中"已解决、非阻塞"的一项就此排期。Windows:WSL2 记录为受支持路径，原生预编译记录为推迟，ucontext/socket 移植点名为阻塞;`docs/toolchain-distribution.md` 同步更新(双语)。 (2026-10-07 完成：四个密钥把 codesign → notarytool → staple 设为条件路径;密钥缺席以未签名发布并出 notice;分发文档双语更新。)
- [x] **T24.8** — 供给渠道与安装文档：Homebrew formula(先自有 tap;项目够格后进 core)与 opam 包——带来 `ocaml` target 的源码渠道。README 安装章节双语更新：预编译归档优先，其后 brew、opam、WSL2。 (2026-10-07 完成：公式在 devtools/homebrew/emo.rb 供自有 tap 使用，校验和发布时填写;dune-project 生成 emo.opam(stanza 无 dev_repo 字段——弃之);README 安装章节双语落地。)
- [x] **T24.9** — 发布验收与剪出：对每个已发布制品端到端——下载、解包、`emo doctor`、`emo new`、`emo run`、依赖解析、`emo build`(`c` target)——包括一个带标准库导入的程序与从安装后的二进制执行的金测子集。发布 commit 携带发布的 VERSION;annotated tag、发布说明、收尾。 (2026-10-07 完成：验收对着打包并解压的归档执行——doctor 以预编译形态全绿;new → run → build 全通，`emo install` 经内嵌标准库解析(该命令已于 2026-10-17 移除，这一步现由 `emo deps resolve` 与构建路径承担);金测 14/14 出自安装后的二进制(13 个经 emo run 逐字节，numerics 走其设计的编译路径——它跨 foreign def,emo run 按设计拒绝;http_roundtrip/tcp_echo 依托树内套件)。)

收尾：2026-10-07 记于 `plan/step-24-toolchain.md`——验收对着打包制品而非构建树执行;默认 target 翻转把每条默认路径移到 `c`(并暴露出内容哈希缓存原本只在 ocaml 分支实现)，内嵌的 dune 规则需要 `-type f -o -type l`(macOS 沙箱把 source_tree 依赖物化为符号链接)，归档不带安装脚本发布。**步骤 24 验收达成。** M7 完成：工具链发布随正式的 1.0 一起。

## M8 — Target 独立

让宿主/目标的区分真正落地。宿主语言(emo 是怎么造出来的——今天是 OCaml)回答一个问题;target(emo 把你的程序变成什么)回答另一个。完整兑现这个区分，意味着宿主只贡献发射器：每个 target 的运行时都活在 target 自己的生态里，绝不在二进制旁、也绝不在宿主构建树里——将来宿主重写(Go 或别的宿主语言)只动发射器。

审计发现五个 target 已有三个达标——**c**(独立 C 运行时，以内嵌生成数据分发，待推广的模式)、**wasm**(运行时编译进模块;那 3 个导入是对 wasm 引擎的 ABI，与编译器宿主分属两个轴)、**beam**(单个自包含 Core Erlang 模块，站在 OTP 上)。两个没有：**typescript** 的运行时前奏是旁挂文件，因此在每个安装好的二进制上都是坏的(发布布局只带 `bin/emo`);**ocaml** 链接宿主自己的八个库、从宿主构建树里找，这就是它只在树内可用的原因——也是 `opam install emo` 带不来它的原因(已验证：opam 安装集为七个文件，零个 `.cmxa`)。

### Step 25 — Target 独立 · `plan/step-25-target-independence.md`

**前置：** 步骤 24(本步骤要修正其表述的工具链)。
**完成标准：** 没有任何 target 从二进制旁或宿主构建树读取运行时——c、ocaml、typescript 的运行时以生成数据随编译器内嵌，wasm 与 beam 的在发射模块内;`emo build --target ocaml` 在任何 OCaml 工具链在 PATH 上的安装形态下可用，无 `.cmxa` 查找、无安装形态条件分支;typescript target 在发布布局下可用;全部金测逐字节;`dune test` 全绿。

- [x] **T25.1** — 原则与 ts 内嵌：运行时独立原则记入 `CHECK.md`;ts 前奏以内嵌生成数据(C runtime 的 dune 规则模式)分发，typescript 分支停止读文件系统。验证：孤零零的发布布局二进制能编译 typescript 程序;ts 金测逐字节。 (2026-10-07 完成：前奏作为生成数据随 `emo_codegen/ts` 内嵌，CLI 不再为它触碰文件系统;孤立二进制能编译并运行 typescript 程序;七个 ts 金测全绿。)
- [x] **T25.2** — 发射代码清单与独立骨架：经 ocaml 发射器发射金测子集，机械收集发射代码引用的每个宿主符号，把清单记为独立运行时的契约;骨架以纯 `ocamlopt` 编译——零 `emo_*` 依赖——由仅从构建目录出发的 fixture 证明。 (2026-10-07 完成：两个模块、七十余个符号作为契约记入 plan，由 `devtools/ocaml-runtime-inventory.sh` 在十六个示例的金测语料上机械收集，并带游离模块告警;骨架随 ADT、信号与 effects 定型落地。)
- [x] **T25.3** — 值与标量核心：值 ADT、字符串、print/插值渲染、算术/比较分派，以及清单点名的 case/错误路径，全部独立化。每片由仅对独立运行时编译的 fixture 覆盖。 (2026-10-07 完成：五个按发射器调用形状编写的 fixture 程序，以 `ocamlopt -open Emo_ocaml_runtime` 仅对抽出的运行时编译。)
- [x] **T25.4** — 调度器与 IO：基于 effects 的调度器、文件 IO 与网络面，按依赖策略执行(核心用 OCaml 标准库加 `unix`;`ssl` 为唯一 opam 依赖;不用 eio)。Fixture：进程程序与 HTTP 往返，均仅对独立运行时编译。 (2026-10-07 完成：det 调度器整体移植——spawn/send/receive、fd 与定时器停靠、TLS、UDP、文件 IO;eio 退出，策略落定为 unix 加 ssl;另有四个 fixture 骑在调度器上。)
- [x] **T25.5** — 切换：ocaml 发射器的引用翻转到独立运行时;分支发射运行时 + `main.ml` 并调用 `ocamlopt`(ocamlfind 只为运行时自己的包);`.cmxa` 机制、库扫描与二进制旁查找删除;拒绝与 doctor 措辞改为与安装形态无关。全部 ocaml 金测与测试逐字节;带 OCaml 工具链的安装二进制构建金测子集。 (2026-10-07 完成：该分支写出运行时 + `main.ml`，并用目标自己的 ocamlopt 编译;cmxa 机制、库扫描与二进制旁查找全部删除;十六个金测逐字节一致，发射的 `main.ml` 不变;孤立的发布布局二进制能构建金测子集。)
- [x] **T25.6** — 独立性审计与收尾：wasm 与 beam 记录为验证独立(无任务——证据在案);文档修正(`docs/toolchain.md`、`docs/toolchain-distribution.md`——用真实的 ocaml target 故事取代"源码安装带来 ocaml target");`benchmarks/results.md` 的 ocaml 列对独立运行时复测;收尾。 (2026-10-07 完成：wasm 与 beam 的证据记入 plan;两份工具链文档双语更正，doctor 删除 installation 行;基准套件在独立运行时上复测，ocaml 行落在机器观测噪声带内;plan 状态记为 done。)

步骤 25 完成(2026-10-07，T25.1–T25.6 于 `feat/target-independence`)：没有任何 target 从二进制旁或宿主构建树读取运行时;ocaml target 在 OCaml 工具链在 PATH 上的任何安装形态下、用孤立的发布布局二进制即可工作;typescript target 亦然;全部金测逐字节，`dune test` 全绿。

## M9 — For / While 循环

`CHECK.md` 已定案的循环面(2026-10-06)：保证的尾调用保留，`for` / `while` 加入其中。`for var i = 0; i < n; i = i + 1 { ... }` 无括号、恰好三个子句、头部的 `var` 作用域限定在头部与循环体;`while cond { ... }` 仅条件;`break` 与 `continue` 是绑定最近循环的裸语句;不加 `do`/`while`，不加 `+=`/`++`。动机：循环是向量化与 OpenMP 并行循环 rung(HPC 闸门)的原生形状，免去循环代码的尾位置证明负担，并与 `var` 自然搭配——而 var 逃逸规则(E4012)已挡住 Go 的循环捕获陷阱。设计记录在 `CHECK.md` 与 README;每个步骤的 plan 文件在步骤启动时编写。

### Step 26 — 循环表面：lexer、parser、checker、解释器

**前置：** Step 25。
**完成标准：** README 的循环示例经 `emo run` 逐字运行;CHECK.md 的演示范例(`for var i = 0; i < 100; i = i + 50`)先打印 `i = 0` 再打印 `i = 50`;千万次迭代的 `while` 栈保持平坦;每种拒绝——保留字用作标识符、缺子句、`;` 出现在 `for` 头之外、循环外的 `break`/`continue`——各有自己的诊断;`dune test` 全绿。

- [x] **T26.1** — 关键字：lexer 保留 `for`、`while`、`break`、`continue`;LSP 补全列表与 VS Code grammar 同步翻转;把这四个词用作标识符的代码得到清晰的保留字诊断。(2026-10-11 完成。)
- [x] **T26.2** — Parser：`while cond { }` 与三子句 `for`——不许省略，post 子句是赋值，`;` 是仅在 `for` 头内合法的记号，`while` 条件与 `for` 三个子句都设 `suppress_block_sugar`，使随后的 `{` 打开循环体而非粘成尾随块;四个语句的 AST 节点。(2026-10-11 完成。)
- [x] **T26.3** — Checker：头部 `var` 在现有深度模型下作用域限定于头部+循环体;`break`/`continue` 绑定最近的循环，循环外一律拒绝;`definitely_returns` 把循环纳入，使 `return` 可达性保持可靠;箭头块捕获头部 `var` 仍是 E4012。(2026-10-11 完成。)
- [x] **T26.4** — 解释器：四个语句进入 `eval_stmt`;迭代跑宿主循环、绝不递归——千万次迭代栈平坦;`continue` 先执行 `for` 的 post 子句;步数预算按每次迭代计一步。(2026-10-11 完成。)
- [x] **T26.5** — 示例与拒绝语料：`examples/loops`——演示范例、`while` 计数、`break`/`continue`、嵌套循环——经 `emo run` 金测;parser 与 checker 的拒绝语料钉住每一种拒绝。(2026-10-11 完成。)
- [x] **T26.6** — README 对齐：README(英文 + 中文)已按定案写好循环语法——对照实现核对，漂移处一并修正。(2026-10-11 完成。)

Step 26 收尾(2026-10-11，`feat/loops` 分支)：循环面在 lexer、parser、checker、解释器全链路落地，每个任务一个提交。`;` 成为正式 token，唯一合法位置是 `for` 头部(E2025);头部形状是解析期法则——init 必须是 `var`、post 必须是赋值、三个子句缺一不可(E2026)，所有子句解析时关闭块语法糖。checker 把循环拆成两层作用域——header 一层，body 是它的子层——因此头部 `var` 比 body 中任何箭头块浅一层，捕获它就是普通的 var 逃逸错误(E4012);`break`/`continue` 经 `loop_depth` 字段绑定最近的循环，箭头块把该字段清零(循环外为 E4022)，且任何循环形状都不算返回点。解释器每轮迭代是一个 OCaml 尾循环、body 每轮全新帧——千万次迭代实测栈平坦;`continue` 仍先执行 `for` 的 post 子句;步数预算计入每一次迭代——循环出现之后，受限配置档的终止性正靠它保证。`examples/loops` 经解释器金测;六个后端对循环语句响亮拒绝，留待 Step 27 下降。

### Step 27 — 循环上全部 target:IR 与六个后端

**前置：** Step 26。
**完成标准：** `examples/loops` 在 c、ocaml、typescript、wasm、beam、riscv64 上编译，每个 target 逐字节打印 `emo run` 的输出(金测入 CI);千万次迭代的循环在每个 target 上栈保持平坦;尾调用保证不被触动(`loops_tail` 不变);`dune test` 全绿。

- [x] **T27.1** — IR：循环语句进入 `emo_ir` 的 `stmt` 与 Ast→IR 降低——头部 `var` 降为循环作用域的可变绑定;一套节点，每个后端一个分支。(2026-10-11 完成;赋值降低改为最内层优先，头部 `var` 正确遮蔽同名模块级 `var`。)
- [x] **T27.2** — c：发射出的 C 自带的 `while`/`for` 与原生 `break`/`continue`;循环内的 `return` 走既有的分支到收尾路径。(2026-10-11 完成;`for` 用 `while(1)` 加 continue 标签使 post 先行;顺带修复动态重绑先释放后求值的未定义行为。)
- [x] **T27.3** — ocaml：原生 `while`/`for` 配既有的 `ref` 纪律表达头部 `var`;`break`/`continue` 经 plan 文件记录的唯一机制降低(done 标记或本地异常——落定，绝不静默回退)。(2026-10-11 完成;机制落定为每循环一对局部异常 `Break_N`/`Continue_N`。)
- [x] **T27.4** — typescript：发射体内原生 `while`/`for`;`break`/`continue` 用目标语言自己的。(2026-10-11 完成。顺带修复循环金测暴露的预存后端 bug：`stmts` 在链头之前发射链的其余部分——sprintf 参数从右往左求值——导致 `var` 的 ref 注册落在需要它的语句之后;现在链头先行发射。自尾调用的 driver 循环获得 `__emo_driver` 标签，使循环内的尾调用续接 driver，而不是 Emo 循环。)
- [x] **T27.5** — wasm：结构化控制流——`Loop` 加条件上的 `Br_if`;`break` 分支出循环块，`continue` 到循环头，post 子句先行执行。(2026-10-11 完成。`for` 降为 `block $exit { init; loop $head { test; br_if $exit; block $post { body } post; br $head } }`，因此 `continue` 落在 post 上、`break` 越过它离开;语句级 if 与 case 分派都会跟踪帧深度，使嵌套控制流内部的分支深度保持相对正确。)
- [x] **T27.6** — beam：循环降为尾递归的局部函数——条件守卫、循环体、带重绑变量的递归调用;`break` 穿线一个 done 标记。(2026-10-11 完成。每个循环是一个隐藏的模块函数，除头部 `var` 外还接收循环体读取或赋值的全部外层绑定，并在线程化的递归调用间传递;done 标志标记 `break`，`continue` 先执行 post。循环体发射为尾链——if 把其余部分编进自己的分支，跳转截断其后的死代码——因此每次跳转都是真正的尾调用;Core Erlang 的 `do` 只对其最后一个操作数做尾调用。)(另修复：单语句 `Assign_var` 路径在求值之前就注册了遮蔽绑定，导致 `n = n + 1` 读到它正在定义的那个变量。)
- [x] **T27.7** — riscv64：标号与条件分支——循环头是标号，`break`/`continue` 是跳转。(2026-10-11 完成。`while` 是 `head: test; beqz exit; body; j head`;`for` 在 body 与回跳之间放一个 post 标签，因此 `continue` 落在 post 上、`break` 越过它离开。头部 `var` 是一个帧槽，沿用既有纪律。值堆那套无回收 arena——与循环之前的尾递归惯用法共用——仍为长跑程序划界;本任务未改动它。)
- [x] **T27.8** — 金测与基准：`examples/loops` 上全部六个 target 金测列表;`benchmarks/results.md` 在 `loops_tail` 旁新增纯循环一行;CI 各组;收尾。(2026-10-11 完成。riscv64 target 补齐 `/` 与 `%`——`div`/`rem` 加零除中止——使示例能在该处启动;纯循环基准在 c target 与解释器之侧记录了 ocaml target 按构造即为动态的数字。)

步骤 27 收尾(2026-10-11，`feat/loops` 分支)：循环语句在全部六个 target 上完成降低，每任务一次提交。IR 承载 While/For/Break/Continue，头部 `var` 是循环作用域的可变绑定;赋值降低按最内层优先解析，使头部 `var` 在同名模块级 `var` 之下仍更新自身。c 发射自己的 `while` 与一个 `while(1)` 形式，其 continue 标签执行 post;ocaml 采用 ref 纪律，每循环一对局部异常;typescript 用目标原生的 `for`，并为尾调用加一个带标签的 driver 循环;wasm 降为 block/loop/br_if 加一个 post 块;beam 把每个自由变量经一个隐藏的递归函数线程化，配 done 标志;riscv64 用标签与跳转——并补齐 `/` 与 `%` 使示例可启动。`examples/loops` 在全部六个 target 加解释器上金测通过，纯循环基准行在 c target 之侧记录了 ocaml target 按构造即为动态的数字。

## M10 — 错误处理

`CHECK.md` 已定案的错误模型(2026-10-11)：预期内的失败是值——来自内置 `R` 枚举的 `(R.ok, value)` / `(R.error, reason)`——用 `case` 匹配，或用绑定模式断言绑定(`const (R.ok, body) = f()`);违例抛出唯一的 `Exception` 类，抛出即结束进程——任何 target 都没有 catch 构造。`R` 位于规格层(`CHECK.md`，类型分层)，包括 riscv64 在内的每个 target 都获得它;stdlib 迁移把 ~220 处 raise 逐包挪到新约定。设计记录在 `CHECK.md` 与 README(双语);每个步骤的 plan 文件在步骤启动时编写。

### Step 28 — 错误处理表面：R、绑定模式、raise 纪律

**前置：** Step 27。
**完成标准：** README 的异常示例经 `emo run` 逐字运行;错误元组流入 `const (R.ok, body)` 时进程以 case 无匹配的运行时错误结束;`raise "str"` 与 `raise user` 各有自己的诊断;内置名 `R` 与 `Exception` 拒绝用户重复声明;未捕获报告打印非空 `data`;`dune test` 全绿。

- [x] **T28.1** — 内置 `R { ok, error }`：绑定在 checker 根环境与解释器全局帧(走 `Exception` 的先例);`R.ok` / `R.error` 在枚举成员已通行的每一处构造与模式匹配;`enum R` / `class R` 报保留名诊断。
- [x] **T28.2** — Parser：`const`/`var` 接受完整模式代替名字(`Ast.Binding` 携带它);`const (` 不再是硬错，不破坏任何文法。
- [x] **T28.3** — IR：模式绑定脱糖为单臂 `case` 包住块的剩余部分——没有新 IR 节点，六个后端只见既有节点。
- [x] **T28.4** — Checker：模式绑定经 `check_pattern` 对初始化式的类型检查;`raise` 的操作数必须是 `Exception` 实例(其余各有自己的 E-code);未捕获诊断附加非空 `data`。
- [x] **T28.5** — 解释器：模式绑定求值，不匹配走 case 无匹配的运行时错误;raise 操作数纪律的运行时面;未捕获格式变化的既有金测重录。
- [x] **T28.6** — 示例与拒绝语料：`examples/errors`——README 示例逐字(ok/error 匹配、断言绑定、违例抛出)——经 `emo run` 金测;匹配示例在全部六个 target 逐字节金测(riscv64 跑匹配的一半;其 raise 拒绝不变);拒绝语料钉住每一种新诊断。
- [x] **T28.7** — README 对齐：README(英文 + 中文)已按定案写好——对照实现核对，漂移处一并修正。

### Step 29 — stdlib 迁移：元组替换 raise，逐包进行

**前置：** Step 28。
**完成标准：** 每个标准库包的数据性失败返回 `(R.error, reason)`，只有契约违例抛出;每个包在其声明的 target 上金测全绿;`dune test` 全绿。

- [x] **T29.1** — `file` + `os`：open/read/write 与权限缺失、路径不存在返回元组;原生 raise 点(os 运行时，interp + ocaml + c)改为返回;waitpid 解码不动。
- [x] **T29.2** — `json` + `yaml`(+ `internal/float`)：解析与访问器失败返回元组——最大的两处，约 150 个点。
- [x] **T29.3** — `xml` + `base64` + `bufio` + `slog` + `http` + `sync`：同样的分界;`http` 的连接被拒/解析失败/超期按 README 网络节改为元组。(`xml`/`base64` 的解码失败与 `net` 全表面返回元组;`bufio`/`slog`/`sync` 保留 raise——每一处都是调用方失误。)
- [x] **T29.4** — 金测：每个被触及包的错误路径 fixture 重录为匹配 `(R.error, why)`;包金测在全部声明 target 上全绿。
- [x] **T29.5** — 文档：`docs/stdlib/` 各包页面(及中文镜像)措辞 raise → 返回;错误消息表更新。

### Step 30 — 检查器严格化：Box 类型化与跨模块值签名

`feat/checker` 上的检查器专项(2026-10-11)：循环专项记下的两处分歧，以及揭开失察后暴露的问题。定案见 CHECK.md。

- [x] **T30.1** — `Box.new` 类型化为 `Box[T]`：在 `List.new`/`Map.new` 之侧补上构造器特判，`read`/`replace` 按单元类型受查，其余成员——包括裸成员访问——在检查期拒绝(裸 `x.v` 分歧;此前 stdlib 的 Box 状态完全失察)。接收者一旦带上类型，两处 c 侧预存偏差随即现形：`emo_box_replace` 返回 box 本身，而其余所有 target 都返回新值(已对齐);发射器的 `to_string` 分派臂劫持了静态类型的实例接收者，打印调试 repr 而不调用类自己的方法(实例先按类分派，无同名方法时才走内建转换)。
- [x] **T30.2** — 跨模块值签名：def 与 foreign 按声明的 `FuncType`、const/var 按初始化表达式的类型、`emo` 组进程序级注册表——全部在类型表之侧预注册。限定调用经 `check_apply` 受查;裸成员读取要么解析出类型、要么静态报 E5004;组成员获得类型(此前连同模块的裸 `Math.tau` 都是 Unknown);局部名遮蔽同名模块，与运行时规则一致。顺带落地两个预存 bug：`longest_module_prefix` 走的是路径的后缀而非前缀;空点路径被当成模块前缀——任何非简单接收者上的裸成员访问(`foo(1).field`)恒为 Unknown。
- [x] **T30.3** — 项目检查下，解析不到任何类型、组或模块的大驼峰值名在书写处报 E4003(运行时携带值的内建名保持合法);单文件视图保持旧的沉默，与它看不见的所有跨文件缺口一致。json/yaml 接口声明 `get`(自引用签名;json 补齐四个标量类的 raise 型变体，与类已有的回答一致)。checker 与 project 测试;CHECK.md 条目;全部 target 金测绿。

## M11 — 标准库

随编译器交付的 stdlib 自成里程碑：每个步骤一个包，各自带上 API 参考与可运行金测。步骤从 `json`(31)排到 `bufio`(37)，其后是原生绑定包 `sqlite3`(38)与 SQL parser `sql`。

### Step 31 — 标准库：`json` · `plan/step-31-stdlib-json.md`

**前置：** Step 11(包)+ Step 25(target 独立)。
**完成标准：** `require "json"` 在编译器交付的每个 target 上解码与编码 JSON 且逐字节一致——严格、携带偏移的错误，数字精确往返，值树是普通 Emo 数据、跑在共享运行时上，除 typescript UTF-8 bytes 修复外零按 target 的运行时工作;六条路径全部金测;`dune test` 全绿。

- [x] **T31.1** — 规格与骨架：包 `stdlib/registry/json/0.1.0`(覆盖五个已测 target 的 `package.emo`;`json.emo` 带值模型——`JsonKind`、`Json` 接口、七个载荷类、各工厂;`internal/float.emo` 承载数值机制)，重新构建时内嵌。验证：工厂构造的值可编码，解释执行。(2026-10-09 完成。)
- [x] **T31.2** — typescript bytes 修复：ts 前奏里 `to_bytes` 按 UTF-8 编码、`Bytes.to_string` 按 UTF-8 解码;全部既有 ts 金测逐字节。(2026-10-09 完成：解释器、c、typescript 就非 ASCII 往返达成一致。)
- [x] **T31.3** — 解码器：逐字节的扫描器加递归下降解析器，按 RFC 8259 文法——转义含代理对、精确的 `Int64`/`Float64` 数字、深度上限、带偏移的错误。(2026-10-09 完成：decode 对小数只舍入一次，就近取整、平局取偶——`strtod` 的答案——经 `internal/float.emo` 里的精确长除法实现。)
- [x] **T31.4** — 编码器：紧凑与 pretty 两种形态;字符串转义;整数走 `Int64.to_string`;最短往返浮点格式化器。(2026-10-09 完成：π 打印 `3.141592653589793`，最小非规格化数打印 `5.0e-324`，最大值打印 `1.7976931348623157e+308`;浮点数永远看得出是浮点数。)
- [x] **T31.5** — 金测示例：`examples/json_demo` 接入解释器 bootstrap 与 typescript 金测列表(共用一份 `expected.txt`);c、wasm、beam 等下方的跨模块后续。(2026-10-09 完成。)
- [x] **T31.6** — 边界 fixture：`examples/json_edge`——转义矩阵、代理对、512 数组上限的往返、重复键、数字边界、往返、pretty 形态——接入解释器 bootstrap 列表。(2026-10-09 完成;揪出紧凑编码器缺失的空容器守卫。)
- [x] **T31.7** — 文档与收尾：`docs/stdlib/json.md` 及 zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 31 收尾(2026-10-09，`feat/stdlib` 分支)：`require "json"` 在解释器、ocaml target、typescript target 上解码与编码逐字节一致——金测 `json_demo`(bootstrap + ts)与 `json_edge`(bootstrap)全绿，`dune build @fmt` 与 `dune test` 端到端全绿。这个包是普通的纯 Emo;c、wasm、beam 仍被一个检查器步骤挡住——跨模块类型名("cross-module types stay unchecked this step"，步骤 10)——最小复现与本步骤已落地的后端修复记录在 `plan/step-31-stdlib-json.md`。随本步骤落地的编译器修复：按文件键控的 span 类型表(多模块类型互窜)、typescript 尾调用重写的实参临时变量 + 字符串转义 + 接口分隔符、c 的 `emo_send` 实参数组 + 未知接收者的 vtable 回退 + 互尾调用簇的入口分派、wasm 接口分派的 `Ref_cast` + 字段显示名解析。

### Step 32 — 标准库：`yaml` · `plan/step-32-stdlib-yaml.md`

**前置：** Step 31(json 包——本包沿用的树设计与浮点机制)。**完成标准：** `require "yaml"` 在检查器支持的 target 上解码与编码 YAML 1.2(core schema)且逐字节一致——块/流样式、带引号标量配 YAML 转义集、块标量配 chomping、重复键后者胜、数字打满边界;解释器/ocaml/typescript 金测全绿;c、wasm、beam 等与 Step 31 共享的跨模块类型后续。

- [x] **T32.1** — 包与解析器：`stdlib/registry/yaml/0.1.0` 重新构建时内嵌;值模型、块/流解析器。(2026-10-09 完成。)
- [x] **T32.2** — 编码器：块样式;无歧义时用 plain 字符串;空容器的流形态。(2026-10-09 完成。)
- [x] **T32.3** — 金测：`examples/yaml_demo`(bootstrap + typescript)与 `examples/yaml_edge`(bootstrap)。(2026-10-09 完成。)
- [x] **T32.4** — 文档：`docs/stdlib/yaml.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 32 收尾(2026-10-09，`feat/stdlib` 分支)：yaml 包沿用 json 包的树设计，在解释器、ocaml、typescript 上金测全绿;c、wasm、beam 仍被与 Step 31 共享的跨模块类型检查器步骤挡住。本包还揪出 typescript 运行时的字段遮蔽方法分派 bug(已在 `ts_runtime.ts` 修复：自有属性不是函数时，E.method 现在会落到原型的方法上)。

### Step 33 — 标准库：`xml` · `plan/step-33-stdlib-xml.md`

**前置：** Step 31(json 包——本包沿用的树设计与字节扫描器模式)。**完成标准：** `require "xml"` 在已验证 target 上解码与编码良构 XML 且逐字节一致——带引号属性的元素、自闭合形式、五个实体加字符引用、CDATA 作原始文本、注释 / PI / 声明 / DOCTYPE 跳过、混合内容、带偏移的错误;解释器/ocaml/typescript/c 金测全绿;wasm 与 beam 等与步骤 31–32 共享的跨模块类型后续。

- [x] **T33.1** — 包、值模型与解码器。(2026-10-09 完成。)
- [x] **T33.2** — 编码器。(2026-10-09 完成。)
- [x] **T33.3** — 金测：`examples/xml_demo`(bootstrap + c + typescript)与 `examples/xml_edge`(bootstrap)。(2026-10-09 完成。)
- [x] **T33.4** — 文档：`docs/stdlib/xml.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 33 收尾(2026-10-09，`feat/stdlib` 分支)：xml 包——三个格式包里最轻的(XML 全是文本，没有浮点机制)——在解释器、ocaml、typescript 以及 c 上金测全绿(xml_demo 挂上 c_goldens 列表)。本包还揪出三个格式包共有的 exact-buffer `to_string().substring(byte_count)` 越界模式(修复：恰好填满的缓冲直接返回 `to_string()`)。wasm 与 beam 仍被跨模块类型检查器步骤挡住。

### Step 34 — 标准库：`os` · `plan/step-34-stdlib-os.md`

**前置：** Step 23(c target)与 Step 25(target 独立——独立 ocaml 运行时同样需要这套分派)。**完成标准：** `require "os"` 给程序进程身份、fork / execv / waitpid / _exit、管道、裸的无缓冲 fd 文件 IO 与目录面;每个失败的调用抛异常并点名系统调用;waitpid 以纯 Emo 解码器应答内核的原始 16 位状态;list_dir 以字节序排序返回名字，不带 `.` 与 `..`;解释器/ocaml/c 金测全绿;ts/wasm/beam 按 targets 声明拒绝该包。

- [x] **T34.1** — checker 签名、`os_` 运行时实现前缀、解释器的 Unix 后端分派。(2026-10-09 完成。)
- [x] **T34.2** — c 运行时的 `emo_os_*` POSIX 实现与 c 发射器的分派。(2026-10-09 完成。)
- [x] **T34.3** — 独立 ocaml 运行时的分派。(2026-10-09 完成。)
- [x] **T34.4** — 包本体：薄封装、wait 状态解码器、fork/pipe 纪律。(2026-10-09 完成。)
- [x] **T34.5** — 金测：`examples/os_demo` 挂上 bootstrap 与 c_goldens 列表。(2026-10-09 完成。)
- [x] **T34.6** — 文档：`docs/stdlib/os.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 34 收尾(2026-10-09，`feat/stdlib` 分支)：os 包——net 之后第二个运行时后端的包，也是第一个伸进进程机制的——在解释器、ocaml、c 上验证;os_demo 金测演练 fork+pipe+waitpid(子进程经 _exit 以 7 退出，父进程解码原始状态)以及裸 IO 与目录面。与格式包不同，os 跨模块只用原生类型，所以 c target 无需跨模块类型检查器步骤即可带走它;ts/wasm/beam 由包的 targets 声明拒绝。

### Step 35 — 标准库：`base64` · `plan/step-35-stdlib-base64.md`

**前置：** Step 31(json 包——字节扫描器纪律)。**完成标准：** `require "base64"` 以标准字母表加 `=` 填充编码，解码严格——只收字母表、填充只出现在末尾分组、零填充位规范——每次拒绝都给出违规字节偏移;金测挂全部五个列表(bootstrap、c、typescript、wasm、beam)，处处逐字节一致。

- [x] **T35.1** — 包本体：双向的算术字母表、严格解码器、带偏移的错误。(2026-10-09 完成。)
- [x] **T35.2** — wasm 修复：`&&`/`||` 左操作数补 cast 与零长度字节拷贝守卫。(2026-10-09 完成。)
- [x] **T35.3** — beam 修复：逻辑运算符、元组索引与 `Make_exception`。(2026-10-09 完成。)
- [x] **T35.4** — 金测：`examples/base64_demo` 挂全部五个列表。(2026-10-09 完成。)
- [x] **T35.5** — 文档：`docs/stdlib/base64.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 35 收尾(2026-10-09，`feat/stdlib` 分支)：base64 是第一个挂满五个金测的标准库包——本步骤还揪出四个从未被已发布示例触及的潜在后端 bug:wasm 的 `&&`/`||` 左操作数漏了 `ref.cast`(这正是把 json/yaml/xml 挡在 wasm 金测之外的墙)、wasm 的零长度字节拷贝是会在 `"".to_bytes()` 上陷阱的 do-while、beam 的逻辑运算符对两个布尔调用 `emo_add`、beam 的元组索引对 Erlang 元组用 `lists:nth`;beam 还补上 `Make_exception`(异常对象即其消息)。json/yaml/xml 的 wasm 闸门应对照这些修复重验——`&&` 之墙已倒，但它们的跨模块类类型可能仍被 step-31 后续挡着。

格式包后端后续(2026-10-14，`develop` 分支)：重验完成——`json_demo`、`yaml_demo`、`xml_demo` 现已挂上 wasm、beam、c 三个金测列表。`String.substring` 在 wasm 与 beam 上都没有运行时;wasm 补了边界内的字节拷贝，beam 补了在解释器范围检查之后的 `binary:part/3`。其后浮出两个 wasm 类 bug:class-pad 公式 `ordinal * (max_fields + 1) + field_count` 让(序号 0， 1 个字段)与(序号 1， 0 个字段)得到同一个两字段结构，于是 WasmGC 合并了两者的 RTT，`ref.test` 无法区分 `YamlNull` 与 `YamlBool`(解码出的 null 答成了 `YamlBool`，看起来像分派 bug);现在每个类的字段总数固定为 `(ordinal + 1) * (max_fields + 1) + 2`，按类唯一，且避开两个全 anyref 的运行时形状。此外 运行时里的 `get` 方法在两个 target 上都遮蔽了每个类的 `get` 方法(`doc.get("k")` 被降为 Bytes 索引);两个后端现在都在运行时判定 Bytes/实例，回退到 Bytes 访问器。

### Step 36 — 标准库：`slog` · `plan/step-36-stdlib-slog.md`

**前置：** Step 35(base64——纯原生类型的表面形状)。**完成标准：** `require "slog"` 每条记录打一行，logfmt 或 JSON，按最低级别过滤;logger 是普通的值——一个携带名称、级别、格式的不透明句柄——attrs 是键严格限于单一字母表的 `Map[String, String]`，金测挂 bootstrap、c、typescript 列表且逐字节一致;wasm 与 beam 在其运行时实现 `Map` 之前拒绝该包。

- [x] **T36.1** — 包本体：有序级别与两种格式、句柄打包/解析、logfmt 与 JSON 渲染器、严格键与精确错误。(2026-10-09 完成。)
- [x] **T36.2** — 金测：`examples/slog_demo`——两种格式、过滤、子 logger、引号与转义、UTF-8、`enabled`——挂 bootstrap、c、typescript 列表。(2026-10-09 完成。)
- [x] **T36.3** — 文档：`docs/stdlib/slog.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 36 收尾(2026-10-09，`feat/slog` 分支)：slog 是第一个金测零编译器改动的标准库包——step-35 的 wasm/beam 修复顶住了，interp/ocaml/c/typescript 上的 `Map` 扛起整个表面。设计回答的是"没有框架的 logger"：句柄把 `name/level/format` 摆在明处，包自身不持任何状态;记录不带时间戳(无时钟——输出确定，有时间的调用方把它作为属性传入);属性键严格限于与句柄百分号转义共享的同一字母表。manifest 声明今天可用的三个 target,wasm/beam 的 `Map` 缺口补上后加宽。

### Step 37 — 标准库：`bufio` · `plan/step-37-stdlib-bufio.md`

**前置：** Step 36(slog——金测零编译器改动的形状)。**完成标准：** `require "bufio"` 经固定大小缓冲、架在两个单方法结构接口上读写——`Reader` 有行、分隔符、peek、discard 与一级 unread;`Writer` 有合并写、显式 flush、绝不静默丢弃——fd 与内存适配器覆盖具体流，金测挂 bootstrap 与 c 列表且逐字节一致，c 后端的跨模块分派可靠(实例经自己的 vtable 应答、且只求值一次，Void 方法语句保住其调用)。

- [x] **T37.1** — 包本体：两个接口、四个适配器、`Reader` 与 `Writer` 表面、严格尺寸与精确错误。(2026-10-09 完成。)
- [x] **T37.2** — 金测：`examples/bufio_demo`——内存流、真正 flush 的 8 字节缓冲文件写、经两个叠层 reader 读回——挂 bootstrap 与 c 列表。(2026-10-09 完成。)
- [x] **T37.3** — c 后端修复：无类型接收者的运行时分派(`emo_dynamic_builtin` + 运行时方法表)、接收者表达式只求值一次、Void 语句方法的发射。(2026-10-09 完成。)
- [x] **T37.4** — 文档：`docs/stdlib/bufio.md` + zh-CN 镜像;`dune build @fmt` 与 `dune test` 全绿。(2026-10-09 完成。)

步骤 37 收尾(2026-10-09，`feat/bufio` 分支)：bufio 是第一个状态以 Box 住在普通类里的标准库包——缓冲、游标、数据源、上次读到的字节都活在 `Box` 中，类在其周围保持不可变。本步骤揪出 c 后端跨模块方法调用路径的三个潜在 bug：把用户类上的 `read_line` 劫持到 socket 实现的名字劫持、接收者表达式被分派求值多达三次、Void 方法语句被编译成空。三处都已在运行时分派(`emo_dynamic_builtin`)修复——它只求值接收者一次，并在任何运行时方法之前把实例交给其 vtable。本包骑在 `os` 上，manifest 声明 ocaml 与 c target，待那些表面到达其他运行时再加宽。

### Step 38 — 标准库：`sqlite3` · `plan/step-38-stdlib-sqlite3.md`

**前置：** Step 23(c target 的直接 C ABI)+ Step 24(内嵌 stdlib)。
**完成标准：** c target 上 `require "sqlite3"` 打开数据库、执行 DDL、准备语句、绑定 int / float / text / null 参数并读取带类型列——消费方无需 `--cclib`、无需手工编译 shim;manifest 的 `link` 字段与随包携带的 `.c`/`.h` 源码随之落地;其他 target 一律拒绝(解析期 `targets` 闸门，或非 c 构建期的 E5007)，解释器运行时拒绝(E3009);`dune test` 全绿。

- [x] **T38.1** — manifest 的 `link` 字段：解析(严格、可选、仅裸库名)与测试。
- [x] **T38.2** — 包可携带 `.c`/`.h`：`Registry.collect_files` 与 `gen-stdlib-data.sh` 收集并内嵌它们;publish 与 checksum 流程不变。
- [x] **T38.3** — 构建接线：`load_deps`/`compile_inputs` 收集每个依赖的 C 源码与链接库;c target 的 cc 调用与缓存键纳入它们;非 c 闸门(E5007)。
- [x] **T38.4** — `sqlite3` 包：manifest、`internal/ffi.emo`、`emo_sqlite3_shim.c`、`Database`/`Statement` 公开表面。
- [x] **T38.5** — c target 上的 `examples/sqlite3_demo` 金测(以 sqlite3 探针为门，与 `cc_available` 并列)，外加 `test/emo_project` 里的原生依赖测试。
- [x] **T38.6** — 文档：CHECK.md 条目、README(+ zh-CN)、`docs/c-backend.md`(+ zh-CN)、`docs/stdlib/sqlite3.md`(+ zh-CN)、stdlib 巡览。

Step 38 收尾(2026-10-12，`feat/sqlite3` 分支)：包系统学会携带原生代码——manifest 新增可选 `link` 字段(仅裸库名;旗标或路径形状的条目报 E5103)，`.c`/`.h` 源码随包树进入收集、校验和、内嵌与发布——于是 c target 自行编译并链接依赖的原生输入，消费方零旗标。`sqlite3` 是首个消费者：以 `foreign def` 绑定随包携带的精确 ABI shim(`emo_sqlite3_shim.c`，每个签名只有 `int64_t`/`double`/`bool`/`const char *`)，仅 c target，按 `os` 约定 raise，直到错误处理迁移落地。

---

## M12 — 可视化(`plot`)

T0 已落地：`plot` 把柱状图渲染成 SVG，在全部五个宿主 target 上逐字节一致，构建在内部 `Buffer`、标度/刻度、带 `SvgRenderer` 的 `Renderer` 接口，以及声明式的 `figure`/`axes`/`mark` 值之上。数值底座与 `math` 包(sequencing A)已完成。本 milestone 完成设计的 sequencing B–E:T0 表面的其余部分、`Table` 与通道(channels)、T1 数据集图表，最后是终端与 PNG 渲染器。设计与定案记录在 `docs/visualization.md`;包当前表面在 `docs/stdlib/plot.md`;本工作触及的语言使能项在 `docs/temp-visual-check.md`。范围之外(decision 9)：交互/GUI 图表、EmoUI 画布、3D、动画。每个步骤的 plan 文件在步骤启动时编写。

### Step 39 — 绘图所需的编译器与语言使能项 · `plan/step-39-plot-enablers.md`

与绘图各步骤相互独立;每一项要么解除下面工作的阻塞，要么降低其风险。
**完成标准：** 使能项自身的测试通过，且受影响的绘图代码用上它。

- [x] **T39.1** — 精确类型化 `self.field`(`docs/temp-visual-check.md` 的 R2)并同步发射器，使 mark 的样式字段不必再扁平存储。今天在动态接收者上读取原生类型字段仍会被装箱，而发射器只按表达式的静态类型来决定原生/动态路径。
- [x] **T39.2** — 与运行时方法同名的类方法不被遮蔽(R3)。`length` 在每个目标上都由实例自己的方法作答;`examples/length_method` 是回归。
- [x] **T39.3** — `math` 的可选原生快路径：在 `c`/`ocaml` 上分设 `*_native` 的 `foreign def` 函数(`math.exp` 纯净且逐字节一致，`math.exp_native` 为钉定的快路径;decision 15)，并记明其 target 钉定。在非原生目标上这些定义是惰性的：解释器在调用时抛 E3009，发射器拒绝调用。`examples/math_native` 是回归。
- [x] **T39.4** — 归档并修复绘图 spike 撞上的 `ocaml` 特化缺陷(`non-native expression in specialized body`、`Type_ref`)，使特化后的原生体与解释器下降结果一致。原生发射器现在下降类型值、枚举成员、字段读取和 def 值(后者仅当其 def 被特化，包装函数与原生递归组同组);容器字面量退出谓词，这些函数保持动态。`examples/specialize_shapes` 是回归。

### Step 40 — T0 收尾：连续轴与其余 mark

**前置：** Step 39 可选(T39.1 让样式类更好写)。
**完成标准：** `examples/plot_demo` 增加 line/scatter/area/histogram 面板，并在全部五个 target 上逐字节一致;`dune test` 全绿。

- [x] **T40.1** — 把 `Mark` 接口从分类式的 `y_max`/`bands`/`x_labels` 扩展出去(连续的 x 与 y 范围、`y_min`、`DrawContext` 所需的点/线图元)，并让 `Bar` 保持首个实现。
- [x] **T40.2** — `plot.mark.line` 与 `LineStyle`。
- [x] **T40.3** — `plot.mark.scatter` 与 `ScatterStyle`。
- [x] **T40.4** — `plot.mark.area` 与 `AreaStyle`。
- [x] **T40.5** — `plot.mark.hist`(分箱计数)与 `HistStyle`。
- [x] **T40.6** — `Axes` 绘制：连续 x 标度、从每个 mark 的范围推断出的 y 域，以及逐 mark 分派(取代今天只支持柱的 `first_labels`/`bands` 路径)。
- [x] **T40.7** — 示例与金测：每个新 mark 一张图，全部五个 target 逐字节。

### Step 41 — 图形保真：标度、域、图例、网格、主题、颜色

**前置：** Step 39–40。
**完成标准：** T0 值已声明的每个字段都被渲染出来——对数标度、域、网格、图例、主题——且 `DrawContext` 按 `Renderer` 接口类型化，而非 `SvgRenderer`。

- [x] **T41.1** — `Scale.log`：对数轴，刻度位置与格式正确。
- [x] **T41.2** — `Domain.auto` / `Domain.fixed`：`Axes` 上的域字段，以及从 mark 推断(decision 19)。
- [x] **T41.3** — `with_legend` 的图例渲染(decision 20 的绘制顺序规则;分面(faceting)下共用一份图例，T41.7)。
- [x] **T41.4** — 从 `Figure.grid` 渲染网格，由主题的网格样式驱动。
- [x] **T41.5** — `Theme` 作为 `Figure` 上的值(背景与前景，网格/轴/标题/标签样式，调色板、colormap、间距、默认尺寸;decision 24)，配 `with_theme`。
- [x] **T41.6** — `plot.rgb` 校验 0–255 范围，裸三元组在绘制时校验(decision 21)，叠在 T41.5 colormap 的 `Float64` 插值之上;`color` 通道按列类型分派随 T42.3 的通道落地(decision 24)。
- [x] **T41.7** — 分面(faceting,decision 23)的图这一半：`rows × cols` 面板网格、主题间距分隔、多出的格子留空、`Share.all` 让每个面板画在并集域上、图题居网格上方;排序水平、逐面板水平标注、单份共享图例随图表层落地(T43.6，经 T42.3 的 `facet_*` 通道)。
- [x] **T41.8** — 把 `DrawContext` 与具体 `SvgRenderer` 解耦：按 `internal` 的 `Renderer` 接口类型化，好让终端或栅格渲染器接入(Steps 44–45 的前置)。

### Step 42 — Table 与通道

**前置：** Step 40。
**完成标准：** `plot.table` / `plot.table_missing` 构建出经校验的 `Table`，图表层通过词表解析通道。

- [x] **T42.1** — `enum Presence { present, absent }` 与用于缺失数字的并行 `Map[String, Array[Presence]]`，统计跳过 `absent` 项(decision 25)。类型公开在 `plot` 根上;数值列经 `plot.observed` 读取，丢掉 `absent` 条目，presence 数组与值不等长时 raise。已验证六条路径——interp、c、ocaml、ts、wasm、beam——跳过与不匹配抛错逐字节一致。(`observed` 落地时是 `internal.stats.observed`;2026-10-20 的重构把它挪到根上，让统计模块不再引用包根——根调用进来，模块图只能弯一次。)
- [x] **T42.2** — `plot.table(numbers, labels)` 与 `plot.table_missing(numbers, presence, labels)`：列式 `Table`，形状违例抛出(decision 4/10)。两个构造器共享同一套形状检查——没有名字被两种列同时认领、所有列同一个长度、每个数值列旁边各有一条 presence 列且无游离项——访问器按列的种类受查(`number` / `presence` / `label`，旁边是 `rows` 行数)。已在六条路径上验证——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增加了表一节)，八个形状违例在每条路径上抛出同一条消息。打印 presence 列暴露了枚举 `to_str` 的缺口：`ts` 渲染全限定名，`wasm`/`beam` 干脆没有渲染;三者现在都渲染裸成员——解释器的规则——金测逐字节成立。
- [x] **T42.3** — 通道 `Map[String, String]`(decision 16)：词表 `x`/`y`/`color`/`size`/`marker`/`dash`/`facet_row`/`facet_col`，未知通道报错，每族只读它支持的通道——并接手 T41.6 的按列类型 `color` 分派(经主题的 palette 与 colormap,decision 24)。检查落在 `internal/channels.emo`——词表与逐族读取(关系图全套;分布图与类别图不带点样式通道;矩阵图只读分面)，外加字节序比较与 `sorted_levels`(类别列取 palette 色所经的排序，因为 `String` 只答 `==`、不答 `<`)。分派以 `plot.channel_colors(table, name, theme)` 公开在根上：类别列按水平的排序位置经 palette 取色，数值列把在场值在跨度上归一化后经 colormap 取色(常数列落在低端)，缺席槽位同样以低端占位。六路验证——interp、c、ocaml、ts、wasm、beam——happy 输出与五条 raise 消息逐字节一致：未知通道、两例族违约、未知列、全缺席的 color 列。demo 增设通道段;接收映射的图表函数随 Step 43 到来。(2026-10-20 的图表层把逐族读取换成了逐图检查——每张图自带支持清单，因为同族各图读的美学通道不同——四个族包装随之删除，不支持的通道报错时点名具体的图。)

### Step 43 — T1 数据集图表

**前置：** Step 41–42。
**完成标准：** decision 17 里的每个 `plot.*` 图表都在 T0 mark 上实现，fixture 在全部五个 target 上逐字节一致。

- [x] **T43.1** — 统计：描述统计、分箱、KDE、ECDF、箱线统计，以及带置信带的 OLS;`normal_quantile` 与 `normal_cdf` 作为 `plot` 内部(decision 13)。落在 `internal/stats.emo`：`sort`(ArrayBuilder 上的自底向上归并排序)、`quantile`、`describe`、`histogram_bins`(复用 `hist` mark 的 `bin_index`，列与 mark 的分箱恒一致)、`ecdf`、`box_stats`(Tukey 须与离群点)、`ols` 与 `ols_band`(大样本置信带，临界值来自 Acklam 的 `normal_quantile`)、`normal_cdf`(Zelen–Severo)，以及 KDE 背后的 `exp`——按 `scale.log10` 的先例内化，`plot` 保持零依赖。已验证六条路径——interp、c、ocaml、ts、wasm、beam——手算核对值与抛错路径逐字节一致。
- [x] **T43.2** — 关系型：`plot.scatter`、`plot.line`、`plot.reg`。每个图把表经通道映射读取，应答一整个 `Figure`——一个 axes，用通道的列名做标签，装着映射建出的 mark。`x` 与 `y` 必备且为数值;任一列缺席的行剔除，剔完没有可画的行直接 raise。读取按图而定——scatter `color`/`size`/`marker`，line `color`/`marker`/`dash`，reg 只读那一对——图不读的通道直接 raise。`color` 分派承接 T42.3 的：类别列把行拆成每个排序水平一条系列(palette 取色，图例以水平命名，两个分组通道共享的水平只命名一次)，数值列经 colormap 给散点逐点取色——这让 `Scatter` mark 长出逐点颜色与尺寸覆盖，`size` 通道的跨度归一化读法与之相同(样式尺寸的一半到一倍半)。分组通道读类别列，按水平挑选 marker(六种形状绕环)与 dash(四种线型);组按各通道水平的组合成形、按排序位置排列。折线按行自身顺序画每条系列——行序即意图。`reg` 画点、OLS 直线(`fit`)，以及先画的 95% 置信带，经 `ols_band` 在保留跨度上取五十个网格点——这给 `plot.mark` 带来第六个 mark `band`(一个多边形，上曲线正向、下曲线反向，工厂检查等长与升序)。分面通道通过检查、但在图表层的面板拆分落地之前直接 raise。已验证六条路径——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增设关系型一节：带 size 通道的分组散点、双水平带 dash 的折线、带置信带的 reg)，十三条 raise 消息逐字节一致。落地 demo 暴露并连带修复两个 beam 运行时缺陷：`emo_g6_sci` 用 `string:trim(二进制, trailing, 二进制)` 做裁剪——第三参应是字符列表，凡 %g 形态需要科学计数法的浮点一律 function_clause(KDE 的小密度值是第一批画出的这类数);%g 小数尾巴保留了 Erlang `compact` 的末尾 `.0`，而解释器的 %g 说 `204`，已剥离。
- [x] **T43.3** — 分布型：`plot.hist`、`plot.kde`、`plot.ecdf`、`plot.box`、`plot.violin`。前三个读一个数值列——经新的单 `x` 读取必备——并经 T43.2 的分组按 `color` 水平各画一个 mark、水平按排序排列：`hist` 数进横跨保留值共同范围的等宽箱、箱数取计数的平方根、各水平共享一套网格;`kde` 每水平一条密度曲线，带宽由 Silverman 经验法则给出(新 `internal.stats.silverman`：0.9 × min(σ， IQR/1.34) × n^(−1/5)，五次方根走内化的 `exp` 与 `scale.log10`，值不铺开的列直接 raise);`ecdf` 画阶梯线，每个值的累积比例在值处抬升。`box` 与 `violin` 落在 `x` 列的水平上——那里给数值列直接 raise——把每个水平的 `y` 经 Tukey 统计概括：`box` 画须、四分位箱、中位线与离群点，`violin` 每水平一条镜像密度、带宽与网格形状同 Silverman、密度按整行归一化——值不铺开的水平 raise 时点名水平。两者给 `plot.mark` 带来两个 mark：`BoxPlot`(因语言的 `Box` 容器而改名)与 `Violin`，类别面上的扁平平行数组，工厂检查等长。`box` 与 `violin` 目前不读 `color` 通道。已验证六条路径——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增设分布型一节：双班分数表过全部五图)，十条 raise 消息逐字节一致。
- [x] **T43.4** — 分类型：`plot.bar`、`plot.count`、`plot.strip`、`plot.point`。四者都落在 `x` 列的水平上——那里给数值列直接 raise。`bar` 与 `point` 需要 `y` 通道，把每个水平的在场值按均值聚合——每水平一根柱;point 是沿 band 排序顺序行走、逐个盖章的均值连线。`count` 完全不需要 `y`：每水平一根柱，高度是该水平的行数。`strip` 在各 band 中心画原始点，经 T43.2 分组按 `color` 水平各一条系列——点不抖动、按行自身顺序，重叠的点就是数据。两个 mark 加入 `plot.mark`：`Strip`(声明 band 的散点，用既有 `ScatterStyle`)与 `Point`(连线均值行，用既有 `LineStyle` 加 `point_style` 默认)——即两个 T0 mark 的类别面，轴因此为它们标注水平。`bar`、`count`、`point` 目前不读 `color` 通道。已验证六条路径——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增设分类型一节：双区销售表过全部四图)，八条 raise 消息逐字节一致。
- [x] **T43.5** — 矩阵型：`plot.heatmap`、`plot.clustermap`。两者把整张表当矩阵读——数值列是单元格的列、行是单元格的行，恰好一个类别列给行命名(没有或多个则按 1 起编号)——映射只认分面通道，通常为空。每格按值在全部单元格跨度上的位置经主题 colormap 取色，常数矩阵落低端。`clustermap` 按欧氏距离做平均联接聚类重排行与列(新 `internal.stats.cluster_order`：先算基础距离矩阵，再反复合并平均成对距离最近的存活簇对，每次合并按最小叶排序两半，dead 标志用 `Map`——数组不能下标赋值);树不画，顺序即聚类。`Heatmap` mark 加入 `plot.mark`——预着色单元格行主序、无样式、不进图例——`Mark` 接口长出 `y_labels` 即类别 y 面：`draw_axes` 让携带行名的 mark 在其 band 中心接管 y 轴标注，与 `x_labels` 接管 x 轴同理，heatmap 因此两轴都标名字，其他 mark 一律答空列表。图把轴域经 `with_x_domain`/`with_y_domain` 钉到精确的格数，不留 nice ceiling 的死带。已验证六条路径——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增设矩阵一节：4 × 4 相关矩阵的 heatmap 与 clustermap)，五条 raise 消息逐字节一致。
- [x] **T43.6** — 在图表层应用分面、调色板与主题;示例与逐字节金测——并接手 T41.7 的水平拆分、逐面板水平标注与单份共享图例。现在每个图都读 `facet_row` 与 `facet_col`：各自指一个类别列，排序后的水平把图拆成面板——行 × 列，单通道即条带——每格画它所持有那些行上的图，水平组合没有行的格子留白，分面列也不进 heatmap 的行命名规则。面板之间可比：图保持 `Share.all`、空白格不进并集(矩阵图在 `Share.none` 下保持各自的格子网格);每格从水平获得标题——`time = Lunch`，双分面用逗号连接——经新的 `Axes.title`(`with_title`);轴标签只在外缘;面板图例让位给整图右侧的一份图例、逐标签去重，经新的 `Figure.shared_legend`(`with_shared_legend`)，并从网格宽度里让出那一列。图表层的 palette 与 colormap 解析不变——分组色按水平排序位置经主题 palette、数值色经 colormap 在构建时解析，同一水平在每格都是同一个颜色。每张图还以 `<chart>_axes` 应答单面板形态——十四个公开核，分面装配器经 `panel_axes` 按类名分派——格子画的子表由 `rows_of` 给出。落地暴露并连带修复又一个 beam 缺口：对静态类型为动态的值(以裸 `[]` 起步的数组)做 `[k]` 下标，即便值是元组也落 `lists:nth`——`emo_index` 现按 `is_tuple` 运行时分派。`refuse_facets` 已删除。已验证六条路径——interp、c、ocaml、ts、wasm、beam——demo 金测逐字节一致(`plot_demo` 增设三张分面图：带共享图例的 1 × 2 散点、含空白格的 2 × 2、2 × 1 直方图)，五条探针应答逐字节一致。

### Step 44 — 终端渲染器

**前置：** Step 41(T41.8 的 `Renderer` 解耦)。
**完成标准：** 同一张图经同一份 Layer 0 值图渲染到终端，证明契约与格式无关。

- [x] **T44.1** — 一个 Unicode `Renderer` 实现(mark 用方块或盲文、文本标签)，位于 `internal` 的 `Renderer` 接口之后。`internal/term.emo` 的 `TermRenderer` 用与 `SvgRenderer` 相同的六个调用应答到一张盲文格子网格上：图的四个像素为一列、八个像素为一行，一格即两点宽四点高、具有终端字形的长宽比，默认的 640 × 480 图打印为 160 列 × 60 行。颜色只有一种墨——每个颜色按它对纸色(渲染器构造时传入的图背景色)的 Rec。 601 亮度对比变成 0 到 8 的墨级，即一格八点中点亮多少点，全程整数运算。填充(`rect`、`circle`、`polygon`，后者是在点中心采样的扫描线奇偶填充)按墨级经同一套分散点序半色调着墨、并清掉该墨级留暗的点，于是纸色填充就是涂纸——图例面板盖住它底下的东西、主题自身的背景矩形成为空操作;线经 Bresenham 一点宽，墨级 2 起实线、墨级 1 每四点一点、墨级 0 清除，虚线图案三点亮两点灭;文本按 UTF-8 序列拆成字符落在字形中点所在的行、从锚点铺开、永远盖在所在格的点之上;出格的一切都裁掉。整图的绘制流程从 `svg()` 抽成与渲染器无关的 `render(r, fig)`——`svg` 与新增的 `plot.terminal(fig)` 只差构造的渲染器——SVG 金测逐字节不变。暴露两个目标缺口，均在包侧化解：`c` 目标拒绝对动态字(从 `Bytes` 字段读回的字节)做位运算，格子更新因此改用算术——`(cur / bit) % 2` 判位、`cur ± bit` 翻位;`typescript` 运行时的 `String.length()` 数的是 UTF-16 码元而其余各路数的是 UTF-8 字节，`Buffer` 一旦装入三字节的盲文就越界——`Buffer.to_string` 现在累加各块编码后的字节长度，分歧本身记入 `CHECK.md`。已验证六条路径——interp、c、ocaml、ts、wasm、beam——四个探针逐字节一致(柱状图、带虚线图例项的双折线图、heatmap、暗色主题)，`dune test` 全绿。
- [x] **T44.2** — 经 CLI/示例路径接入，并测试同一张图既能经 SVG 也能经终端渲染。`examples/plot_demo` 现在把四张图作为值持有——柱状图、带虚线图例项的双折线图、带置信带与点的回归图、heatmap——照旧逐张打印成 SVG，并在末尾把同样四个值再经 `plot.terminal` 打印一遍，于是同一个 `Figure` 值进了两个渲染器、两种输出落在同一份金测里：`expected.txt` 增长了四张终端渲染(244 行)、SVG 前缀逐字节不变，既有金测套件在全部六条路径——interp 与 `c`、`ocaml`、`typescript`、`wasm`、`beam` 构建——逐字节钉住(`dune test` 全绿、0 失败)。四张图合起来覆盖渲染器应答的每一种图元：`rect` 填充与边框的线、虚线与图例面板、置信带 `polygon` 与 `circle` 标记、heatmap 跨越各墨级的单元格。`docs/stdlib/plot.md`(及 `zh-CN` 镜像)的表面加入 `terminal`，「输出」一节加终端段落——格子几何、放进 80 列终端用 `with_size(320.0, 240.0)`、着墨规则、哪些不渲染——完整例子两种都打印，已落地清单点名第二个渲染器;`docs/visualization.md` 第 0 层记录落地;`plan/README.md` 把 Step 44 标为完成。Step 44 的完成标准成立：一张图经同一份 Layer 0 值图渲染到终端，契约与格式无关。

### Step 45 — PNG 渲染器

**前置：** Step 44。
**完成标准：** `plot.png(fig)` 在全部五个 target 上从同一份值图产出合法 PNG，不依赖宿主图像库。

- [x] **T45.1** — 纯 Emo 的 DEFLATE,stored blocks。`internal/png.emo`
      以 `deflate_stored` 开出 PNG 后端的字节层：对 `Array[Int64]`
      字节序列产出 raw DEFLATE 流，每 65535 字节一块，块头五字节——
      BFINAL/BTYPE、LEN 与 LEN 的反码——空输入落一个空的收尾块。
      字节数组取 `Array[Int64]` 而非 `Bytes`：元素读取保持静态
      Int64，后头的校验和与 Huffman 打包需要动态世界拒绝的位运算
      (term 渲染器的算术位规则)。对外部解压器与各路同时验证：七个
      探针——空、单字节、255 字节游程、256/65535/65541 边界、以及
      70000 字节变体——在解释器上经 Python zlib 解压与输入逐字节
      一致，c/ocaml/typescript/wasm/beam 五个目标构建各自打印的
      201,640 行与解释器逐字节一致(`dune test` 绿)。
- [x] **T45.2** — Fixed-Huffman DEFLATE、CRC32 与 Adler-32。
      `internal/png.emo` 长出真正的压缩器：单一 fixed-Huffman 块，贪婪
      LZ77 走哈希链——三字节哈希投 32768 个桶，更早的位置经 `prev` 表
      穿线，两张表都是可变 `Bytes`、每槽三字节小端(零填充的槽写
      none，因为位置 0 是真实位置)——四字节以上的匹配胜过字面量，至多
      试十六个候选，匹配覆盖的每个位置都入链。位层是 `put_bits` 助手，
      builder 作参数穿透、应答 `(acc, cnt)`，Huffman 码高位在前、额外
      位低位在前，定码全部算出(`lit_code`、`len_code`、`dist_code`)——
      长度符号要经它的 `lit_code` 表项发出，不是符号编号。
      `crc_table`/`crc_push`/`crc32` 承载反射多项式 0xEDB88320(常数在
      Emo 里是十进制——手算换算错过两次，直到由 Python 生成)，
      `adler32` 是 mod 65521 的两个和，`zlib_stream`、`chunk`、
      `png_file` 组装包裹层与文件：120， 156 头、四字节大端帧、IHDR
      8 位真彩、IDAT、IEND，每个块对 kind 与 data 求 CRC。T45.1 的
      stored blocks 让位——LZ77 流取而代之。第一个探针抓到的是缺了块
      头(BFINAL、BTYPE 01)，第二个是符号当码;之后真相全线成立：六个
      探针在 Python zlib 下解压逐字节精确(最大 65800 字节、45 倍)，
      校验和等于 `zlib.crc32`/`adler32`(含 `123456789` 的
      `0xCBF43926`)，拼出的 4 × 3 PNG 逐块可解析——CRC 全对、IDAT
      还原出精确扫描线、`file`/`sips` 认其为合法图像——五个编译目标
      各自打印的 4191 行与解释器逐字节一致(`dune test` 绿)。顺带
      发现并记入 `CHECK.md`：遮蔽外层 `var` 的 `const` 在各路径上没有
      一致的语义(interp 平面改绑、`c` 块作用域、其余四路拒绝)——
      打包器改为只声明一次、分支内仅赋值。
- [x] **T45.3** — 带超采样的扫描线多边形/线段光栅化器。`internal/png.emo`
      长出 `PngRenderer`，第三个 `Renderer`：显示列表画到 2 倍超采样的
      RGB 样本网格上——每像素 2 × 2 个样本，四样本求和加二再除四(就近
      舍入)得抗锯齿像素。填充走扫描线：矩形按 `sample_from` 边界逐行
      跨段，圆逐行弦段，多边形逐样本行求偶奇交点排序
      (用 `internal.term` 的 `insert_sorted`，internal 互调);线段是
      样本空间里的 Bresenham 游走，方画笔与线宽同宽，dash 词表
      ("7 4"、"1.5 3.5"、"7 3 1.5 3")按游走里程配速，斜步折 0.707 px。
      纸色在构造时铺满网格，每次绘制都以 `write_color` 的消息校验
      颜色。又因格式是二进制，`finish()` 对所有渲染器改应答 `Bytes`——
      文本格式即其 UTF-8 字节，`Buffer` 长出 `to_bytes`，
      `plot.svg`/`plot.terminal` 从中取字符串——这正是 `plot.png`
      需要的形状，`typescript` 上 String 根本装不下 PNG(编解码器的
      U+FFFD 规则)。text 暂只校验颜色，等 T45.4。验证用一幅画出来的
      探针——白纸上矩形、圆、三角、实对角线、虚线——逐像素对 Python
      解码(填充精确，虚线 7–8 开 3–4 关)，读回图像目视核对，六路逐
      字节一致(`dune test` 绿)。路上撞出两条目标事实，均已记入
      `CHECK.md`：解释器上内建方法直接链在用户类方法调用结果上会误读
      其接收者(`b.to_bytes().length()` 得 0，先存 const 再调得 8)
      ——`finish()` 改字节的那一刻它清空了所有 SVG，包侧一律先绑定再
      调用;而名为 `to_bytes` 的类方法在 `wasm` 上无论接收者是谁都会
      被分派给 String 内建，故 buffer 的字节侧叫 `join()`。
- [x] **T45.4** — 经 Hershey 笔画字体的文本。`internal/font.emo` 承载
      Hershey Simplex 全部 95 个可打印 ASCII 字形——公有领域，
      A。 V。 Hershey 为美国国家标准局所作——为三张平面表：每个字形的
      步进、编码在表中的起点、以及编码本体，笔画数、点数、点列，x
      向右、y 自基线 0 向上，大写高 21(绑定名小写：大写开头是类型
      名)。`PngRenderer.text` 把每个字形的笔画经线段路径画出，按大写
      高为字号 0.7 缩放，按步进之和从锚点排布，调用的 y 即基线，粗体
      笔画加倍，可打印区之外的码落回空格。验证用一幅画出来的探针
      ——粗体居中标题、start 与 end 锚点的标签、数字加标点行——读回
      图像，笔画清晰、锚点到位，六路逐字节一致(`dune test` 绿)。
- [x] **T45.5** — `plot.png(fig)`、其示例与金测。`plot.png` 在根上加入
      `svg` 与 `terminal`：同一次 `render` 遍历，身后是
      `PngRenderer`，返回 `Bytes`——PNG 是二进制而 `String` 在
      `typescript` 上装不下它。`examples/png_demo` 把两张小图双向打印
      ——钉住值图的终端渲染，与钉住文件的 PNG 字节长度及 33 字节头
      (签名、尺寸、位深)——金测进全部五个名单(`emo_cli_test` 的
      `c`、`wasm`、`beam`，`emo_project_test` 的 ocaml bootstrap 与
      `typescript` 名单)，与解释器逐字节一致，伴着 `plot_demo` 既有
      的六路金测。`docs/stdlib/plot.md`(及 `zh-CN` 镜像)在表面加入
      `png`、「输出」下新增 PNG 一段、已落地清单记入第三个渲染器;
      `docs/visualization.md` 的第 0 层记录落地并把 `finish()` 改为
      `Bytes`;`plan/README.md` 标记 Step 45 完成。Step 45 的完成标准
      成立：`plot.png(fig)` 在全部五个 target 上从同一份值图产出合法
      PNG，不依赖宿主图像库。金测又顶出两面 target 墙，均已记入
      `CHECK.md` 并以改表示的方式绕开：beam 对 `Array` 的索引是走其
      底层 list(230,640 字节的 deflate 流跑了 19 分钟，字节搬进分块
      存储后 4 秒——流走 `Pack`，网格每样本行一块 `Bytes` 存于
      `Map`——且逐字节同一文件);类方法名与内建同名时，IR 丢失构造器
      类型就会分派到形状测试，故 `Chain` 应答 `slot`/`set_slot`，
      `Pack` 应答 `add`/`byte`/`count`。

---

## M13 — 单元测试

`feat/unit-test` 上定案的测试面(2026-10-12)：项目根部的 `test/` 目录——其中每个 `.emo` 文件都是测试文件，每个顶层 `def test_*` 都是一个测试——断言做成内建(`expect_equal` / `expect_true` / `expect_false` / `expect_fail`)，失败时抛出唯一的 `Exception` 类，由 OCaml 运行器逐个测试捕获(Emo 没有 catch，运行器是唯一能截获 raise 的地方)。不新增任何语法构造。本分支上工作已经开始：T46.1–T46.5 与 T46.7 的部分实现留在树中尚未评审——各自按下面的任务定义补齐完成，而不是按现状直接并入。

### Step 46 — 单元测试框架：`emo test` 与 `expect_*` 内建

**前置：** 无(基于 develop)。
**完成标准：** 在带 `test/` 目录的项目里 `emo test` 运行每个 `def test_*`，逐测试报告 pass/fail/error 与捕获的输出，按退出码族退出 0/1/65;`expect_*` 内建在解释器中抛出真正的 `Exception`，在编译 target 上诚实地拒绝;`emo new` 脚手架带一个通过的测试;`dune test` 全绿。

- [x] **T46.1** — 解释器中的 `expect_*` 内建：在 `global_env` 注册、`apply_builtin` 分派，经 `expect_raise` 辅助函数抛出(沿用 `net_raise` 先例——真正的 `Exception` 实例;消息点名断言本身，`expect_equal` 渲染双方值);元数错误 E3007 / 类型错误 E3001 沿用现有内建风格。eval 测试：通过与失败路径、消息渲染、错误码。
- [x] **T46.2** — checker + IR 表面：checker 的 `empty_env` 补 `expect_*` 签名(Unknown 值参数、Void 返回——`println` 模式)，`is_builtin` 的裸名列表加入四个 `expect_*` 名字，使编译程序引用这些名字时得到各后端的标配诚实拒绝(riscv 对所有内建统一拒绝;c / ocaml / ts / wasm / beam 在内建分派穷尽处补拒绝臂)。checker 测试覆盖签名。
- [x] **T46.3** — 求值器加 `reset_output`：默认输出槽具名化，`set_output` 重定向后可恢复(运行器的逐测试输出捕获)。
- [x] **T46.4** — `emo_project` 的运行器核心：`prepare_root`(在工作目录发现、从那里找 manifest)、`test_outcome` / `test_result` 类型，以及 `run_tests`——先全树检查(静态错误经 `Static_errors` 抛出)，按首段 `test/` 选出测试模块，从模块 env 收集 `def test_*`(仅 `ArrowBlock`;带参数的 `test_*` 是收集错误，绝不调用)，每个测试在独立的 `Emo_sched_det.run` 中运行，输出捕获后恢复;`Emo_raise` 判 failed，`Emo_eval.Error` 判 errored。project 测试：混合结果、收集错误、无 `test/` 目录、测试模块中的静态错误。
- [x] **T46.5** — `emo test` 子命令：报告(每测试一行，失败时附渲染的诊断与捕获的输出，末尾汇总行)、退出码 0/1/65、注册进根命令组、帮助文本写明约定。CLI 测试：一个全通过项目与一个失败项目，端到端。
- [x] **T46.6** — `emo new` 脚手架补 `test/greet.emo`(一个通过的 `test_greet`，内建无需 manifest 依赖)，提示语提到 `emo test`;脚手架金测同步更新。
- [x] **T46.7** — `examples/test_demo/`：一个小模块、`test/` 下全通过的测试、供金测 harness 使用的 `expected.txt`;协调逐 target 金测构建(编译构建会排除每个 `test/` 模块，所以示例的测试不会触达拒绝 `expect_*` 的后端;产品代码仍会)。
- [x] **T46.8** — 文档：README 增加 Testing 一节(约定、命令、内建、raise 只失败当前一个测试)，并同步 `docs/zh-CN/README.zh-CN.md` 镜像。

## M14 — CSV 读写

`csv` 包像其他格式包一样从随编译器交付的 registry 读取和写出 RFC 4180 记录(只认 UTF-8)。它不需要任何按 target 的运行时工作：字节与数组就撑起整个表面，所以 golden 骑上全部五张 target 名单。

### Step 47 — 标准库：`csv`

**前置：** Step 35(base64——字节扫描纪律与“五张名单”的形态)与 step 31(json——格式包的约定)。
**完成判定：** `require "csv"` 把 RFC 4180 文本解码为 `Array[Array[String]]` 并写回，在全部五个 target 上逐字节一致——严格的引号规则、CRLF/LF/CR 记录、忽略开头 BOM、逐字节校验 UTF-8、带字节偏移的错误，以及用于 TSV 的单字节分隔符这对函数;五条金测路径全绿;`dune test` 全绿。

- [x] **T47.1** — 包：`stdlib/registry/csv/0.1.0`(manifest 声明全部五个 target，`csv.emo` 含记录模型、严格解码器、规范编码器、UTF-8 校验、分隔符那对函数)。
- [x] **T47.2** — 金测：`examples/csv_demo` 上 bootstrap、c、typescript、wasm、beam 名单;`examples/csv_edge` 上 bootstrap 名单——覆盖每种记录形态、格式错误矩阵、UTF-8 边界、BOM，以及编码器的引号规则。
- [x] **T47.3** — TypeScript 的 UTF-8 修复：运行时的解码器把三字节首字节 E8–EF 判为非法(`b < 0xe8`)，导致 U+8000–U+FFFF 被解成 U+FFFD;`csv_demo` 暴露了它。
- [x] **T47.4** — wasm 的 `!` 修复：一元 `!` 直接读 `$vbool` 字段而漏了 `&&`/`||` 已经发出的 `ref.cast`，于是任何用到 `!` 的模块都无法通过 WebAssembly 验证;`bad_utf8` 里的 `!continuation(…)` 暴露了它。
- [x] **T47.5** — 文档：`docs/stdlib/csv.md` 及其 zh-CN 镜像;stdlib 导览与 README 的包清单。

## M15 — EmoUI

EmoUI 是语言语法为之塑形的声明式 UI 框架：UI 是组件的树，从显式状态渲染，没有模板语言——UI 就是普通 Emo。一个共享的应用模块(组件、`update`、`view`，对着可移植的 `ui` 核心写)渲染到终端、服务端页面、macOS/AppKit 窗口与 GTK 4 窗口;浏览器 DOM 随后按自己的运行时路径接入。每个平台可以有各自的组件库，但组件的调用与组合方式完全一致。设计与证据是 `docs/emo-ui.md`、`docs/emo-ui-check.md`、`spike/components` 与 `spike/emo-ui-probe`;EmoUI 各包活在本仓库的 `projects/emo-ui/` 下(`CHECK.md`，in-tree 项目布局)，而设计发现的那几道编译器侧关口(原生打包机制、浏览器运行时路径)与终端输入包也落在本仓库。`c` 目标的长跑内存是 UI 逼出来的第四条，也是它拿不到白送的一条：2026-10-14 的 arena-scope spike 落定「廉价的解法不存在」，所以它被单独排期(**M16**，step 49)，在它落地之前原生后端停在 demo 尺度——限制写进文档，而不是糊过去。(已于 2026-10-17 落地;demo 尺度注记退役——见 M16。)

### Step 48 — EmoUI

**前置：** Step 23(`c` 目标与 `foreign def`)与 step 25(target 独立);跨模块类型名(2026-10-14)与 C→Emo 回调契约(2026-10-11)已在 `develop` 上。
**完成判定：** 共享的可移植 app 模块在 debug 与 SSR 后端上对全部五个托管 target 逐字节一致，并经薄薄的每平台入口驱动 TUI、macOS、GTK 4 与浏览器后端;组合语法在每个后端上完全相同;原生打包机制已落定，于是原生 UI 后端是一个 `require`，而不是手抄的 shim 构建;不需要任何语言改动。

**已落定决策(2026-10-14;全文在 `docs/emo-ui.md`)：**

1. EmoUI 是**独立项目**，不是标准库包;稳定之后把可移植核心与纯 Emo 后端搬进标准库是可能的后续分拆，不是 v1。*(2026-10-15 由决策 11 修订：托管在本仓库的 `projects/emo-ui/` 下，而不是一开始就另建独立仓库。它仍不是 stdlib 包。)*
2. 树类型是**多模块的 `ui.Node`**(接口树脊加带类型 props 的具体类)，不是字符串化的单类，也不是每平台一套节点类、没有核心。
3. **子节点是显式的 `Array[Node]`**;尾随 block 用于回调与迭代，且必须 `return` 其值——没有隐式子节点收集，所以 README 的示意树要改。
4. **布局是一套映射到原生布局的可移植词汇表**(CSS flexbox / GTK boxes / AppKit stack views / TUI 字符网格)，不是共享 Emo 布局引擎;TUI 保留一个小 Emo 盒模型。
5. **样式是带类型值**，配工厂与 `with_*` 复制——不用字符串 map，不用默认参数(E4009)。
6. **状态是 Elm**，压在显式原语上;事件是登记在 Emo 侧的带类型消息，以后端可见的 `Int64` tag 暴露。
7. **后端是一个 Emo 接口**(`mount`/`patch`/`run`);九动词 `ui_*` 契约是原生实现细节。
8. **平台库共享收敛命名**;平台特有组件在调用点带上平台包名。
9. **顺序：TUI 与 SSR 先行，原生工具包其次，浏览器 DOM 最后。**
10. **不加新语法**;带检查的 block/函数类型是唯一值得之后掂量的语言诉求，不是关口。
11. **EmoUI 各包活在本仓库的 `projects/emo-ui/` 下**(已定 2026-10-15，`CHECK.md`)。该目录以将来那个仓库命名，好让 `git subtree split` 之后能带着历史把它拆出去;`projects/emo-os/` 与 `projects/emo-shell/` 由同一条决定预留，排期之前保持为空。终端输入(T48.5)随它一起落定为 `sqlite3` 形状的标准库包。

- [x] **T48.1** — 可移植 `ui` 核心包：`Node` 树脊与原语、带类型 `Style` 及其 `with_*` 复制、布局词汇表、`Backend` 接口。纯 Emo，全部五个托管 target —— 这也让 A/B 拼写 spike 发现的两个 codegen 缺陷成为本任务的一部分。**两项均已于 2026-10-15 落地：** `c` 的类元数据表移出方法符号所在的 `<cname>__<member>` 命名空间(现为 `vt_<cname>_fields` / `vt_<cname>_methods`，归入 `vt_<cname>` 与 `iface_<name>` 惯例)，以及 `ocaml` 原生 `String` 的 `+` 补上它的 `= Emo_check.String` 分支(在 `emit_native_expr` 里产出 `(^)`);`spike/emo-ui-spelling/codegen/` 下的两个夹具就是回归，其 `check.sh` 断言两者的构建与运行。**核心包已于 2026-10-15 落地**：`projects/emo-ui/` 下 `ui.emo` 与它自己的 `package.emo`(`emo/ui`，声明全部五个托管 target)并列;它回答了 spike 留给它的 children 问题——children 仍是显式的 `Array[Node]`，而遍历之前不知道的子节点列表用 `ArrayBuilder` 攒，不是用 Emo 的 `Array.append` 循环。`projects/emo-ui/check.sh` 是这个包的关口。写它时又翻出一个工具链缺陷，已在此修掉：`emo emoji build` 把每个 target 的产物命名为 `emoji-<target>`，而 `beam` target 拒绝这样的模块名，于是任何声明了全部五个 target 的包都过不了发版前置关口。
- [x] **T48.2** — Elm 循环：`App`(model/`update`/`view`)、`ui.on(msg)` tag 登记表与 `ui.dispatch(tag)`、`ui.run(view, update, model, backend)`;tag 往返测试，以及保留式 `patch` 对全量重建。**已于 2026-10-15 落地**：`projects/emo-ui/ui.emo` 连同它的 `test.emo`(十四条断言，由 `./check.sh` 跑)。tag 登记表是循环自己持有、并交给 `view` 的 `Registry` 对象，而不是 Layer 5 草拟的模块级表——模块级 `const` 在编译目标上每次读取都会重跑初始化式，而模块级 `var` 只有 `ocaml` 支持(`CHECK.md`)。循环在 `ocaml`、`typescript`、`beam` 上可编译;`c` 拒绝 `ui.run` 收下的裸 def，`wasm` 拒绝 `update` 需要的双参动态调用——把这两个函数放到 `Handler` 接口后面之后，同一个循环五个 target 全部可编译(`CHECK.md`、`projects/emo-ui/probe/`)。
- [x] **T48.3** — 无头 `debug` 后端：把树渲染成稳定文本，作为逐字节一致的金测 harness。**2026-10-15 落地**为 `projects/emo-ui/debug.emo`(核心自己那个包里的一个模块，好让核心的测试也能用它)加 `projects/emo-ui/golden/`(处在消费者位置上的包，`deps { "emo/ui" = "0.1.0" }`，经 `./check.sh` 现场搭出的 registry 抵达核心)。文本形式是一个节点一行、每层两个空格，先属性再一份字段顺序固定的样式摘要;`Debug` 就在这份文本之上实现 `Backend`，把循环交给它的每一棵树记进日志，而它的 `run()` 什么也不驱动——无头意味着没有输入源，事件靠手工步进。`golden/main.emo` 是一块涵盖每个原语、`w=`/`h=` 两个分支、全部四个 `Align` 取值、一个空属性与嵌套容器的界面;`expected.txt` 是解释器的输出，在 `ocaml`、`c`、`typescript`、`beam` 上相同，而 `wasm` 根本降不下核心(即 T48.2 的循环形状)。过程中掉出两处静默的跨 target 分歧，已连同最小对照记下(`CHECK.md`)：操作数曾按 target 的顺序求值，`ocaml` 与其它 target 相反——2026-10-17 已修，所有 target 统一从左到右;枚举在 `typescript` 上插值出的字节不同、在 `beam` 上根本插不了(`probe/eval_order`、`probe/enum_print`)。
- [x] **T48.4** — `ui-tui`：字符网格布局(那个小 Emo 盒模型)与 ANSI 绘制;一段脚本化输入的金测。**2026-10-16 落地**为 `projects/emo-ui/tui/`(包 `emo/ui_tui`：`ui_tui.emo` 与 `test.emo`)，声明四个能写 stdout 的托管目标——`wasm` 的运行时没有 `printf`，所以终端后端不是 `wasm` 包。盒模型以字符格为单位度量核心的 `Style`：列是纵向堆叠、行是横向排列，`padding`、`gap`、`align`、`grow`、`width`、`height` 决定每个子节点的位置;`screen(root, w, h)` 把网格作为 `Array[String]` 交回，于是这套算术不必靠字节就能测;`paint(root, w, h)` 把一帧写成 ANSI(清屏、归位、每行一行)，转义字节经 `printf("%c", [27])` 发出，因为字符串字面量的转义是最小集合、0x1b 不在其中。`Tui` 在其之上实现 `ui.Backend`，`Input`/`Script` 是脚本化事件源：`run()` 从输入拉取 tag，交给循环的 sink，直到输入说没有了，这就是金标不碰终端的原因(T48.5 替换的是源，不是接缝)。`tui/golden/` 是两个包的消费者(`deps` 指向 `emo/ui` 与 `emo/ui_tui`)：一块界面包含一行带居中较矮子节点的 row、一个带 grow spacer 的 scroll、一个定宽 text input 与两个按钮，由一段点击 Add、Add、Sub 的脚本驱动。`expected.txt` 是解释器的输出，在 `ocaml`、`typescript` 与 `beam` 上相同;`c` 能编译后端，却曾拒绝金标那个循环形状(`Global`)——T48.2 留下的那个决定，当时深了三个 target;T48.8 已把它关掉，金标语料如今也在 `c` 上跑。`tui/check.sh` 是关口(包通过类型检查、十三条断言跑过、四个声明的 target 都能构建、`wasm` 的 `printf` 拒绝被钉住、金标字节被比对)。金标逼出的两个 `beam` 缺陷在这里修好，都记在 `CHECK.md`：`Block` 值的裸 def 被发射成指向未导出函数的远程 fun，`erlc` 接受但加载器让它无法调用(`main/0` 报 `undef`);循环体里的 `case` 重绑外层 `var` 时没有把重绑穿出，于是分支里设置的 `while` 退出永远看不到。`test/emo_cli` 的 `beam_block` 与 `beam_var` 两组是回归。`examples/tui_menu/` 是用法示例——同样的模式，换成一个四行菜单与更长的脚本——同一个关口在它声明的每个 target 上检查它。
- [x] **T48.5** — 终端输入：raw mode 与按键事件，做成 **`sqlite3` 形状的标准库包**——包自带 `.c`/`.h`，经 `foreign def` 调用，由 manifest 的 `targets` 把关——而不是 UI 框架侧或编译器侧的产物(已定 2026-10-15，`CHECK.md`);行模式先行。**2026-10-18 落地**为 `stdlib/registry/term/0.1.0/`(包 `term`，`targets = ["c"]`)：`term.emo` 是表面，`internal/ffi.emo` 是那些 `foreign def`，`emo_term_shim.c` 是精确 ABI 的 C 侧，编译时对着生成的 `emo_defs.h` 校验。`read_line` 保留行终止符，所以空行与输入结束是两个不同的答案;`enable_raw` 与 `restore` 保存并恢复 termios 设置，进程退出路径也会恢复;`read_key` 回答一个 `Key` 成员加一段 code(`char` 是 Unicode 标量值，`ctrl` 是 `0`–`26`)，并解码方向键、Home/End、Insert/Delete、Page Up/Page Down、F1–F12、Shift-Tab 与 Alt 序列，孤立的 Esc 在 50 毫秒后定案。`size` 与 `is_tty` 从终端驱动取答案。标量与 String 返回把生成的 struct 名字挡在 ABI 之外，元组在 Emo 里组装。普通 `require` 就能到达这个包——内嵌 registry 带着它——解释器以 E3009 拒绝。`test/emo_cli` 的 `term` 组用管道走过行模式、按键解码与失败值;`examples/term_demo` 是可运行示例，列在 `c_goldens` 里。raw mode 是管道唯一扛不动的那条路径：该组钉住它在非 tty 上的拒绝，模式本身在包开发期间经 pty 验过。参考：`docs/stdlib/term.md`。
- [x] **T48.6** — `ui-ssr`：节点树到 HTML 加样式表，在全部五个托管 target 上逐字节一致;交互模型是表单与链接。**2026-10-18 落地**为 `projects/emo-ui/ssr/`(包 `emo/ui_ssr`：`ui_ssr.emo` 与 `test.emo`)，声明全部五个托管 target。渲染器是纯 Emo、不点名任何宿主：三个入口——整份文档的 `page(title, root)`、供浏览器换入某个区域的 `fragment(root)`、只要 CSS 的 `stylesheet(root)`——走同一棵先序树，所以页面标记里的 class 就是它样式表里定义的那些。节点的 class 由「基础声明 + `Style`」的驻留决定(按文档顺序叫 `e0`、`e1`……)，相等的样式只写一次，同时又把 `row` 和 `column` 区分开;进入标记的每个属性值都经 `substring(i, 1)` 逐字节转义，多字节字符原样穿过。渲染器补上只有服务端往返放得下的三个节点——`form(action, children, style)`、`link(href, label, style)`、`field(name, value, style)`——表单里的 `ui.button` 以 `event` 之名提交它的事件 tag，核心的 `text_input` 仍只是模型值的只读视图。`Ssr` 实现 `ui.Backend`：`mount` 打印整份文档，`patch` 打印片段;`run()` 直接返回，因为服务端没有输入源，`deliver(tag)` 就是推进一个事件的那次请求。`test.emo` 用十二条断言钉住转义、规则形状、驻留，以及每种节点的标记;`golden/` 渲染一棵包含全部原语、全部 `Align`、小数尺寸与可转义文本的树，其字节在五个 target 上都是解释器的;`examples/ssr_page/` 是用法示例。`ssr/check.sh` 是关口，由 `../check.sh` 一并运行。
      本任务还关掉了 T48.2 那条未决记录里 `wasm` 那一半：`Call_value`、`Closure` 与 `Global` 的降级现在按参数个数分配一对函数/struct 类型(`closure_type`，`emo_wasm.ml`)，于是任意参数个数的 `Block` 值都是一等值——核心循环里的双参调用现在能降级。核心金标与 `probe/def_shape` 因此在 `wasm` 上可构建，核心金标的字节在五个 target 上都是解释器的;`c` 当时仍拒绝裸 def 名(`Global`)，直到 T48.8 补上 def-as-value 才关上(SSR 包自己的 `test.emo` 经 `ui.run` 曾碰到它)。
- [x] **T48.7** — 原生打包机制：per-package 的 manifest 字段(`pkg_config` 与/或编译/链接 flags，以及收集 `.m` 的那部分);应用级构建脚本不是受支持的路径。T48.8 与 T48.9 的关口。**2026-10-18 落地**：manifest 新增 `pkg_config`——裸的 pkg-config 模块，其 `--cflags` 编译包的源码、`--libs` 进入链接——与 `frameworks`——裸的 macOS framework，以 `-framework NAME` 链接;两者都拒绝空、旗标形状与路径形状的条目，因此 manifest 仍然只是数据。`.m` 与 `.c`/`.h` 一起进入收集集合(依赖解析、内嵌标准库与发布)，并在 `-fobjc-arc` 下编译，这是 c 目标对 Objective-C 的固定策略。解析出的旗标进入 c 构建的缓存键，无法解析的模块以 69 退出并给出安装提示，`emo emoji build` 也按依赖的方式传入包自身的原生输入，所以发布前门禁链接的正是消费者会得到的东西。
- [x] **T48.8** — `ui-macos`：九动词 AppKit shim，压在回调契约上;一致性语料跑通。demo 尺度——`c` 目标的长跑内存是 step 49(`CHECK.md`)。**2026-10-18 落地**：`projects/emo-ui/macos/` 带上以点为单位的盒模型(`box.emo`，纯 Emo，因此解释器就能测)、九个 foreign 动词(`ui_macos.emo`，其中 `ui.Events` 以回调对跨越 ABI)与 `shim.m`——`spike/` 之外唯一的 Objective-C;`corpus/` 让一个可移植应用在它上面、在 `EMO_GUI_AUTOTEST` 下运行，并打印钉住的字节。为走到这一步，`c` 目标长出 def-as-value(`Global`)：每个 def 一条动态 thunk，外面包一层无捕获闭包。这关掉了循环最后一项拒绝，也让 `c` 进入每一轮语料运行。
- [x] **T48.9** — `ui-gtk`：GTK 4 shim，用 `pkg-config` 构建;一致性语料跑通。demo 尺度，同 T48.8。**2026-10-18 落地**：`projects/emo-ui/gtk/` 是包 `emo/ui_gtk`，声明 `c` target 与 `pkg_config = ["gtk4"]`;以点为单位的盒模型(`box.emo`)、九个 foreign 动词与 `Gtk` 类(`ui_gtk.emo`)、以及 `shim.c` 都与 macOS 后端同形，GtkFixed 的原点在左上角所以不必翻转 y，`ui.Events` 仍以同一对回调值跨越 ABI。`corpus/` 跑同一个应用、同一段脚本、同一份钉住的字节。`gtk/check.sh` 在 `pkg-config gtk4` 能回答时本机构建并运行，否则在 `emo-ui-gtk-build` 容器(GTK 4 加 Xvfb)里编译同一份生成的 C，所以 macOS 宿主也能跑这道关口。
- [x] **T48.10** — 浏览器运行时路径：TypeScript 运行时拆出浏览器安全版(或一个 `dom_*` 家族)加打包步骤;T48.11 的关口。**2026-10-18 落地**：TypeScript 运行时现在是 `ts_core.ts`——无宿主，输出、进程上下文、收尾、方法分派与运行时实现都经一个 host 对象——加上 `ts_node.ts`(网络段、AsyncLocalStorage、net 方法表)与 `ts_browser.ts`(按行缓冲的 console 输出、页面唯一的 pid、`dom_*` 家族)。编译器把 core+node 拼成 `ts_prelude`、core+browser 拼成 `ts_browser_prelude`，都以生成数据内嵌。`dom_*` 家族是十三个调用——root、element、text、set_text、set_style、set_prop、append、clear、connect、value、sink、title、viewport——以 Int64 句柄索引宿主侧的节点表;checker 在每个 frame 里给它们定类型，IR 把这个前缀当作与 `net_` 同类的 runtime implementation。`emo build --target browser` 发射一个 `.js` bundle:emitter 按名拒绝进程(`do`、`<-`、`receive`)与所有非 `dom_` 的 runtime implementation，`typescript` 目标按名拒绝 `dom_*`。打包步骤归 CLI：它用 Node 自带的 `module.stripTypeScriptTypes`(Node >= 22.13)去掉类型、缓存 JavaScript,Node 缺失或过旧时以 69 退出。`browser` target 加入 `known_targets` 与 `emo/ui` 的 manifest，`emo doctor` 也会报告它。测试钉住一个无宿主 import 的 bundle 在 stub 页面上运行、一个事件带着它的 tag 到达 sink、三条按名拒绝，以及 doctor 行。
- [x] **T48.11** — `ui-browser`：压在浏览器路径上的 DOM 后端;一致性语料跑通。**2026-10-18 落地**：`projects/emo-ui/browser/` 是包 `emo/ui_browser`，声明 `browser` target，对 `emo/ui` 取版本。`css.emo` 把 `Style` 映射成浏览器自己的布局引擎消费的声明——这里没有 macOS 与 GTK 那样的 point 盒模型——`test.emo` 在解释器上以值的形式检查这份映射，共二十七条断言。`ui_browser.emo` 是压在 `dom_*` 调用上的 `Dom` 类：`mount` 设置标题、页面根声明与 sink;`render` 为每个节点建一个元素，其中 `button` 像 SSR 标记那样把 tag 放进 `name`/`value` 这一对;`patch` 全量重建树，与每个后端一致;`run()` 直接返回，因为事件循环归页面所有。`corpus/` 是收敛消费者——同一个应用、同一段 `0,0,1,2` 脚本与同一份 `expected.txt`——`page.mjs` 是关口运行它的 stub 页面。`browser/check.sh` 是这个包的关口，Node < 22.13、没有 bundle 可构建时会明说并跳过。
- [x] **T48.12** — 一致性语料：一个示例应用跑在每个后端上，全程用同一个可移植 app 模块。**2026-10-18 落地**：`projects/emo-ui/corpus/` 是包 `emo/ui_corpus`，即共享应用——状态是计数器，表单是显示计数的一个输入框与一个提交按钮，列表是可滚动列表，另有 `view` 注册的三个 tag——只写一次，每个后端都消费它。`corpus/debug`、`corpus/ssr` 与 `corpus/tui` 是它自己关口下的薄入口;`macos/corpus`、`gtk/corpus` 与 `browser/corpus` 是各自后端关口下的薄入口。只有后端包与入口模块才提到平台。`corpus/check.sh` 把 debug 与 SSR 入口在全部五个托管 target(`ocaml`、`c`、`typescript`、`wasm`、`beam`)上逐字节钉住，终端入口钉在 `ocaml`、`c`、`typescript`、`beam` 上，并按其名写明 `wasm` 的拒绝。语料还暴露了一个 `wasm` codegen 缺陷——指向普通 def 的 `ref.func` 不在声明式 element 段里——现已修好并由一个 CLI 测试钉住(`CHECK.md`)。不需要改动语言。
- [x] **T48.13** — 文档：README 的 EmoUI 一节改成数组子节点写法并写入已定决策;`docs/emo-ui.md` 中够格进 README 的部分落定为已定设计;EmoUI 各包的参考写进它自己的仓库。**2026-10-18 落地**：README 的 EmoUI 一节现在陈述已定设计——子节点是显式的 `Array[ui.Node]`(遍历才知道的列表用 `ArrayBuilder` 攒起)、唯一的 `ui.Node` 树类型及小写构造函数、带 `with_*` 拷贝的类型化 `Style`、压在循环自有的 `Registry` 与 `Int64` tag 上的 Elm 循环、`ui.Backend` 接缝、各后端包，以及收敛语料——并删掉了两处过时说法(响应式原语住在标准库、UI 事件是进程消息)。`docs/emo-ui.md` 开头加了状态注记：已定设计住在 README 与各包参考里，本文档保留为评估、证据、被否掉的备选方案与开放问题;已定问题上以 README 为准。其发现 1、建议段与决策 3 都写明 README 的树已改。EmoUI 仓库在 `projects/emo-ui/docs/` 下给出各包参考——`ui`、`debug`、`ui_tui`、`ui_ssr`、`ui_macos`、`ui_gtk`、`ui_browser` 与 `ui_corpus`——沿用 `docs/stdlib/term.md` 的格式：清单、`def` 签名、调用方可依赖的行为，并带一个索引页。两份 README 与两份设计文档的中文翻译同步更新。
- [x] **T48.14** — 各后端的 sink 从出生就带类型，EmoUI 全部 gate 重跑转绿。**2026-11-02 落地。** 2026-10-18 的类字段精确类型化(`8171d0d`，字段带初始化器的类型)让每个后端的 `self.sink = Box.new(0)` 变成 `Box[Int64]`，`mount` 再也不能把循环交来的 `ui.Events` `replace` 进去(E4004，随后 `deliver` 上 E4001)：`debug.emo`、`ui_tui`、`ui_ssr`、`ui_browser`、`ui_macos`、`ui_gtk`、translator demo 里 debug 后端的副本，以及核心测试的两个 recorder。那次提交迁了标准库的 `plot` 与 `json`，没有碰 `projects/emo-ui`，而 EmoUI 的 gate 不在 `dune runtest` 之下，于是核心包自己的 `emo check` 失败了两周无人察觉，直到 fb backend(emo-desktop A7.1)成为此后第一个消费者。**修法就是 fb backend 自己的形状**：每个后端带一个 `deliver` 什么都不做的 `Unmounted` 和一个声明返回 `ui.Events` 的 `unmounted()`，于是 `Box.new(unmounted())` 从 `init` 起就是 `Box[ui.Events]`;核心测试复用 `debug.unmounted()`。**两周后重跑 gate 又发现两件事。** 核心 gate 的 `enum_print` 探针仍钉着 2026-10-19 之前的分歧——`typescript` 给 tag 加限定、`beam` 抛 `emo_no_to_str`——而探针程序自己的注释早已写成修后行为(`CHECK.md`，枚举显示形式);pin 现在在两个目标���都期望裸的 `red (ok, 12.5)`。另外 SSR golden 里的 `— 世界` 只在 `typescript` 上变成替换字符：`escape` 靠 `substring(i, 1)` 逐字节重建文本，信了一条说这种切片"字节保真"的注释，但 TS 运行时的文档化契约是切进多字节序列解码为 U+FFFD(JS 字符串装不下半个字节)，字节目标则保住原始字节。`escape` 现在只在五个 ASCII 特殊字符处切、整段 run 拷贝——紧挨特殊字符的切口必然落在字符边界——逐位置只做与那五个的相等探测;字节目标的字节不变，TS golden 与解释器一致。十八个消费者的 `package.lock` 按新内容摘要再生。伞 gate(`projects/emo-ui/check.sh`：核心与其探针、golden、debug 后端、`tui`、`ssr`、AppKit 下自驱脚本的 `macos`、容器里编译运行的 `gtk`、`browser`、`corpus`)答 218 ok、0 FAIL;translator demo、`examples/ssr_page`、`examples/tui_menu` 随之全绿;fb gate 不受影响。这些 gate 仍留在 `dune runtest` 之外——它们要 `node`、`erl`、`opam`、Docker 和一个已登录的会话——那两周就是这个代价。

---

## M16 — 值语义家族的回收

`c` 目标的回收模型(T23.5，2026-10-11)只对带身份的那些格做引用计数——实例、闭包、`Box`——而所有值语义的种类(字符串、元组、数组、map、list、bytes、枚举、装箱标量)都住在 bump arena 里，直到进程退出才释放。UI 每个事件重跑一次 `view()`，用的恰好就是这些种类——这就是把一个整洁度问题变成产品问题的原因。2026-10-14 的 arena-scope spike 实测了代价、排除了廉价的解法，并落定了方向：region 回收 100% 的 arena 字节与 0% 的泄漏，因为身份是在 region 之外 `malloc` 的，而 arena 的聚合体跨过它的边界 retain 它们——reset 于是把那些引用计数永久搁死。真正的解法是值语义家族的引用计数，也就是本里程碑(`CHECK.md`、`spike/arena-scope/`)。这里没有任何东西是 step 48 的先决条件：原生后端以 demo 尺度构建，限制写进文档。(该注记已于 2026-10-17 退役——里程碑落地，工作集平坦;T49.4 闸门钉住它。)

### Step 49 — 值语义家族的回收 · `plan/step-49-value-reclamation.md`

**前置：** 无——明确不是 step 48 的先决条件。
**完成判定：** 一个长跑的 `c` 目标程序持有平坦的工作集——arena 字节与身份存活数不再随每次渲染上涨，而是跟随活着的树;数组增长是线性而非二次;每个 target 上既有的金测逐字节不变;解释器与非 `c` 目标不受影响。

- [x] **T49.1** — 运行时：把身份纪律(`emo_identity_kind`、`emo_retain`/`emo_release`，以及往聚合体里存值的那些构造器)从三种身份格扩展到值语义家族，让一个值格能走到引用计数归零、聚合体释放它所持有的东西;包含「值语义的构造不会成环」这一审计。发射器本来就对每个动态绑定做 retain 与 release(`emo_c.ml:1851`、`:423`)，所以这一项从运行时侧起步。**2026-10-17 落地。**每个格都计数并单独释放;发射器的 `may_own` 加宽到全部动态类型，每次构造把自己的出生权入池、每个发放的 claim 落进语句的池;尾递归重绑与提升绑定的屏障先拿新 claim 再放旧的;`Map.remove` 交回 claim;动态→原生的 String 跨越改为拷贝。无环审计：不可变族结构性无环，可变身份族并入既文档化的循环泄漏类。live count 探针在值族 churn 后回到基线;原生瞬态缓冲仍是 T49.2 的剩余项。
- [x] **T49.2** — 粒度：在每种动态类型都可能持有内存之后，决定 autorelease pool 拥有什么并实现它——表达式内部的临时值是难的那一半，`may_own` 加上随之而来的构造器审计(`emo_c_runtime.c:1753`)。**2026-10-17 落地：String 并入动态世界**(书面权衡在 `CHECK.md`——更宽的池不可靠，更聪明的发射器正是 pool 要消灭的那类分析)。typed `String` 位置全部是 cell;leaf 字符串构造器直接产出自入池的出生(无 arena 中转、无自己的池帧);通用构造器仍由发射器入池;运行时自身的瞬态(printf 缓冲、文件/网络读、argv、list_dir 名单)在调用内部 malloc/free。churn 探针在 3 000 / 30 000 / 120 000 轮下 RSS 全平坦、live count 归零，所有金测逐字节不变。
- [x] **T49.3** — 数组的形状：一个 O(1) 的 append 或一个 builder，让 k 元素数组的增长在字节与 retain 上都不是二次的;T48.1 的 children 表示取决于这个答案。**2026-10-15 已定 —— 走 builder，并且是语言层的新类型(`ArrayBuilder`)，而不是 `Array` 的表示层改动。** 方法面 `new()` / `push` / `length` / `get` / `to_array`，解释器与五个宿主目标全上(`riscv64` 按名拒绝，退出码 65，`Map` 的先例);第一条静态可知类型的 `push` 钉住被 push 链最底端那个 `const` 绑定的元素类型(`docs/intro/syntax.md`，可变性)。这一项点名的第二种形状——从 `List` 转回可索引的 `Array`——刻意不做。数组这一半由此在没有动运行时的前提下得到回答，所以 step 49「数组增长是线性而非二次」这条判据现在可以从语言侧达成，而不必等 T49.1;T48.1 的表示问题是解除了阻塞，并已由核心包给出答案(2026-10-15)：children 是一份显式的 `Array[Node]`，而动态的子节点列表由容器自己攒。
- [x] **T49.4** — 闸门：把 spike 的渲染阶梯与 region 探针做成签入的测试——今天失败、之后通过，只针对 `c` 目标，且 `dune test` 全绿。**2026-10-17 落地**——`emo_arena_bytes` 加入运行时探针，`c_flat_working_set` 组按 spike 的渲染形状(view 重建、样式 map、append 攒子节点、布局遍历)跑两档：arena 字节与 live cell 两个增量都精确钉在零。region 探针的职责由引用计数模型本身承担(`arena_mark`/`arena_reset` 未进随附运行时)。
- [x] **T49.5** — 文档：`CHECK.md`、`docs/emo-ui.md` 及其 zh-CN 镜像，以及 step 48 的 demo 尺度注记都改为指向此处。2026-10-17 落地——`CHECK.md` 的条目读作已落地的决定，`docs/emo-ui.md` 的 ask 4 与各层告诫都指向平坦工作集，每条 demo 尺度注记都带上退役标记。

---

## M17 — 跨 target 一致性

2026-10-14 的一次 target 可行性调查，把并发相关的承诺逐条对照了每个实现，发现三处规则与代码不一致(`CHECK.md`，跨 target 不变量)。其中两处从来就不是开放的设计问题：`docs/intro/concurrency.md` 早就承诺未捕获的错误「只杀掉出错的那个进程」，`docs/intro/syntax.md` 早就承诺 Map、Box、List 与 ArrayBuilder 在进程边界上按快照复制——解释器、独立 OCaml 运行时与 BEAM 都遵守这两条，`stdlib/registry/sync/0.1.0/sync.emo` 更是白纸黑字写明了句柄的发送规则。`c` 目标是唯一跑偏的实现，所以这里做的是**一致性修复，不是语言设计**：没有承诺被改动，README 也没有变化。第三处是同一形状的 emitter 侧问题——能力表本该是 `foreign def` 的唯一闸门，但它对每个 target 都放行 `Float64`/`String`/`Bool`，于是一个 `foreign def` 绕过了闸门，直接抵达 `wasm` 与 `beam` 两个 emitter。本里程碑自己的发现是：调查对 `raise` 缺口的代价估算是错的，而且错得很远——它设想的机制(`setjmp`/`longjmp`，外加沿每个被展开的 C 帧做引用计数排空)从来就不需要，因为运行时的 autorelease pool 本就是挂在 fiber 上的堆分配帧链，而 fiber 的收尾路径早已存在。这里的一切都局限在运行时与 emitter 内部。

### Step 50 — 跨 target 一致性 · `plan/step-50-cross-target-conformance.md`

**前置：** 无。
**完成标准：** `c` 目标里派生的进程 raise 后独自死亡、父进程继续运行;可变值在 `c` 目标进程之间发送后送达的是快照;`foreign def` 在 `wasm` 与 `beam` 上按名拒绝并以 65 退出;每个 target 上既有的金测逐字节不变;`CHECK.md` 把三处都记为已定，并把 `typescript` 的 send 缺口点名列为剩余项。

- [x] **T50.1** — `foreign def` 的拒绝：`emo_wasm.ml` 与 `emo_beam.ml` 逐函数、就在本该降级它的代码旁，用 `Emo_ir.Lower_error` 拒绝 `foreign def`——riscv 的先例——于是 CLI 把它渲染成退出码 65。调查留下的悬念(「最后是干净的拒绝，还是一个悄悄缺席的符号」)答案是后者：IR 把符号挂在一条其余部分普通的 `func` 记录上、函数体为空，所以两个 emitter 都在为一条没有 Emo 函数体的声明发射一个真实的函数。
- [x] **T50.2** — `c` 目标的 `raise` 结束逻辑进程：`emo_raise` 在当前 fiber 不是根的时候排空它的帧链并停掉它，而调度器之外或根进程里的 raise 保持「渲染并 `exit(1)`」这条路(`docs/intro/concurrency.md`)。`halt()` 走同一个排空——它此前泄漏整条帧链，是另一处形状完全相同的站点。没有 emitter 改动，也没有展开器：帧链在堆上，而 fiber 的收尾路径早已存在。
- [x] **T50.3** — `c` 目标的 `send` 送快照：`emo_deep_copy` 在发送处重建可变的那些种类，信箱持有这份副本，遵循解释器自己的规则，覆盖本运行时装有的那些种类。随之而来的是一行 emitter 改动——信箱的 take 会释放它唯一的那份持有，所以 receive 的扫描现在自己持有一份。
- [x] **T50.4** — 文档：`CHECK.md` 的跨 target 条目改写为已定并修正代价估算，`docs/intro/concurrency.md` 里按引用传递那句修掉，T23.6 的注记更新，设计闸门表更新，本里程碑补上。`typescript` 目标 send 仍共享这一项记为条目的开放剩余项，而不在这里修，因为修它属于浏览器运行时拆分(T48.10)的工作。

---

## M18 — `c` 目标上的 TLS

TLS 从来不缺位于标准库——`net_tls_connect`、`net_tls_connect_insecure` 与 `net_listen_tls` 早已是内建，解释器的调度器与独立 OCaml 运行时通过 opam `ssl` 库实现了它们，`typescript` 映射到 `node:tls`，`http` 的 `https://` 更是在纯 Emo 源码里路由到 `net.tls_connect`。缺口在 `c` 目标——也就是默认 target：三个名字落进 `emo_unsupported`，`https` 恰好死在 `emo build` 默认运行的地方。这里做的是一致性，不是新表面：C 运行时以 ocaml 调度器为语义基准，把三个内建落在系统 OpenSSL/LibreSSL 之上;链接按 IR 的实际使用闸住，不碰 TLS 的程序绝不链接 OpenSSL;原型全部手写，因为没有哪个 target 平台欠我们一份 OpenSSL 头文件;用户级 FFI 路线经过评估后被拒绝(`CHECK.md`)。

### 步骤 51 — `c` 目标上的 TLS · `plan/step-51-tls-c-target.md`

**前置：** 无。
**完成标准：** `https://` 请求在 `c` 上端到端跑通(captive TLS server，与解释器的 `expected.txt` 逐字节一致);验证通过的握手、verify-fail 钉子、insecure 轮转与服务端 TLS echo 在解释器与 `c` 上全绿;不用 TLS 的 `c` 构建既不链接也不依赖 OpenSSL(`nm` 钉子)，每个 target 上既有的金测逐字节不变;运行时自造的 reason 字符串在 interp / `c` / 独立 ocaml 运行时三方逐字节一致;文档把故事讲全(`docs/stdlib/net.md`、`docs/stdlib/http.md`、zh-CN 镜像)。

- [x] **T51.1** — 链接闸门：`emo_c_runtime.c`/`.h` 里圈出的 TLS 段——手写原型加冻结常量，`EMO_HAS_TLS` 下是真实现，否则是 `emo_unsupported` 函数体——emitter 为三个名字开显式臂并翻起 IR 走查的 `uses_tls` 旗标，CLI 经 cclib 槽位有条件地追加 `-DEMO_HAS_TLS` + `-lssl -lcrypto`，前置一个探测调用、失败时报出修复办法;c_goldens 里用 `nm` 钉住「不用 TLS 的构建不引用任何 `SSL_` 符号」。
- [x] **T51.2** — 客户端握手：TCP 复用既有的 `emo_net_connect`，随后非阻塞 `SSL_connect` 按 `WANT_READ`/`WANT_WRITE` 停车(调度器的 poll 循环补上可写等待钩子);`TLS_client_method`、TLS 1.2–1.3 窗口、系统信任库、SNI、`SSL_set1_host` + `SSL_get_verify_result`、带库自身版本串的版本下限拒绝、`the TLS handshake with <host>: ` reason 前缀，以及 CA + 服务端证书夹具(`SAN=localhost,127.0.0.1`)经 `SSL_CERT_FILE` 驱动的验证通过回环握手。
- [x] **T51.3** — 数据面与 insecure 变体：读/写按 `fd → SSL*` 侧表分流，停车纪律与握手相同;`close()` 走 `SSL_shutdown` 并释放;超时语义对齐 ocaml 侧 conn;`net_tls_connect_insecure` 是同一条路只关验证。
- [x] **T51.4** — 服务端：`net_listen_tls` 加载 PEM 对(失败时报 ocaml 同形的 `cannot load the TLS certificate for <host>:<port>`)，监听 fd 登记上下文，`accept` 执行 `SSL_accept` 并登记连接;解释器与 `c` 各跑一个程序内的 TLS echo 服务端 + 客户端，落在本机 `127.0.0.1:0`。
- [x] **T51.5** — 金测：`examples/https_roundtrip` 打 harness 的 captive ocaml-ssl TLS 服务端，`expected.txt` 取自解释器、在 `c` 上逐字节一致，挂进 c_goldens;独立 OCaml 运行时补上它自己的 TLS 轮转测试——那条路实现了 TLS 却从来没测过。
- [x] **T51.6** — 文档：`docs/stdlib/net.md` 的 TLS 限制改成已实现的故事(ocaml-ssl / node:tls / 系统 OpenSSL-LibreSSL，写明版本下限)，`docs/stdlib/http.md` 的「`https` 需要 TLS，而 `c` 拒绝」退场，zh-CN 镜像、闸门表与 `plan/README.md` 状态表同步。

---

## M19 — `wasm` 与 `beam` 上的 Map

`Map` 是仅剩的两个宿主 target 都拒绝的唯一能力内建：解释器、`c`、`ocaml` 与 `typescript` 都实现了它，而 `wasm` 与 `beam` 在降级阶段就拒绝 map 字面量(`the wasm/beam target does not support Map yet`，这条拒绝从 T16–T18 两个运行时诞生起就在)。它如今已经承重：`plot` 包的 `Table` 与通道词表是 Map 形状的(decision 4/10/16，Step 42 因此阻塞)，`slog` 的 manifest 在缺口合上之前主动收窄自己，而 `Exception.new(data:)`——一个 Map——在这两个 target 上无法携带崩溃上下文(`CHECK.md` 记有常设注记)。机制在两边都已有蓝本：`wasm` 用 WasmGC 结构体降级可变的 `List`(`$vlist` 叠 `$lnode` 节点，运行时函数 61–67)，`beam` 用新 ref 作键的进程字典(`emo_list_new`，`{'emo_list', K}` 标签)，两者的方法面形状正是 Map 需要的。M19 沿这两个先例落地 Map——插入序、六种键类型、结构化 `==`(内容相等、与插入序无关，解释器的规则)、`{key: value}` 渲染与已有实现的四个 target 逐字节一致——并顺手关掉新可变性使之可达的那条 `wasm` send 快照遗留(`CHECK.md`，step 50)。可变种类在 `beam` 上保持进程内(这是 `List` 的先例——标签跨进程发送后，首次使用时响亮报错，今天是 `emo_no_list`，`emo_no_map` 与之并列);`riscv64` 仍是唯一的拒绝，能力层维持冻结。

### 步骤 52 — `wasm` 与 `beam` 上的 Map

**前置：** 无(解释器与 `c`/`typescript` 的实现是语义基准)。
**完成标准：** 一个 map 程序——字面量、`Map.new`、七个方法、结构化 `==`、`{key: value}` 打印、双绑定上的别名——在全部六条路径(interp、c、ocaml、ts、wasm、beam)上逐字节一致;`Exception.new(data:)` 在 `wasm` 与 `beam` 上携带 data;`send` 在 `wasm` 上送快照;`slog` 声明这两个 target、其金测进入两个名单;每个 target 上既有的金测逐字节不变;文档把故事讲全。

- [x] **T52.1** — wasm 运行时的 map 结构：`$vmap`——键数组、值数组、计数，采用 `$vbuilder` 倍增缓冲的形状，线性扫描查找(plot 尺度的 map 很小，而数组顺序*就是*插入序)——加运行时函数 `map_new`、`map_get`(未命中报 E3004 `no key ... in this Map`，解释器的错误)、`map_set`(已存在的键保留首次插入的位置)、`map_has`、`map_remove`(压缩时保持相对顺序)、`map_len`、`map_keys`、`map_values`、`map_str`(按插入序渲染 `{key: value}`，键与值都走共享的 `to_str`)，以及装箱原始值的键相等助手;追加在数组/builder 渲染之后，索引表与 `runtime_count` 机械更新(main 保持 60，List 保持 61–67，map 操作随后)。
- [x] **T52.2** — wasm 降级：`Map_lit` 经 `map_new` 构建(emitter 负责把 `Map.new` 的变长 pairs 打包)，七个方法按接收者的 `MapType` 分派，结构化 `==` 与 `to_string` 接线;`emo_wasm.ml` 里两处 `Lower_error` 拒绝(`Map_lit` 臂与 `MapType` 方法臂)删除，过时的 `Make_exception` 注记更新，`Exception.new(data:)` 得以降级。
- [x] **T52.3** — wasm 的 send 快照：`rt_send` 在消息进信箱前深拷贝——Map、Box、List、ArrayBuilder 重建(map 副本保持插入序)，不可变种类与 `Pid` 原样通过——即 `c` 运行时 `emo_deep_copy` 的规则，关掉记录在案的一致性遗留(`CHECK.md`，step 50);`cross_target` 语料在 `wasm` 上钉住它。
- [x] **T52.4** — beam 运行时的 map 助手，走 `emo_list_new` 的纪律：`emo_map_new/1` 铸新 ref，把 `{Order, Pairs}`——插入序键表与 Erlang map 键→值——存进进程字典，标签 `{'emo_map', K}`;`emo_map_get/2`(未命中报解释器的 E3004 消息)、`emo_map_set/3`(已存在的键保留首次插入位置)、`emo_map_has/2`、`emo_map_remove/2`(过滤顺序表)、`emo_map_length/1`、`emo_map_keys/1`、`emo_map_values/1`、`emo_map_str/1`，以及 `emo_map_equal/2`(同尺寸、逐键值相等、与顺序无关);键限于六种可哈希原始类型、以 `=:=` 比较，`1` 与 `1.0` 保持不同。
- [x] **T52.5** — beam 降级：`Map_lit` → `emo_map_new`，方法臂在名字服务多个类型处按 `{'emo_map', K}` 标签分派(`get`、`length`、`to_string`——bytes 的先例)，结构化 `==` 经 `emo_map_equal`，过时的 `Make_exception` 注记更新，`Exception.new(data:)` 在 `beam` 上携带 data。
- [x] **T52.6** — 金测：`examples/map_demo`——字面量、`Map.new(pairs)`、七个方法、经 `keys()`/`values()` 看插入序、首次插入位置、删除、别名、`==`(同内容不同插入序相等、不等的 map 不等)、`{key: value}` 打印，以及一个携带 `data` 的 `Exception.new`——`expected.txt` 取自解释器，在全部五个金测名单里逐字节一致;检查期键类型钉子(E4020)走既有的诊断测试。
- [x] **T52.7** — 标准库加宽：`slog` 的 manifest 增至 `wasm` 与 `beam`(它收口时记下的条件——今天声明能跑的 target，缺口合上时加宽)，`slog_demo` 进入 wasm 与 beam 金测名单，逐字节一致。
- [x] **T52.8** — 文档：`docs/demo-targets.md` 的能力故事(`wasm`/`beam` 的 Map 拒绝退场;`riscv64` 仍是唯一)、`docs/stdlib.md` 的 slog 行、`docs/visualization.md` 的五 target Table 主张就此字面为真、`CHECK.md` 的 T16.5 注记(`slog` 等待 `Map`)记录其解决、zh-CN 镜像，以及 `plan/README.md` 的状态表。

---

## M20 — 数值库

netlib 评估(`docs/math-netlib.md`，2026-10-22)把「基于 netlib 的高性能数值库」拆成两个互相拉开的目标：netlib 提供的是算法与参考语义，不是速度;而数组级的性能档位横在数组 FFI 之门后面——`Array[T]` 在任何位置都过不了 `foreign`(E4200)，数组是装箱且值语义的，`c` 运行时只有一条 OS 线程。评估发现已经就绪的，是这扇门之前的一切。`math` 0.1.0 已经用建在 `Float64.to_bits`/`from_bits` 之上的固定阶级数，让 `exp`/`log`/`log10`/`pow` 在全部五个宿主 target 上逐字节一致(plot 的 SVG 金测正立足于此);T39.3 定下了钉在 `c`/`ocaml`、其余 target 惰性的 opt-in `*_native` 快速通道。M20 沿评估的前两个阶段延伸这套机制。步骤 53 补全纯 Emo 表面——三角、反三角与双曲函数，`log2`/`exp2`/`hypot`，复数算术与仿 FFTPACK 的 radix-2 FFT，值语义数组上的 BLAS1，仿 LAPACK `gesv` 的带部分主元 LU 求解器，以及误差函数与伽马函数——每一项在五个 target 上逐字节一致，并有一套源自 ELEFUNT 的测试电池把位损失打印成金测，让精度成为一次 diff。步骤 54 加上原生快速通道：`fastmath` 包——把 `math` 的标量表面作为宿主 libm 绑定落在 `c`/`ocaml` 上;T39.3 放进 `math` 0.1.0 的四个 `*_native` 孪生在未发布状态迁入，`math` 在全部五个 target 上保持纯 Emo、逐字节一致——以及 `quad` 包——把 f2c 转译的 QUADPACK 收在一个「标量 + 回调」的 shim 之后(今天的 FFI 唯一放行的形状)，仅在 `c` 上，收敛失败经 `(R.ok, …)`/`(R.error, …)` 二分上报。阶段 3——BLAS2/3 与 LAPACK 子集的原生绑定——不在本里程碑之内;它等待数组 FFI 之门作为独立的编译器 step 落地。每个任务都按闲余时间的尺寸切分：每一项完成后 `dune test` 保持绿、既有金测逐字节不变。暂定决策标在做出它的那条任务上：以 BLAS 名字作 API 词表、复数以交错形式放在扁平 `Array[Float64]` 里、矩阵是带显式维度的扁平行主序 `Array[Float64]`、range reduction 的上界，以及包名 `quad`。

### 步骤 53 — 纯 Emo 数值表面

**前置：** 无(`math` 0.1.0 的级数纪律是基底;T39.3 定下了原生机制，在步骤 54 之前被 `fastmath` 包取代)。
**完成标准：** 每个新函数经级数纪律在全部五个宿主 target 上逐字节一致，各自在 `examples/` 下有金测;源自 ELEFUNT 的测试电池本身是一个金测;每个 target 上既有的金测逐字节不变;`dune test` 绿;文档记下表面及其精度记录。

- [x] **T53.1** — `sin` 与 `cos`：Cody–Waite range reduction 到 |r| ≤ π/4，对照拆成三段的 π/2 常量(于是在一个写明的 |x| 上界内归约是精确的——超过上界的调用 raise，而不是悄悄丢位;暂定，日后可用 Payne–Hanek 归约抬高上界)，象限选择，各自一个固定阶 Taylor 级数——在每个 target 上同样的运算、同样的顺序。`examples/math_trig` 是金测。
- [x] **T53.2** — `tan`：沿用 T53.1 的归约，然后取两个归约后级数的商，按象限切换符号与倒数;极点在二进制浮点里不可达，故没有定义域 raise，π/2 附近的行为写进文档。`examples/math_trig` 加面板。
- [x] **T53.3** — `atan` 与 `atan2`：参数折叠(|x| > 1 走倒数恒等式，tan(π/12) 折叠进短级数区间)，固定阶奇级数，`atan2` 的象限拼装把坐标轴与带符号零的情形逐一写明——`atan2(0.0, 0.0)` raise(暂定：C 的惯例返回 0，Emo 的定义域规则说这里没有值)。金测 `examples/math_inverse_trig`。
- [x] **T53.4** — `asin` 与 `acos`：经 `atan` 核心(`asin(x) = atan(x / sqrt(1 − x²))`，|x| 趋近 1 时用互补形式以免根号抵消)，`acos` 由 `asin` 得出;|x| > 1 raise，包的定义域规则。`examples/math_inverse_trig` 加面板。
- [x] **T53.5** — `sinh`、`cosh`、`tanh`：在既有 `exp` 之上组合，`sinh` 与 `tanh` 在小 |x| 处用短奇级数(差 `(e^x − e^−x)/2` 在那里抵消)，`tanh` 在 `exp` 可能溢出之前饱和到 ±1;`sinh`/`cosh` 溢出 raise，即 `exp` 的规则，因为 `beam` 的浮点装不下无穷。金测 `examples/math_hyperbolic`。
- [x] **T53.6** — `log2`、`exp2`、`hypot`：`log2` 取自 `log` 分解出的指数与尾数而不是 `log(x) / ln 2`，于是每个 2 的幂都精确作答;`exp2` 走 `exp` 的缩放(整数部分用 `pow2`，小数部分用级数);`hypot` 经 2 的幂重缩放做到既不上溢也不下溢。`examples/math_demo` 加面板。
- [x] **T53.7** — 复数算术(`internal/complex.emo`)：加、减、乘、除(Smith 算法，朴素商式不会溢出)、经 `hypot` 的 `abs`、`conj`、缩放，以及经 T53.1 的 `sin`/`cos` 的 `from_polar(r, θ)`;一个值在标量表面上是 `(re, im)` 的 `Float64` 对，需要向量时交错放进扁平 `Array[Float64]`(暂定——FFT 是消费者)。`examples/math_complex` 是金测。
- [x] **T53.8** — 仿 FFTPACK `cfftf`/`cfftb` 的 radix-2 复数 FFT：在 T53.7 的交错数组上做迭代式 Cooley–Tukey，位反转置换，旋转因子取自包自己的 `sin`/`cos`(于是表是逐字节一致的，而非 libm 的)，正变换与逆变换(`ifft` 按 1/n 缩放);长度不是 2 的幂则 raise——混合基数是日后的工作，不是静默回退。金测 `examples/math_fft` 在同一程序里用朴素 O(n²) DFT 钉住结果。
- [x] **T53.9** — `Array[Float64]` 上的值语义 BLAS1：`dot`、`nrm2`(参考 BLAS 的缩放累加，不会溢出)、`asum`、`iamax`，以及返回新数组的 `scal`/`axpy`——没有任何原地写入，Emo 里没有原地;长度不匹配 raise。累加顺序固定并写进文档，这正是五个 target 能一致的原因。以 BLAS 名字作词表(暂定)。金测 `examples/math_blas1`。
- [x] **T53.10** — 仿 LAPACK `getrf`/`getrs` 的稠密求解器：`lu(a, n)`——在带显式维度的扁平行主序 `Array[Float64]` 上做带部分主元的 LU(暂定：不用嵌套数组，一个矩阵一次分配)，返回打包的因子与 `Array[Int64]` 主元向量;`solve(a, n, b)` 是 `gesv` 的形状;主元恰为零则 raise——矩阵版的除零——阈值写进文档。金测 `examples/math_solve` 用教科书方程组，其中一组不做主元就会失败。
- [x] **T53.11** — `erf` 与 `erfc`：交叉点以下用 Maclaurin 级数，以上 `erfc` 用连分数，各自固定阶;`erfc` 是独立函数而不是 `1 − erf`，尾部才不会抵消。金测 `examples/math_special`。
- [x] **T53.12** — `tgamma` 与 `lgamma`：Lanczos 近似，一组固定系数写死在源码里(构造上逐字节一致)，负半轴走反射公式，`lgamma` 覆盖 `tgamma` 溢出的区间;非正整数 raise，即极点。`examples/math_special` 加面板。
- [x] **T53.13** — 源自 ELEFUNT 的测试电池：Cody & Waite 的恒等式测试铺满整个表面(`sin` 对照 `3 sin(x/3) − 4 sin³(x/3)`，`exp` 对照其移位参数恒等式，`log` 对照乘积形式，等等)，参数取固定伪随机序列——包自带一个小线性同余生成器，序列才逐字节一致——按函数打印最大与 RMS 位损失。这是一个金测，`examples/math_elefunt`，其 `expected.txt` 就是精度记录：退化即 diff。
- [x] **T53.14** — 文档：`docs/stdlib/math.md`(含 zh-CN 镜像)写全表面、定义域与 raise 规则、T53.13 的精度记录、表示法决策(交错复数、扁平行主序矩阵);`docs/stdlib.md` 的 math 行;新金测进入五个金测名单;`plan/README.md` 的状态表。

### 步骤 54 — 原生快速通道

**前置：** 步骤 53(原生档遮蔽的纯表面;T53.13 的电池是验收标准)。
**完成标准：** `fastmath` 包在 `c` 与 `ocaml` 上承载绑到宿主 libm 的 `math` 标量表面，其余 target 不可用(require 在装载期报 E5007);`quad` 包在 `c` 上完成积分，QUADPACK 的错误标志经 `(R.ok, …)`/`(R.error, …)` 二分映射;每个 target 上既有的金测逐字节不变;`dune test` 绿;文档把两者讲全。

- [x] **T54.1** — 步骤 53 标量函数的宿主 libm 绑定进 `fastmath`，不带后缀(`sin` 到 `tanh`、`atan2`、`log2`、`exp2`、`hypot`、`erf`、`erfc`、`tgamma`、`lgamma`——包限定名本身就说明是原生)，扩充这个已承载四个未发布孪生的包(自 `math` 0.1.0 迁出：`exp`、`log`、`log10`、`pow`，连同 `e`/`pi` 常量)与 `examples/fastmath_demo`(自 `math_native` 更名，进 c 金测名单)。钉死机制就是包的 `targets = ["ocaml", "c"]`：其余 target 上 require 在装载期报 E5007，解释器下调用报 E3009。文档写明「跟随宿主 libm、不逐字节一致」。
- [x] **T54.2** — 电池跑原生版：一个仅 `c` 的伴生金测(`examples/fastmath_elefunt`，只进 c 金测名单)，在 `fastmath` 的绑定上跑 T53.13 的恒等式，按函数打印「是否在写明的位损失预算内」的判定而不是原始位数，于是金测在不同宿主 libm 上都成立——这正是评估所要求的、在把快速通道称为「准确」之前要拿到的数字。
- [x] **T54.3** — `quad` 包(名字暂定)，`targets = ["c"]`，沿 `sqlite3` 的先例：f2c 转译的 QUADPACK `dqags` 及其牵出的例程(`dqagse`、`dqk21`、`dqelg`、`dqpsrt`，`d1mach` 常量改写为字面量)vendored 进包树;一个持有工作区(固定 `limit`)的 C shim，暴露今天的 FFI 唯一放行的形状——被积函数是单方法接口(`def at(x Float64) Float64`，回调契约)，界与容差是 `Float64`，回传 `(result, abserr, neval, ier)` 元组;Emo 表面 `integrate(f, a, b, epsabs, epsrel)` 把 `ier = 0` 映射为 `(R.ok, (value, abserr))`，QUADPACK 的失败码映射为带 netlib 措辞的 `(R.error, reason)`——收敛失败是预期结果，不是违规。金测 `examples/quad_demo` 进 c 金测名单。
- [x] **T54.4** — 无穷区间：`dqagi` 经同一个 shim(netlib 变换到 (0， 1])，以一个枚举参数命名三种区间——从某界到 +∞、从 −∞ 到某界、整条实轴——而不是用无穷的 `Float64` 界(命名暂定)。`examples/quad_demo` 加面板。
- [x] **T54.5** — 文档：`docs/stdlib/quad.md`(EN + zh-CN)写 API、错误码映射与宿主依赖说明;`docs/stdlib.md` 的行(`math` 行、新增 `fastmath` 行与 `quad` 行);`docs/stdlib/fastmath.md` 扩全表面(页面已存在，含四个迁入的绑定与 zh-CN 镜像);`docs/math-netlib.md` 的阶段表标注阶段 1–2 已落地、阶段 3 仍挂起，连同 zh-CN 镜像;`plan/README.md` 的状态表。

## M21 — crypto 包

Go 调研(`pkg.go.dev/crypto@go1.27.3`，26 个包)用减法定出了范围。Go 保留坏掉的过去——DES、RC4、DSA、MD4——只因存量数据还要解密;一门全新语言的标准库没有这种包袱，可以直接拒收。Go 一半的包是协议管道——`tls`、`x509`、`asn1`——而这一层在步骤 51 已有答案：`net` 的 TLS 骑在系统 OpenSSL/LibreSSL 上，不是 Emo 侧的协议栈。剩下的正是可移植的原语层，而纯 Emo 规则在这里是要点而非妥协：`math` 0.1.0 已确立固定阶源码在全部五个宿主 target 上逐字节一致，RFC 与 NIST 测试向量随之把每个 target 钉到同一个答案——并与 Go 自己的包逐位对照，向量在本机生成、冻结进金测，互操作的主张就是一次 diff。本步骤落地一个包 `crypto`——哈希(SHA-2、SHA-3、SHAKE;MD5 与 SHA-1 收在 `crypto.legacy` 后面，名字即警告)、HMAC、HKDF 与 PBKDF2、常量时间比较、ChaCha20-Poly1305、AES 连同 GCM 与块模式、Ed25519/X25519——外加独立的 `rand` 包，熵源是纯 Emo 唯一变不出来的东西，而按 target 绑定它会把 `crypto` 的 target 名单撕开。错误二分沿 house 规则：密钥长度错 raise,tag 校验失败是 `(R.error, "crypto: authentication failed")`。文档里骑两节诚实说明：AES 先以 T-table 落地，缓存时序的告诫与它同一口气写明(AES-NI shim 是日后 `c` 上的可选加固;GHASH 是纯位运算，没有这条告诫)，常量时间承诺为源级纪律——没有依赖秘密的分支或查表下标——各后端的保证逐 target 写文档，不夸大。RSA 等一个内部 bignum 地基;Ed25519 以定长 limb 域算术承担签名。TLS、x509 与后量子集合都不在本里程碑，各自是未来的独立步骤。每个任务保持闲余时间尺寸的纪律：每项之后 `dune test` 绿、既有金测逐字节不变。

### 步骤 55 — 标准库：`crypto` · `plan/step-55-stdlib-crypto.md`

**前置：** 无(`base64` 是字节纪律的现成范例;`math` 0.1.0 证明纯 Emo 的级数纪律承载得起真算法)。
**完成标准：** 每个纯函数在其金测所骑的每个 target 上逐字节一致;RFC/NIST 向量与 Go 生成的伴生向量钉成 diff;Project Wycheproof 的案例摆在抽样的边界上;每个 target 上既有的金测逐字节不变;`dune test` 绿;文档写全表面、错误二分与诚实说明各节。

- [x] **T55.1** — 字纪律与包骨架：先做探针——`>>` 实测为算术移位(符号扩展)，`<<` 按 2^64 回绕，解释器与 `c` 逐字节一致;`internal/word.emo` 带掩码惯用法的逻辑右移(常量 `n > 0` 时 `(x >> n) & ((1 << (64 - n)) - 1)`)，两种宽度的 `rotl`/`rotr`，大端的 u32/u64 `Bytes` 读写;`stdlib/registry/crypto/0.1.0`——manifest 覆盖全部五个 target，根 `crypto.emo` 承载 `subtle`(各 MAC 经它做常量时间等值);29 个探针向量经独立计算复核，自 T55.2 起经摘要金测钉死——示例够不到 `internal/`。探针还撞出一个 c target 的角落：模块绑到一个名字上(`const word = word`)后，其使用点是动态的，而动态世界拒绝位运算符——包内各模块调用内部一律走直接限定路径(`word.lshr(…)`)，不经过接线 const。
- [x] **T55.2** — SHA-256 与 SHA-224(FIPS 180-4)：压缩函数以 `Int64` 承载 32 位字(带掩码，每次移位都精确)，消息调度走 16 字滚动窗口，填充;`crypto.sha2` 的流式(write/sum/reset/size)与一次式，底下是 `internal/sha256.emo` 的引擎——一个类，其可变状态骑在一个 `Bytes` 上(字段只能在 init 里赋值，于是盒子装着工作字、待填块与两个计数，经字层的 store 变异);金测 `examples/crypto_hash` 收 RFC 6234 全套——"abc"、56 字节双块边界、112 字节两块向量、55/56/57/63/64/65/119/120/127/128 的填充边界、0x00–0xFF 字节横扫——每条摘要都由本机 Go `crypto/sha256` 生成、经核对后冻结进 `expected.txt`，另有流式等场面板(1 到 65 的分块)、sum 不扰状态与 reset 面板、hex 编解码的边界;`examples/crypto_hash_million` 骑 RFC 6234 的百万 `a` 向量过流式路径——解释器十九秒、编译后四分之一秒，故只进 c 金测名单;`crypto.hex_encode`/`hex_decode` 进根模块作摘要的渲染(严格、带偏移)。解释器到 `c` 逐字节一致;`dune test` 绿。
- [x] **T55.3** — SHA-512 家族与 legacy 一对：SHA-512/384/512-224/512-256 落在 `internal/sha512.emo`——128 字节块、80 轮、64 位 lane 原生回绕(无需掩码;只用 T55.1 的逻辑右移与旋转)，常量从规范定义推导并与参照摘要核对，不是手抄(/224 与 /256 的初始字走 §5.3.6 的生成函数——靠推导而不是记忆，记忆里那八个字错了三个);公开面骑 `crypto.sha2` 的 `Wide` 类，摘要长度即变体(64/48/28/32)，工厂 `new512`/`new384`/`new512_224`/`new512_256` 与一次式并列在 32 位家族旁;SHA-1 与 MD5 在 `internal/sha1.emo`/`internal/md5.emo` 之后收进 `crypto.legacy`——只做一次式，文档写明对一切安全用途都是坏的，MD5 从头到尾小端;金测长到 98 条 Go 一致向量(64 位家族过五条消息、111/112/113/127/128/129 的填充边界、横扫;legacy 一对过同样的五条与横扫)外加 64 位流式/reset 面板;本步还趟出一个真后端 bug:crypto 带来了第一批越过 2^63 的 Int64 常量，OCaml 发射器不带括号的负字面量(`Emo_eval.Int64 -…L`)被解析成减法——所有 `%LdL` 发射点现在都过一个加括号的助手(`emo_codegen.ml`)，ocaml target 与解释器、`c` 一样逐字节一致;`dune test` 绿。
- [x] **T55.4** — `Hash` 接口与 HMAC(RFC 2104)：结构式接口(`write`/`sum`/`reset`/`size`/`block_size`)落在 `crypto.hash`，`Digest` 与 `Wide` 以形状作答——金测用一个收接口参数的函数同时握住两者;HMAC 覆盖 SHA-2 家族，引擎在 `internal/hmac.emo`——RFC 的密钥准备(长于块先哈希、短于块补零、0x36/0x5c 两块垫)，变体骑在包装器自报的代号上，于是引擎只骑 sha2 的一次式、依赖保持单向(模块环会被拒;而流式 HMAC 想要的「接口工厂」形状这门语言还没有，故 HMAC 只做一次式——暂定);tag 按文档经 `crypto.constant_time_compare` 比较，不用 `==`;金测长到 134 条 Go 一致向量——RFC 4231 的 tc1–tc4、tc6、tc7(131 字节密钥强制走哈希密钥路径)铺满六个算法;解释器、`c`、ocaml 逐字节一致;`dune test` 绿。
- [x] **T55.5** — `crypto.kdf` 上的 HKDF(RFC 5869)与 PBKDF2(RFC 8018)，引擎在 `internal/kdf.emo`：HKDF 的组合式与 expand 步覆盖六个 SHA-2 变体，extract 如实写成它本来的 HMAC 调用(不重复出函数)，缺席的盐以哈希长度的零字节顶上;输出长度上限(255 倍哈希长度)、负长度、少于一次的迭代数都 raise——这些是构造自身的规则——而次数本身就是普通的 `Int64` 参数，包里没有工作因子政策;引擎骑 internal.hmac 的一次式，依赖单向;金测长到 145 条 Go 一致行——RFC 5869 的 tc1–tc3 铺满家族(tc2 的 80 字节输入在内)、把 RFC 自己的 PRK 经 hex 解码器喂进 expand、RFC 7914 的 PBKDF2 向量外加宽家族——`examples/crypto_kdf`(仅 c，与百万 a 同理)钉住经典的 4096 次迭代，这是迭代循环每个差一错误最先现形的形状：解释器一分钟、编译两秒;解释器、`c`、ocaml 逐字节一致;`dune test` 绿。
- [x] **T55.6** — `crypto.sha3` 上的 SHA-3 与 SHAKE(FIPS 202)，引擎在 `internal/keccak.emo`：Keccak-f[1600] 按 Keccak 团队的紧凑参考实现——ρπ 原地携带走位(无偏移表)、轮常量由 0x71 LFSR 逐位生成(无常量表)——是推导不是手抄，并经参照摘要证明;四个定长输出的哈希与 SHAKE128/256(长度由调用方命名)，暂只做一次式(暂定——流式形状等出现消费者再说);金测长到 175 条 Go 一致行(四个哈希过五条消息与横扫、SHAKE 取 32 与 137——跨过 rate，挤压会续杯);本步还撞出两面语言墙：`Bytes.new` 应答渐进类型，静态接收者上的严格 `set` 拒绝渐进实参——字节访问改走六个参数化门助手，即 base64 `fill_encode` 的形状;E3005 拒绝检查器无法证明非负的移位计数——字层的旋转器带上 `n <= 0` 收窄守卫(ρ 的移位量是动态的);解释器、`c`、ocaml 逐字节一致;`dune test` 绿。
- [x] **T55.7** — `rand` 包：熵源经一个运行时实现 `rand_bytes` 逐宿主 target 绑定——`rand_` 前缀进 IR 的 runtime-impl 表、checker 的签名表、解释器与独立 OCaml 运行时(`/dev/urandom`，读满计数)、C 运行时(`getentropy`，一次 256 字节)、Node 宿主(`crypto.randomBytes`)、beam 发射器(`crypto:strong_rand_bytes`，像 `emo_bytes_new` 一样存在 ref 之下);wasm 宿主供不出熵，target 名单拒收，是声明在案的拒绝。表面是 `rand.bytes(n)` 应答 `(R, Bytes)`——沿 `plot.png` 先例：熵本就是字节，而 String 在 typescript 上装不下——负计数 raise，熵源拒绝是 `(R.error, "rand: …")` 值。确定性流是 `rand.drbg_sha256(seed, length)`——SP 800-90A 的 HMAC-DRBG,SHA-256，一次式形状——应答 `Bytes`，在每个 target 上逐字节一致，这需要 crypto 的第一批字节门：`sha2.sha256_bytes`、`hash.hmac_sha256_bytes`，以及 `Digest`/`Wide` 上的 `write_bytes`/`sum_bytes`(引擎的 `finish` 现在应答 `Bytes`，String 门是它的 `to_string`)。金测 `examples/rand_demo` 钉住流(与 Python 公式核对)并对熵源做长度与二次抽取不同的冒烟——解释器、`c`、ocaml、typescript、beam 五个名单全上。**found-not-fixed，记在 `CHECK.md`**：crypto 的 String 面在 typescript 上不健全(摘要字节过 0x80 变 U+FFFD;131 字节密钥的 HMAC 崩溃)——字节门是已证明的修法形状，表面迁移是待决。
- [x] **T55.8** — 表面落到 Bytes：`crypto` 的每扇门都收 `Bytes`、答 `Bytes`——SHA-2 一次式与 `Digest`/`Wide` 类(`write`/`sum`)、`Hash` 接口、HMAC、HKDF 与 PBKDF2(缺席的盐现在是空 `Bytes`)、SHA-3 与 SHAKE、legacy 一对、`constant_time_compare`，以及 `rand.drbg_sha256` 的种子——文本仍是文本：`hex_encode` 答 String，`hex_decode` 读 String，哈希文本的调用方交 `text.to_bytes()`。这项决定(2026-11-01)修订了 T55.2 的「String 在表面」规则，理由正是步骤 45 `plot.png` 定下的：String 在 typescript 上装不下原始字节。内部引擎本就是 Bytes;String 管道(HMAC 与 KDF 的 String 引擎、`_bytes` 孪生)删除而非翻倍。每个金测的 `expected.txt` 迁移前后逐字节相同——算法没有动——`crypto_hash` 进入 typescript 金测名单，在前一天还打印 U+FFFD 并崩溃的地方通过;`CHECK.md` 的条目记下决议。
- [x] **T55.9** — `crypto.cipher` 上的 ChaCha20-Poly1305(RFC 8439)：块函数与密钥流 XOR(`chacha20(key, nonce, counter, data)`)、一次式 Poly1305(`poly1305(key, message)`——五个 26 位 limb,Donna 的 32 位基数，每个乘积都在 2^56 之下)、AEAD 一对——`chacha20_poly1305_seal` 应答密文接 tag，`chacha20_poly1305_open` 应答 `(R.ok, plaintext)` 或 `(R.error, "crypto: authentication failed")`，翻转的字节、错误的 AAD、截断的盒子是同一个回答;密钥/nonce/计数器错误则 raise。金测 `examples/crypto_aead` 钉住密钥流块、§2.4.2 流、§2.5.2 tag、§2.8.2 盒与 open、三种伪造，以及块与 pad16 边界的尺寸——对照 RFC 自带向量与一份先自证再使用的 Python 参照(Go 把这套构造藏在 x/crypto 之后)——五条路径逐字节一致。本步趟出 typescript `get_u32_le` 带符号读取的 bug(`CHECK.md`，已修)与新代码自身的两处块边界缺陷。
- [x] **T55.10** — `crypto.cipher` 上的 AES 与 GCM：分组密码落地为 S-box 字节式而非 T-table——一张推导表而非五张，SubBytes 查表的缓存时序告诫同口气写明(无分支的 xtime 与域乘;AES-NI 的 C shim 仍是日后 `c` 的可选加固)——带 128/192/256 的密钥扩展、正向与逆向分组、CTR(全 128 位大端计数器，复制调用方的 IV)、带 PKCS#7 的 CBC(坏填充是值 `(R.error, "crypto: invalid padding")`，填充预言机告诫写明)、以及 GCM——GHASH 纯位运算(无分支、无表、无此告诫)，12 字节 nonce、16 字节 tag,nonce 复用是调用方不可挽回的合同违约。S-box 与逆表由 GF(2^8) 求逆与仿射映射推导，落地前经 Python AES 过齐 FIPS 197 附录 C 的三条已知答案。金测 `examples/crypto_aead` 长出 AES 面板——三条 KAT 与其解密、GCM 的 NIST 案例 1 与 2、跨块与 pad16 边界的九个 GCM 尺寸、各六长度的 CBC 与 CTR、以及越过低字节的计数器进位——五十条 Go 行逐字节一致;五条路径逐字节。顺手找到并修复：`aes_ctr` 改写了调用方的 IV——计数器块现在先复制。
- [x] **T55.11** — Ed25519 与 X25519(RFC 8032、RFC 7748)：先做探针——`Int128` 是 E4005，`2^32 · 2^32` 答 0(乘法按 2^64 回绕，没有 128 位乘积)，`(2^51 − 1)²` 回绕——于是五 limb 的 radix 2^51 出局，域骑十个带符号 `Int64` limb、26/25 位交替基数(ref10 的 32 位形状)，落在 `internal/fe25519.emo`：每个 limb 乘积都在 2^53 之下，跨过 2^255 的项乘 19、奇奇项乘 2，十项之和在 2^63 之下;乘法器的和式由这条规则生成、整个 limb 层先在 Python 里镜像并对大整数算术模糊三千对再转写(生成器的初稿漏了奇奇项的因子 2——limb 0、1 对而 2 起的偶数 limb 错，limb 级 diff 一轮定位);舍入进位链、忽略第 255 位的 `from_bytes`、经商估计的 `to_bytes`、求逆与 (p − 5)/8 链、掩码 `cmov`/`cswap`;热路径直接读写 limb 盒并内联进位——冒烟面板解释器从 2.8 秒到 1.4 秒，逐字节不变。`internal/ed25519.emo`：点是持四个域盒的类、扩展坐标，§5.1.4 的加法与倍点(2d 与 Z·2Z 作单次乘积，乘法器的每个输入都守在界内)，标量乘走 256 位 double-and-add-always 加掩码选择，解码经 u·v³·(u·v⁷)^((p−5)/8) 带 sqrt(−1) 修正与 x = 0 带符号位的拒绝(非规范 y 接受，与 Go 读法一致)，模 L 标量骑十六个 32 位字——schoolbook 乘积里每个字乘积作为 64 位位型精确、经逻辑右移拆半，归约是 260 次掩码试减——以及方案本身：公钥、签名、验证即 [S]B − [k]A 重编码后与 R 比对(无 cofactor 的等式，Go 的形状)，S 不小于 L 拒绝。`internal/x25519.emo`：Montgomery 梯子 255 步带掩码交换、clamp，最高位由域自己的 `from_bytes` 忽略。常量推导不手抄：d、2d、sqrt(−1) 作 limb，基点作其编码，L 作其字。公开面：`crypto.sign`——`ed25519_public(seed)`、`ed25519_sign(seed, message)`、`ed25519_verify(public, message, signature)` 答 `Bool`，错消息、翻字节、非 64 字节签名、S 不小于 L、解不出的公钥同一个 false,seed 或公钥非 32 字节 raise——与 `crypto.ecdh`——`x25519(scalar, point)` 答 `(R, Bytes)`，全零共享密钥是值 `(R.error, "crypto: x25519 low-order point")`，另有 `x25519_public(scalar)`。金测：`examples/crypto_sign` 收 §7.1 五条向量(公钥、签名、验证)与拒绝面板(翻字节、错消息、S + L、63 字节签名、x = 0 带符号位、无根的 y)——21 行与 Go `crypto/ed25519` 一致，解释器五秒;`examples/crypto_ecdh` 收 §5.2、§6.1 双向、第一次迭代、u = 0 与 u = 1 的拒绝(原因钉死)与横扫——与 Go `crypto/ecdh` 一致;两者五个名单逐字节;`examples/crypto_sign_sweep`(十三个消息长度——解释器十一秒、编译十分之一秒)与 `examples/crypto_ecdh_iterated`(RFC 7748 的一千次迭代——解释器八十秒、编译 0.6 秒)仅 c。本步趟出 typescript 发射器的缺口：名为 `public` 的局部名原样发出，而它是严格模式 JavaScript 的保留字——`ts_local` 现在以 Emo 标识符不可能含有的 `$` 后缀护住 JS/TS 保留字，即 C 发射器 `c_ident` 的形状(`CHECK.md`，已修)。
- [x] **T55.12** — 文档：`docs/stdlib/crypto.md` 与 `docs/stdlib/rand.md`(EN + zh-CN)——根模块与八个子模块的全部表面连同每个签名、逐函数写明的 raise/error 二分(`rand` 另列表)、Bytes 载体规则、构造无法替调用方强制的两条合同(nonce 重用、CBC padding oracle)、常量时间一节写明源码级纪律、它的两处写明的例外(AES 的 S-box 查表、公开数据上的比较)以及逐 target 说明 `Int64` 是什么、这条纪律变成了什么——在任何 target 上都不是保证，没有任何 target 做过泄漏测量——还有点名被拒算法的 legacy 警告;`docs/stdlib.md` 的 `crypto`、`rand` 行与节，EN 与 zh-CN;README 的参考清单。金测名单按各 target 已落地的情况补齐：`crypto_hash` 进 beam 名单、四个 crypto 金测进 wasm 名单——全部逐字节一致，包声明的五个 target 现在每一个都有金测跑过。顺手两处小修正：SHAKE 的负长度以包自己的消息 raise(此前是引擎里 `Bytes.new` 的 E3004 冒出来)，仅 c 金测的解释器耗时改为实测而非估算——签名横扫十一秒、一千次 X25519 迭代八十秒。`plan/README.md` 的行写 done;M21 完成。

## M22 — `wasm` 上的文件 IO

wasm target 的宿主边界长出文件系统 syscall，规范宿主随编译器走，
最后一批还缺宿主 target 的 IO 包在它上面落地。决定记录在
`plan/step-56-wasm-file-io.md`;验收标准：`file`、`os`(fd/目录
半边)与 `bufio` 在 `wasm` 上可解析且逐字节一致，进程半边在调用点
拒绝并点名能力，`emo run --target wasm` 用随编译器走的宿主在 Node
下运行产物，一切既有 golden 在一切 target 上逐字节不变
(`CHECK.md`)。

### 步骤 56 — wasm 目标上的文件 IO(与规范宿主) · `plan/step-56-wasm-file-io.md`

**Prereq：** 步骤 16、20–22、31–38、50。**Done when：** `emo run
--target wasm` 逐字节跑通 `examples/os_fs_demo`、`file_read` 与
`bufio_demo`;fork 拒绝点名 `os_fork`;`emo build --target wasm` 仍
只产出 `.wasm` + `.wat`;`dune runtest` 绿。

- [x] **T56.1** — 协议与 `file` 两件套。import 表长出 `file_read`、
      `file_write` 与 `fetch`——syscall 把应答(文件内容，或宿主按
      Node 错误码 → strerror 对照表拼好的整条原因，与 c 运行时逐字
      节一致)暂存，guest 用 `fetch` 拷进一个新 `alloc` 运行时 bump
      出来的缓冲;`rt` 索引映射改为相对 import 数，新 import 机械地
      平移一切已定义函数;`Runtime_impl` 经 `string_args`/
      `fetch_string`/`r_pair` 降级两个名字;规范宿主以生成数据的形
      式随编译器走(`src/emo_codegen/wasm/wasm_host.mjs`)，金测的
      内联 runner 为它删除;bump 基址挪到 65536(页 0 留给宿主，内
      存以 2 页开局)。顺手找到并修复两个 wasm 运行时 bug——bump
      游标从未动过(拷贝循环的出口分支直接跳过了游标推进，是后端
      落地以来的死代码;每个消费者都在下一次分配前读走缓冲，所以一
      直无害)与 grow 增量只给长度算了页数(跨页边界后变负 →
      `memory.grow` 失败、`-1` 被 drop、拷贝越界——`plot_demo` 的
      第二张 SVG 抓住了它)。金测：scratch 探针钉住 ok 与 error 两
      路字节。
- [x] **T56.2** — os 的 fd/目录半边。再长十一个 import(共用 mode
      参数的 `os_open`、`os_read`、`os_write`、`os_close`、
      `os_list_dir`、`os_mkdir`、`os_rmdir`、`os_unlink`、
      `os_rename`、`os_getcwd`、`os_chdir`);`list_dir` 骑 NUL 分隔
      的名字流，guest 用既有的 `str_split` 拆分，宿主侧按字节序排
      序(对齐 c 运行时的 `qsort`);进程半边(`getpid`、`getppid`、
      `fork`、`waitpid`、`pipe`、`execv`、`_exit`)降级为调用点
      raise 并点名能力——解释器的运行时拒绝是先例，而编译期拒绝会
      杀死整个包(它自己的函数体就调用这些名字)。金测：scratch
      探针钉住 fork 拒绝的消息。
- [x] **T56.3** — `emo run --target wasm`：riscv64 臂的形状——构建
      进 `.emo-build`，探测 `node`(缺席 exit 69)，宿主写在产物旁
      边，从调用方工作目录运行，相对路径的解析与解释器一致;`emo
      doctor` 的 wasm 行点名运行路径;`--target` 帮助与未知目标拒
      绝点名两个可运行目标。
- [x] **T56.4** — manifest、示例、金测：`file`、`os`、`bufio` 声明
      `wasm`;`file_read`、`bufio_demo` 与新的 `examples/os_fs_demo`
      (fd 写/读、目录建/列/删/移除、两种拒绝形状——与解释器和 c
      逐字节一致)进 wasm 金测名单，`os_fs_demo` 进 c 名单与解释器
      排除名单;所有钉住已改 manifest 的 lockfile 重生成;测试
      fixtures 根目录改为在定义处创建而非假设存在——一次被清空的
      temp 目录曾把所有写 scratch 的测试一起带走。`os_demo`(它
      fork)仍是 c golden;`bufio_demo` 的临时文件为同样理由去掉
      `getpid` 后缀。
- [x] **T56.5** — 交换区审计(步骤原本要查的 bump/scratch 相撞是
      真实但次要的——并入 T56.1 的两个发现：基址挪到 65536，而游
      标在循环修复前从未动过)。
- [x] **T56.6** — 文档：`docs/demo-targets.md` 的 wasm 节(17 个
      import 的表、fetch 协议、`emo run --target wasm`、能力叙述)
      + zh 镜像;`docs/stdlib/{file,os,bufio}.md` 与 `docs/stdlib.md`
      索引 + zh 镜像;本步的 plan 文件;`plan/README.md` 的行;
      `CHECK.md` 的轨迹。`plan/README.md` 的行写 done;M22 完成。
- [x] **T56.7** — 熵源：`rand_bytes` 进 wasm import 表——`(i64 n) ->
      (tag, size)`，payload 骑 `fetch`(ok 分支是熵字节，error 分支是
      原因文本)，宿主从 Node 的 CSPRNG 应答——即 typescript target
      的同一来源;`rand` 声明 `wasm`——T55.7 拒绝的前提("wasm 宿主
      供不出熵")随规范宿主而死——`rand_demo` 进 wasm 金测名单且逐
      字节一致(它的熵行与宿主无关：长度、两次抽取不同、零)。文档
      翻转拒绝段落(EN + zh：`rand.md`、`stdlib.md` 行、
      `demo-targets.md` 的 import 表与能力 bullet)。
- [x] **T56.8** — 性能基线：`benchmarks/run.sh` 经
      `benchmarks/wasm_driver.mjs`(复用规范宿主导出的 import 工厂;
      只计模块执行，不含 node 启动)长出 wasm 行。数字：fib(30) 与 c
      持平(38 ms 对 39)，两条直循环 ~5–6× c,Bytes 扫描 ~4×
      c——step 16 记录的 Int unboxing follow-up **依证据谢绝，重开
      触发器已点名**(某个真实工作负载的 profile 显示装箱搬运占主;
     论证在 plan 文件)。顺手修复仍调 M10 前 `net.listen` 形状的
      `http_echo` 基准。
- [x] **T56.9** — 第二引擎：`devtools/wasmtime-smoke.sh` 把每个 wasm
      golden 交给 wasmtime 的 cranelift 编译验证——49/49，零偏差;
      执行宿主仍是 Node(wasmtime CLI 供不了非 WASI 模块的自定义
      import;规范宿主的 Rust 驱动移植是已点名的后续)。

## M23 — httpd 服务器

HTTP 的服务端半边从 `http` 迁入独立的 `httpd` 包，长成一台真正的
HTTP/1.1 服务器：骑在 `net` 上每连接一进程，请求作为一个值进来、
handler 用一个值应答，连接机制——keep-alive、请求体、限额、超时、
优雅关闭——和路由都住进包里，不再住进每个程序的 accept 循环。
Go 的 `net/http` 服务器是机制调研对象;表面保持 Emo 自己的样子。
决定记录在 `plan/step-57-httpd.md`;验收标准：`httpd_parse`、
往返、线上形状、路由与关闭金测在 `net` 声明的三个宿主 target 上
逐字节一致，bench 与 `http_roundtrip`/`https_roundtrip`/`ssr_page`
跑在 `httpd` 上，`http` 回归纯客户端，一切既有 golden 在一切
target 上逐字节不变(`CHECK.md`)。

### 步骤 57 — httpd 包 · `plan/step-57-httpd.md`

**Prereq：** 步骤 13、26–27、28–30。**Done when：** 解析器、路由、
线上形状、往返与关闭金测在 `ocaml`、`c`、`typescript` 上逐字节
一致;bench 与三个 roundtrip 示例跑在 `httpd` 上;`http` 不再携带
服务端;`dune runtest` 绿。

- [x] **T57.1** — 包骨架与纯解析器：`Request` 与 `Response` 作为值，
      `response`/`error` 构造器，`parse_head`——请求行(三段、
      token 方法、仅 HTTP/1.x)、头行(token 名规范化、冒号位置
      严格)、origin-form target 拆成裸路径 + 查询 map(同名键首次
      胜出、无 `=` 的对拒绝、HTTP/1.1 的 Host 规则)、可打印
      ASCII 纪律下的百分比解码。`httpd_parse` 示例遍历夹具头——
      解析出的字段与拒绝——三个宿主 target 逐字节一致。
- [x] **T57.2** — 连接半边：431 限额下的头块读取、413 限额下的
      Content-Length 与 chunked 请求体、`100 Continue`(对等方等待
      时先答再读)、响应写出(`Content-Length` 恒在——handler 自带
      的算数、HEAD/204/304 去体)、keep-alive 协商(HTTP/1.1 见
      `Connection: close` 即关、HTTP/1.0 见 `keep-alive` 才留)、
      每连接一进程的循环、每请求超时
      (`with_read_timeout`/`with_idle_timeout`)、`serve`/
      `serve_with` 应答 `Server` 句柄——`stop()` 优雅关闭、
      `wait()` 依托 sync.WaitGroup 形状的排水计数进程——以及
      `server_options()` 的 with_* builder 加 `with_date`(注入
      时钟;语言没有时钟)。路上抓到三个编译器 bug，各配钉死它
      的探针：IR 把"点名顶层 const 持有的可调用"的调用路由到零参
      thunk、整队丢掉实参(中间件在两个编译 target 上全灭;零参
      符号 + 有实参现在下沉为值调用);c target 在 `-O2` 严格别名
      下构建，值世界的字视图让垃圾指针进 `emo_cell_kind`——确定性
      崩溃、对布局敏感(`-O0` 与 `-fno-strict-aliasing` 逐字节一
      致)，c target 改为 `-fno-strict-aliasing` 构建，底层 pun 是
      已点名的后续;ts 两处——`listenerClose` 留下停车的 accept
      (Node 带着它结束程序)，现照 error 事件的形状拒绝等待者;
      receive 的值返回把 `EReturn` 抛过 `E.receive` 直达进程包装
      层(方法或被调 def 里返回值的 receive 静默终结整个程序)，
      现由 receive 本身应答;外加发射器兑现尾位 receive(`await`
      丢掉了 def 的值)。金测：`httpd_serve`(中间件、往返、排水)与
      `httpd_wire`(裸连接上十四种线上形状)在三个宿主 target 上
      手工验证逐字节一致，解释器腿在 test/emo_project 过已提交的
      lockfile。serve 示例与 `https_roundtrip` 次日在后续 flake
      根因查明并修复后回到 c_goldens 名单(CHECK.md)：那是一场被
      误读为干净退出的 SIGSEGV(首个诊断从未打印子进程状态)，ASan
      在互尾调用簇里抓到陈旧释放——兄弟重入跳过了目标成员的局部
      清零——修法是把 hoist 局部块挪到重入标签之后;ASan 5/5 净、
      harness 用例 3/3 红 转 3/3 绿，`-fno-strict-aliasing` 保险背
      后的 word-view pun 也一并消除(cell 现在是覆盖整个分配的单
      一声明类型)。
- [x] **T57.3** — 路由器：模式只在注册时解析一次——
      `handle("GET /users/{id}", h)` 与收裸路径的
      `get`/`post`/`put`/`delete`(在那里命名方法会 raise 并点名两
      种形态)，字面量、`{name}`、`{name...}` 段当场验证(raise
      族：不闭合的花括号、空名字、不在末尾的 rest、`//` 与
      `.`/`..`——线上清理是对等方的事，模式是精确的)，同形状且方
      法重叠的第二次注册 raise。分发先清理路径(`//`、`./`、`../`
      越过根停在根、尾斜杠与查询串都保留)，变了就用 301 应答;
      匹配走 token——字面量压过通配压过 rest，共享前缀之外更长的
      模式胜出，精确模式的尾斜杠是地址的一部分，子树要尾斜杠或
      更多段，rest 收下所剩的一切(包括空)——GET 模式应答 HEAD，
      捕获按路径自己的 `+` 是加号约定解码(查询的
      `percent_decode` 与路径的 `percent_decode_raw` 分立)再经
      `with_params` 交给 handler。无匹配但形状以别的方法匹配时以
      去重后的 `Allow` 答 405;已注册子树的无斜杠拼写答 301
      (`/static` → `/static/`);彻底无答 Go 自己的
      `404 page not found\n`。`serve_routes`/`serve_routes_with`
      把 Router 放进同一个 `Server` 的 handler 座位。`httpd_routes`
      示例走十七个探针——解码与保留 `+` 的参数、空 rest、字面量
      优先、405+Allow、带查询串的四种清理形状、斜杠重定向、子
      树、404——三个宿主 target 手工逐字节一致，解释器腿在
      test/emo_project 过已提交的 lockfile(c/ts 腿手工验证，serve
      示例的 c_goldens 缓期同样覆盖这一个)。
- [x] **T57.4** — 迁移与文档：`http` 回归纯客户端(`serve`、
      `serve_requests`、`handle_connection`、`read_request`、
      `write_response`、`reason_phrase` 删除;头注释把服务端半边
      指向 httpd)，调用方迁移——`benchmarks/http_echo`(deps
      `httpd` + `net`，经真实 curl 冒烟)、`examples/
      http_roundtrip` 与 `examples/https_roundtrip`(deps 增
      `httpd`，`httpd.serve` 尾随块站在 `http.serve_requests` 原
      位，输出不变)，`ssr_page` 无需动(它不点名服务器)——每个
      源动过的包重生成 lock;`docs/stdlib/httpd.md` 与 zh 镜像
      (服务、请求与响应、路由、选项、线上严格性、诚实的限制)，
      `docs/stdlib/http.md` 双语瘦身回客户端，`docs/stdlib.md`
      行拆分并双语新增 `httpd` 摘要节，networking intro 的
      HTTP bullet 双语拆成客户端与服务器;plan 文件勾齐、
      `plan/README.md` 加行;迁移后的 `https_roundtrip` c 二进制
      在 harness 下 3/3 红、单独运行 3/3 绿——又是那个已点名的
      flake 家族——其 c golden 因此加入缓期，解释器腿承载覆盖;
      M23 完成。

## M24 — 宏

元编程机制作为一件事落地：编译期宏，藏在保留的指令命名空间之后——
`// #macro` 声明、`// @name` 应用——宏体在运行之前先过检查，构造上
即确定性(一切副作用与触宿内建一律拒绝)，应用在 parse 与 check
之间展开，所以每个 target 构造上继承，宏 def 在展开后擦除，拼接的
代码随模块一起检查。运行期 `eval`、开类与 `method_missing` 作为
语言机制被永久拒绝(`CHECK.md` 记录决策与被拒的备选);
`docs/macros.md` 是工作设计。

### 步骤 58 — 编译期宏 · `docs/macros.md`

**前置：** Step 9(checker)、21(eval 的内建)。**完成标准：**
`examples/trace_demo` 在每个 target 上逐字节运行;`// #macro` /
`// @trace` 完成 parse、展开与检查;严格性弹药库(E2029–E2035、
E3030、E4300–E4310)对每种错误拼法响亮拒绝;`dune runtest` 绿。

- [x] **T58.1** — 指令层：首 token 为 `#` 或 `@` 的 `//` 注释不再
      是注释——词法器把 sigil、名字与原始实参文本捕获为指令
      token;解析器收集、校验摆放(独占一行、连续叠加、紧贴声明
      上方，体内不行、文件尾不行)，并把指令挂到条目上;LSP 把这些
      行高亮为宏。未知 role 名、空行漂浮、体内指令、重复、同行
      尾随、应用带实参各有自己的拒绝码
      (E2029/E2030/E2031/E2032/E2033/E2035)。
- [x] **T58.2** — 宏模型：`Syntax` 是保留的编译期类型，只在
      `// #macro` def 的签名与体内合法(checker 的编译期窗口为宏
      自身的收集、签名解析与宏体打开);形状恰为 `(f Syntax) Syntax`
      (E4302);宏体在任何运行之前像普通 def 一样过类型检查;展开后
      宏 def 被擦除。`@name` 解析到同模块宏，或按名拒绝(E4300);
      宏不接受应用(E4310);拼接必须产出声明(E4303)。
- [x] **T58.3** — 编译期 profile：宏体跑在编译器自己的解释器上，
      一切副作用拒绝、一切触宿内建拒绝(`rand_bytes` 经内建与
      runtime-impl 两条路都拒绝)、输出钩子下毒、步数预算——构造上
      确定性，不需要副作用系统(E3030)。
- [x] **T58.4** — 展开趟骑在 parse cache 上：每个消费者——check、
      各后端、求值器——看到的是展开后的声明;预检是原模块的完整
      检查，所以没有指令的文件原样走快路，用宏的模块在拼接前后各
      检查一次;裸解释器(`Emo_eval.run_program`)以单文件预检展开。
      应用按最近优先逐个套用，每个宏拿到上一个应用的产物。
- [x] **T58.5** — `Syntax` API：读取器(`name`、`params`、
      `param_name`、`result`)与构造器(`rename`、`new_def`、`seq`、
      `ident`、`lit_string`、`interp`、`call`、`call_stmt`、
      `expr_stmt`、`const_stmt`、`return_stmt`、`gensym`)作为
      `Syntax` 组的内建成员，只在运行中的宏体内绑定;
      `Syntax.gensym` 发放无冲突名字。
- [x] **T58.6** — 试点：`examples/trace_demo`——`trace` 宏把原 def
      挪到隐藏名，让可见名变成记录每次调用实参与应答的包装;转发
      调用由被包装声明自己的参数树构造，不会漂移;生成的包装随
      模块一起检查，参数个数不对的包装死在那里。设计决策与被拒
      备选(运行期 eval、`by` 关键字、作为独立机制的值 decorator)
      在 `docs/macros.md`。

### 步骤 59 — 带实参的宏应用与 quote 面 · `docs/macros.md`

**前置：** Step 58(指令层、展开管线、编译期 profile)。**完成
标准：** `examples/memoize_demo` 在解释器与 c、TypeScript 二进制上
逐字节运行;`// @memoize(2)` 对照宏声明的参数检查实参并在展开期
求值;`quote { ... }` 把包装体铺成带 `${...}` 洞的普通代码;拒绝
路径(E2033–E2036、E4306–E4309)响亮拒绝;`dune runtest` 绿。

- [x] **T59.1** — 应用实参：指令的实参表在名字之后按普通 token 走
      词法(原始文本捕获退役)，实参携带文件的真实 span;括号必须
      贴着名字(E2034)并在指令自己那行闭合(E2033);role 指令不
      带实参(E2035);宏的签名推广为前置标量编译期参数加末尾的
      `Syntax` 树参数(E4302);个数(E4306)与逐实参类型一致
      (E4307)在展开求值所处的仅内建环境里静态检查，值在受保护
      profile 内绑定到前置参数上。
- [x] **T59.2** — quote 面：`quote { ... }` 是表达式位上的上下文
      拼法——操作数起始座位(`=`、`(`、`,`、`[`、`return`、`do`、
      `->`)且大括号同行;其余 `quote` 仍是普通名字。规则被语料
      驱动了两次：标准库的 JSON 转义器以 `quote(self.value)` 调用
      (关键字会弄坏它)，sql 的 `== quote {` 收尾一个 if 条件
      (只认大括号跟随会弄坏它);`foreign` 是先例——只在宏体内
      可解析(他处 E4301);quote 体在 quote 自己的 token 流上按
      普通条目解析——真实 span、体内无错误恢复——每个 `${expr}`
      洞就地解析，由编译器拥有的占位标识符(拼法保留，E2036)
      站在流里;占位符的 span 覆盖整个洞，邻接规则把它读成一个
      token;求值器把每个洞的树替换其占位符，产出非表达式树的洞
      是 E4309。
- [x] **T59.3** — 生成的运行期状态：`Syntax.const_item` +
      `Syntax.empty_map` 在包装旁拼出模块级 `Map` 常量;
      `Syntax.new_def` 接受整段 quote 作为体;`Syntax.seq` 拍平，
      嵌套序列拼接;`lit_int` / `lit_bool` / `lit_float` 把编译期
      值抬升为字面量树;宏体内的 `raise` 浮现为展开的编译错误
      E4308，携带 Exception 的消息。
- [x] **T59.4** — 试点：`examples/memoize_demo`——`@memoize(2)`
      包装一个每次真实求值都会打印的 def;输出展示缓存命中跳过
      计算、表到上限后丢弃、被逐出的实参重新计算——解释器、
      c 二进制、TypeScript 输出三者逐字节一致。

### 步骤 60 — 类上的 `@derive` · `docs/macros.md`

**前置：** Step 59(应用实参、quote 面)。**完成标准：**
`examples/derive_eq_demo` 在解释器与 c、TypeScript 二进制上逐字节
运行;`class` 上方的 `// @derive_eq` 从字段表生成相等方法;裸模块
不再把关展开(宏域检查取代整模块预检);拒绝路径保持响亮;
`dune runtest` 绿。

- [x] **T60.1** — 类的座位：解析器接受 `class` 条目上方的应用
      (role 仍仅限 def,E2031 点名规则;重复规则 E2032 适用于类;
      其他条目仍拒绝)，展开让类树原样穿过既有机制——
      `Sx_item (Item_class _)` 进，宏变换后的类出。
- [x] **T60.2** — 类 API：`Syntax.fields` / `Syntax.field_name` 读
      字段表(只有名字;AST 不携带字段类型——记为 JSON 派生的
      有名缺口)，`Syntax.with_methods` 把生成的 def 作为普通方法
      追加，`Syntax.name` 应答类或 def 树;体构造器——`new_param`、
      `named_type`、`self_expr`、`bin_eq`、`bin_and`、`member`——
      外加 `Sx_field` 树变体。
- [x] **T60.3** — 预检收窄到宏域：step 58 的整裸模块门撑不过
      derive，因为点名生成方法的调用点会在宏运行前先撞裸类而
      失败(实测发现：第一次 derive 冒烟正死在那里，死在裸模块
      预检一直遮掩的运行期 NoMethodError 上)。
      `Emo_check.check_macro_domain` 检查 `#macro` def 的形状与
      宏体，加每个应用的编译期实参——应用载体以空心壳骑过(体
      清空、return 降为 Void，空心壳不该绊倒必须返回规则)——而
      展开后模块的完整检查才是点名派生不产出的方法的调用点死掉
      的地方。随之落地一条约束：宏体自包含(它的参数、`Syntax`、
      内建)。
- [x] **T60.4** — 试点：`examples/derive_eq_demo`——`@derive_eq`
      在两个类(一对 Int64 加一个 String)上生成逐字段两两比较的
      `eq?` 方法(`self` 对 `other`，`&&` 链接，无字段类派生出
      常量 `true`);解释器、c 二进制、TypeScript 输出逐字节一致。

### 步骤 61 — 跨模块宏 · `docs/macros.md`

**前置：** Step 60(类的座位、宏域门)。**完成标准：**
`examples/derive_shared` 在解释器与 c、TypeScript 二进制上逐字节
运行——`derive_eq` 在同级 `eq_macros.emo` 里声明一次，以限定形式
(`// @eq_macros.derive_eq`)应用到 `main.emo` 的两个类上;裸名
应用仍在本地解析并被遮蔽;跨模块个数/类型检查响亮拒绝;
`dune runtest` 绿。

- [x] **T61.1** — 程序的宏表：对所有注册文件一次裸扫(不展开——
      扫描不得递归穿过它所喂的 parse cache)，把每条 `// #macro`
      def 按(模块路径，宏名)收集，记忆化在 project 记录上。
- [x] **T61.2** — 限定应用：指令词法器接受点分名字(`@mod.macro`，
      任意路径深度，点只在段之间)，展开对照宏表解析——宏体跑在
      应用方模块的展开里，每个模块自己的展开擦掉自己的宏 def。
      裸名只在本地解析，同名本地宏遮蔽外来者(实测验证：本地
      恒等宏给被包装 def 改名，应答的是外来版本会留成未定义的
      调用)。路径或其下的宏缺失时，E4300 点名模块。
- [x] **T61.3** — 跨模块实参检查：宏域门把每个外来宏注册为按点分
      拼法键控的伪 def——真签名、一条 `Role_macro` 指令(`Syntax`
      窗口)、返回 `Syntax` 名的体——实参检查看外来宏与看本地宏
      一模一样(E4306/E4307 跨模块实测)。
- [x] **T61.4** — 试点：`examples/derive_shared`——同级模块里一个
      派生，两个类限定应用，解释器、c 二进制、TypeScript 输出
      逐字节一致。包边界宏(require 作用域的库宏加 deps 可见性
      规则)仍是有名的后续。
- [x] **T61.5** — 每个 target，验证：四个试点加入 wasm、beam、
      riscv64 金测名单并逐字节通过——`memoize_demo` 在 riscv64 上
      等 `Map`(拒绝是活的，名单里点名)——而验证抓到一个真 bug：
      宏造出的每个节点都带宏体的 span,span 键控的类型表让两个被
      装饰的类互相覆写条目(derive_eq 生成的 `self.x` 在 wasm 与
      beam 上被当成第二个类的类型;解释器/c/ts 上不可见，因为
      span 在那里不键任何东西)。修法是合成唯一性：构造器造的
      span 挪进远超任何真实文件的保留偏移段，line/col 仍指向
      构造调用。
- [x] **T61.6** — `emo dump`：展开后的声明面，按类源码形态打印——
      签名、每条语句一行——宏应用的效果直接可读(`emo dump` 列出
      生成的声明;`emo dump --raw` 展示宏作者写的原文，指令带注)。
      宏模型的可见性承诺，守住：宏做的事没有一件不可见。

## M25 — postgres 客户端

### 步骤 62 — 标准库：`postgres`

**前置：** Step 38(原生绑定机制：清单 `link`/`pkg_config` 字段、
包自带 C 源、E5007 诚实门)，Step 50(`foreign def` 在其他目标
上的拒绝)。**完成标准：** `examples/postgres_demo` 在 `c` 目标
上对真实服务端逐字节运行——`exec` 跑 DDL、各参数类型写入(含
SQL NULL)、带按名查找的类型化读取、带 SQLSTATE 的错误分支;
解释器以 E3009 拒绝、其他目标在解析期拒绝;文档 EN+zh;
`dune runtest` 绿。

- [x] **T62.1** — 包本体：`stdlib/registry/postgres/0.1.0`，照
      sqlite3 四件套——`package.emo`(`targets = ["c"]`，
      `pkg_config = ["libpq"]`)、`internal/ffi.emo`(每个 shim
      函数一条 `foreign def`，纯标量 ABI)、`emo_postgres_shim.c`
      (libpq 精确 ABI 包装：`exec_begin` 到 `exec_fire` 之间的
      参数 staging 带绑定掩码绊线、状态枚举在 shim 内归一化、
      类型化读格走 `_ok`/读对)，以及 `postgres.emo` 公开 API：
      `connect`/`connect_info` 与 `ConnOptions` 的 `with_*`
      构建器、`Param`(`text`/`i64`/`f64`/`bool`/`none`)经
      `$1` 占位符的 `exec`/`query`、带类型校验与 `finish()` 的
      `Rows`，`net` 形状的错误分派(`(R.error, reason)` 是值，
      违约才 raise)。
- [x] **T62.2** — 示例与金测：`examples/postgres_demo` 骑
      temp 表对真实服务端运行(不留残留)，三次运行对
      `expected.txt` 逐字节一致;`postgres_demo` 加入
      `c_goldens`，骑 `postgres_available` 探针(pkg-config
      解析带 Homebrew keg 回退并 putenv 进环境、一次微型
      `-lpq` 链接、一次对 5432 的 TCP connect)，机器没有
      libpq 或服务端时如 `sqlite3_demo` 般跳过;解释器(E3009)
      与 ocaml 解析期(E5007)拒绝均实测。
- [x] **T62.3** — 文档与追踪：`docs/stdlib/postgres.md` + zh
      镜像(使用、错误、连接、执行 SQL、读取行、边界)，
      `docs/stdlib.md` 行与节 + zh 镜像——顺带补上自 step 38
      起就缺失的 `sqlite3` 表行——README 参考行、CHECK.md 决策
      记录、`plan/step-62-postgres.md`、`plan/README.md` 行。
      途中发现并修掉：enum 成员要逗号分隔;类方法名在兄弟方法
      体内可见(E4004);元组 foreign return 在 shim 里不可用
      (生成的 shape typedef 是按程序计数的名字)。

## M26 — Emo shell

### 步骤 63 — `emosh`，用 Emo 写的 shell

**前置：** 步骤 56(`os` 表面在其声明的每个 target 上就位，wasm 上进程半边运行时 raise)。
**完成标准：** `projects/emo-shell` 在 ocaml 与 c 双 target 构建通过，其 fixture 脚本——词与引号、扩展、管道、重定向、连接符、内建、错误路径——双腿逐字节一致且退出状态钉死;`os` 表面长出 `dup2`/`execvp`/`isatty`/`argv` 与环境、信号两半，reason 逐字节一致;文档 EN+zh;`dune runtest` 绿。

- [x] **T63.1** — os 接线四件：`dup2`、`execvp`、`isatty`、`argv`
      落遍解释器、编译型 ocaml 运行时、c 运行时(argv 在 main 经
      `emo_args_set` 捕获)、checker 的表，以及 wasm 进程半边的
      raise——生成的 c main 长成 `int main(int argc, char **argv)`。
- [x] **T63.2** — os 环境与信号两半：`getenv`(未设置返回值
      `os: getenv NAME: is not set`)、`setenv`、`unsetenv`、
      `signal_ignore`/`signal_default`(经典范围守卫骑在调用前)，
      以及信号常量 `sig_hup`…`sig_term`;三个示例 lock 对着长大的
      包重新解析;`docs/stdlib/os.md` + zh。
- [x] **T63.3** — 骨架：`projects/emo-shell`(manifest
      `emo/emo-shell`，`targets = ["ocaml", "c"]`)，`Shell` 会话
      (状态、运行标志、裸描述符写出器——每个字节都走 `os.write`，
      绝不经缓冲 stdout,fork 子进程的输出因而能活过 `_exit`，交错
      顺序保持确定)，入口经 `_exit` 离场。
- [x] **T63.4** — 词法器与扩展器：词即字面与可扩展部件(裸跑一段
      一部件，`$` 因此能找到自己的名字;引号在词法期解决)，算符、
      `#` 注释、`&` 的拒绝、未闭合引号作为值;`$var`/`${var}`/`$?`
      /`$0`/词首波浪号，未设置为空，无 IFS 重切分——指南写明的诚实
      契约。
- [x] **T63.5** — 解析器：行 → 条目(管道 + 连接符)，对空段与悬空
      连接符严格，松手处恰与经典 shell 一致(行尾 `;`、纯重定向
      命令)，错误作为 `(R.error, reason)` 值——shell 没有 catch
      可依赖。
- [x] **T63.6** — 执行器与驱动：带承接状态的连接符行走，管道逐段
      fork 经管道与 `dup2` 接线，重定向开到子进程上，`execvp` 与
      127 拒绝，信号死亡按 128+信号，子进程 exec 前恢复
      `sig_int`/`sig_quit`/`sig_pipe` 默认，交互态忽略(Ctrl-C 冲掉
      本行，shell 存活)，提示符，被拒行状态 2。
- [x] **T63.7** — 八件内建：`cd`(无参 → $HOME)、`pwd`、`echo`
      (逐字，无旗标)、`exit`(最后状态，低字节折叠，数字参数
      拒绝)、`export`/`unset` 走真环境、`true`/`false`。
- [x] **T63.8** — 金测：六个 fixture 脚本，输出与退出状态钉死，
      stderr 并入同一条流，从项目自身目录运行，ocaml 与 c 双 target
      在一个 Alcotest 用例里逐字节一致(`emosh_golden`);`projects`
      树随 suite 的 dune deps 走。
- [x] **T63.9** — 文档与追踪：`docs/emosh-guide.md` + zh(语法、
      内建、诚实边界)，`os.md` 表面已在 T63.2 落地，TASKS M26/
      步骤 63 EN+zh，`plan/step-63-emosh.md` + `plan/README.md` 行，
      CHECK.md 决策记录，README 引用行。
## M27 — `websocket` 与 `playwright` 包

### 步骤 64 — 浏览器自动化：先 `websocket`，再 `playwright`

**前置：** Step 37(`net` 的 TCP 表面与每操作期限)，Step 62 的包解剖(manifest、注册表嵌入、demo 金测、文档 EN+zh)。**完成标准：** `examples/websocket_demo` 在解释器与 `c` 目标上逐字节回声;`examples/playwright_demo` 对本仓库自带的迷你 driver 跑完整门面梯子——真 websocket 帧上拼回分片消息、ping 用带掩码 pong 应答且被 driver 读回、120000 字符应答骑八字节长度形态、两种 dispatcher 错误形状——解释器与 `c` 目标逐字节一致;`dune runtest` 绿，两个 demo 同时进 lockfile 套件与 `c_goldens`;文档 EN+zh。

- [x] **T64.1** — `websocket` 包：`stdlib/registry/websocket/0.1.0`——`websocket.emo` 承载两半：`connect`(升级请求带 `rand` 出的 `Sec-WebSocket-Key`，首帧之前先对 `crypto.legacy.sha1` 校验 accept，应答头逐行读到空行、不让任何握手字节漏进帧流)，`accept`(请求校验升级、版本 13、key;应答 `101`)，以及两角色共用的一个 `Websocket`——`send_text` 只在客户端侧加掩码，`recv_message` 在客户端拒带掩码帧、在服务端拒裸帧，拼回续帧，ping 用原载荷应答，不请自来的 pong 跳过，close 先应答再关套接字;帧读取收全部三种长度形态，角色禁止处的对端掩码按名拒绝。`package.emo`：`targets = ["ocaml", "c", "typescript"]`，deps `net`/`base64`/`crypto`/`rand`。
- [x] **T64.2** — `playwright` 包的引擎：`stdlib/registry/playwright/0.1.0/internal/channel.emo`——一条文本帧一条 JSON 文档，命令 `{id, guid, method, params, metadata}`，应答按 id 结账，`__create__` 与 `__dispose__` 维护 guid 对象表，其余事件一律跳过，驱动的错误包裹拆进 `(R.error, "playwright: " + 原文)`，空安全字段读取器(`field`/`string_field`/`int_field`/`guid_field`)把驱动数据挡在 raise 路径之外。
- [x] **T64.3** — 门面：`playwright.emo`——`connect`/`connect_with` 拨 run-server 端点，浏览器骑 `?browser=` 查询参数(chromium、firefox、webkit;未知名字 raise)，initialize 握手钉住根 Playwright 通道与预 launch 的浏览器，核心门面——`Browser.new_page`/`version`/`close`，`Page.goto` 应答 `PageResponse` 树、没赢得响应的导航走 null 响应，`click`/`fill`/`press` 路由到页面的主帧，`title`/`content`，`text_content` 应答 `Text` 树、null 经 `is_null?()` 读，`screenshot` 把驱动的 base64 解进 `Bytes`，每层都有 `close`。
- [x] **T64.4** — 两个 demo：`examples/websocket_demo`(经 `websocket.accept` 的回声服务端，客户端经 `connect` 往返：多字节、70000 字节消息骑两字节长度形态、告别);`examples/playwright_demo`(迷你 driver 以裸帧应答 run-server 形状——initialize 对象群、一条被跳过的事件、带主帧的 page 创建、分片的 70013 字节文档、客户端必须应答的 ping、骑八字节形态并绕开 json 包栈深地雷手工拼装的 120000 字符截图应答、两种错误形状、告别——客户端半爬完每扇门);两个金测在解释器三轮与 `c` 二进制上逐字节一致。
- [x] **T64.5** — 注册：`test/emo_project/emo_project_test.ml` 两个 `tc` 用例，`websocket_demo` 与 `playwright_demo` 进 `c_goldens`，每次改包后 `emo deps resolve` 重出 lockfile。途中发现并当场修掉：c 后端的方法查表拿保留字转义后的调用名(`goto_c`)去比 IR 的裸名，凡 C 关键字命名的方法一律被拒——现在调用名从匹配到的声明自己取。
- [x] **T64.6** — 文档：`docs/stdlib/websocket.md`、`docs/stdlib/playwright.md` EN+zh，`docs/stdlib.md` 行与节 + zh 镜像，README 引用行，CHECK.md 决策记录，`plan/step-64-playwright.md`，`plan/README.md` 行。途中发现并记录：json 包的转义长度按字符递归，120000 字符的 `json.encode` 在 c 目标上骑穿纤程栈(解释器扛得住;found-not-fixed,demo 手工拼装那条大应答绕开)。**2026-11-16 修复**：计长那一半改为 `while` 循环(唯一非尾的骑栈者;写出半与 decode 扫描本就是后端重绑的出口位尾调用)，今天 8 MiB 纤程栈的阈值约 300000 字符，120 万逃逸字节在解释器与 `c` 二进制上逐字节一致;demo 的手工拼装退役——改走 `json.encode`，golden 未变，七个钉 json 的锁随摘要重钉。
- [x] **T64.7** — 真实检查：`npm install -g playwright`(1.65.0，chromium headless shell 158.0.8127.18)，再经 `examples/playwright_live` 对真 `playwright run-server` 跑完整门面阶梯——握手、带预 launch 浏览器的 initialize、先 context 后 page 两跳、对程序自带 httpd 页面的导航、标题、多字节 DOM 文本、缺失选择器按 30000 ms metadata 死线以错误值应答、真截图、告别——**在 `c` 目标上全绿**;解释器在同一等待中撞上 det 调度器的驻留读墙(found-not-fixed，记入 CHECK.md)。driver 版本已记入 CHECK.md。

## M28 — EmoDB

### 步骤 65 —— emo-db 的 RocksDB 半边

**前置：** Step 38(原生绑定机制：manifest 的 `link`/`pkg_config` 字
段、包内携带的 C 源、E5007 诚实闸门)，Step 62(包的解剖：shim、暂
存、错误二分、金测)，`docs/emo-db.md` D1–D9(D10 由 T65.1 落定)。
**完成标准：** 项目内的 `emo/rocksdb` 绑定在 `c` target 上打开/关闭
数据库与 column family、读写任意 `Bytes`、原子提交 WriteBatch、迭
代、前缀扫描、按快照读——全部经 `projects/emo-db/check.sh`，其 KV
金测跑三遍逐字节一致;C ABI 的 `Bytes` 借用视图作为 D10 落地;解释
器以 E3009 拒绝、其余 target 在解析处以 E5007 拒绝，两者活体验证;
文档 EN+zh;仓库可构建。

- [x] **T65.1** —— 设计记录 EN+zh 落 D10：`Bytes` 的借用
      `{data, len}` 视图、仅参数位、读走 out 参数、返回拒绝、仅
      `c`;D1 的绑定句、架构的存储项、两条开放项，以及 M28 表行。
      纯文档;这段措辞就是后续任务实现的契约。
- [x] **T65.2** —— 运行时的字节视图：`emo_c_runtime.h`/`.c` 里的
      `emo_bytes_view` 与 `emo_bytes_view_build`(cell 的内联字节加
      长度，只在调用期间借用);纯增量，尚无程序使用时 `dune build`
      保持绿。
- [x] **T65.3** —— 检查器：`Bytes` 只加进 `c` target 的 `ffi_ok`;
      `Bytes` 的 foreign 返回报 E4200 并带 out 参数文案;struct 形状
      字段层仍拒绝;`emo_check_test.ml` 的四个 `bytes_ffi` 用例钉住
      合法参数、被拒返回、非 c 拒绝、被拒字段。测试二进制可构建;
      行为另经 `emo check`/`emo build --target ocaml` 手工探针验证。
- [x] **T65.4** —— 发射器：`foreign_c_type` 把 `Bytes` 映射为
      `emo_bytes_view`，调用点用 `emo_bytes_view_build` 造视图，返回
      位置保留拒绝守卫。编译器可构建;T65.11 的 demo `c` 构建是端到
      端证明。
- [x] **T65.5** —— `docs/intro/native-builds.md` + zh:FFI 层段落点
      名 `Int64`、`Void` 返回、struct 形状、回调与 `Bytes`(借用、
      拒绝返回、out 参数)。
- [x] **T65.6** —— 绑定的骨架、打开/关闭与 column family：
      `projects/emo-db/rocksdb/` 的 `package.emo`(`emo/rocksdb`，
      `targets = ["c"]`,`pkg_config = ["rocksdb"]`)、
      `internal/ffi.emo`、`internal/reason.emo`、shim 的包装与唯一的
      last-error 缓冲、`cfs_new`/`cfs_add`/`cfs_free`/`open`/
      `close`、`cf`/`cf_create`/`cf_list` 与 `destroy_db`，以及门面
      的 `Db`/`Cf` 与 `(R, reason)` 二分。`emo check` 绿;demo 的
      open/close 与列族节拍验证它。
- [x] **T65.7** —— 值：`put`/`get_len`/`get_into`/`delete` 穿过 shim
      与 `Cf`，两遍读(先问长度，再拷进调用方的 `Bytes`)，0-or-1
      的 `get`，以及存储失败的 `(R, reason)` 二分与契约违约
      raise。demo 的文本、NUL、空值与缺失节拍验证它。途中发现并当
      场修掉：RocksDB 状态为 NULL 是成功，而第一版 shim 的错误助手
      把它当失败——现在 `emo_rdb_check` 分开 void 形状调用与
      NULL-即失败两类。另定：`(R, Void)` 不是合法形状，写操作返回资
      源。
- [x] **T65.8** —— 批量：`batch_new`/`batch_put`/`batch_delete`/
      `batch_write`/`batch_close`、`Batch` 门面、同库守卫，以及 Db
      的活句柄计数。demo 的批量节拍把两 put 一 delete 放进一次
      写。
- [x] **T65.9** —— 迭代器：`iter_new`/`iter_seek`/
      `iter_seek_to_first`/`iter_valid`/`iter_next`/`iter_key`/
      `iter_value`/`iter_close`、键值拷贝对，与 `Iter` 门面。表面足
      以做前缀扫描：demo seek 前缀，键仍以前缀开头就继续走。
- [x] **T65.10** —— 快照与生命周期守卫：`snapshot_new`/
      `snapshot_close`、shim 的 snapshot + readoptions 捆绑、
      `Snapshot` 门面与迭代器计数、`Db.close` 在有活
      batch/snapshot/iter 时拒绝、`Snapshot.close` 在有活迭代器时
      拒绝、重复 close raise。demo 的快照节拍验证它。途中发现并当
      场修掉：`close` 里的局部
      `const live` 撞上 `live()` 方法(E4004)——改名 `running`。
- [x] **T65.11** —— demo 骨架与文本节拍：`projects/emo-db/kv_demo`
      (`package.emo`、`main.emo` 的 die-on-failure 助手)、destroy、
      以 `default` + `notes` 打开、一次文本 put/get，并播下
      `expected.txt`。在 `c` 上可构建可跑。
- [x] **T65.12** —— 二进制证明：四字节值 `00 01 ff 41` 往返
      (bytes=4，value=0001ff41)，空值存在且零字节，缺失键是空结果
      ——NUL 结尾跨界分不清的三个边。
- [x] **T65.13** —— 批量与前缀扫描节拍：三效果 batch(两 put 一
      delete)，以及从 `user:` seek 走三个键、停在 `other:1`。
- [x] **T65.14** —— 快照、`cf_create` 与重开节拍：快照答旧值、最
      新态答新值，该快照上的迭代器读旧视图并在快照之前关闭，open 之
      后创建的列族持久化，重开找到字节与三个列族名。`expected.txt`
      最终十二行。途中发现并当场修掉：只被 thunk 使用的顶层 const
      仍会发出根条目局部变量、招来 unused-variable 警告——`digits`
      挪进 `hex`，第二个 const 内联。
- [x] **T65.15** —— 闸门：`projects/emo-db/check.sh` 解析 RocksDB
      (默认 pkg-config，再 Homebrew keg，再一次小链接探针)，把绑定
      暂存进按内容命名的 registry，检查包、构建 demo、跑三遍对照
      `expected.txt`，并活体钉死 E3009(exit 70)与 E5007
      (exit 65)。最后一次改包后用 `emo deps resolve` 生成并提交
      `kv_demo/package.lock`。
- [x] **T65.16** —— `projects/emo-db/README.md` + zh：布局、绑定的
      形状(二进制键值、错误二分、生命周期)、RocksDB 前置、闸门，
      以及 M28 状态。
- [x] **T65.17** —— 收尾：TASKS 行 EN+zh、`plan/README.md` 的 M28
      条目与步骤行、`CHECK.md` 条目、sqlite3 的 blob 说明(文档
      EN+zh、包内注释、重解析的
      `examples/sqlite3_demo/package.lock`)、
      `plan/step-65-emo-db-rocksdb.md`，以及 `dune build` /
      `dune build @fmt` 绿。

### 步骤 66 —— 记录层

**前置：** Step 65(`emo/rocksdb` 绑定与 `Bytes` 视图)。
**完成标准：** 项目内的 `emo/record` 包在目录里建表、插入覆盖 v0 类型
子集的行(NULL、BYTEA 里内嵌 NUL、UTF-8 TEXT)，按 rowid 读回、扫表、
经二级索引找到行——全部在 `c` target 上经
`projects/emo-db/check.sh`，其 record 金测跑三遍逐字节一致，且 KV
金测与 E3009/E5007 钉死保持绿;目录与索引 CF 重开后仍在;文档
EN+zh;仓库可构建。

- [x] **T66.1** —— 规格与追踪：`plan/step-66-record-layer.md`(编码契
      约)、plan README 行，以及本节的 EN+zh。
- [x] **T66.2** —— 设计注记：`docs/emo-db.md` + zh——D7 的 REAL
      注、架构里共享的 `data` CF、M28 行，以及开放项(范围扫描、
      流式扫描)。
- [x] **T66.3** —— `rocksdb.list_families(path)`：shim 的 list 句柄
      骑 `rocksdb_list_column_families`(`list_new`/`count`/`name`/
      `free`，路径不存在答空)，FFI 声明，以及门面的
      `(R, Array[String])`。KV demo 的闸门保持绿。
- [x] **T66.4** —— `projects/emo-db/record/` 骨架与
      `internal/codec.emo`：u8/u32/u64/i32/i64/bytes/string 的
      `Buf`/`Reader`(带边界检查)，外加 UTF-8 长度与前缀助手。编码
      器与目录编解码住在 `record.emo`——内部模块调用根 def 会构成
      模块环。
- [x] **T66.5** —— `record.emo` 的公开类型：`ColType`、`Column`、
      `Index`、`ColumnDef`、`IndexDef`、`Value`、`Row`、`Table`、
      `Store`、值构造器、`type_name`，以及契约检查(名字唯一、索引
      引用列、VARCHAR 长度为正、primary 蕴含 NOT NULL)。
- [x] **T66.6** —— 行编码/解码、值编码、索引键编码、VARCHAR 码点
      检查，以及畸形输入的守卫(在 `record.emo` 里)。
- [x] **T66.7** —— 目录键、表定义编码/解码、oid 计数，以及经绑定
      的 load/save(在 `record.emo` 里)。
- [x] **T66.8** —— `Store.open`/`close`/`table`/`tables`/
      `create_table`：CF 枚举、基础 CF 打开、目录加载与索引 CF 校验、
      oid 分配、索引 CF 创建、目录批量写，以及重开路径。
- [x] **T66.9** —— `Table.insert`：值校验、唯一索引前缀检查、rowid、行/索
      引/目录批量、成功后计数更新，以及重复键的错误值。
- [x] **T66.10** —— `Table.get`/`scan`/`scan_index`：按键读行、表前
      缀扫描、带 rowid 后缀的索引前缀扫描，以及有序结果。
- [x] **T66.11** —— `projects/emo-db/record_demo/` 骨架：destroy、
      打开、建 `users`、列目录、关闭;播下 `expected.txt`。
- [x] **T66.12** —— demo 的插入节拍：三行覆盖每种类型、NULL、
      BYTEA 内嵌 NUL、UTF-8 TEXT，以及重复唯一键答错误值。
- [x] **T66.13** —— demo 的读节拍：按 rowid 取、扫表、按名字索引
      等值扫描、按 id 索引扫描，以及重开后列目录与行。
- [x] **T66.14** —— 闸门：暂存 `emo/record`、构建 record demo、跑三
      遍对照 `expected.txt`，并保持 KV demo 与 E3009/E5007 钉死绿;
      record demo 的 lock 经 `emo deps resolve`。
- [x] **T66.15** —— 项目 README + zh：记录层的格式、demo 与闸门。
- [x] **T66.16** —— 收尾：TASKS EN+zh、plan README、M28 行、
      `CHECK.md` 条目，以及 `dune build`/`@fmt` 绿。

### 步骤 67 —— SQL 门面长 DML 与 DDL

**前置：** Step 30(`sql` 包的 SELECT 表面与表达式语法)。**完成标准：**
`sql` 包在 `SELECT` 旁解析 `CREATE TABLE`(v0 列类型、`NOT NULL`、
`PRIMARY KEY`)、多行 `INSERT`、`UPDATE`、`DELETE`，每个树都能渲染回
规范 SQL，畸形输入答理由与字节偏移;SELECT 语法不动;
`example/sql_demo` 与 `sql_edge` 在解释器与全部五个 hosted target
上打印钉死的字节;文档 EN+zh;仓库可构建。

- [x] **T67.1** —— 规格与本节的 EN+zh。
- [x] **T67.2** —— AST：四个 `StmtKind` 成员、`SqlType`、`ColumnDef`、
      `CreateTable`/`Insert`/`Update`/`Delete`、`Assignment`，以及规范
      渲染器。
- [x] **T67.3** —— token 助手与 `is_reserved` 的新词。
- [x] **T67.4** —— `parse_create_table`：名字路径、列清单、类型(含
      `DOUBLE PRECISION` 与 `VARCHAR(n)`)、约束、重复列检查、不受
      支持约束的拒绝。
- [x] **T67.5** —— `parse_insert`：`INTO`、可选列清单、VALUES 行、
      行宽检查、重复列、不受支持的尾部。
- [x] **T67.6** —— `parse_update`：SET 赋值、重复检查、可选 WHERE、
      尾随 token 拒绝。
- [x] **T67.7** —— `parse_delete`：FROM、可选 WHERE、尾随 token 拒
      绝。
- [x] **T67.8** —— `parse_stmt` 分发五种语句。
- [x] **T67.9** —— `examples/sql_demo`：DDL/DML 解析、渲染与 AST 读
      取;重出 `expected.txt`。
- [x] **T67.10** —— `examples/sql_edge`：旧的 INSERT 拒绝替换;新的
      畸形 DDL/DML 用例;重出 `expected.txt`。
- [x] **T67.11** —— 包头注释、`docs/stdlib/sql.md` + zh，以及索引行
      (措辞若动)。
- [x] **T67.12** —— 收尾：两个 `sql` lock 重解析、`plan/README.md`、
      M28 行、`CHECK.md`、`dune build`/`@fmt`，以及证据。

### 步骤 68 —— 计划器与执行器

**前置：** Step 66(记录层)与 Step 67(SQL AST 的 DDL/DML)。**完成标
准：** 一个嵌入式引擎在 `c` target 上把 SQL 文本变成行——CREATE
TABLE、INSERT、带 WHERE 与投影的单表 SELECT(表扫描与等值索引扫
描)、UPDATE、DELETE——计划文本钉死，PG 形状的错误(`42P01`、`42703`、
`42883`、`42804`、`23505`、`23502`、`22012`、`0A000`)以值回答;
engine demo 经 `projects/emo-db/check.sh` 跑三遍逐字节一致;record/KV
金测与 E3009/E5007 钉死保持绿;文档 EN+zh;仓库可构建。

- [x] **T68.1** —— 规格与本节的 EN+zh。
- [x] **T68.2** —— 记录层的 `Table.update`/`delete`：索引维护与唯一
      检查。
- [x] **T68.3** —— 引擎骨架：manifest、`SqlError`、`Result`、
      `open`/`close`。
- [x] **T68.4** —— 分析器：表/别名/列解析、类型映射、符合性、PG 形
      状错误。
- [x] **T68.5** —— 类型化表达式与求值器(3VL、IS/IN/BETWEEN/LIKE/
      CASE、强制转换、运行时错误)。
- [x] **T68.6** —— CREATE TABLE 执行(类型、约束、pkey 索引、拒
      绝)。
- [x] **T68.7** —— INSERT 执行(列清单、NULL 填充、强制转换、
      NOT NULL、重复键映射)。
- [x] **T68.8** —— SELECT 计划/执行(扫描选择、过滤、投影)。
- [x] **T68.9** —— UPDATE/DELETE 计划/执行。
- [x] **T68.10** —— 计划文本与结果的 plan 字段。
- [x] **T68.11** —— engine demo 与 `expected.txt`。
- [x] **T68.12** —— 闸门：暂存 engine、构建/跑 demo 三遍。
- [x] **T68.13** —— 项目 README + zh、包文档、lock。
- [x] **T68.14** —— 收尾：TASKS、plan README、CHECK.md、build/fmt。

### 步骤 69 —— 事务与会话面

**前置：** Step 66(记录层)、Step 67(SQL AST)、Step 68(引擎)。**完成
标准：** BEGIN/COMMIT/ROLLBACK 骑记录层新增的事务(一个 WriteBatch、
每语句一个快照、穿过 pending 覆盖层的读己之写、commit 时才发布
rowid 计数);引擎的会话面经 Emo 锁管理器进程持有表锁、阻塞第二个写
者、以 `40P01` 中止死锁、在 commit/rollback 时释放;两会话金测在
`c` 上展示读已提交、阻塞与死锁，经 `projects/emo-db/check.sh` 跑三
遍逐字节一致;既有金测与 E3009/E5007 钉死保持绿;文档 EN+zh;仓库可
构建。

- [x] **T69.1** —— 规格与本节的 EN+zh。
- [x] **T69.2** —— `sql`：`BEGIN`/`COMMIT`/`ROLLBACK`、示例用例、五
      target 重跑。
- [x] **T69.3** —— 记录层 `Txn` 与 `Table` 的 tx 方法。
- [x] **T69.4** —— 引擎的事务状态与 autocommit 路径。
- [x] **T69.5** —— `LockClient` 接口与引擎的表锁。
- [x] **T69.6** —— 锁管理器进程与死锁检查。
- [x] **T69.7** —— 会话进程与 `RemoteLocks`。
- [x] **T69.8** —— `txn_demo`：三个场景与 `expected.txt`。
- [x] **T69.9** —— 闸门：第四个 demo 与构建失败守卫。
- [x] **T69.10** —— 文档 EN+zh 与设计记录注记。
- [x] **T69.11** —— 收尾：TASKS、plan README、CHECK.md、build/fmt。

### 步骤 70 —— 线协议

**前置：** Step 66(记录层)、Step 67(SQL 门面)、Step 68(引擎)、
Step 69(事务与锁管理器)。**完成标准：** emo-db 经 `net` 说 PostgreSQL
协议 v3 的简单查询路径——启动(拒绝 SSL/GSSENC、trust 认证)、
ParameterStatus/BackendKeyData/ReadyForQuery、带多语句字符串的 Query、
带 v0 类型 OID 的 RowDescription、文本格式 DataRow、CommandComplete、
EmptyQueryResponse，以及遵循 PG 字段约定的 ErrorResponse;错误终止后
续语句并让会话的事务状态干净;每连接一个会话 actor，骑共享 Store 与
Step 69 的表锁;psql 端到端驱动整个表面，标准库 `postgres` 客户端经
新的零参数简单路径连上并跑同一脚本，两者在 `psql`/`libpq` 可用性探
针后逐字节钉死;既有金测保持绿;文档 EN+zh;仓库可构建。

- [x] **T70.1** —— 规格：本节 EN+zh 与 `plan/step-70-wire.md`。
- [x] **T70.2** —— `sql.split`：在词法器自己的 token 流上切分语句;
      `sql_demo`/`sql_edge` 用例与六条路径。
- [x] **T70.3** —— 引擎的 `Result.types`(投影值类型，供
      RowDescription)，以及 `engine.start_lock_manager` /
      `engine.RemoteLocks` 从 `txn_demo` 移进包。
- [x] **T70.4** —— `postgres` shim 的零参数 `PQexec` 简单路径，让标
      准客户端能对不跑扩展协议的服务器说话。
- [x] **T70.5** —— `emo/wire`：字节缓冲、启动消息各形态(SSLRequest/
      GSSENCRequest 答 `N`、CancelRequest 关闭)、后端消息构造器、v0
      的 OID 与文本编码。
- [x] **T70.6** —— 查询循环：切分、空查询、多语句执行、错误响应与
      停止、ReadyForQuery 的事务状态、干净的 abort。
- [x] **T70.7** —— 会话 actor 与 accept 循环：每连接一个骑共享 Store
      的 Engine 与 `RemoteLocks`、最大连接数的停止、锁管理器。
- [x] **T70.8** —— `wire_demo`(服务器，带 ready 文件)与
      `wire_client`(`postgres` 客户端)及各自金测。
- [x] **T70.9** —— 闸门：构建 wire 包与两个 demo，探测 `psql` 与
      `libpq`，跑两个阶段，钉死金测。
- [x] **T70.10** —— 文档 EN+zh：项目 README、设计记录的线协议注记、
      `postgres` 零参数路径、`sql.split` API。
- [x] **T70.11** —— 收尾：TASKS、plan README、CHECK.md、build/fmt。

### 步骤 71 —— 符合性与文档

**前置：** Step 65–70(整个行存弧)。**完成标准：** 引擎的 SQL 表面有一
套 SQLLogicTest 精神的文本可比语料——语句用例钉死命令标签、查询用例
钉死行、错误用例钉死 `code: message`——对一台全新数据库跑，经
`projects/emo-db/check.sh` 三遍逐字节一致;实测性能表只记录 bench 脚
本真正测出的数字，并写明机器、日期与方法;`docs/emo-db.md` 长出已交
付表面一节、语料与基准的指针、被修正的过时说法，以及对照弧一实际建
出东西的弧二复核(EN+zh);项目 README 带上新闸门与 M28 状态;仓库可
构建。

- [x] **T71.1** —— 规格：本节 EN+zh 与
      `plan/step-71-conformance.md`。
- [x] **T71.2** —— 语料格式与 `corpus_runner`：每次一台全新数据库、
      按文件计数、收集失败并以非零退出。
- [x] **T71.3** —— 语料文件：DDL、v0 类型、DML、SELECT 及其表达式、
      事务，以及错误/SQLSTATE 表面。
- [x] **T71.4** —— 闸门：构建语料 runner 并跑三遍逐字节一致。
- [x] **T71.5** —— bench 程序与 `bench/run.sh`(一次预热加三次计时)，
      以及实测记录。
- [x] **T71.6** —— 闸门的 bench 烟测：核对各模式计数，不钉时间。
- [x] **T71.7** —— `docs/emo-db.md` + zh：已交付表面、语料与基准两
      节、实测表、被修正的开放项，以及弧二复核。
- [x] **T71.8** —— 项目 README EN+zh：语料、bench、闸门新检查与
      M28 状态。
- [x] **T71.9** —— 收尾：TASKS、plan README、CHECK.md、build/fmt。

### 步骤 72 —— 列存格式

**前置：** Step 71(弧一收尾)。**完成标准：** `CREATE TABLE ...
STORE = COLUMN` 可以解析(规范渲染写出 `STORE = COLUMN`，`STORE =
ROW` 是默认)，目录的表定义升到版本 2 带 `store` 字段而版本 1 记录
读作行存，记录层把列存表按每列一个 column family 里的 1024 行块存
储——插入走事务的 pending 覆盖层与批量、整块扫描、重开时校验列
family;列存表不建索引(`PRIMARY KEY` 与二级索引答 `0A000`);引擎
映射 DDL 并以具名的 `0A000` 桥接 DML/SELECT;记录层金测(建表、插
入、重开、扫描、拒绝)经 `projects/emo-db/check.sh` 三遍逐字节一
致;所有既有金测保持绿;文档 EN+zh;仓库可构建。

- [x] **T72.1** —— 规格：本节 EN+zh 与
      `plan/step-72-column-format.md`。
- [x] **T72.2** —— `sql`：`StoreKind`、`CreateTable.store`、尾巴
      解析、渲染、示例、六条路径。
- [x] **T72.3** —— `record`：`Storage`、`TableMeta.store`、版本 2
      编码、列 family、列插入与扫描、重开校验。
- [x] **T72.4** —— `column_demo` 与其金测。
- [x] **T72.5** —— `engine`：DDL 映射与桥。
- [x] **T72.6** —— 闸门：第五个 demo。
- [x] **T72.7** —— 文档 EN+zh 与收尾。

### 步骤 73 —— 列执行器

**前置：** Step 72(列存格式)。**完成标准：** 列存表上的 SELECT 路由到
批量执行器——块扫描、骑块物化值的共享 filter 与 project、全局聚合
COUNT/SUM/AVG/MIN/MAX(零行时 COUNT 答 0、其余答 NULL;SUM 把
integer 拓宽到 BIGINT、real 到 DOUBLE PRECISION;AVG 是 DOUBLE
PRECISION;MIN/MAX 答参数类型);选择列表要么全普通项要么全聚合调
用(混用答 `42803` 并点名列);聚合只能是整个选择项(嵌套调用保留函
数拒绝);无 WHERE 的 `count(*)` 走块计数快路径;UPDATE 与 DELETE 答
`0A000: column-store tables are insert-only in v0`，INSERT 经同一事
务骑列块;计划文本显示 `column scan`/`aggregate`;引擎 demo 长出执
行器用例且一切经 `projects/emo-db/check.sh` 三遍逐字节一致;文档
EN+zh;仓库可构建。

- [x] **T73.1** —— 规格：本节 EN+zh 与
      `plan/step-73-column-executor.md`。
- [x] **T73.2** —— `record`:`scan_column_batches`、
      `column_block_counts`、骑批次的 `scan_column_tx`。
- [x] **T73.3** —— `engine`：路由、拒绝、列计划节点、聚合机器。
- [x] **T73.4** —— 引擎 demo 的执行器用例。
- [x] **T73.5** —— 闸门三遍全绿。
- [x] **T73.6** —— 文档 EN+zh 与收尾。

### 步骤 74 —— 双引擎证明

**前置：** Step 72–73(列存格式与列执行器)。**完成标准：** 一台数据库
同时持两种存储，一次会话在一个事务里跨过它们——`htap_demo` 经引擎播种
行表与列存表(1100 行，跨过块边界)后服务线协议;psql 跑一个脚本：读两
台引擎、在 BEGIN/COMMIT 里更新行表并向列存表插入、再读提交后的聚合，
逐字节钉死;标准库 `postgres` 客户端经其简单路径跑同一脚本，钉死;语
料长出 `column.test`(DDL、投影、五个聚合、零行规则、混用/类型/
DISTINCT/只插入/主键拒绝)，runner 的输出保持三遍逐字节一致;bench 长
出列存扫描与列存聚合两行并记录实测数字;文档 EN+zh;仓库可构建。

- [x] **T74.1** —— 规格：本节 EN+zh 与
      `plan/step-74-two-engines.md`。
- [x] **T74.2** —— `htap_demo` 与 `htap_client` 及各自金测。
- [x] **T74.3** —— 闸门的双引擎阶段。
- [x] **T74.4** —— 语料的 `column.test`。
- [x] **T74.5** —— bench 的列存模式与实测数字。
- [x] **T74.6** —— 文档 EN+zh 与收尾。
## M29 — Wasm 能力

### 步骤 75 — wasm 包：执行面与宿主接口

**前置：** 步骤 20–22(用 Emo 写的运行时：解码器、验证器、解释器、spec 套件金测)。**完成标准：** 包落在 `stdlib/registry/wasm/0.1.0/`，与其他 bundled 包同路解析;声明 `"wasm" = "0.1.0"` 的用户项目能从字节加载模块、用 Emo 闭包伺候其 import、实例化、调用导出、读全局、在线性内存里搬运字节——一切失败都是 `(R.error, reason)` 值，从不 raise;`examples/wasm_demo` 钉住整条阶梯(加载→宿主→实例化→调用→内存往返)逐字节一致;smoke 切片随包从新家骑 `dune test`，`wasm_spec` / `wasm_runs` 别名仍报零 pending 零 failed;文档 EN+zh。

- [x] **T75.1** — 搬家：`runtime/wasm/` → `stdlib/registry/wasm/0.1.0/`——`wasm.emo`、`internal/`、manifest、driver 与 fixture、`testdata/`、包 README，连同承载 smoke 切片与两个别名的 dune 规则;根 `dune` 注释与 `devtools/vendor-wasm-spec` 的输出路径随行;步骤 20–22 的 plan 文件留作历史。
- [x] **T75.2** — 公开面：R 拆分的执行 def 落包根(`load`、`instantiate`、`call`、`get_global`、`read_memory`、`write_memory`、`register_instance`、`describe`)，值构造器(`i32`/`i64`/`f32`/`f64` 与 `from_bits` 一对)与 `as_*` 读取器，`(kind, bits)` 编码一次写清;`load` 从五元组迁移，fixture 随行更新;`decode` 保留诊断判定。
- [x] **T75.3** — 宿主表：`(module, name, fn)` import 三元组骑 `instantiate`，统一宿主签名 `-> (args Array[(Int64, Int64)]) (Int64, Int64)`，解析序=显式表→register 命名空间→`spectest`;fixture：一个从 `env` 导入的模块由 Emo 闭包伺候，解析序钉死，缺失 import 照旧链接失败。
- [x] **T75.4** — demo 金测：`examples/wasm_demo/` 带手工构造的模块(十六进制写在 Emo 里，可评审)走完整阶梯;金测经解释器跑，registry 指向 bundled 副本。
- [x] **T75.5** — 文档：`docs/wasm.md` EN+zh(表面、值编码、宿主接口、边界——尚无 WASI、无 GC 类型、仅 `["ocaml"]`);`docs/stdlib.md` 行与节 + zh 镜像;temp 笔记退役并入新参考;README 行;`plan/README.md` 行;CHECK.md 决策记录。包参考落在
      `docs/stdlib/wasm.md`(house 的逐包位置)，不是 `docs/wasm.md`;
      temp 笔记移出仓库。`wasm.emo` 的 smoke 驱动从 `main.emo` 改名
      `smoke.emo`——包根存在 `main.emo` 时 require 绑定的是它，smoke
      驱动那个文件会遮住公开面。
- [x] **T75.6** — c 后端长出模块级 `var`：每个 `pglobal` 一格
      `static emo_value`，声明在所有函数体之前;读取交出 pooled
      claim(原生类型读取点拆箱);赋值走局部覆盖同款的写屏障;格子
      在 `emo_root_entry` 开头按声明序初始化。解释器的依赖检查宇宙
      按 `c` target 解析，没有这一步，包根本无法跨 deps 边被消费。
      铁证是逐字节一致：五个 fixture 与 demo 金测在解释器与 c 目标
      应答相同;全仓 `dune runtest` 保持绿;包 manifest 放宽到
      `["ocaml", "c"]`——验证过的，不是假设的(CHECK.md)。

### 步骤 76 — `emo wasm run`：CLI 环

**前置：** 步骤 75(包与它的执行面)。**完成标准：** `emo wasm run foo.wasm` 经嵌入式 driver 加载、验证、实例化工件——实例的 start 函数运行，入口阶梯应答 `_start`，再 `main`，再对两者都不指认的模块应答一行摘要;结果按运行时的 `value : kind` 格式打印;一切失败(坏工件、链接失败、trap)都以原因与非零退出码应答，从不 raise;纯二进制的机器(无 registry、无项目)即可跑工件;publish/login 嵌入路径行为不变;`dune runtest` 绿;文档 EN+zh。

- [x] **T76.1** — 泛化嵌入式 runner：`run_embedded` 委托 `run_embedded_deps`(依赖清单成为参数);wasm driver 程序落为嵌入式字符串(`__artifact` 全局、入口阶梯、骑公开面的 `value : kind` 结果格式)。嵌入式 scratch 项目不再打印锁文件提交提示——它指向的 manifest 随运行而亡。
- [x] **T76.2** — `emo wasm run` 命令：`wasm` 组、run 子命令(工件实参、chdir 之前解析绝对路径)、错误判定到 stderr 退出码 1、doctor 行点名命令。
- [x] **T76.3** — 测试：`test/emo_cli` 的 `wasm_run` 组六用例——导出结果、仅 start 摘要、trap、链接失败带 import 名、畸形工件进 decode 阶段、缺失工件的读取原因。工件以十六进制骑在测试里就地解码(语料纪律：`.wasm` blob 不进仓库)，每条钉死前都先对运行时验证过。

### 步骤 77 — WASI preview1：其他工具链的模块赖以运行的一环

**前置：** 步骤 75(包与宿主接口)、73(CLI 环)。**完成标准：** 内建宿主应答 `wasi_snapshot_preview1` 的十二函数子集(args、environ、proc_exit、fd_write、fd_close、fd_seek、fd_fdstat_get、random_get、clock_time_get ENOSYS、sched_yield)，其余一律以函数名在链接时拒绝;CLI 收多余实参作为 WASI argv、把 proc_exit 的代码映射为退出码，模块的 stdout 在自身退出后照样送达;真 `rustc --target wasm32-wasip1` 模块(target 经用户授权安装)经 `emo wasm run` 运行——打印、经 random_get 播种 HashMap、经 proc_exit 退出;fixture 钉死 errno 编号与 iovec 走查;`dune runtest` 绿;文档 EN+zh。

- [x] **T77.1** — wasi 宿主：`internal/wasi.emo`——errno 名、函数表、内存 io(iovec 走查、guest 写入、fdstat 布局)、proc_exit 的判定上 trap 通道、argv 消费端。`clock_time_get` 的 precision 参数是 i64——子集里唯一的非 i32，已检查。
- [x] **T77.2** — 解析臂(显式表→wasi→register→spectest，签名逐项检查)与调度臂(宿主调用触及调用方实例的活内存);包根的 `wasm.set_wasi_args`;包 `deps` 为 random_get 的熵加入 `rand`，demo 的 lockfile 重出。
- [x] **T77.3** — CLI：多余位置实参即 wasi argv(argv[0] 为工件基名)，proc_exit 的代码从 driver 判定行解析并静默映射为退出码。嵌入式 runner 拆出 `run_embedded_deps_out`(二元组：判定与 partial stdout)——先打印后退出(或 trap)的模块字节照样送达。
- [x] **T77.4** — fixture：`wasi-fixture.emo`——iovec 走查逐字节精确、nwritten 经包自己的内存门读回，proc_exit 的代码上 trap 通道，argv 编码(指针数组、后跟 nul 结尾缓冲)，EBADF、ENOSYS、random 成功，fdstat 布局，签错的 import 什么都绑不上，path_open 以函数名链接失败。途中发现并当场修掉：dune 的并行 fixture 规则竞跑共享包缓存——共享临时名把兄弟 materialization 的文件 rename 掉、半写文件被 digest、manifest 解析撕裂——在 `materialize` 修掉(每进程临时名、原子 rename、open 失败时重建目录重试一次)，并给每条 fixture 动作把 `EMO_CACHE_DIR` 钉到沙盒本地目录(CHECK.md)。
- [x] **T77.5** — live check：`rustc --target wasm32-wasip1`(1.98.1，std 经用户授权安装)——hello world 经 fd_write 打印带 argv 计数;HashMap 模块经 random_get 播种;`process::exit(7)` 骑到 CLI 退出码且此前的打印存活。全绿。
- [x] **T77.6** — 文档：`docs/stdlib/wasm.md` EN+zh 的 WASI 节(子集表、诚实边界：无时钟、无文件系统、仅 fd 1/2;`emo` 宿主模块缓议的论证);TASKS/plan/CHECK 更新。

## M30 — 文本模板

`template` 包从 `json` 上下文渲染带洞的文本——Go `text/template` 的机
制、Emo 自己的表面，纯 Emo 写在共享运行时之上，每个托管目标逐字节给出
相同答案。raw-strings 决议点名的文本模板这一类就是它;EmoUI 的"UI 不用
模板语言"决议仍然成立——那条管的是 UI 组合，这台引擎的表达式是 json
树上的数据路径，从来不是 Emo 代码，checker 看不见它们，运行时也没有任
何 eval。

### 步骤 78 — 标准库：`template` · `plan/step-78-stdlib-template.md`

**前置：** 步骤 31(json——上下文骑的值树与错误拆分)、47(csv——字节扫
描纪律与五 target golden 形状)。**完成标准：** `require "template"` 在
五个目标上逐字节渲染带 json 上下文的模板——一次成型的 `render`、
`Set`(new/with/render)、`if`/`else if`/`else`/`end`、数组与对象上的
`for` 带 `else`、带深度上限的 `template` 引用、修剪标记、注释、七个
ASCII 安全的过滤器——解析与渲染都从严，五条路径都有 golden;
`dune test` 绿。

- [x] **T78.1** — 包：`stdlib/registry/template/0.1.0`(manifest 五个
      目标，deps `json` + `float`)，`template.emo`——root：`render`、
      `new`、带 `with`/`render` 的 `Set`——以及 `internal/engine.emo`
      ——AST、字节扫描器、解析器(以循环走光标，递归只按构造，512 嵌套
      上限封顶)、渲染器(最近绑定-再根的解析、过滤器表、带深度上限的引
      用)。
- [x] **T78.2** — golden：`examples/template_demo`(全走一遍：一次成
      型、带 partial 的集合、if 链、数组与对象上的 for、for-else、每个
      过滤器、修剪标记、注释、方括号路径、带与不带管道的引用)与
      `examples/template_edge`(拒绝矩阵：每种解析错误形状、每种渲染错
      误形状、引用上限、守住的边界)——两张名单都骑：bootstrap、
      typescript、c、wasm、beam。
- [x] **T78.3** — 文档：`docs/stdlib/template.md` + zh 镜像(使用、语
      法、解析、真值、引用、过滤器、错误、边界)，`docs/stdlib.md` 行 +
      节 + zh 镜像，README 的参考行。
- [x] **T78.4** — 追踪：`plan/step-78-stdlib-template.md`、
      `plan/README.md` 的里程碑条目与状态行、CHECK.md 的决议记录、本节
      与 zh 镜像。

golden 冲出来并当场修掉的两个编译器 bug，都对着全套测试验证过：**IR 的
模块级 def mangle 漏了 `sanitize_ident`**(`filter_exists?` 下落成裸
`?`——TypeScript 和 OCaml 的非法标识符;类方法有清洗，模块级 def 和
`emo` 组成员没有——两处 mangle 都补上)，以及 **BEAM 发射器在
threaded-chain 的 case 路径里，把分支的模式绑定注册在 per-branch save
之前**(`emit_pattern` 的 `fresh_var` 注册，save 骑在它后面)——兄弟分
支的模式变量泄漏进外围作用域和后继 continuation 的 live 集，erlc 报
`unbound variable`(`stmt` 的 case 路径本来就把 save 放在 pattern 之
前;`expr` 的 threaded case 与 `emit_threaded_control` 现在对齐)。
`template_edge` 的 golden 还把裸 `}}` 的问题按与计划草稿相反的方向定
了：动作之外的 `}}` 是文本，不是错误——代码生成模板的静态文本里到处
是收口的嵌套花括号，Go 自己的扫描器也这么办。

## M31 — repl 的行编辑器

### 步骤 79 — repl 的行编辑器(linenoise)

**前置：** 步骤 08(repl 本身)。**完成条件：** 交互会话用 vendored 的上游
linenoise 编辑输入——跨会话持久化的方向键历史召回、长行的多行编辑、
续行提示按括号深度缩进、Ctrl-C 放弃而非杀死——而管道、重定向与测试
保持普通读行路径逐字节不变;vendored 的 C 经 dune 的 `foreign_stubs`
编译，藏在一个把库的 errno 判定映射为变体的绑定模块后面;测试经上游
的 `LINENOISE_ASSUME_TTY` 钩子用管道驱动真实编辑器;`dune runtest`
全绿;文档 EN+zh。

- [x] **T79.1** — vendored 编辑器：`linenoise.c`/`linenoise.h` 钉在上游
      `a473823d74b93eab2ba83480df16ed37617493f2`(2026-05-01)，带两处
      显式补丁——编辑会话的临时历史条目在 Ctrl-C 与输入结束的出口
      按 ENTER 的方式弹栈，输入结束并回答 `ENOENT`(上游原本每次
      Ctrl-C 都向历史泄漏一个空条目);阻塞读的判定 errno 在
      `linenoiseEditStop` 之前捕获、之后恢复(该清理会探测终端、
      覆盖判定)。C 桩与 `emo_linenoise` 绑定模块——桩遵循 OCaml
      混合变体编码(常量构造器与带载荷构造器独立编号);dune 的
      `foreign_stubs`。
- [x] **T79.2** — seam：输入函数收到提示文本(编辑器自己渲染)，其
      回答区分 `Line`、`Aborted` 与 `Eof`;`unbalanced` 与续行提示
      共享括号计数——每个未闭合的 `{`/`(`/`[` 两个空格，lexer 无法
      扫描待输入时保持纯点;编辑器会话装载、逐行加入并保存历史，
      附带其警告。
- [x] **T79.3** — 测试：repl 套件走上新 seam;深度/缩进单元;历史文件
      的解析(`EMO_STATE_DIR` → `XDG_STATE_HOME` → `$HOME`，无 home
      无文件);管道上的编辑器冒烟——敲入的行、上箭头召回、不漏空
      条目的 Ctrl-C、输入的结束、以及经 state 文件的两会话持久化
      往返。
- [x] **T79.4** — 文档：`docs/toolchain.md` EN+zh 的 repl 节;
      TASKS/plan/CHECK 更新。

## M32 — 标准库：`uuid`

### Step 80 — `uuid` 包(RFC 9562)

标识符是一个值，版本是铸造它的门。本步的任务，全部落地：

- [x] **T80.1** — 包 `stdlib/registry/uuid/0.1.0`，纯 Emo，骑
      `crypto` 与 `rand`：`Uuid` 类(`to_string` 协议方法渲染小写
      hex-and-dash 形式，`to_bytes` 是网络字节序的字节，`version`
      是第 6 字节的高 4 位，`variant` 按表 1 读第 8 字节的最高位
      ——`ncs`/`rfc`/`microsoft`/`future`——`is_nil?`/`is_max?`,
      以及 `compare` 的 RFC 6.11 大端序)，和模块的门——
      `nil`/`max`，`from_bytes`(任意 16 字节;非 16 长度拒绝)，
      `parse`(恰好规范的 36 字符形式，数字不区分大小写，如 RFC
      自己的 ABNF 所读，点名第一个出错的字节)，`v4`(经
      `rand.bytes` 抽 122 个随机位，熵的 reason 原样透传)，
      `v7(now_ms)`(调用方的时钟——`time.now()`——48 位 Unix 时间骑
      74 个随机位;负数或超出 48 位的时间戳 raise，即公元 10889
      的界限)，`v3`/`v5` 走 `crypto.legacy` 的 MD5 与 SHA-1(确
      定性;namespace 字节接 name 的 UTF-8 字节;任意 `Uuid` 都
      是自定义 namespace)，以及 `ns_dns`/`ns_url`/`ns_oid`/
      `ns_x500`。一张 `source_of` 映射同时驱动 `parse` 与
      `to_string`，两个方向读的是同一个 36 字符形状。
- [x] **T80.2** — golden `examples/uuid_demo`：RFC 图 1 的例子被
      解析、渲染成小写、读回 version/variant;附录 A.2 与 A.4 的
      name-based 向量(`5df41881-3aed-3515-88a7-2f4a814cf09e`、
      `2ed6657d-e927-568b-95e1-2665a8aea6a2`)与 URL namespace 里的
      另一个名字——冻结前全部对着 Python 标准实现核过;表 3 的
      namespace ID;Nil/Max 与它们的顺序;16 字节往返与非 16 长
      度拒绝;严格拒绝(32/35/38/45 字符、第 8 字节的错连字符、
      第 35 字节的错数字)各带字节偏移;随机的门只打印结构——v4
      的 version、variant、两次抽取不同;v7 的 version、variant、
      从字节里读回的 A.6 时间戳 `1645557742000`、同一毫秒两次抽
      取不同、下一毫秒排在其后——golden 在每个 target 上逐字节
      一致。
- [x] **T80.3** — 注册：`uuid_demo` 上 `test/emo_cli` 的
      `wasm_goldens`、`beam_goldens`、`c_goldens`，以及
      `test/emo_project` 的 typescript golden 名单与 bootstrap
      名单;落地前在解释器、`c` target、`typescript` target 上核
      过逐字节一致。
- [x] **T80.4** — 文档：`docs/stdlib/uuid.md` EN+zh;`docs/
      stdlib.md` 的行与节 EN+zh;README 参考名单 EN+zh;
      TASKS/plan/CHECK 更新。

## M33 — 时钟与心跳

### 步骤 81 — 标准库：`time`

**前置：** 步骤 12(定时家族泊车的进程)。**完成条件：**
`require "time"` 给程序墙钟(`time.now()`，UTC 纪元毫秒的 `Time`，
日历字段用纯 Emo 计算)、单调时钟(`time.mono()`，纳秒)、严格的
九记号排版格式化(`format`/`format_iso`/`format_http`，永远
UTC)、普通 Int64 毫秒上的 between 与转换家族，以及说秒的定时家
族——`sleep`、`after`、`tick`——可钉住的部分在解释器、ocaml、
c、typescript、beam 上逐字节相同，wasm 目标经两个宿主导入承载时钟
半、在调用处抛出定时半;演示 golden(`examples/time_demo`)上
bootstrap、c、typescript、beam 四个名单;文档 EN+zh。

- [x] **T81.1** — 门：checker 的表、解释器的帧绑定与分发臂、
      `Sleep` effect 走两个 OCaml 调度器(解释器的 `emo_sched_det`
      与编译运行时自己的)、两个运行时旁边的 POSIX 单调时钟桩
      (`emo_posix_stub.c`、`emo_ocaml_stub.c`)、C 运行时的三个函数
      加调度器里的睡眠泊车(send 永不唤醒睡眠者)、wasm 的导入对与
      定时拒绝、TypeScript 宿主的三个臂(Node 与浏览器，shutdown
      清睡眠计时器)、BEAM 的降级臂(`os:system_time`、
      `erlang:monotonic_time`、`timer:sleep`)。
- [x] **T81.2** — 包：`stdlib/registry/time/0.1.0`——`Time` 类
      (UTC 日历字段、`format`、预设)、转换家族、
      `now`/`of`/`of_ms`/`mono`、定时家族、between 家族——门之上
      的纯 Emo。
- [x] **T81.3** — golden：`examples/time_demo`——从字段构造的固定
      时刻、每个格式记号、日历字段、between 家族、转换、一次睡眠
      前后的 `mono`、以块的 `halt` 收尾的三次 tick、一次
      `after`——上 bootstrap、c、typescript、beam 名单。
- [x] **T81.4** — 文档：`docs/stdlib/time.md` + zh-CN 镜像、
      `docs/stdlib.md` 的表行 + 小节 + 镜像、demo-targets 的导入
      表、以及把过时的"没有时钟"立场更新为点名归属(slog 的记
      录、httpd 的 `Date` 段、template 参考的边界列表)。
- [x] **T81.5** — 跟踪：`plan/step-81-stdlib-time.md`、
      `plan/README.md` 的里程碑 bullet 与状态行、`docs/TASKS.md` 的
      M33 节 + zh 镜像、CHECK.md 的定案记录。

### 在这里发现并修掉

- **IR 的 Void 函数体出口位置把裸尾调用降成了 Effect，而每个后端
  的尾调用机器都只认 `Return_stmt (Call f)`**——以自调用收尾的
  Void 函数(`tick_loop(ms, f)`)在每个后端上每次调用长一层栈：C
  发射器往 8 MiB 纤维里发一条普通递归调用，TS 发射器保持 await 形
  状(每次 tick 一节 promise 链)，解释器内联求值调用。降级现在把
  出口位置的裸调用变成它本来的 Return(函数体、`if` 的两个分支、
  `case`/`receive` 分支;循环体保持自己的 effect;一等块调用仍是
  普通出口)，C 发射器的 Void return 路径发射它携带的表达式，解释
  器的帧把 tailness 穿过语句走查。
- **c 后端的 Void return 弃用路径把同一份声明两次入池**——Void 函
  数体的 return 现在求值它携带的表达式，但 `emit_expr` 自己就把动
  态答案入池("动态结果落进池"的规则)，弃用路径又包了一次：
  `emo_autorelease(emo_autorelease(call))` 把同一个字放进语句的池
  两次，drain 就释放两次——shell(emosh)在读 `emo_builder_to_array`
  的 freelist 单元时段错误。弃用路径保留表达式自己的声明;只有语
  句形状的构造器(`emit_runtime_impl`、spawn 位、foreign call——
  裸字符串)才拿语句自己的包。
- **c 后端的闭包捕获从没走过 `Send` 语句的操作数**——
  `closure_free` 在语句处停下，于是一个块对外层绑定的唯一使用就是
  它要发送的 pid(心跳的 `owner <- (...)`)时什么都捕获不到，构建
  拒绝(`the variable `owner` here`)。走查现在覆盖 send 的目标与
  消息，以及 raise 的值。
- **TS 发射器的 `receive` 语句没带结尾 `;`**——后面一个以 `(` 开
  头的语句被解析成对 receive 回答的调用
  (`await E.receive(...)(await time__after(...))`)。语句形式现在
  以序列器规则早已写明的分号收尾。
- **BEAM 发射器的模式降级发出字面 `_`**——Core Erlang 没有通配
  符，一个模式里的两个 `_`(日历解构
  `const (y, _, _) = ...`)以重复变量相撞。通配符现在降成互不相同
  的新变量。


## M34 — 锁刷新

### Step 82 — `emo deps resolve`：诚实地解析，廉价地刷新

**Prereq：** 无。**完成标准：** `emo deps resolve` 按项目自己声明的
targets(或显式 `--target`)解析，并与其他命令一样尊重
`EMO_REGISTRY`;家族 staging 清单收敛到 `scripts/stage-registry.sh`，八个门禁消费它;`just lock-refresh` 一条命令重钉全树所有过期锁;CHECK.md 的 c-target-only 注记退役。(计划：
`plan/step-82-deps-resolve.md`。)

- [x] **T82.1** — 按项目 targets 解析：去掉 resolve 处理器里的
      `~target:"c"` 硬编码，按声明的每个 target 各解一轮，逐依赖、点名
      target 地拒绝，新增 `--target <t>`，退役 CHECK.md 的
      c-target-only 注记——即 T4.3 在案的那条 found-not-fixed。
      (2026-11-14 完成：`riscv64`-only 项目解析其 `syscall` pin——前一天
      还 E5007 被拒——现在通过;`c` target 项目钉 `syscall` 则点名
      target 拒绝。)
- [x] **T82.2** — `scripts/stage-registry.sh`：家族 staging 映射(包 →
      源目录 → 文件集)收敛一处;八个 `check.sh` 的 staging 块改为消费
      它;各门禁 staged 的文件集与之前逐字节一致，摘要一个都不动。
      (2026-11-14 完成：tui 门禁整轮跑完锁逐字节不变;全树刷新零锁变化。)
- [x] **T82.3** — `just lock-refresh`：遍历每个被跟踪
      `package.lock` 所在目录，原地解析，逐目录报告结果，`REGISTRY=<dir>`
      为家族项目透传;改包源后的刷新流程写在 recipe 旁。(2026-11-14
      完成：118 个锁全部 ok 零 diff;recipe 先重建 CLI——解析器读的内置
      标准库编译在二进制里，上次构建之后改的源会刷了个寂寞。)
- [x] **T82.4** — 测试：声明多 target 的 manifest 仅在全部 target
      可行时解析;`riscv64`-only 依赖在 `riscv64`-only 项目里可解析;
      过期检出重钉是幂等的(第二次 resolve 零变化)。(2026-11-14 完成：
      五个用例进 `test/emo_cli` 的 `resolve_targets` 组，已编译进套件;
      全量 `dune runtest` 按自动测试规则等点名再跑——同等行为已
      经 CLI 手动实证。)
- [x] **T82.5** — 文档：依赖工作流写明 targets 规则、registry 链与
      刷新流程(EN + zh-CN 镜像，落在 `docs/intro/package-management.md`
      ——`toolchain.md` 无依赖节);CHECK.md 退役的注记指向这里。

## M35 — 严格性收口

### Step 83 — 严格性收口

**Prereq：** 无。**完成标准：** 四个在案 checker 缺口都能在检查期以点名
构造与位置拒绝(块内遮蔽绑定、同一枚举成员的梯子臂 payload 不一致、
Bytes 方法规则 Unknown 容忍之后的 `Bytes.new` 构造规则、混合 payload
梯子)，链式内建形态在解释器与全部编译目标上答出 receiver 的真实值且
链式形态钉进 `examples/builtin_names`，语料在新规则下扫干净，checker
规则落入门户文档(EN + zh-CN)。(计划：
`plan/step-83-strictness-closeout.md`。)

- [x] **T83.1** — 遮蔽拒绝：块内绑定与外层绑定同名即编译错误，两个
      位置都点名;解释器的平铺重绑定随拒绝一并退役。
- [x] **T83.2** — 链式内建的临时值寿命：`b.to_bytes().length()` 在
      解释器上答出真实字节数(今天临时值在链式读取前就被排走)，五个
      编译目标逐一探查是否有同样分裂，链式形态钉进
      `examples/builtin_names`。
- [x] **T83.3** — `Bytes` 定型：先做 Bytes 方法规则的 Unknown 容忍
      一轮，再上 `Bytes.new` 构造规则;`Atomic.new(Bytes.new(4))`
      检查通过并进构造金测。
- [x] **T83.4** — 梯子 payload 规则：同一枚举成员的各臂对元组 payload
      类型必须一致(与已定型的 scrutinee 也要一致);拒绝时点名成员与
      两处 payload 类型;`:chain` 经其嵌套 `case` 继承该检查。
- [x] **T83.5** — 扫描与文档：新规则下全语料 `emo check`，四条拒绝的
      负例金测进 `test/emo_cli`，`docs/intro/type-system.md` 与
      `docs/intro/syntax.md`(+ zh-CN 镜像)的 checker 节写明四条规则。

## M36 — 配置格式

### 步骤 84 — 标准库：`toml`

**前置：** 步骤 78(`template` 包，最近的纯 Emo 格式包)。**完成
条件：** `require "toml"` 把任何 TOML 1.1.0 文档解码为 `Toml` 值
树——七个类别、没有 null、四种日期时间形式共用一个 `TomlDateTime`
类(`datetime_kind()` 点名形式，`to_text()` 渲染规范文本)——在
解释器、ocaml、c、typescript、wasm、beam 上逐字节相同，覆盖 1.1
全部表面(`\e`/`\xHH` 转义、秒可省略、小写 `t`/`z`、多行 inline
table、尾逗号)与严格的重复定义规则，`inf`/`nan` 与越界整数以
`(R.error, reason)` 加字节偏移拒绝;encode 是文档形式、标量先行，
`decode(encode(v)) == v` 在值层面成立;golden(`examples/toml_demo`、
`examples/toml_edge`)上 bootstrap、wasm、beam、c、ts 名单;文档
EN+zh。

- [x] **T84.1** — 包：`stdlib/registry/toml/0.1.0`——manifest、值
      树(接口、七个类、日期时间类)、decode(文档帧、键、值、字
      符串、数字、日期时间、数组、inline table、带 origin 标签的
      文档装配)、encode(文档形式、段、值字面、键与字符串引
      号)——float 包之上的纯 Emo。
- [x] **T84.2** — golden：`examples/toml_demo`(happy path——表、
      点分键、表数组、inline table、每种数字拼写、四种日期时间形
      式、encode 往返)与 `examples/toml_edge`(每个转义、数字与
      日期时间的边界、1.1 放宽、重复定义规则、以及每个都打印原因
      的拒绝)。
- [x] **T84.3** — 接线：`test/emo_cli` 的 wasm、beam、c golden
      名单，`test/emo_project` 的 bootstrap 与 ts_golden 套件，以
      及 `devtools/wasmtime-smoke.sh` 的 GOLDENS。
- [x] **T84.4** — 文档：`docs/stdlib/toml.md` + zh-CN 镜像、
      `docs/stdlib.md` 的表行 + 小节 + 镜像。
- [x] **T84.5** — 跟踪：`plan/step-84-stdlib-toml.md`、
      `plan/README.md` 的里程碑 bullet 与状态行、`docs/TASKS.md` 的
      M36 节 + zh 镜像、CHECK.md 的定案记录。

### 在这里发现并修掉

- **basic 字符串的 fill 在"下一个下标"的位置回答了写入长度**——
  json 的两遍形状回答 `(written, next)`;toml 的拷贝只回答了
  `written`，于是每个字符串之后解析器停在与解码长度相等的字节偏
  移上。
- **十六进制转义数字的位权算错**——递归读取器不管深度一律乘十六，
  `\u4e16` 解码成 U+0136，`\U0001F600` 离 U+1F600 差了十万八千里，
  代理检查形同虚设——读错的值根本落不进代理区。位权恢复，两者都
  对了。
- **浮点缓冲把下划线数了进去**——`1_000.000_1` 按字节跨度定整数
  部分长度，规范缓冲里留了一个陈旧的零，解码出 9952.0001。位数
  现在取自数字收集器的回答。
- **指数值把下划线当数字吃掉**——`1e1_0` 读出 570 的指数，拒绝
  了一个恰好等于 1e10 的数。
- **`doc_inline?` 对全表数组回答 true**——encode 把同一个值输出
  两次：一次 inline、一次 `[[x]]` 段，inline 文本本身作为文档行就
  是非法的。
- **段内的行渲染了完整点分路径**——`[owner]` 里面条目打成
  `owner.name = ...`，看似合法的 TOML，解码出来是别的东西。段内
  的键相对 header 点名的表。
- **日期时间类缺了接口**——站在 `Toml` 方法集之外的
  `TomlDateTime` 根本上不了树;现在与其他类别一样实现接口。

三个编译器后端缺陷被 golden 冲出——都是树上既有的，直到有一个包压
到它们弄坏的那个形状才现形：

- **TypeScript 后端的 Void 尾调用 driver 没有出口**——带标签的
  `for(;;)` 只靠 `return` 退出，尾调用骑在无 `else` 的 `if` 上的
  Void 函数体跌回循环头：每个 Void 尾递归在 TS 上永远旋转(json 的
  `fill_spaces`、float 的 `copy_range` 都算——整条 ts_golden 名单
  在这棵树上空烧 CPU)。Void driver 现在以 `return undefined;`
  收尾。
- **BEAM 后端的运行时分派把 builtin 臂绑在可被覆盖的 map 上**——
  开放接收者的调用的 builtin 臂经由 `local_map` 解析字面量
  `"__inst_recv"`，嵌套分派的 `fresh_var` 会覆盖它：一层深时 map
  答对(所以 json_demo 过了)，两层及以上的外层链的 builtin 臂指向
  越scope 的内层绑定，erlc 以未绑定变量拒绝模块。该臂现在直接点名
  自己的新鲜绑定。
- **wasm 后端的 `deep_eq` 没有 tuple 臂**——元组跌穿到常量
  false，于是任何 `Array[(A, B)]` 类型的类字段与自己的孪生比都不
  相等(toml 的根表、json 的 `JsonObject`——直到有 golden 去比较
  解码出的树才现形)。数组臂参数化了操作数局部，tuple 臂把两个元素
  数组溢出到新鲜局部后复用它;元组像数组一样逐元素比较。

## M37 — wasm target 说 WASI 0.3

### Step 85 — WASI 0.3 生产者之门

**状态：** 完成。(`plan/step-85-wasi03.md` 为本 step 的记录。)

- [x] **T85.1** — 探针战役：`devtools/wasi03-probe/`——手写组件对
      `wasi:cli/stdout@0.3.0` 跑完整 stdout stream 循环，钉住四个
      承重事实(async 类型的 run 以 sync ABI lift、`use` 拆分的
      双 instance 导入形状、packed-i64 stream 句柄与所有权转移
      协议、exit 通道)及二进制编码(README 事实表 1–16，含
      T85.5 增补：37-case fs error-code 变体、`(eq)` export 集、
      own/borrow deftype、宿主写回列表的 realloc)。
- [x] **T85.2** — `src/emo_codegen/emo_component.ml`：组件级 AST、
      二进制写出器、组件 WAT 打印器;`emo build --target wasm
      --wasi` 产出 wasmtime 46+ 可执行的 command component，退出
      码传递。
- [x] **T85.3** — `emo_wasm.ml` 的 ABI 模式：导入表重映射为二十
      七个标准门、memory provider、stdout/stderr stream 循环，
      guest 侧 `%g` 本档拒绝(exp 式移植落地前的诚实之门)。
- [x] **T85.4** — CLI flag 面(build/run/doctor)。
- [x] **T85.5** — 文件系统、随机、环境三门：descriptor 以
      `(sub resource)` export、37-case error-code 变体、`(eq)`
      export 集、provider 的 canonical realloc 与 guest 共享 bump
      cursor cell、preopen 表 + 路径解析 + fd 表 + stream
      读/写循环、五处 store 操作数序(value 先于 address)修复、
      generated `instance_str` 的 accumulator 移至 local 6、rand
      填充的剩余量方向(n − got 而非 got − n)。hello、argv、
      environment 在 wasmtime -S cli 下读回正确;文件链最后一层
      (resolve 到宿主接受的句柄)记录为 found-not-fixed。
- [x] **T85.6** — 金测：`wasi_examples`——43 个 demo 与 Node 清单
      逐字节一致——无 wasmtime 时跳过;`devtools/wasmtime-smoke.sh`
      的执行 rung(39/39);`docs/demo-targets.md` EN+zh;
      TASKS/plan/CHECK 更新。
- [x] **T85.7** — 文件链最后一层，五个 guest 侧 bug，各由探针钉死：
      provider realloc 的 cursor store 操作数序反了(cell 永不前进，
      每次宿主分配都落在同一地址——探针命中的 "unknown handle
      index 256" 就是 cell 自身地址)、`fs_init` 的拷贝循环与
      resolve 的扫描从外层块的标签退出(count 单元恒零、cwd hint
      永不获取、绝对路径落进相对回退戴着双斜杠)、写循环在 ok 分支
      读 future 的 error-code 单元(成功写入答出陈旧句柄字节)、
      `os_write` 的 fd 分派读了恒假合取(每次文件写入都是假成功;
      两腿改为 `or`)。链路活了之后：目录门的 `read-dir-entries`
      导入(scan 骑在 u8 read 上、按类型困住)、scan 的批量形状
      (槽随枚举推进、记录 24 字节、name 的 (ptr,len) 在
      +16/+20)、冒泡排序改升序交换、harness 把入口目录映射为
      guest 根(`--dir <dir>::/`——cwd hint 在 wasmtime 下答 none)、
      `os_getenv` 恢复按扫描作答。金测增至 46(`file_read`、
      `bufio_demo`、`os_fs_demo` 加入);smoke rung 跑 42/42。
- [x] **T85.8** — guest 侧 `%g`：node 宿主的 `floatStr`/`g6` 以 wat 级
      移植——-0 作 `-0.0`、1e16 以下整值按 i64 数字 + `.0`、1e-4 到
      1e6 之间六位有效数字的 fixed 形式(小数位数按 |v| 比较、数字取自
      缩放后的 i64)、区间外的 exp 形式(尾数舍入到五位、进位走宿主代码
      的 double 除法、指数带符号补零两位)。途中发现并修复七个 wat 级
      bug，各由探针钉死(abort 门作打印、`WASMTIME_LOG=trace`、对自旋
      循环的进程采样)：NaN 测试缺第二个操作数、extend 缺 convert 使
      f64 mul 下压着 i64、store8 缺地址、decimals 链配对错一格、
      up-adjust 循环以反向比较退出(无限自旋)、数字写循环读到副本的
      零、指数后缀的补零与 backward 数字行走相撞。二十个含浮点 demo
      加入 `wasi_examples`(66 个金测);smoke rung 跑 62/62。
- [x] **T85.9** — 时钟环(2026-11-20)：time 包时钟半所降层的两扇
      `wasi:clocks@0.3.0` 门——`system-clock` 的 `now`(`instant {
      seconds: s64, nanoseconds: u32 }` 记录骑 retptr，带 memory 选
      项、无 realloc，字段在 +0/+8)与 `monotonic-clock` 的 `now`
      (mark 作一个平铺 i64，裸降层);探针战役钉死两形状与 valtype
      字节(事实 19–21，首个 s64 编码被 wasmtime 链接器读成 f32);
      `time_now_ms`/`time_mono_ns` 两门降层其上(毫秒由记录合成，亚
      毫秒尾数截断);`clock_demo` 加入金测——67 个，smoke rung 对
      齐——六腿逐字节一致。step-85 out 行里的拒绝("语言无时钟原
      语")就是压力本身：`time` 包在该步收口两天后落地。

## M38 — 库的手册

### Step 86 — 标准库的 man 页：`emo man`

**前置：** Step 24(工具链——标准库以生成数据随二进制分发)。**完成
标准：** `emo man` 列出随标准库携带的页面，`emo man <package>` 把
其中一页渲染成 man page——NAME 取自总览表格，SYNOPSIS 取自内嵌
manifest 的版本钉与 `require`，DESCRIPTION 带着文档自己的各小节、
签名与示例，外加 SEE ALSO——数据在构建时从 `docs/stdlib.md` 与
`docs/stdlib/*.md` 生成，所以装好的二进制旁边不需要任何文件;渲染
器读取文档所用的 Markdown 子集(正文折行到 `COLUMNS`，代码不折行，
过宽表格逐单元格折行);`emo man stdlib` 渲染总览;`MANPAGER`/
`PAGER` 只在能运行时才使用;未知名字以 65 拒绝;文档 EN+zh。

2026-12-06 扩展:`emo man` 是手册的唯一入口——介绍页(`docs/intro/`)与
核心结构页(`docs/lang/`)走同一条路径随二进制携带，`emo docs` 与
`emo lang` 已移除，走管道时按原样输出页面本来的 Markdown(`CHECK.done.md`)。

- [x] **T86.1** — 数据：`devtools/gen-man-data.sh`，以及从文档生成
      CLI 页面模块的 dune 规则。
- [x] **T86.2** — 渲染器：`src/emo_cli/emo_man.ml`——Markdown
      子集、man 版式、取自总览表格的包列表、带可运行检查的分页器。
- [x] **T86.3** — 命令：`emo_cli.ml` 里的 `emo man [package]`，以及
      `test/emo_cli` 的 `man` 组。
- [x] **T86.4** — 文档：`docs/toolchain.md` 与 `docs/stdlib.md` +
      zh-CN 镜像、`plan/README.md` 的里程碑条目与状态行、本节 +
      zh 镜像、CHECK.md 的定案记录。

## M39 — WASI 宿主的文件半边

### 步骤 87 — WASI 的文件半边：preopens 与 path_open

**前置：** 步骤 77(WASI preview1)、os 包的 fd 半边。**完成标准：**
宿主应答真模块会导入的文件函数——发现环的 `fd_prestat_get` 与
`fd_prestat_dir_name`、打开的 `path_open`、读字节的 `fd_read`——授予
显式(`wasm.set_wasi_preopens`、CLI 的 `--dir`)且默认为空;词法围栏
拒绝越界;errno 编号对齐 wasip1.h;fixture 逐字节钉死每个裁决;
文档 EN+zh。

- [x] **T87.1** — `os_lseek` 门：checker 表、解释器的帧绑定与分派
      臂、c 发射器与运行时、ocaml target 的运行时——五个 hosted
      位，`(fd, offset, whence) -> (R, Int64)`。
- [x] **T87.2** — 宿主：`internal/wasi.emo` 的 preopen 表与 fd 表
      (`set_preopens` 授予、fresh-run 重置接
      `clear_wasi_files`)，`path_open` 的词法解析与一方向一门的
      打开，`fd_read` 的单次读与散布，`fd_write`/`fd_close`/
      `fd_seek`/`fd_fdstat_get` 长出文件 fd,prestat 一对，
      ENOTCAPABLE 围栏，以及 errno 表两个漂移值对 wasip1.h 纠偏;
      `fd_seek` 的导入形状修复(i64 偏移)，fixture 的链接拒绝探针
      换名 `fd_readdir`。
- [x] **T87.3** — fixture：经 os 门自建的沙盒、一个 preopen、五个
      手编模块走无授予、发现、打开/读/寻/关、建写、越界、tty 寻位
      ——每个裁决逐字节钉死。
- [x] **T87.4** — CLI：`emo wasm run --dir HOST[::GUEST]`(可重复)
      经内嵌驱动器的 `__dirs` 通到同一张 `set_wasi_preopens` 表。
- [x] **T87.5** — 文档：本节 + zh 镜像、`plan/README.md` 的行、
      `plan/step-87-wasi-files.md`、`docs/stdlib/wasm.md` + zh 镜像、
      CHECK.md 的定案记录。

## M40 — 文件半边的第二环

### 步骤 88 — 列举、stat 与突变

**前置：** 步骤 87(preopens 与 path_open)。**完成标准：** 宿主应答
真文件模块还需要的函数——`fd_readdir`(cookie 环、整条目、UNKNOWN
d_type)、`fd_filestat_get` 与 `path_filestat_get`(经 `os_stat` 门取
size 与 filetype)、四个路径突变——目录经 DIRECTORY oflag 打开，每次
解析都被 fd 携带的授予根围住，errno 文本通道覆盖突变各 miss;fixture
逐字节钉死列举、stat 与突变链;文档 EN+zh。

- [x] **T88.1** — `os_stat` 门：checker 表、解释器帧绑定与分派臂、
      c 发射器与运行时、ocaml target 运行时——
      `(path) -> (R, (is_dir, size, atime_ms, mtime_ms, ctime_ms))`。
- [x] **T88.2** — 宿主：六元 fd 表、`resolve_under`(围栏走查以
      base 自身组件为种子、授予根为地板)、DIRECTORY 打开带开前
      stat、`fd_readdir` 的 cookie 环、`write_filestat`、两个
      filestat、四个突变。
- [x] **T88.3** — fixture:stat 一对、按 cookie 的根列举、建而复列
      的目录、rename/unlink/rmdir 链、`fd_pread` 拒绝探针——每个
      裁决逐字节钉死。
- [x] **T88.4** — 文档：本节 + zh 镜像、`plan/README.md` 的行、
      `plan/step-88-wasi-files2.md`、`docs/stdlib/wasm.md` + zh 镜像、
      CHECK.md 的定案记录。

## M41 — GC 自举

### Step 89 — 解释器的对象模型：struct、array、ref，与 Emo 写的收集器

**Status：** complete。(`plan/step-89-gc-bootstrap.md` 是本步的
记录，`docs/gc-heap.md` 是设计笔记。)

- [x] **T89.1** — 检查器：`Ref` 类型加入检查器的类型语言，十六个
      签名(`gc_heap_bindings`)，`base_env` 里的准入门——运行以
      target `interpreter` 检查，是门绑定的唯一席位——以及点名堆
      与 target 的 E4032 拒绝，裸内存家族的形状反转。
- [x] **T89.2** — 求值器：堆状态(块表、id 从 1 起、奇偶打标、
      为响亮 double free 准备的墓碑表)，弱注册的根表(宿主的
      收集器当活性 oracle;`ref_roots()` 强制一次 major 周期，根集
      恰为变异者所持)，十六个 builtin 臂与各自的响亮结局
      (E3050–E3055)，`Ref` 跨进程边界传递自身的格，每轮运行随
      程序注册表一起重置。
- [x] **T89.3** — `gc` 包(`stdlib/registry/gc/0.1.0`，纯 Emo)：
      打标访问器(移位;`_ref` 一对拒绝偶数非零词而放行 null)，
      头词分派，带工作栈排空的 mark-sweep——首轮 fixture 抓到行走
      在根旁一步就停，排空循环是修复——`collect()` 应答 sweep
      收回的词数。
- [x] **T89.4** — 金测：`examples/gc_demo` 的九行只在解释器运行上
      逐字节(`gc_demo` 以 interpreter-only 腿加入
      `test/emo_project`——所有 build target 拒绝，不存在二进制
      腿);checker 套件里的 `gc_heap_tests`(准入、类型推断、
      七个拒绝 target 的矩阵、准入席位上的载荷与 arity 拒绝);
      在每个拒绝 target 上逐门点名的 `gc_refusal` 负向金测。
- [x] **T89.5** — 文档：`docs/gc-heap.md` + zh-CN 镜像，
      `docs/stdlib.md` + zh 的 `gc` 行，本节 + zh 镜像，
      `plan/step-89-gc-bootstrap.md`，CHECK.md 的决策记录。

## M42 — GC 阶梯

### Step 90 — GC 堆的阶梯：分配器、载荷、压缩、宿主

**Prereq：** step 89(自举)。**Done when：** `plan/step-90-gc-ladder.md`
的四环各一次提交落地——arena 与 Emo 自有分配器、float 与 byte 载荷
装箱、移动式收集器、真实内存宿主。

- [x] **T90.1** — arena 与分配器：`heap_new`(每轮一次，至多 2^41
      词)、裸 `heap_load`/`heap_store` 通道、`heap_carve`/
      `heap_release` 把头词偏移绑成块，每偏移一个代数(陈旧句柄的
      结局穿过 arena 依然成立，无需墓碑——E3053 退休，E3056/E3057
      加入);头词在槽 0 打包 magic/kind/代数/标记/尺寸;`gc` 包
      自有自由几何——两张 Map(`by_start`、`by_end`)，首适配、
      切分、经 `gc.arena`/`take`/`ranges_free` 的邻合并——而
      `struct_new`/`array_new`/`heap_free` 退休：绕开自由表铸块的
      门是个策略漏洞。验收：demo 的第二代落进 sweep 自己的词里
      (word 18 与 word 12027——junk 区和环的地址空间)，十七行逐
      字节，arena 从不增长;门表与拒绝金测长到十八个名字。
- [x] **T90.2** — 载荷：float 拿到自己的块类型——kind 3，每个槽经
      位转换门(`heap_float_bits`/`heap_bits_float`、
      `float_array_get`/`float_array_set`)存裸 Float64 位，无奇偶、
      内部无引用，收集器追踪块但不走它的词。标量通道的 float 死在
      fixture 里：移位往返只保真最高位重复的词，3.5 回来成了
      −3.5——一个槽装不下 64 位加一位奇偶。字节走标量通道完全保真
      (0..255 无损往返)，包的字节访问器读取时查范围。门族二十二
      个;demo 精确读回 3.5 与 −2.25。
- [x] **T90.3** — 移动式收集器：包内 mark-compact——标记同 collect，
      活块(地址序、目的从零)经 `heap_slide` 滑动，该门验证连续滑
      动、搬词、一次序列完成换绑(一次性移动走 `heap_rebind`);
      `ref_roots` 改答 `Ref` 格，sweep 重指根;字段引用经前向表全部
      重写;自由几何重置为滑后背后那一个区间。demo 的洞(区间
      2 → 1，归还 65496 个尾词)在新地址读出 11 与 33，链经重写后
      的根读出 210。门族二十四个。
- [x] **T90.4** — 真实内存宿主：`c` target 准入各门，其运行时在真实
      `malloc` 的 arena 上实现全部二十四扇门——同一绑定、同一句柄
      编码(offset + 代数)、同样的响亮结局;EMO_REF 格加入引用计数
      值模型，格死即出根(引用计数正是弱注册表所逼近的精确活性
      oracle)。`Emo_ir.is_builtin` 收入各门(准入 target 经 IR 下降
      ——step 89 的跳过有其理由，理由已尽)，c 发射器下降每扇门，
      `gc_demo` 长出二进制腿：**同一份 Emo 包、同一个 demo，解释器的
      模拟 arena 与编译出的 `c` 宿主逐字节一致。**fixture 的变异者
      绑定改成了 `var`——`c` target 记忆化脚本 const，含副作用的
      初始化器在首次读取时重跑(CHECK.md 命名该边界)。riscv64 的
      tagged-word 堆仍是下一个宿主，未画。

## M43 — GC 堆的 riscv64 宿主

### Step 91 — 金属自己的堆：区域、门、kind，与三宿主上的 demo 金测

**Status：** complete。(`plan/step-91-riscv64-gc-host.md` 是本步的
记录，`docs/gc-heap.md` 是设计笔记。)

- [x] **T91.1** — 准入：`base_env "riscv64"` 在裸内存绑定旁边收下
      `gc_heap_bindings`——堆的门与裸通道在机器上共存，与内存模型
      一直的意思相同——`gc` 包的 manifest 长出 `riscv64`、锁重钉，
      E4032 拒绝的文案点名三个准入宿主、拒绝其余;准入测试把
      riscv64 从拒绝名单翻进准入名单，map 字面量与 raise 的拒绝
      测试随它们钉住的缺口一起退役。
- [x] **T91.2** — 区域与门：`emo_gc_region` 进镜像的 `.bss`
      (NOBITS，各 profile 统一)——一 MiB 的 arena、绑定表(8192
      项 × 32 字节：offset、代数、kind、size)、根表、slide 暂存
      ——二十四扇门落成随程序编译的运行时助手，响亮结局应答解释
      器的文案;第一轮的最大墙在此找到：薄助手 tail-call 穿过一个
      已被被调者花掉的 `ra`，陈旧返回地址反复重入助手，直到 arena
      被走干。
- [x] **T91.3** — kind 与缺口：`Ref` 以 kind 12 加入 tagged 值
      模型(identity 计数，归零的释放从根表摘链)，金属的 Map 以
      kind 13(金属的话写成的哈希表，entries 的认领骑在格上，
      `keys()` 按插入序应答)，`Raise` 降为 `emo_raise`(`c` 宿主
      的渲染规则——裸消息透传，`Exception` 实例取 message 字段)，
      模块级 `var` 也降(格在镜像的静态内存里，序言初始化，池的
      预走查数它们的出生)。
- [x] **T91.4** — 验收：`examples/gc_metal` 钉住 demo 自己的源，
      24 行金测在解释器、`c` 宿主与金属上逐字节一致——金属经
      EmoOS 内核三 boot 稳定(checksum 喂入、gate 的写出)，直跑
      三次;调试轮的六面墙逐一点名并修掉(CHECK.md 记录清单)。
- [x] **T91.5** — 金测腿与文档：`@emo_os` 套件的 `gc_metal` 组
      (parity 用例把金属 demo 的源钉在 demo 自己的源上;内核腿
      ×3 对拍 `expected.txt`，与其他腿一样不进 `dune runtest`);
      `docs/gc-heap.md` + zh(矩阵第三行、金属节)，`docs/stdlib/
      gc.md` + zh(三宿主)，stdlib 索引行，本节 + zh 镜像，
      `plan/step-91-riscv64-gc-host.md`，CHECK.md 的记录。

## M44 — shell 的日用表面

### Step 92 — emosh 以脚本与 `-c` 开场、对准 stderr、glob 裸写的模式、应答日用的 `${…}`

**状态：** complete。(`plan/step-92-emosh-everyday.md` 是本步的
记录。)

- [x] **T92.1** —— 调用方式：`emosh script.esh args` 的会话行来自
      文件(会话永不交互，参数即位置参数，打不开的文件报 os reason
      并以 127 离场)，`emosh -c 'line' name args` 跑这一行——连接符
      照常——并以其状态离场(行后的词充作 `$0`)，未知选项以 2 拒绝;
      shell 经其会话打开的描述符读入，stdin 仍是命令们自己的。
- [x] **T92.2** —— 扩展：`$1`…`$9` 与 `${N}` 应答位置参数(越界为
      空)，`${var:-word}` 应答值、未设或空时应答 word(word 也扩展;
      无嵌套花括号)，规则叫不出名字的 `$` 形态按整个形态的字面回
      来(`${1x}` 按 `${1x}` 运行)，且 `${` 扫描从形态自己的位置找
      `}`——`a}b${SETV}c` 正常扩展，不再死在负数 substring 上。
- [x] **T92.3** —— stderr 重定向：`2>` 与 `2>>` 照 stdout 对的规矩
      把文件开到 fd 2，`2>&1` 无文件而 dup(顺序即语义：`> f 2>&1`
      双双进 `f`)，`>` 前的 `2` 只有整个裸词恰是这个数字才算数
      (`echo hi2> f` 把 `hi2` 传给 `echo`)，`2>&` 里不是 `2>&1` 的
      按名拒绝;单命令的词现在只展开一次，展开后的 argv 传给子进程。
- [x] **T92.4** —— glob：在一切引号之外裸写的 `*` 与 `?` 把词变成
      排序后的匹配——引号现在作为标记骑在部件上(修掉在案的 v0
      bug：被引的 `~` 曾够到 `$HOME`)，扩展结果永不 glob，模式按
      路径段行走、死分支静默出局、末段对文件一视同仁，段首的 `.`
      才解开隐藏名，无匹配拒绝命令(`emosh: no matches: …`，状态 1)
      而不是拿着模式当字面参数跑下去。
- [x] **T92.5** —— 验收：`fixtures/globs.esh`、`fixtures/defaults.esh`、
      `fixtures/redirs2.esh` 加入六套旧例(各自在双 target 上钉死
      合并输出与退出码;`words.esh` 增补被引波浪号与空位置参数钉)，
      harness 在双 target 上逐字节钉死带名与位置参数的 `-c`、各
      拒绝、脚本文件的运行与打不开的孪生，`docs/emosh-guide.md` +
      zh 长出调用方式、glob 一节、花括号形态与诚实的边界新形状，
      本节 + zh 镜像，`plan/step-92-emosh-everyday.md`，CHECK.md 的
      记录。

### Step 93 — `os.waitpid_nohang`，与 emosh 的 `&`、作业表、五个内建

**状态：** complete。(`plan/step-93-emosh-jobs.md` 是本步的
记录。)

- [x] **T93.1** —— os 表面：`waitpid_nohang(pid)` 对已退子进程答
      `(R.ok, (pid, raw))`(内核自己的 16 位状态字，waitpid 的同一
      契约)，有子进程但都没退答 `(R.ok, (0, 0))`，ECHILD 的 errno
      reason 逐字节一致——落地骑 kill/setpgid 清单的每一处：
      os.emo、解释器的臂与 stub(`emo_posix_stub.c`)、ocaml 目标
      的运行时与 stub 孪生、c 运行时与头文件、c 发射器的名字表、
      checker 的 empty_env 准入、点名能力的 wasm raise 臂、os 文档
      EN+zh(以及 `docs/stdlib.md` 自进程半长出后一直陈旧的 targets
      行)、与其进程组兄弟并列的 wasm 拒绝测试。
- [x] **T93.2** —— os_demo 的轮询：泊在管道读上的子进程是"仍在
      运行"的应答，父进程该让它结束时写下的唤醒字节——while 轮询
      骑着已退的子进程回家(退出码解码)，第三次轮询答 ECHILD
      reason，三宿主对 `expected.txt` 逐字节一致(不用
      `os.sleep_ms`——这个停顿只归 c 运行时，首版大声地撞上了)。
- [x] **T93.3** —— 拉起：`&` 以自己的算符身份过词法，把整个条目标
      记为后台;`a & b` 在拉起之后跑 `b`，拉起即分隔符;后台拉起由
      父进程把每个 fork 出的成员钉进首成员的进程组——终端瞄准
      shell 组的 Ctrl-C 永远够不到后台作业，前台保持 v0 纪律不动。
- [x] **T93.4** —— 表与内建：`jobs`(先轮询一次，再列运行中的
      `[1] 4821 running sleep 5`)、`fg %n`(阻塞等，作业自己的
      状态，诚实边界是 Ctrl-C 够不到它带回来的)、`bg %n`
      (`already in background`——这里无物会停)、`wait [%n]`
      (无参清空作业表;未知 127)、`kill [-N] [%n|pid]...`(`%n`
      以负 pid 打整组，缺省 15)，以及 `$!`/`$$` 骑在扩展新添的
      pid 应答上。
- [x] **T93.5** —— 验收：通知行 `[1] done sleep 5` 在每个交互
      提示符前轮询(pty 手驱，双二进制一致);`bg` fixture 骑
      `sleep`/`kill`/`awk`，后台子进程的输出永不交织(一个 `echo`
      作业的交织是首版被当场抓到的双腿分叉);`errors.esh` 里 `&`
      拒绝行退役，让位给它一直坐在旁边的 `2>&11` 拒绝;十套
      fixture 在 ocaml 与 c 目标逐字节;guide EN+zh 长出后台任务
      节与诚实边界(无终端交接、无停止作业、stdin 仍是 shell 的)，
      本节 + zh 镜像，`plan/step-93-emosh-jobs.md`，CHECK.md 的
      记录。

### Step 94 — emosh 的 Emo 同款控制流：大括号复合命令、声明与走查器

**状态：** complete。(`plan/step-94-emosh-control-flow.md` 是本步的
记录。)

- [x] **T94.1** —— 语法：`if LIST { LIST } else { LIST }`、
      `while LIST { LIST }`、
      `for var I = EXPR; I < EXPR; I = I + EXPR { LIST }` 与
      `def name() { LIST }`(紧贴的 `greet()` 与分写的 `greet ()`
      两形并存)，外加 `const NAME = WORD` / `var NAME = WORD`——
      关键字只在命令位置、裸未引用词上认出，`{`/`}` 作为独立词保留
      并终结命令，`else` 链 `if` 解析期压平为嵌套，行尾块未闭合时
      回答 incomplete 给驱动。
- [x] **T94.2** —— 驱动：incomplete 读下一行(交互态 `> ` 提示)，
      两行拼接处骑一个 `;` 作换行分隔符，空语句按经典宽松跳过;块
      中途 EOF 以经典的 unexpected end of input 拒绝。
- [x] **T94.3** —— 走查：`run_compound` 走 if/while/for/def,for 头
      由递归下降的整数表达式求值器求值(裸变量、`$#`、`+ - * / %`、
      六种比较、括号、除零拒绝、步进是 `name = expr` 赋值)，
      break/continue/return 骑会话信号由循环与调用消费，且信号
      压过连接符——`return 3` 停住它的列表。
- [x] **T94.4** —— 表：声明的绑定先于环境被 `$name` 读到(const
      拒绝重声明与 unset,for 变量快照-恢复)，函数表裸名字调用、
      调用参数变 `$1..` 返回后恢复、函数调用不带重定向、函数就地
      运行 body(状态改动归会话)。
- [x] **T94.5** —— 验收：`fixtures/ctrl.esh` 走遍声明、if/else 与
      嵌套 else-if、双向数值 for、零轮循环、break、带命令条件的
      while、const 拒绝族、函数返回与顶层 return 的拒绝——双腿
      逐字节，与十套旧 fixture 并列;harness pin `-c` 开块 EOF 拒;
      guide EN+zh 长出控制流节与诚实的边界新形(复合不进管道、无
      case/until、无词表 for、无局部、声明值一词)，本节 + zh 镜像，
      `plan/step-94-emosh-control-flow.md`，CHECK.md 的记录。

### Step 95 — Emo 写在 os 终端层之上的编辑器

os 包在 0.1.0 原位长出 `tty_raw(fd)`/`tty_restore(fd, saved)`——`cfmakeraw` 是可移植的策略(旗标位本身在 macOS 与 Linux 之间不同，字因此永不过界)，保存的状态是不透明 `Array[Int64]`、只归同一运行时解包，失败是带 errno 文本的数据驱动值(`os: tty_raw: Inappropriate ioctl for device` 双目标逐字节，wasm 点名能力抛出)。`emosh` 消费它：`edit.emo` 逐字节解码按键，走查 UTF-8 续字节让多字节字符整插、整擦、整步，渲染经裸 `os.write` 走 stderr 描述符，应答三种结局——接受、输入结束、废弃。会话驱动在每次读入前后配对 raw/恢复：子进程保持经典熟终端，Ctrl-C 废弃半输入的行并重新提问，在跑的命令照旧死于 Ctrl-C。历史骑最近 1000 条，走 repl 自己的状态目录链(`EMO_STATE_DIR` → `XDG_STATE_HOME/emo` → `$HOME/.local/state/emo`)，会话开始时装载、结束时一次写盘。补全把光标下的词补到全部候选的公共前缀，第二次 Tab 列出它们：行首词骑命令词汇表——内建名单、会话函数、然后 PATH 服务的每条命令——后继词骑工作目录。`EMOSH_ASSUME_TTY` 只跳过 raw 配对，编辑器的按键与渲染照跑在管道上，金测按它的字节驱动;十一套 fixture 保持逐字节(无钩子时编辑器在管道上从不接手)，pty 手验双腿跑完全套按键。

## M45 — EmoUI v2：可交互的绘制表面

**已完成(2026-11-29)——steps 96–103。验收是 `projects/emo-ui/apps/chart/`：一张可移植的 K 线图，拖拽平移、滚轮缩放、指针设定十字光标、clock 推进实时 K 线，它的 debug 形式与 SVG 在解释器与全部五个编译 target 上逐字节一致。**

EmoUI 已经证明一棵控件树能在所有后端渲染，但它从未被要求承载真正规模的应用。本里程碑用一个问题来衡量它——一个复杂、长时间运行的 GUI，需要树里还没有的什么？答案是绘制表面、指针与 focus 模型、实时数据所需的 effects/subscriptions、颜色与排版、叠加布局与视口，以及应用赖以构成的控件词汇。验收是一个带平移、缩放、十字线与实时行情的 K 线图应用，同一个应用由每个后端渲染。

### Step 96 — 绘制表面：`scene` 与 `ui.canvas` · `plan/step-96-scene-canvas.md`

**前置：** step 48(可移植核心、六个后端、收敛语料)。
**完成标准：** 同一个场景值在每个后端渲染——debug 文本、服务端 SVG、终端网格、帧缓冲摘要、AppKit 窗口、GTK 4 窗口与浏览器页面——文本腿在五个宿主 target 上逐字节一致，每个光栅后端各自的金标摘要固定;既有金标不变，`projects/emo-ui/check.sh` 通过。

- [x] **T96.1** — 场景模块：`projects/emo-ui/scene.emo`——带 alpha 通道的 `Color`、`Op` 接口下的 `Rect`/`Line`/`Text` 三个操作、`Painter` 接口与 `paint`;为走查、空列表与颜色转换写断言。
- [x] **T96.2** — 画布节点：核心里的 `ui.Canvas` 与 `ui.canvas(ops, event, style)`，`keyed`/`same_kind`/`key_of` 的条目，`debug.render` 里的一行场景摘要，以及 `golden/` 中在五个宿主 target 上固定的画布屏。
- [x] **T96.3** — SVG painter：`ui_ssr` 把画布节点渲染为内联 `<svg>`(`<rect>`、`<line>`、`<text>`)，浮点数走同一个目标稳定写法;五个 target 上逐字节一致的金标。
- [x] **T96.4** — 终端 painter：`ui_tui` 把矩形画成块状单元、线段走 Bresenham、文本按单元落位;既有金标旁新增一个脚本金标。
- [x] **T96.5** — 帧缓冲 painter：`emo/ui_fb` 在 `ui_fb.Surface` 上实现 `scene.Painter` 并补一个线段光栅器;托管画布固定摘要，金属腿保持不变。
- [x] **T96.6** — AppKit painter：`shim.m` 增加 `canvas_make`、`canvas_clear`、`canvas_rect`、`canvas_line`、`canvas_text`，走 Core Graphics;`box.emo` 把画布的 frame 交给它;离屏位图固定摘要。
- [x] **T96.7** — GTK painter：`shim.c` 里同样的五个动词，经 cairo 画进每画布的 image surface，由 drawing area 的 draw 函数贴出;容器闸门固定摘要。
- [x] **T96.8** — DOM painter：`ts_browser.ts` 增加 2D context 上的画布 host 调用;`ui_browser` 为每个节点造一个 `<canvas>`，尺寸取自 style 里显式的宽高，在 patch 时重绘;存根页面固定绘制调用。
- [x] **T96.9** — 证明与文档：`projects/emo-ui/chart_corpus/`(一个 K 线场景、每个后端一个入口、闸门接好)，包参考与 `docs/emo-ui-missing.md` 更新，计划与任务追踪及其中文镜像，以及 `CHECK.md` 的 settle 记录。

### Step 97 — 指针 · `plan/step-97-pointer.md`

**前置：** step 96(canvas 携带事件 tag 与 frame)。
**完成标准：** 指针事件以应用自己的消息到达，坐标局部于接收它的 canvas;悬停、拖拽与滚轮在拥有设备的每个后端上可用;click tag 与 pointer tag 互相拒绝对方的 sink;既有金标逐字节不变。

- [x] **T97.1** — 词汇与 sink：`ui.Pointer` 的 `point(tag, code, x, y, dx, dy)`(kind 与 mods 打包进 `code`)、六种 kind(`move`/`down`/`up`/`wheel`/`enter`/`leave`)、四个修饰位、`Backend.mount` 的第三个参数，以及 `App`/`RawApp` 实现 `point`。
- [x] **T97.2** — 注册表：`on_pointer(name, make)` 与 `message_for_pointer`、指针槽位数组，以及两个跨 sink 拒绝。
- [x] **T97.3** — debug 后端：存下指针 sink 并提供手动的 `point(...)`;核心测试补工厂、tag 稳定性与拒绝的断言。
- [x] **T97.4** — 终端：`Step` 增加指针字段(kind 0 = 普通事件)，`point_step` 构造指针步，`run` 路由到正确的 sink;加脚本测试。
- [x] **T97.5** — 帧缓冲：`Fb` 携带指针 sink，`ui_fb` 能从一个点找到 canvas 的 frame 与 tag;加手动步测试。
- [x] **T97.6** — AppKit：`ui_canvas_tag`、`EmoCanvas` 上的 tracking area 与鼠标/滚轮事件，以及 `ui_run` 的第二个 sink。
- [x] **T97.7** — GTK：同样的 tag 动词与 drawing area 上的 motion/click/scroll 控制器;`ui_run` 的第二个 sink。
- [x] **T97.8** — DOM：浏览器 host 的 `dom_point_sink` 与 `dom_connect_point`，后端为 canvas 安装监听并给出局部坐标，以及存根页面金标。
- [x] **T97.9** — 文档与追踪：`docs/ui.md`、`docs/emo-ui-missing.md`、计划与任务追踪及其中文镜像，以及 `CHECK.md` 的 settle 记录。

### Step 98 — focus · `plan/step-98-focus.md`

**前置：** step 97(指针与 seam 的第二个 sink)。
**完成标准：** 焦点归属由应用决定;Tab 与 Shift-Tab 按应用的顺序移动它;聚焦字段的 caret 是后端在变化时应用的 steer;既有金标逐字节不变。

- [x] **T98.1** — 节点与词汇：`TextInput` 的 `focused` 与 `caret`、`focused_input`、`key_shift_tab`、`keyed` 的拷贝，以及只在聚焦时出现的 debug 后缀。
- [x] **T98.2** — 顺序助手：`next_focus`/`prev_focus` 的环绕与未知当前名;核心断言。
- [x] **T98.3** — 循环测试：两个字段、Tab 移动焦点的应用，经 debug 后端步进并固定。
- [x] **T98.4** — 终端与 SSR：脚本化 Tab 步;聚焦字段渲染 `autofocus`。
- [x] **T98.5** — AppKit：`ui_focus` 与 `ui_set_selection`、delegate 的 `doCommandBySelector:` 处理 Tab/Shift-Tab，后端在变化时应用 focus 与 caret。
- [x] **T98.6** — GTK：`ui_focus` 与 `ui_set_selection`、key controller 的 Tab/ISO_Left_Tab，后端应用两者。
- [x] **T98.7** — DOM：`dom_focus` 与 `dom_set_selection`、keydown 的 Tab/Shift-Tab 与 `preventDefault`、记录两者的存根页面，以及 focus 金标。
- [x] **T98.8** — 文档与追踪：`docs/ui.md`、`docs/emo-ui-missing.md`、计划与任务追踪及其中文镜像，以及 `CHECK.md` 的 settle 记录。

### Step 99 — effects 与 subscriptions · `plan/step-99-effects.md`

**前置：** step 98(focus;loop 与两个 sink)。
**完成标准：** timer、one-shot、frame、channel 都是值，loop 经后端的 clock 调度它们;manual clock 能在每个 target 上步进语料;既有金标逐字节不变。

- [x] **T99.1** — 词汇与 manual clock：`Sub`、四个构造器、`Clock`、`ManualClock`、`NullClock`，以及集合、`fire`、`tags` 的断言。
- [x] **T99.2** — loop：`App` 与 `RawApp` 的 `subs`/`clock` 槽位、每次投递后的 `reschedule`，以及增量的 `run_subs`/`run_subs_raw` 入口。
- [x] **T99.3** — effects 语料：由 manual timer、one-shot 与 frame 推进的计数器，在五个 target 上固定并接进总闸门。
- [x] **T99.4** — 终端与 debug：manual clock 就是测试源;终端的脚本化输入保持不变。
- [x] **T99.5** — DOM：浏览器 host 的 `clock_clear`、`clock_timer`、`clock_after`、`clock_frame`，一个 `DomClock`，以及存根页面金标。
- [x] **T99.6** — AppKit：`UiClock` 类背后的 `NSTimer` clock。
- [x] **T99.7** — GTK：同一个类背后的 `g_timeout` clock。
- [x] **T99.8** — 文档与追踪：`docs/ui.md`、`docs/emo-ui-missing.md`、计划与任务追踪及其中文镜像，以及 `CHECK.md` 的 settle 记录。

### Step 100 — Style：颜色、排版、边框与文本测量 · `plan/step-100-style.md`

**前置：** step 99(effects;loop、clock 与语料)。
**完成标准：** `Style` 带文本颜色、填充、字体与字号、字重与边框;每个后端绘制其平台能兑现的部分;测量的文本随字号把盒子撑宽;既有金标逐字节不变。

- [x] **T100.1** — 词汇：`Weight`、`Style` 的七个新字段及其 `with_*` 拷贝、`ui.text_width`、debug 后缀，以及核心断言。
- [x] **T100.2** — Web 后端：`css.emo` 与 `ui_ssr` 发出 ink、fill、font、size、weight 与 border，且两者一致。
- [x] **T100.3** — 终端：ink 作为 ANSI SGR、weight 作为粗体、fill 作为该段背景，以及一个彩色金标。
- [x] **T100.4** — AppKit 与 GTK：原生控件上的文本颜色、字号与字重、背景填充与边框。
- [x] **T100.5** — style 语料：一棵设了所有 look 字段的树，在每个 target 上固定，并接进总闸门。
- [x] **T100.6** — 文档与追踪：`docs/ui.md` 及其中文镜像、`docs/emo-ui-missing.md` §3、计划与任务追踪，以及 `CHECK.md` 的 settle 记录。

### Step 101 — 叠加布局、滚动视口与分割面板 · `plan/step-101-layout.md`

**前置：** step 100(look;颜色、排版与边框)。
**完成标准：** overlay 在同一帧里叠放、split 按比例划分一个轴、滚动的视口把内容放在偏移处并裁剪;每个后端都布局这三者;既有金标逐字节不变。

- [x] **T101.1** — 词汇：`Overlay`、`Split`、`SplitAxis`、`Scroll.offset`、构造器与 `scrolled`、diff 的 `same_kind`/`keyed`/`key_of`、debug 头部，以及核心断言。
- [x] **T101.2** — 终端：按绘制顺序的 overlay、split 的两个格子，以及裁剪到其行的滚动视口。
- [x] **T101.3** — Web 后端：`css.emo` 与 `ui_ssr` 发出共享的 grid 单元、split 的 flex 轴与比例 basis。
- [x] **T101.4** — AppKit 与 GTK：三者在该盒模型里的 place/measure，以及工具包的裁剪。
- [x] **T101.5** — layout 语料：三个节点在每个 target 上固定，并接进总闸门。
- [x] **T101.6** — 文档与追踪：`docs/ui.md` 及其中文镜像、`docs/emo-ui-missing.md` §2、计划与任务追踪，以及 `CHECK.md` 的 settle 记录。

### Step 102 — 控件词表 · `plan/step-102-widgets.md`

**前置：** step 101(overlay、split 与视口)。
**完成标准：** 复杂应用赖以构成的控件都是组合原语的可组合函数，在每个后端上都跑，不新增节点;既有金标逐字节不变。

- [x] **T102.1** — `checkbox`、`slider`、`separator` 与 `tab`，组合 `row`、`button` 与填充的 `spacer`;核心断言。
- [x] **T102.2** — `dropdown`、`menu` 与 `tooltip`，组合 `overlay` 与 `column`;断言。
- [x] **T102.3** — `table` 与 `dialog`;断言。
- [x] **T102.4** — widget 语料：每个控件经 debug 后端，在五个 target 上固定并接进总闸门。
- [x] **T102.5** — 文档与追踪：`docs/ui.md` 及其中文镜像、`docs/emo-ui-missing.md` §2、计划与任务追踪，以及 `CHECK.md` 的 settle 记录。

### Step 103 — 证明应用：实时 K 线图 · `plan/step-103-chart.md`

**前置：** steps 96–102(scene、指针、焦点、effects、样式、布局、控件)。
**完成标准：** 一个应用能平移、缩放、读十字光标并在 clock 上推进一根实时 K 线;它的纯绘制器在每个 target 上逐字节一致;每个后端入口都能构建并运行。

- [x] **T103.1** — 模型与场景：K 线、窗口映射、pan/zoom/十字光标、`update`、`view`、`subs`、`describe`。
- [x] **T103.2** — 语料：chart 的 debug 形式与 SVG 在解释器与五个 target 上固定，拖拽、滚轮、十字光标与 tick 各自步进，金标接进闸门。
- [x] **T103.3** — 后端入口：一个 `apps/chart` 包带服务端渲染、终端与浏览器入口，以及构建它们的闸门。
- [x] **T103.4** — 文档与追踪：`docs/ui.md` 及其中文镜像、计划与任务追踪、里程碑收尾，以及 `CHECK.md` 的记录。

## M46 — EmoUI v3：可生产表面

**已完成(2026-11-29)——steps 104–106。**

M45 证明了一个应用能在每个后端渲染。M46 让这个表面真正能干它该干的活：窗口成为一个值，长时间运行的应用据此重排;视口的偏移只有一个归属;文本按布局换行与省略，而不是永远一行;主题说一次，而不是穿过每个 `Style`。三步都是纯 Emo 与后端工作，不改语言，可以按序落地。M46 明确不做的：多行编辑、选择、剪贴板与输入法(编辑表面)，右键菜单，无障碍，打包，Windows 与移动端，以及评估记录里的语言级事项(checked `Block`、事件级错误隔离、两个事件循环、targeted refresh、虚拟化列表)。这些留给后续里程碑，写在这里是为了让"缺席"是一个决定，而不是遗漏。

### Step 104 — 窗口事实与视口滚动 · `plan/step-104-window-and-viewport.md`

**前置：** steps 99–103。
**完成标准：** 窗口是可读的 `ui.Window`(宽、高、scale)，由后端经 `Screen` 提供;resize 作为 `Effects` 订阅进入同一个 sink;`Scroll` 的偏移归模型，滚轮按它自己的 tag 送达，Web 后端不再自己滚动;一个步进的语料在解释器与全部五个编译 target 上逐字节一致地重排与滚动。

- [x] **T104.1** — `ui.Window`、`Screen` 接口与 debug 后端自己的窗口;`ManualScreen` 与核心断言。
- [x] **T104.2** — `Clock` → `Effects` 改名，`on_resize` 作为一种 kind;`ManualClock` → `ManualEffects`;每个后端同步更新。
- [x] **T104.3** — Web 后端经 `dom_viewport`/`devicePixelRatio` 送达 resize 与 scale;存根页面步进两者。
- [x] **T104.4** — `Scroll` 的事件 tag 与滚轮到 tag 的送达。
- [x] **T104.5** — Web 视口按模型的偏移绘制，而不是自己滚动;浏览器金标随之更新。
- [x] **T104.6** — AppKit、GTK、帧缓冲与 Wayland 送达同样的 resize 与滚动。
- [x] **T104.7** — 窗口/视口语料、文档、追踪与 `CHECK.md` 的记录。

### Step 105 — 文本布局：换行、省略与多行显示 · `plan/step-105-text-layout.md`

**前置：** steps 100 与 104。
**完成标准：** `Wrap`(`no_wrap`/`words`/`ellipsis`)是每个后端用自己的布局执行的 `Style` 值;段落与带省略号的说明在每个后端都能渲染;`no_wrap` 让所有既有金标逐字节不变;多行编辑明确不在范围内。

- [x] **T105.1** — `Wrap`、`with_wrap` 与作为糖的 `ui.paragraph`。
- [x] **T105.2** — debug 形式与 SVG painter 渲染该模式。
- [x] **T105.3** — Web 后端把该模式映射到 CSS;`css.emo` 的测试增加。
- [x] **T105.4** — 终端的贪心换行与裁剪省略，配一个脚本金标。
- [x] **T105.5** — AppKit、GTK 与帧缓冲原生换行。
- [x] **T105.6** — 文本语料、文档、追踪与 `CHECK.md`。

### Step 106 — 主题与定位样式 · `plan/step-106-theme-and-placement.md`

**前置：** step 105。
**完成标准：** `Theme` 值在 `view` 中合并一次，后端无需改动;`radius`/`opacity`/`visible`/`float` 是 `Style` 属性，每个后端绘制或摆放;隐藏节点在 patch 中保持身份;主题与定位语料在解释器与全部五个编译 target 上固定。

- [x] **T106.1** — `Theme`、它的五个 role 与 `theme_light`/`theme_dark`。
- [x] **T106.2** — `ui.with_theme` 的一次前序遍历解析。
- [x] **T106.3** — `with_radius`/`with_opacity`/`with_visible` 与 CSS 映射。
- [x] **T106.4** — `with_float(x, y)` 与每个后端的摆放。
- [x] **T106.5** — 主题与定位语料，接进闸门。
- [x] **T106.6** — 文档、追踪、里程碑收尾与 `CHECK.md`。

## M47 — wasm 运行时说 WasmGC

**进行中(2026-12-06)——step 107。**

`emo build --target wasm` 发射一个 WasmGC 核心模块，它的运行时门从 `emo` 宿主模块 import;用 Emo 写的 `wasm` 运行时两者都不认，所以 `projects/emo-wasm` 在编译器自己的工件上、第一个类型化引用类型处就失败了——一个 `malformed type section` 判决，判的却是一个合法模块。Step 107 按并入 Wasm 3.0 的垃圾回收与类型化函数引用两个 proposal 让运行时生长，并把 `emo` 宿主带进包里。不改语言：活都在包的内脏、它的 fixture 与文档里。里程碑明确不做的：回收(arena 在程序生命期里只增不减)、异常处理、SIMD、线程、memory64、多内存。

### Step 107 — wasm 运行时说 WasmGC · `plan/step-107-wasm-gc.md`

**前置：** steps 21–22(解码器、验证器、解释器)、step 75(包)、step 88(WASI 宿主)。
**完成标准：** `projects/emo-wasm` 跑 `emo build --target wasm` 的输出——hello world，然后是 wasm 金标示例——与编译器的 Node 宿主逐字节一致;MVP 语料保持全绿;函数引用与 GC 家族供应商化，零 pending。

- [x] **T107.1** — 类型模型：类型码、规范注册表、递归组、子类型、复合类型匹配、每模块类型上下文(`internal/types.emo`)。
- [x] **T107.2** — 解码器的指令形状:`ref.null`、`ref.func`、`ref.is_null`、`ref.as_non_null`、`ref.eq`、`br_on_null`/`br_on_non_null`、`call_ref`、`0xFB` 家族、三种 `return_call` 形式。
- [x] **T107.3** — 验证器：带子类型的操作数栈、新指令、局部变量初始化、常量表达式、模块级规则。
- [x] **T107.4** — 解释器：arena(`internal/heap.emo`)、指令及其 trap、`call_ref`、常量表达式经机器求值、按子类型链接、引用局部变量默认为 null。
- [x] **T107.5** — `emo` 宿主：导入方实例内存上的二十扇门，含多结果的那些(`internal/emo_host.emo`)，由 `emo-host-fixture.emo` 钉住。
- [ ] **T107.6** — 证明：GC fixture 的金标，以及编译器自己的工件在 `projects/emo-wasm` 与 Node 宿主下逐字节一致。金标已入;hello world 与 95 个能为 `wasm` 构建的示例中的 74 个输出与退出码都和 Node 宿主一致，无一不同——运行器的调用栈归机器自己所有之后，`dom_relaxed` 与 `template_edge` 也在其中(`CHECK.done.md`);二十个计算密集的示例在那之前在解释器下 600 秒内跑不完，之后在帧机器下重试的四个也仍然跑不完。
- [ ] **T107.7** — 一致性语料：函数引用与 GC 家族从测试套件按第二个钉住的版本供应商化。生成器已落地（T-32）：`devtools/vendor-wasm-spec` 经 `devtools/wasm-spec-dump.ml` 读取 GC 文本，在第二个钉住的版本上这两个家族能导出 327 条用例与 933 条运行命令。函数引用半边已在 `c` 腿上通过（74 条用例、143 条命令）；GC 半边在等包这一侧——16 个解码器/验证器判定、全量用例运行时规范类型注册表的崩溃，以及运行清单编解码器缺失的 GC 引用词（`CHECK.md`）。
- [x] **T107.8** — 文档：计划、`plan/README.md` 的行、`docs/stdlib/wasm.md` + 中文镜像、TASKS + 中文镜像、`CHECK` 的记录、`projects/emo-wasm/README.md` + 中文镜像。
