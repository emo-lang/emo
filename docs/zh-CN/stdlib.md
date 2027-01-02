# 标准库

标准库是编译器自带的一组包：它们随编译器内置的 registry 一起分发，像普通依赖一样参与解析——每个包都带版本，并且都要在 manifest 的 `deps` 块里钉住。使用一个包，就是这条钉住的版本加上 `import`：

```emo
// package.emo
deps {
  "json" = "0.1.0"
}
```

```emo
import "json"
```

manifest 没有钉住的 `import` 是编译错误(E5006)，错误消息直接指出要补哪一行;被引入的包自身依赖什么，由它自己的 manifest 带入。包的 `targets` 不含本次构建目标的，在解析阶段直接拒绝——格式 struct 包在所有目标上运行，系统 struct 包只声明拥有 Unix 形态宿主的目标，网络 struct 包声明 `c`。

REPL 是唯一没有 manifest 的 `import`：会话不钉任何版本，标准库的名字直接从内置 registry 解析(`import "math"` 之后，`math.pow(2.0, 10.0)` 即答)。带 scope 的名字或标准库没有的名字在 REPL 里拒绝(E5015)并指回项目路径——registry 包仍然是 manifest 的事。

两条约定贯穿所有包：

- **预期内的失败是值，违例才抛出。** 可能因数据而失败的调用返回 `(R.ok, value)` 或 `(R.error, reason)`——reason 是以包名加冒号开头的字符串(`json: expected array element at byte 3`、`os: open_write notes.txt: Permission denied`;`file` 的错误以 `os:` 报出，因为系统调用由共享的 os 运行时执行)。没有错误码，没有 nil。抛出保留给契约违例：`Exception` 是唯一的异常 struct，`Exception.with_data` 的 `data` Map 装机器可读的上下文，不往消息里拼接，抛出即结束进程。流结束不是错误：空字符串表示流结束。
- **语言够用就用纯 Emo。** 格式 struct 包和编解码器用 Emo 写在共享运行时之上，声明的每个目标都给出逐字节相同的答案。`os` 与 `file` 分发到 POSIX 支撑的运行时实现;`net` 与 `http` 同样分发到运行时实现，在 `c` 上由 POSIX 支撑。

## `emo` 运行时命名空间

编译器自带一个不属于任何包的命名空间：`emo`，运行时自己的门。需要宿主能力的包只包一层门——`file.read` 就是 `return emo.file_read(path)`，`write` 同理;`os`、`net`、`rand`、`time` 用同样的写法调用各自的门。`emo` 是内建的：不需要 `dep` 条目，不需要 `import`，也没有版本号。任何程序都可以调用它;命名空间里没有的名字是编译错误，而不带 `emo.` 的裸门名(`file_read(...)`)根本不存在。

各包一览：

| 包 | 提供的能力 | 目标 |
|---|---|---|
| [`file`](#file-包) | 整文件读写 | `c`、`wasm` |
| [`os`](#os-包) | 进程、管道、描述符接线、环境、信号、文件句柄与裸 fd IO、目录 | `c`、`wasm`（fd/目录半边） |
| [`dotenv`](#dotenv-包) | `.env` 文件：严格解析并分层加载到进程环境变量 | `c` |
| [`io`](#io-包) | 流的形状：`Reader` 与 `Writer` | `c`、`wasm` |
| [`bytes`](#bytes-包) | 字符串之上的内存流 | `c`、`wasm` |
| [`bufio`](#bufio-包) | 任意流上的缓冲读写 | `c`、`wasm` |
| [`net`](#net-包) | TCP、UDP、Unix 域套接字、DNS、TLS | `c` |
| [`http`](#http-包) | HTTP 客户端 | `c` |
| [`httpd`](#httpd-包) | HTTP 服务器 | `c` |
| [`valkey`](#valkey-包) | Valkey 客户端，RESP2 | `c` |
| [`websocket`](#websocket-包) | WebSocket 客户端与服务端双半，RFC 6455 | `c` |
| [`playwright`](#playwright-包) | Playwright 客户端，经 `run-server` 讲驱动的通道协议 | `c` |
| [`json`](#json-包) | JSON 解码与编码 | `c`、`wasm` |
| [`yaml`](#yaml-包) | YAML 1.2(core schema)解码与编码 | `c`、`wasm` |
| [`toml`](#toml-包) | TOML 1.1.0 解码与编码 | `c`、`wasm` |
| [`xml`](#xml-包) | XML 解码与编码 | `c`、`wasm` |
| [`dom`](#dom-包) | HTML 解析(严格或宽容)与 CSS 选择器查询 | `c`、`wasm` |
| [`template`](#template-包) | 文本加洞，从 Map 上下文渲染，步步从严 | `c`、`wasm` |
| [`config`](#config-包) | 配置 profile：密闭、有预算的表达式求值，配宿主定义的 schema | `c`、`wasm` |
| [`base64`](#base64-包) | RFC 4648 base64 编解码 | `c`、`wasm` |
| [`hex`](#hex-包) | hex 编解码：字节到小写 hex 文本，再回来 | `c`、`wasm`、`riscv64` |
| [`crypto`](#crypto-包) | SHA-2/SHA-3、HMAC、HKDF/PBKDF2、ChaCha20-Poly1305、AES-GCM、Ed25519、X25519 | `c`、`wasm`、`riscv64` |
| [`rand`](#rand-包) | 操作系统熵与确定性的 HMAC-DRBG 流 | `c`、`wasm` |
| [`uuid`](#uuid-包) | RFC 9562 UUID:v4/v7/v3/v5，严格的文本与字节形式 | `c`、`wasm` |
| [`csv`](#csv-包) | RFC 4180 CSV 记录，UTF-8 | `c`、`wasm` |
| [`float`](#float-包) | binary64 与十进制文本的精确转换 | `c`、`wasm` |
| [`math`](#math-包) | 浮点标量、超越函数、复数、FFT、BLAS1、稠密求解器 | `c`、`wasm` |
| [`fastmath`](#fastmath-包) | 宿主 libm：`math` 的标量、原生速度 | `c` |
| [`quad`](#quad-包) | 标量回调之后的 QUADPACK 自适应求积 | `c` |
| [`plot`](#plot-包) | 声明式二维图表，渲染为 SVG | `c`、`wasm` |
| [`canvas`](#canvas-包) | wasm target 的绘制表面：七个 Canvas 2D 门 | `wasm` |
| [`slog`](#slog-包) | 结构化日志，logfmt 或 JSON | `c`、`wasm` |
| [`sync`](#sync-包) | 等待组：让一个进程等待 N 份工作完成 | `c`、`wasm` |
| [`time`](#time-包) | 墙钟、单调时钟、日历与定时家族 | `c`、`wasm` |
| [`sql`](#sql-包) | SQL 文本解析为抽象语法树 | `c`、`wasm` |
| [`sqlite3`](#sqlite3-包) | SQLite：预备语句、逐行步进 | `c` |
| [`postgres`](#postgres-包) | 基于 libpq 的 PostgreSQL 客户端：`$1` 参数、错误是值 | `c` |
| [`term`](#term-包) | 终端输入：按行读取、raw mode、按键事件、尺寸 | `c` |
| [`wayland`](#wayland-包) | Wayland 客户端协议：编解码器、核心与 xdg-shell 接口表、shm | `c` |
| [`syscall`](#syscall-包) | EmoOS 门的用户侧：带类型的 `ecall` 表面 | `riscv64` |
| [`wasm`](#wasm-包) | 用 Emo 写的 WebAssembly 运行时：解码、验证、执行、宿主 import | `c` |
| [`gc`](#gc-包) | GC 堆的收集器：机器对象模型上的打标访问器，带环回收的 mark-sweep | 解释器运行、`c`、`riscv64` |
| [`lexer`](#lexer-包) | 无损 Emo 源码词法器：编译器 token、注释、换行、位置与指令 | `c`、`wasm` |

"两个托管目标"指 `c` 与 `wasm`，也是多数包声明的名单；表格逐项列出每个包自己的 target。这是包的清单，不是语言的：解释器直接求值程序、不产生产物;完整的构建目标集合——`c`、`wasm`、`riscv64`——在 [`demo-targets.md`](demo-targets.md) 里被逐一走通。

所有包版本均为 0.1.0。每个包在 [`docs/stdlib/`](../stdlib/) 下有完整的 API 参考(中文翻译在 [`docs/zh-CN/stdlib/`](stdlib/));程序直接调用的每个包在 `examples/` 下有可运行的示例。同样的页面随编译器二进制分发：`emo man <package>` 在终端里渲染其中一页，`emo man` 列出全部页面(见 [`docs/toolchain.md`](../toolchain.md))。

## file 包

调度器上的直接风格整文件 IO：一次调用读入整个文件，一次调用写出整个文件。路径按原样使用(相对路径相对进程的工作目录解析)。

```emo
def read(path String) (R, String)
def write(path String, contents String) (R, Int64)
```

`read` 返回文件的字节，文件缺失或不可读时返回 `(R.error, reason)`。`write` 创建或截断，写完全部字节，返回写入的字节数。需要流式、缓冲或追加的 IO，用 `os` 和 `bufio`——`file` 是一次性读写的那一档。

```emo
import "file"

const (R.ok, n) = file.write("notes.txt", "hello from disk\n")
const (R.ok, text) = file.read("notes.txt")
println(text)
```

参考：[`docs/zh-CN/stdlib/file.md`](stdlib/file.md) · 示例：`examples/file_read`。

## os 包

进程级的外部接口：进程 id、`fork`、`execv`、`execvp`、`waitpid`、管道、描述符接线、环境变量、信号、工作目录、目录列举、打开的文件，以及裸(无缓冲、基于 fd 的)IO——系统程序在构建任何东西之前需要的机器。

```emo
def getpid() Int64
def getppid() Int64
def fork() (R, Int64)
def waitpid(pid Int64) (Int64, Int64)
def execv(path String, argv Array[String]) Void
def _exit(status Int64) Void

def pipe() (R, (File, File))

def open_read(path String) (R, File)
def open_write(path String) (R, File)
def open_append(path String) (R, File)
def file(fd Int64) File
def stdin() File
def stdout() File
def stderr() File
def read(fd Int64, n Int64) (R, String)
def write(fd Int64, data String) (R, Int64)
def close(fd Int64) (R, Int64)

def list_dir(path String) (R, Array[String])
def mkdir(path String) (R, Int64)
def rmdir(path String) (R, Int64)
def unlink(path String) (R, Int64)
def rename(old_path String, new_path String) (R, Int64)
def getcwd() String
def chdir(path String) (R, Int64)
```

`fork()` 以 `(R.ok, pid)` 回答——子进程得 `0`，父进程得子进程的 pid——子进程通过 `_exit` 离开。`waitpid(pid)` 返回 `(pid, status)`，`status` 是内核原始的 16 位状态字，由 `wait_exited` / `wait_exit_code` / `wait_signaled` / `wait_signal` / `wait_stopped` / `wait_stop_signal` 这些助手解码。`open_write` 创建或截断，`open_append` 创建或追加;`read` 最多返回 `n` 字节，文件结束返回空字符串。`list_dir` 返回按字节序排序的目录项名，不含 `.` 和 `..`，两个目标上顺序一致。

`open_*` 各门和 `pipe` 的两端都回答一个 `File`——流层，按形状满足 `io.Reader` 和 `io.Writer`，`read`、`write`、`close` 失败时 raise errno reason。`stdin()`、`stdout()` 和 `stderr()` 是进程自己的三个;`file(fd)` 包装程序已经持有的描述符，`File.fd()` 回到号码供 `dup2` 使用。裸 `read` / `write` / `close` 保留 `(R.ok, value)` 的划分，供要自己决定失败含义的代码使用。

目标：`["c", "wasm"]`。参考：[`docs/zh-CN/stdlib/os.md`](stdlib/os.md) · 示例：`examples/os_demo`。

## dotenv 包

`.env` 读取器与进程环境加载器：严格解析 `KEY=VALUE` 文件，支持可选的
`export ` 前缀、`#` 注释，以及无引号、单引号或双引号值（引号值可跨行;
双引号支持 `\n`、`\r`、`\t`、`\"` 和 `\\` 转义）。值是字面量——不做
`${VAR}` 展开——数据失败是值，每个解析错误都带行列。

```emo
def parse(text String) (R, Map[String, String])
def read(path String) (R, Map[String, String])
def load(path String) (R, Int64)
def overload(path String) (R, Int64)
def load_files(paths Array[String]) (R, Int64)
def overload_files(paths Array[String]) (R, Int64)
def load_env(environment String) (R, Int64)
```

`load` 与 `load_files` 保留进程已经带有的变量;`overload` 与
`overload_files` 覆盖它们。`load_files` 按顺序读取路径（靠后的文件覆盖
靠前的文件），`load_env("production")` 只读取 `.env.production`——
不隐式加载 `.env` 或 `.env.local`;需要多层文件时显式列出路径即可。
每个加载函数都先读完、解析完全部文件再设置任何变量，并回答写入了多少
个变量。

目标：`["c"]`。参考：[`docs/zh-CN/stdlib/dotenv.md`](stdlib/dotenv.md) · 示例：`examples/dotenv_demo`。

## io 包

流的词汇：两个单方法接口，没有实现，也没有依赖。`read(n)` 回答至多 `n` 字节——流结束时是空字符串;`write(data)` 要么收下全部字节要么 raise。满足关系是结构化的，所以 `os.File`、`bytes.Reader`、`bytes.Sink` 和 `bufio.Reader` 都不需要写出接口名就回答在这里。

```emo
interface Reader {
  def read(n Int64) String
}

interface Writer {
  def write(data String) Int64
}
```

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/io.md`](stdlib/io.md) · 示例：`examples/bufio_demo`。

## bytes 包

内存流：字符串字节之上的 `Reader`，以及累积写入内容的 `Sink`。这一对让缓冲逻辑在身后空无一物时也能使用，也把 `bufio.Writer` 变成字符串构造器。

```emo
def reader(data String) Reader
def sink() Sink
```

`Sink.to_string` 交回累积内容而不排空——可重复调用，之后的写入会延长同一份累积。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/bytes.md`](stdlib/bytes.md) · 示例：`examples/bufio_demo`。

## bufio 包

缓冲 IO：在任意字节流前面放一块固定大小的内存缓冲，读方少量大块地读，写方把小写合并成大写，双方都获得整行和读到分隔符为止的读取。形状沿 Go 的 `bufio`：一个 `Reader` 和一个 `Writer`，架在 `io` 的形状之上，缓冲大小由调用方显式给定。

```emo
def default_size() Int64          // 4096
def reader(src io.Reader) Reader
def reader_size(src io.Reader, size Int64) Reader
def writer(sink io.Writer) Writer
def writer_size(sink io.Writer, size Int64) Writer
```

这些都不打开任何东西：`bufio` 包装流，从不制造流。描述符流是 `os.File`(`os.open_read`、`os.stdin`、`os.pipe` 的任一端)，内存流是 `bytes.Reader` 或 `bytes.Sink`，调用方自己的 struct 只要有一个匹配的 `read` 或 `write` 即可。`bufio` 对它包装的东西既不开也不关，而带缓冲的 `Reader` 本身就是 `io.Reader`，所以读缓冲可以层层堆叠。`Reader`：

```emo
r.read(n)            // 最多 n 字节;流结束返回 ""
r.read_byte()        // 一个字节,以单字节字符串返回
r.read_string(delim) // 读到下一个单字节分隔符(含分隔符)为止
r.read_line()        // read_string("\n") 的别名
r.peek(n)            // 取 n 字节但不消费;超过缓冲宽度则抛出
r.discard(n)         // 最多跳过 n 字节,返回实际跳过的数量
r.unread_byte()      // 把刚读的一个字节推回去,仅一次
r.buffered()         // 缓冲内未读的字节数
r.reset(src)         // 清空缓冲,改从 src 继续
```

`Writer`:

```emo
w.write(data)   // 写入缓冲,满了就刷出;大写入直通底层
w.write_byte(b) // 一个字节,以单字节字符串给出
w.flush()       // 把缓冲内的全部字节交给底层
w.buffered()    // 等待下次刷出的字节数
w.available()   // 距离自动刷出还剩的空间
w.reset(sink)   // 先刷出,再改挂到 sink
```

流结束是一个值——空字符串——绝不是异常;`read_line` 保留终止符，空行因此始终可以和流结束区分。`Writer` 在流结束前必须 `flush`：缓冲里的尾巴属于调用方。

目标：`["c", "wasm"]`。参考：[`docs/zh-CN/stdlib/bufio.md`](stdlib/bufio.md) · 示例：`examples/bufio_demo`。

## net 包

套接字：TCP、UDP、Unix 域套接字、DNS 和 TLS——一层薄而可读的 Emo 源码，架在运行时的网络实现之上。直接风格：阻塞调用读起来和其他函数调用一样，套接字忙时调度器把进程停驻。每个失败——连接被拒、名字解析不出、超时——都以 `(R.error, reason)` 返回，reason 写明对端、操作与原因。

```emo
def resolve(host String) (R, Array[String])
def env(name String) (R, String)
def connect(host String, port Int64, timeout Float64) (R, TcpConn)
def listen(host String, port Int64) (R, TcpListener)
def connect_unix(path String, timeout Float64) (R, TcpConn)
def listen_unix(path String) (R, TcpListener)
def tls_connect(host String, port Int64, timeout Float64) (R, TcpConn)
def tls_connect_insecure(host String, port Int64, timeout Float64) (R, TcpConn)
def tls_wrap(conn TcpConn, server_name String, options TlsClientOptions) (R, TcpConn)
def listen_tls(host String, port Int64, cert_path String, key_path String) (R, TcpListener)
def udp_bind(host String, port Int64) (R, UdpSocket)
```

超时以秒计;`0.0` 表示无限等待。连接会对其候选地址竞速(happy eyeballs)，超时同时约束 TLS 握手。`tls_connect` 按系统信任库验证对端证书;`tls_connect_insecure` 是显式、可见危险的退出。`tls_wrap` 把已连好的明文 socket 就地升级为 TLS(即代理 `CONNECT` 隧道的另一半)，`env` 读取进程环境——`http` 通过这扇门读取代理设置。

```emo
conn.read_line()          // (R, String) —— 一行,不含终止符
conn.read_exactly(n)      // (R, String) —— 恰好 n 字节
conn.read_all()           // (R, String) —— 读到对端关闭为止
conn.write(data)          // (R, TcpConn) —— 经解构的 (R.ok, conn) 链式写入
conn.close()              // (R, TcpConn)
conn.set_timeout(seconds) // TcpConn

listener.accept()         // (R, TcpConn) —— 停驻直到连接到来
listener.port()           // Int64 —— 绑定的端口
listener.close()          // (R, TcpListener)
listener.set_timeout(seconds)

socket.send_to(host, port, data) // (R, UdpSocket)
socket.recv_from()               // (R, (String, String, Int64)) —— 数据、主机、端口
socket.port()                    // Int64
socket.close()                   // (R, UdpSocket)
socket.set_timeout(seconds)
```

EOF 绝不是静默的部分结果：对端提前关闭时 `read_exactly` 以 reason 失败，行中途中闭是错误元组，`read_all` 是唯一把 EOF 当作正常读完的读取。这样失败的读取，字节随错误一起离去——半行或短缺部分已到的字节，不会留给下一次读取。Unix 域监听器没有端口——对它调 `port()` 是错误。

目标：`["c"]`。在 `c` 上本包覆盖 TCP、TLS 与 Unix 域套接字;UDP 与 `net.resolve` 在 `c` 上运行时被拒绝。参考：[`docs/zh-CN/stdlib/net.md`](stdlib/net.md) · 示例：`examples/tcp_echo`。

## http 包

构建在 `net` 之上的纯 Emo HTTP 客户端。全程直接风格;每个请求一条连接，交换完成后关闭;重定向从不自动跟随——3xx 和其他响应一样。提供 HTTP 服务是 `httpd` 包的那半边。

```emo
def get(url String, params Map[String, String]) (R, HttpResponse)
def post(url String, body String) (R, HttpResponse)
def put(url String, body String) (R, HttpResponse)
def delete(url String) (R, HttpResponse)
def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
def request_with(method String, url String, headers Array[(String, String)], body String, timeout Float64, tls_options net.TlsClientOptions) (R, HttpResponse)
def with_proxy(proxy String) Client
def with_timeout(seconds Float64) Client
def with_header(key String, val String) Client
```

`timeout` 是整个请求的一份预算。请求直连;代理只走 `http.with_proxy(proxy)` 建立的 `Client`。chunked 响应会被解码，靠关闭定界的正文读到关闭为止。

`get(url, params)` 把 `params` 按 Map 插入顺序以表单编码拼到 URL 的 query 上(`{}` 不改变 URL)。`http.with_proxy(proxy)` 只声明一次代理，回答一个绑定在它上面的 `Client`，它的 `get`、`post`、`put`、`delete`、`request`、`request_with` 就是包里那几个调用，每个都走它的代理——`http.with_proxy("http://localhost:7892").get(url, {})` 可以直接串下去。空代理在这里是错误元组，绝不直连。`http.with_timeout(seconds)` 回答一个 `Client`，它就是按一份预算运行的动词助手:它的 `get`、`post`、`put`、`delete` 在那么多秒后放弃，每个都走 `request` 的路线——`http.with_timeout(1.0).get(url, p)` 就是 `http.get(url, p)`，只是一秒后放弃。在任一种客户端上，`with_timeout` 都回答一个沿用原路线的新客户端，所以 `http.with_proxy("http://localhost:7892").with_timeout(1.0).get(url, {})` 把两者都声明了;`request` 与 `request_with` 仍逐次调用自带超时。`with_header(key, val)` 同样返回一个新客户端，让每个请求带上一个 header，连续调用可附加多个 header。

URL 必须带显式的 `http://` 或 `https://` scheme;`https` 走 `net.tls_connect`——证书验证开启。`request_with` 把逐连接 TLS 策略(`net.tls_client_options()`)传给 `net.tls_connect_with`：私有信任库、客户端证书，或校验名覆盖。响应：

```emo
struct HttpResponse {
  // 字段:status Int64, headers Array[(String, String)], body String
  def header(name String) String   // 大小写不敏感;不存在返回 ""
}
```

目标：`["c"]`(构建在 `net` 之上，由它自己的 manifest 固定)。在 `c` 上覆盖范围继承自 `net`：TCP、TLS 与 Unix 域套接字。参考：[`docs/zh-CN/stdlib/http.md`](stdlib/http.md) · 示例：`examples/http_roundtrip`、`examples/https_roundtrip`。

## httpd 包

构建在 `net` 之上的纯 Emo HTTP 服务器：每连接一进程，一个请求作为值进来、处理者用一个值应答——keep-alive、chunked 请求体、`100-continue`、每请求超时与尺寸限额、优雅关闭，全都住在包里，不住进每个程序的 accept 循环。客户端半边是 `http` 包。

```emo
const server = httpd.serve(listener) -> (req httpd.Request) {
  return httpd.response(200, [], "hello from emo\n")
}

server.stop()   // 关闭监听;在途连接跑完各自的事
server.wait()   // 等待排干
```

`serve`(或带 `server_options()` 的 `serve_with`——读/空闲超时、头与体的限额对应 431/413、注入的 `Date` 时钟)立刻应答一个 `Server` 句柄;`wait()` 阻塞到排干完成。处理者收到一个完整的 `Request`——`method`、`path`、`query`、规范化过的 `headers`(大小写不敏感查找)、按 `Content-Length` 或 chunked 解出的 `body`(含 `100-continue`)、`params`——并应答一个 `Response` 值;线上恒带 `Content-Length`(派生，或处理者自带的)，HEAD/204/304 去体，keep-alive 保持到对端说关。

路由住在 `httpd.router()`，一次注册一条：

```emo
var r = httpd.router()
r = r.get("/hello/{name}", greet)      // req.params["name"],已解码
r = r.get("/files/{path...}", files)   // 路径剩余部分,一个捕获
r = r.handle("/static/", serve_static) // 全方法,其下整棵子树
const server = httpd.serve_routes(listener, r)
```

最具体的模式胜出(字面量 > 通配 > rest，共享前缀之外更长者优先);形状以别的方法匹配时以 `Allow` 答 405;`//`、`.`、`..` 以 301 应清理后的路径。模式在注册时解析——坏的或冲突的会 raise。对端的坏字节是值(400/431/413 纯文本，连接关闭);包本身不碰时钟——`Date` 头需要调用方选定的时区，所以响应默认不带，除非经 `with_date` 注入(`time` 包的 UTC 时钟提供仪器)。

目标：`["c"]`。参考：[`docs/zh-CN/stdlib/httpd.md`](stdlib/httpd.md) · 指南：[`docs/zh-CN/httpd-guide.md`](httpd-guide.md) · 示例：`examples/httpd_routes`、`examples/httpd_serve`、`examples/httpd_wire`、`examples/httpd_parse`、`examples/https_roundtrip`。

## valkey 包

构建在 `net` 之上的纯 Emo Valkey 客户端，讲 RESP2。直接风格;一条连接、一条命令、一个回复——没有流水线，没有连接池，没有把掉线藏起来的自动重连。服务器的错误回复是值：`(R.error, "valkey: " + 服务器原文)`。缺键是经 `is_null?()` 读取的 null 回复，不是错误。

```emo
valkey.connect(host, port, timeout)   // (R, Valkey) —— 另有 connect_unix、
                                      // connect_tls、connect_tls_insecure

v.get(key)                  // (R, Reply) — bulk,或 null 回复
v.set(key, value)           // (R, String) — "OK"
v.incr(key)                 // (R, Int64)
v.hgetall(key)              // (R, Array[(String, String)])
v.lrange(key, start, stop)  // (R, Array[String])
v.smembers(key)             // (R, Array[String])
v.command(args)             // (R, Reply) — 任意命令,原始回复
```

四十五扇左右的类型化门覆盖字符串、键、哈希、列表、集合五族外加 `ping`/`echo`/`auth`/`select`;每扇门解码自己命令的契约所命名的形状，服务器答出别的形状就以错误值返回。回复是一棵 `Reply` 树——每种 RESP2 类型一个 struct (`rnull`、`rstring`、`rint`、`rarray`;简单字符串与 bulk 字符串同为一类)，`as_*` 访问器是调用者的断言，json 的规矩。timeout 约束每一次交换;`0.0` 表示无限等待。

目标：`["c"]`(构建在 `net` 之上，由它自己的 manifest 固定)。参考：[`docs/zh-CN/stdlib/valkey.md`](stdlib/valkey.md) · 示例：`examples/valkey_demo`。

## websocket 包

构建在 `net` 之上的纯 Emo WebSocket 双半(RFC 6455)：`connect` 拨号并校验握手的 accept，`accept` 接下一条客户端升级来的连接，双方在同一个 `Websocket` 上会合，交换单位是一条文本消息。帧留在这层屋顶之下——按角色加掩码、ping 用原载荷应答、close 被应答，拆成多帧的消息在 `recv_message` 应答前拼回。

```emo
websocket.connect(host, port, path, timeout)  // (R, Websocket)
websocket.connect_url(url, timeout)           // (R, Websocket) —— ws:// 与 wss:// URL
websocket.with_proxy(host, port).connect_url(url, timeout)  // (R, Websocket) —— 经 HTTP CONNECT 代理
websocket.accept(conn)                        // (R, Websocket)
ws.send_text(data)    // (R, Websocket)
ws.recv_message()     // (R, String) —— 分片已拼回,控制帧已处理
ws.close()            // (R, Websocket) —— 一个 close 帧,然后关套接字
```

目标：`["c"]`。参考：[`docs/zh-CN/stdlib/websocket.md`](stdlib/websocket.md) · 示例：`examples/websocket_demo`。

## playwright 包

纯 Emo 的 Playwright 客户端：经 `websocket` 包对着官方 `playwright run-server` 讲驱动的通道协议。run-server 为连接预 launch 浏览器——客户端从不 launch——门面驱动页面。被拒的调用是 `(R.error, "playwright: " + 驱动原文)`;线路永不因驱动数据 raise。

```emo
playwright.connect(host, port, timeout)  // (R, Playwright) —— chromium
pw.browser()                             // Browser —— 预 launch 的那个
browser.new_page()                       // (R, Page)
page.goto(url)                           // (R, PageResponse) —— status 与 url
page.click(sel)                          // (R, Page) —— fill、press 同型
page.text_content(sel)                   // (R, Text) —— 先 is_null?(),再 as_string()
page.screenshot()                        // (R, Bytes) —— 一张 PNG
pw.close()                               // (R, Playwright)
```

目标：`["c"]`。参考：[`docs/zh-CN/stdlib/playwright.md`](stdlib/playwright.md) · 上手：[`docs/zh-CN/playwright-guide.md`](playwright-guide.md) · 示例：`examples/playwright_demo`。


## json 包

JSON 读写器：严格、字节级的 RFC 8259 解码进 `Json` 值树，再编码回去——紧凑或带缩进。`Json` 是一个接口，每种 JSON struct 一个实现 struct (`JsonNull`、`JsonBool`、`JsonInt`、`JsonFloat`、`JsonString`、`JsonArray`、`JsonObject`)，由 `JsonKind` 枚举区分。

```emo
def decode(text String) (R, Json)
def encode(v Any) String           // Json 值与普通 Map/Array/List/标量均可
def encode_pretty(v Any) String   // 两空格缩进
```

`encode` 和 `encode_pretty` 也能直接接收普通 `Map`（含开放 `Map[Unknown, Unknown]`）、`Array`、`List` 或标量——Map 键必须是 `String`，不支持的值直接抛出。

标量访问器在接口上——类型不对就抛出;数组和对象通过 `is()` 读进具体 struct：

```emo
def as_bool() Bool
def as_int64() Int64
def as_float64() Float64
def as_string() String
def kind() JsonKind
def is_null?() Bool
```

`JsonArray` 返回 `items()`(`Array[Json]`);`JsonObject` 返回 `entries()`(`Array[(String, Json)]`)和 `get(key)`——重复键后写者胜，缺键抛出。对象上的 `doc["key"]` 与数组上的 `doc[i]` 也可直接索引读取（内部调用 `at(key Any) Json`）；`has(key)` 无异常探测键是否存在（缺键或非对象返回 `false`）。值用工厂构造，键和元素以显式数组给出：

```emo
def null() Json
def bool(b Bool) Json
def int64(n Int64) Json
def float64(x Float64) Json
def string(s String) Json
def array(items Array[Json]) Json
def object(entries Array[(String, Json)]) Json
```

解码以 `(R.ok, doc)` 或 `(R.error, reason)` 回答——reason 带字节偏移，覆盖每个格式错误，嵌套超过 512 层同理。浮点以最短往返形式编码，且始终保持可见的浮点形态(`1.0`，绝不是 `1`)，因此 encode → decode → encode 是恒等——值与种类都不变。

目标：两个托管目标——每个目标上都逐字节一致。参考：[`docs/zh-CN/stdlib/json.md`](stdlib/json.md) · 示例：`examples/json_demo`、`examples/json_edge`。

## yaml 包

YAML 读写器：YAML 1.2 的 core schema 解码进与 json 包同构设计的 `Yaml` 值树，再以块风格编码回去。两个包相互独立——require yaml 不需要 json。

```emo
def decode(text String) (R, Yaml)
def encode(v Yaml) String
```

`Yaml` 是一个接口，实现 struct 为 `YamlNull`、`YamlBool`、`YamlInt`、`YamlFloat`、`YamlString`、`YamlArray`、`YamlObject`，由 `YamlKind` 区分;访问器和工厂与 json 完全同名(`yaml.null()`、`yaml.bool(b)`、`yaml.int64(n)`、`yaml.float64(x)`、`yaml.string(s)`、`yaml.array(items)`、`yaml.object(entries)`);映射的键是字符串。

解码覆盖块映射与块序列(含紧凑的 `- key: value` 形式)、flow 集合、带 YAML 转义集的引号标量、注释、带 chomping 的 `|`/`>` 块标量，以及按 core schema 解析的 plain 标量(`null`/`~`、布尔、十进制与 `0x`/`0o` 整数、含 `.inf`/`.nan` 的浮点)。锚点与别名、tag、多文档输入、缩进中的 tab 都以 `(R.error, reason)` 返回并带字节偏移。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/yaml.md`](stdlib/yaml.md) · 示例：`examples/yaml_demo`、`examples/yaml_edge`。

## toml 包

TOML 读写器：TOML 1.1.0 解码进与 json、yaml 包同构设计的 `Toml` 值树，再以文档形式编码回去。各包相互独立——require toml 不需要 json。

```emo
def decode(text String) (R, Toml)
def encode(v Toml) String
```

`Toml` 是一个接口，实现 struct 为 `TomlBool`、`TomlInt`、`TomlFloat`、`TomlString`、`TomlDateTime`、`TomlArray`、`TomlTable`——TOML 没有 null——由 `TomlKind` 区分;访问器和工厂与 json 同名(`toml.bool(b)`、`toml.int64(n)`、`toml.float64(x)`、`toml.string(s)`、`toml.array(items)`、`toml.table(entries)`)。四种日期时间形式共享一个 `TomlDateTime` struct：解析出的字段、指明四种形式之一的 `datetime_kind()`，以及能把规范文本渲染回去的 `to_text()`。

解码覆盖 1.1 全部表面：裸键、带引号键与点分键;四种字符串形式含 `\e` 与 `\xHH` 转义;十进制、十六进制、八进制、二进制整数带下划线;浮点(小写 `e`，小数点两侧必须有数字);全部四种日期时间形式，秒可省略，允许小写 `t`/`z`;数组与多行 inline table 带注释和尾逗号;以及严格的重复定义规则——点分键造出的表不再被 header 打开，inline table 不再增长，`[[x]]` 只向数组追加。`inf`/`nan` 浮点拼写与超出 Int64 的整数，连同一切畸形输入，都以 `(R.error, reason)` 返回并带字节偏移。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/toml.md`](stdlib/toml.md) · 示例：`examples/toml_demo`、`examples/toml_edge`。

## xml 包

XML 读写器：良构的 XML 解码进 `Xml` 值树，再编码回去。XML 全是文本——任何东西都不强转成数字或布尔，全部文本子节点都保留，因此 `encode(decode(x))` 精确复现原树。

```emo
def decode(text String) (R, Xml)
def encode(v Xml) String
```

`Xml` 是一个接口，实现 struct 为 `XmlElement` 与 `XmlText`，由 `XmlKind` 区分：

```emo
def kind() XmlKind
def is_text?() Bool
def as_text() String      // 文本节点;元素节点拒绝
```

容器访问器在 `XmlElement` 上，经 `is()` 读入：`name()`、`attrs()`、`attr(name)`(属性缺失抛出)、`children()`(文档序的全部子节点)、`get(name)`(第一个该名字的子元素;缺失抛出)、`text()`(子树内全部文本)。值用工厂构造：

```emo
def element(name String, attrs Array[(String, String)], children Array[Xml]) Xml
def text(s String) Xml
```

解码严格检查良构性——元素按序嵌套闭合、属性唯一且值带引号、根元素恰好一个——并跳过声明、注释、处理指令和不含内部子集的 DOCTYPE;CDATA 按原始文本解码;五个预定义实体加 `&#ddd;` / `&#xhh;` 字符引用在文本和属性值里处处解码。每个失败都以 `(R.error, reason)` 返回并带字节偏移。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/xml.md`](stdlib/xml.md) · 示例：`examples/xml_demo`、`examples/xml_edge`。

## dom 包

只读的 DOM：HTML 解析成 `Node` 树，用 CSS 选择器查询——goquery 的形状，纯 Emo 写在共享运行时之上。`parse` 走 `xml.decode` 的方向：格式错误的输入以 `(R.error, reason)` 带字节位置回答，绝不返修一棵树。`parse_relaxed` 按浏览器的方式恢复——未闭合的元素在它的语境结束处闭合,杂散闭标签丢弃——只答深度守卫一个错误。两扇门都不合成 `html`/`head`/`body`——树忠实反映源码，片段解析出它点名的那些元素。

```emo
dom.parse(text)               // (R, Document) —— 严格
dom.parse_relaxed(text)       // (R, Document) —— 宽容恢复
dom.encode(n Node) String     // 规范化 HTML 写出

doc.find(sel)                 // (R, Selection) —— 命中的全部元素
sel.find(sel)                 // (R, Selection) —— 后代
sel.eq(i) / first() / last() / slice(start, end)
sel.attr(name)                // (R, String) —— attr_or 给默认值
sel.text() / html() / outer_html()
sel.children() / parent() / parents() / closest(sel)
sel.next_all() / prev_all() / siblings()
sel.filter(sel) / not(sel) / has(sel) / is?(sel)
sel.each(f Block)             // 尾随块走完整个 selection
```

选择器带类型、`*`、`.class`、#id、属性测试(`[href]`、`=`、`^=`、`$=`、`*=`、`~=`、`|=`)、四个组合器、逗号分组、结构伪类 (`:first-child`、`:nth-child(an+b)`、`:not(...)`、`:empty`、`:root`……)，以及 goquery 的 `:contains`。伪元素和未知伪类以选择器错误回答——`find` 从不悄悄匹配成空。`script`/`style` 存原始文本，`title`/`textarea` 只存字符引用;标签名和属性名折叠为小写。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/dom.md`](stdlib/dom.md) · 示例：`examples/dom_demo`、`examples/dom_edge`、`examples/dom_relaxed`。

## template 包

纯 Emo 写的文本模板引擎：文本加洞，从 `Map` 上下文渲染——Go `text/template` 的机制、Emo 自己的表面。步步从严：解析以字节位置拒绝格式错误的动作(`dom.parse` 的方向);渲染拒绝没有文本的东西——缺键、类型不对、下标越界、null 洞、容器洞——从不悄悄输出空文本。上下文是装普通值的映射——`{ "user": { "name": "ada" } }` 数据长什么样就怎么写——`List` 经由自己的 `to_array` 拷贝进来，`json.Json` 值放进去原样保留，`json.decode` 的结果可以随行(`render_json` 把解码树本身当整个上下文)。数字走 `float` 包的精确十进制文本，构造上就逐字节一致。

```emo
template.render(text, ctx)          // (R, String) —— 一次成型;ctx 是 Map
template.render_json(text, ctx)     // (R, String) —— 解码的 json 树
template.new()                      // 空集合
set.with(name, text)                // (R, Set) —— 解析一个具名模板
set.render(name, ctx)               // (R, String) —— 渲染一个成员
set.render_json(name, ctx)          // (R, String) —— 从 json 树渲染
```

动作：`{{ user.name }}` 数据洞，路径是裸点分(`users[0].name`、`m["a b"]`);过滤器管道(`{{ name | upper }}`——upper/lower/trim/length/join/default/escape_html，固定且 ASCII 安全);`{{ if }}`/`{{ else if }}`/`{{ else }}`/`{{ end }}`，"不是零值"的真值;`{{ for x in e }}` 遍历数组与对象，带 `{{ else }}`;`{{ template "name" e? }}` 引用(绑定不过引用边;深度上限点名链条);`{{- ` / ` -}}` 修剪标记与 `{{! ... }}` 注释。没有算术、没有比较——模板渲染，程序计算。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/template.md`](stdlib/template.md) · 示例：`examples/template_demo`、`examples/template_edge`。

## config 包

纯 Emo 写的配置 profile：配置源是一个 Emo 形态的表达式——字面量、数组、映射、带命名参数的构造器调用、字符串插值、运算符和方法调用——在密闭、带步数预算的条件下求值成一棵 `Value` 树。宿主用普通 Emo 代码提供 schema：每个可调用名字一个 `Ctor` struct，再加上 `Env` 的常量和符号；`Args` 辅助函数把坏的配置数据变成带行号列号的 `(R.error, reason)`。它跑在共享运行时之上，因此每个托管目标携带同一份求值器、逐字节给出相同答案——这是普通程序在运行期使用的能力，与编译器内部用于 manifest 和宏的受限 runner 并列。

```emo
config.env()                                  // 空 Env
env.with_ctor(name, ctor)                     // (R, Value) —— 绑定一个可调用的 schema 名字
env.with_symbol(name)                         // 绑定一个裸标识符
config.eval_source(source, env, budget)       // (R, Value) —— 解析并求值
config.default_budget                         // 100000 步
```

值有 `Bool`、`Int64`、`Float64`、`String`、`Symbol`、`Array`、`Map` 和宿主值（实现 `config.Value` 的普通 struct）。profile 里没有循环、函数、import 和副作用；步数预算约束所有工作，每个错误都带源位置。完整语法、`Args` 表面与 schema 示例见 [`docs/zh-CN/stdlib/config.md`](stdlib/config.md)；架构说明见 [`docs/zh-CN/intro/configuration.md`](intro/configuration.md)。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/config.md`](stdlib/config.md) · 示例：`examples/config_demo`。

## base64 包

RFC 4648 base64 编解码器：字节进，带填充的 base64 文本出，再回来——纯 Emo 写在共享运行时之上，每个目标都给出相同的字节。

```emo
def encode(data String) String
def decode(text String) (R, String)
```

`encode` 永远输出标准字母表加 `=` 填充。`decode` 只接受编码器产出的东西：仅标准字母表，填充只在最后一个量子，RFC 要求为零的填充位必须真的是零——`QR==` 是错误，不是 `QQ==` 的同义词。不容忍空白，不接受换行拆分;每次拒绝都以 `(R.error, reason)` 返回，带出错字节偏移。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/base64.md`](stdlib/base64.md) · 示例：`examples/base64_demo`。

## hex 包

hex 编解码器：字节进，每字节两个小写字符出，再回来——编码骑语言自己的 `Bytes.to_hex()`，解码是纯 Emo，每个目标都给出相同的字节。

```emo
def encode(data Bytes) String
def decode(text String) (R, Bytes)
```

`encode` 是语言自己的渲染、冠以包的名字——对 `Bytes.to_hex()` 内建的一次调用;`decode` 是语言没有携带的另一半。它是严格的逆：偶数个字符、数字的两种大小写都收，其余以 `(R.error, reason)` 返回，带首个出错字节偏移——不容忍空白，不接受 `0x` 前缀，不接受分隔符。

目标：`c`、`wasm`、`riscv64`。参考：[`docs/zh-CN/stdlib/hex.md`](stdlib/hex.md) · 示例:`examples/hex_demo`。

## crypto 包

原语层：哈希、MAC、密钥派生、AEAD 密码、一个签名方案、一个密钥协商——纯 Emo 写在 `Int64` 与 `Bytes` 之上，每个目标都给出相同的字节，每个 golden 都是对 RFC 与 NIST 向量、以及(凡 Go 标准库带有该原语之处)对 Go 自家答案的一次 diff。一个根模块加八个子模块，按限定名调用：

```emo
def constant_time_compare(a Bytes, b Bytes) Bool

// crypto.sha2:   sha256、sha224、sha512、sha384、sha512_224、sha512_256,
//                以及流式的 Digest 与 Wide struct
// crypto.sha3:   sha3_224、sha3_256、sha3_384、sha3_512、shake128、shake256
// crypto.hash:   interface Hash;hmac_<alg>(key, data)
// crypto.kdf:    hkdf_<alg>(ikm, salt, info, length)、hkdf_<alg>_expand、
//                pbkdf2_<alg>(password, salt, iterations, length)
// crypto.cipher: chacha20、poly1305、chacha20_poly1305_seal/open、
//                aes_encrypt_block/decrypt_block、aes_ctr、
//                aes_cbc_encrypt/decrypt、aes_gcm_seal/open
// crypto.sign:   ed25519_public(seed)、ed25519_sign(seed, message)、
//                ed25519_verify(public, message, signature)
// crypto.ecdh:   x25519(scalar, point)、x25519_public(scalar)
// crypto.legacy: sha1、md5
```

Bytes 进、Bytes 出;摘要唯一携带的文本形式——小写 hex 渲染——是 [`hex`](#hex-包) 包的 `hex.encode` 与 `hex.decode`。错误二分是标准库的那条：长度或计数不对 raise，数据原因是值——验不过的 tag 无论何种伪造都是 `(R.error, "crypto: authentication failed")`，坏签名是 `false`，全零的共享密钥是 `(R.error, "crypto: x25519 low-order point")`。常量时间是源码级纪律——没有取决于秘密的分支或下标，AES 的 S-box 查表是写明的例外——参考文档逐 target 说明这条纪律变成了什么，而在任何一个 target 上它都不是保证。SHA-1 与 MD5 收在 `crypto.legacy` 之后，对一切安全用途都是坏的，只为既有数据而存在。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/crypto.md`](stdlib/crypto.md) · 示例：`examples/crypto_hash`、`examples/crypto_aead`、`examples/crypto_sign`、`examples/crypto_ecdh`，以及仅 c 的 `examples/crypto_hash_million`、`examples/crypto_kdf`、`examples/crypto_sign_sweep`、`examples/crypto_ecdh_iterated`。

## rand 包

熵、一个带上界的均匀整数，以及一条可复现的流：给密钥与 seed 用的操作系统随机字节，同一来源上 Go 形状的 `rand.Intn` 语义，和一次式形状的 SP 800-90A HMAC-DRBG(SHA-256)，给一切必须每次回答相同字节的东西。

```emo
def bytes(n Int64) (R, Bytes)
def intn(n Int64) (R, Int64)
def drbg_sha256(seed Bytes, length Int64) Bytes
```

`bytes` 按目标从 `/dev/urandom`、`getentropy`、Node 的 `crypto.randomBytes` 或 `crypto:strong_rand_bytes` 回答 `(R.ok, bytes)`，来源拒绝时回答 `(R.error, "rand: …")`;负计数 raise。`intn` 从同一来源回答 `[0, n)` 内均匀分布的整数——靠拒绝采样让每个值等概率，`n <= 0` raise，`n = 1` 回答零。`drbg_sha256` 回答只取决于 seed 的 `length` 个字节，在每个目标上永远相同——fixture 与测试密钥的生成器，不是秘密的来源。

目标：`c`、`wasm`——`wasm` 上规范宿主经 Node 的 CSPRNG 提供来源。参考：[`docs/zh-CN/stdlib/rand.md`](stdlib/rand.md) · 示例：`examples/rand_demo`。

## uuid 包

RFC 9562 的标识符是一个不可变的 16 字节值：各版本是具名的门，文本和字节形式都是严格的转换。纯 Emo，骑 `crypto` 和 `rand`，每个目标逐字节一致。

```emo
def nil() Uuid
def max() Uuid
def from_bytes(data Bytes) (R, Uuid)
def parse(text String) (R, Uuid)
def v4() (R, Uuid)
def v7(now_ms Int64) (R, Uuid)
def v3(namespace Uuid, name String) Uuid
def v5(namespace Uuid, name String) Uuid
def ns_dns() Uuid
def ns_url() Uuid
def ns_oid() Uuid
def ns_x500() Uuid
```

`Uuid` 值经 `to_string` 回答它的规范形式——`id.to_string()` 是小写的 hex-and-dash 形式，而渲染出来的值是结构转储——并回答 `to_bytes`、`version`、`variant`、`is_nil?`、`is_max?`，以及 RFC 的大端 `compare`。`parse` 恰好接受规范的 36 字符形式，十六进制不区分大小写，每次拒绝都点名第一个出错的字节;`from_bytes` 的错误长度以同样的方式拒绝。`v4` 从操作系统的熵抽取 122 个随机位;`v7(now_ms)` 从调用方自己的时钟(`time.now()`)取 Unix 毫秒时间，骑 74 个随机位，负数或超出 48 位的时间戳 raise;`v3` 和 `v5` 是骑 `crypto.legacy` 摘要的确定性 name-based 门，四个 IANA namespace ID 在旁作 `ns_dns`/`ns_url`/`ns_oid`/`ns_x500`，任意 `Uuid` 都是自定义 namespace。v1/v2/v6 和 v8 构造器不在包内，参考文档里点名。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/uuid.md`](stdlib/uuid.md) · 示例：`examples/uuid_demo`。

## csv 包

CSV 读写器：把 RFC 4180 记录表示成字符串字段的数组，只认 UTF-8。解码对引号、记录结尾和 UTF-8 都很严格;编码写的是 RFC 的规范形式，所以 `decode(encode(rows))` 就是 `rows`。纯 Emo，两个托管目标逐字节一致。

```emo
def decode(text String) (R, Array[Array[String]])
def encode(rows Array[Array[String]]) String
def decode_delimited(text String, delimiter String) (R, Array[Array[String]])
def encode_delimited(rows Array[Array[String]], delimiter String) String
```

一份文档就是若干条记录，每条记录是一串字符串字段——不强行规定表头;第一条记录只有在调用方按表头读它时才是表头。记录在 CRLF、LF 或单独的 CR 处结束(末尾的一个不会再开出一条空记录);引号字段内可以放分隔符和换行;开头的 BOM 会被去掉;每个字节都必须是合法 UTF-8。单字节分隔符(TSV、分号)由 `_delimited` 这对函数承担。格式错误的输入是 `(R.error, reason)`，带字节偏移;分隔符不合法和零字段的记录会抛出。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/csv.md`](stdlib/csv.md) · 示例：`examples/csv_demo`、`examples/csv_edge`。

## float 包

binary64 与十进制文本之间的精确转换：十进制字面量变成离它最近的那些位，`Float64` 变成能读回它的最短文本。两个方向都是包内 `internal` 子树里的 `Int64` 运算，所以两个托管目标都逐字节相同;`json`、`sql`、`yaml` 读写数字都经过它。

```emo
def parse_exact(neg Bool, digits Bytes, n Int64, e10 Int64) Int64
def parse_decimal(src Bytes, ii Int64, il Int64, fl Int64, e10 Int64, neg Bool) (R, Float64)
def finite_bits(bits Int64) Bool
def to_text(x Float64) String
```

`parse_decimal` 是格式 struct 包读取字面量时经过的受检构造函数：把字面量的两段数字与指数变成最近的 binary64，并拒绝 binary64 装不下的量级。`parse_exact` 是它底下的裸原语，只舍入一次——就近舍入、平局取偶，即 `strtod` 的答案——超出 binary64 范围的值给出无穷的位模式;`finite_bits` 说明一个位模式究竟是不是值。`to_text` 打印最短的能读回原值的文本，非有限值没有十进制文本，于是 raise。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/float.md`](stdlib/float.md)。

## math 包

标准库其余部分所依赖的浮点函数：标量、2 的幂、超越函数、误差函数及其补函数、gamma 对、复数算术、radix-2 FFT、BLAS1 核心与稠密求解器。纯 Emo 写在两个托管目标共享的标量运算之上，级数顺序固定、系数写死在源码里，所以每个函数都逐字节相同。

```emo
const e = 2.718281828459045
const pi = 3.141592653589793

def abs(x Float64) Float64
def min(a Float64, b Float64) Float64
def max(a Float64, b Float64) Float64
def clamp(x Float64, lo Float64, hi Float64) Float64
def sqrt(x Float64) Float64
def hypot(a Float64, b Float64) Float64
def pow2(n Int64) Float64
def exp(x Float64) Float64
def exp2(x Float64) Float64
def log(x Float64) Float64
def log10(x Float64) Float64
def log2(x Float64) Float64
def pow(base Float64, exponent Float64) Float64
def sin(x Float64) Float64
def cos(x Float64) Float64
def tan(x Float64) Float64
def atan(x Float64) Float64
def atan2(y Float64, x Float64) Float64
def asin(x Float64) Float64
def acos(x Float64) Float64
def sinh(x Float64) Float64
def cosh(x Float64) Float64
def tanh(x Float64) Float64
def erf(x Float64) Float64
def erfc(x Float64) Float64
def tgamma(x Float64) Float64
def lgamma(x Float64) Float64
def complex_add(z (Float64, Float64), w (Float64, Float64)) (Float64, Float64)
def complex_div(z (Float64, Float64), w (Float64, Float64)) (Float64, Float64)
def complex_abs(z (Float64, Float64)) Float64
def fft(v Array[Float64]) Array[Float64]
def ifft(v Array[Float64]) Array[Float64]
def dot(x Array[Float64], y Array[Float64]) Float64
def lu(a Array[Float64], n Int64) (Array[Float64], Array[Int64])
def solve(a Array[Float64], n Int64, b Array[Float64]) Array[Float64]
```

`exp` 先把参数归约到 `2^k * exp(r)`，再用短 Taylor 级数展开 `exp(r)`;`log` 用 `log(x) = e*ln2 + log(m)` 加 atanh 级数;`tgamma` 与 `lgamma` 跑一组固定系数的 Lanczos 近似，负半轴经反射公式折叠。复数值是交错的 `(re, im)` 数对;矩阵是维度显式给出的扁平行主序数组。域外参数是契约违反而不是值——`log` 的非正数、三角归约界、gamma 极点(非正整数)、越过 `x ≈ 171.62` 的 `tgamma`、`lu` 的奇异矩阵——都 raise，因为 Emo 的浮点根本无法表示 NaN 或无穷，返回值不是可选项。`examples/math_elefunt` 里源自 ELEFUNT 的电池按固定恒等式样本打印每个函数的最大与均方根位损失;golden 的 `expected.txt` 就是精度记录。整个包是纯的：宿主侧的更快档位在独立的 `fastmath` 包里。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/math.md`](stdlib/math.md) · 示例：`examples/math_demo`、`examples/math_special`、`examples/math_elefunt`。

## fastmath 包

直接绑定平台 `libm` 的宿主数学函数：与 `math` 同一标量表面、宿主库的速度。每次调用就是一次纯粹的逐调用 libm 绑定——不重结合、不松弛——但位跟随宿主，不跨平台逐字节相同，也没有定义域卫兵：越界参数返回宿主所返回的，而不是 raise。

目标：`c`(其余目标上 require 在装载期报 E5007;解释器下调用报 E3009)。参考：[`docs/zh-CN/stdlib/fastmath.md`](stdlib/fastmath.md) · 示例：`examples/fastmath_demo`、`examples/fastmath_elefunt`。

## quad 包

netlib 的 QUADPACK 自适应求积，vendored 进包树(f2c 转译，`d1mach` 为字面量，无 libf2c)，收在今天 FFI 唯一放行的形状之后——一个标量回调：

```emo
interface Integrand {
  def at(x Float64) Float64
}

enum InfiniteRange { from_bound, to_bound, whole_line }

def integrate(f Integrand, a Float64, b Float64, epsabs Float64,
  epsrel Float64) (R, (Float64, Float64))
def integrate_infinite(f Integrand, range InfiniteRange, bound Float64,
  epsabs Float64, epsrel Float64) (R, (Float64, Float64))
```

带 `at` 方法的 struct 直接可积，状态随回调同行。`integrate` 在有限区间上跑 `dqags` 的全局自适应 21 点 Gauss–Kronrod 规则加 ε-算法;`integrate_infinite` 在枚举命名的三种无穷区间上跑变换后的 15 点规则。成功回答 `(R.ok, (value, abserr))`;QUADPACK 的每个失败码都以 netlib 自己的措辞回答 `(R.error, reason)`——收敛失败是值，不是违规，完整映射在 [`docs/zh-CN/stdlib/quad.md`](stdlib/quad.md)。

目标：仅 `c`(其余目标上 require 在装载期报 E5007;解释器下调用报 E3009)。参考：[`docs/zh-CN/stdlib/quad.md`](stdlib/quad.md) · 示例：`examples/quad_demo`。

## plot 包

声明式二维绘图包：一张图就是一个值——`Figure` 持有 `Axes`，每个 `Axes` 持有 mark——一次调用即渲染成 SVG。纯 Emo，两个托管目标逐字节相同。

```emo
def figure() Figure
def axes() Axes
def svg(fig Figure) String

def with_title(t String) Figure
def with_size(w Float64, h Float64) Figure
def with_axes(a Array[Axes]) Figure

def with_x_label(s String) Axes
def with_y_label(s String) Axes
def with_marks(m Array[Mark]) Axes
```

`plot.mark` 子模块带着各种 mark——柱状、折线、散点、面积、直方图、置信带、箱线、小提琴、条带、均值点、热图——各自经自己的样式值细化。颜色是 `(Int64, Int64, Int64)` 的 sRGB 三元组，每通道 0–255。每个标签都是 SVG `<text>` 元素，所以这个包不带字体引擎。

`svg` 返回文档;写进文件是调用方的事——这个包在两个托管目标上都能跑，而文件 IO 只有原生目标可用。同一张图也能渲染成终端文本和一个 PNG 文件。

目标：两个托管目标。带校验的 `Table` 之上有十四种数据集图表——关系型、分布型、类别型、矩阵型——外加对数刻度、固定域、图例、分面、主题，以及手搭的 mark。参考：[`docs/zh-CN/stdlib/plot.md`](stdlib/plot.md) · 指南：[`docs/zh-CN/guide/plot-guide.md`](guide/plot-guide.md) · 示例：`examples/plot_demo`。

## canvas 包

wasm target 的绘制表面：七个门，浏览器宿主以 Canvas 2D 调用应答，Emo 侧一个函数对一个门——缝本身，不叠任何层。颜色是 scene 的 `Color.to_int` 应答的打包 RGBA 字，dash 是三个代码之一，文本笔的 `y` 是基线。编译器的 Node 宿主把门接成 no-op，画图的工件在无头运行下照常跑完；其余 target 在解析门处拒绝本包。

```emo
import "canvas"

canvas.clear(0xFF131722)
canvas.rect(10.0, 20.0, 100.0, 50.0, 4.0, 0xFF336699)
canvas.text("BTCUSD", 8.0, 16.0, 13.0, 400, 0xFFD1D4DC)
```

目标：仅 `wasm`。解释器没有表面，所以每个门把自己的 op 经 `println` 同一条输出渠道渲染成一行文本——op 流是解释器的金色形式。参考：[`docs/zh-CN/stdlib/canvas.md`](stdlib/canvas.md) · 宿主：[`devtools/browser-host`](../../devtools/browser-host)。

## slog 包

结构化日志器：每条记录一行，logfmt 或 JSON，按最低级别过滤。日志器是一个 `Logger` 值，自带名字、级别和格式;背后没有可配置的全局状态，没有需要拆除的东西。级别和格式都是 enum，所以没有可以误传的句柄，也没有可以越界的级别数字。

```emo
enum Level { debug, info, warn, error }
enum Format { logfmt, json }
enum AttrKind { text, i64, f64, bool }

def new(name String, min Level, format Format) Logger

struct Logger {
  def child(name String) Logger
  def enabled(level Level) Bool
  def debug(msg String)
  def info(msg String)
  def warn(msg String)
  def error(msg String)
  def debug_with(msg String, attrs Map[String, Attr])
  def info_with(msg String, attrs Map[String, Attr])
  def warn_with(msg String, attrs Map[String, Attr])
  def error_with(msg String, attrs Map[String, Attr])
}

def text(v String) Attr
def i64(v Int64) Attr
def f64(v Float64) Attr
def bool(v Bool) Attr
```

级别有序，`debug < info < warn < error`;低于最低级别的记录不打印，`enabled` 让调用方在构造记录之前问同一个问题。只带消息时得到一条无属性记录(`info(msg)`)，`_with` 形式再加 attrs(与 `http.request` / `request_with` 同一配对);`child` 把自己的名字嵌在父名之下(`web` 加 `db` 得 `web.db`)，继承级别和格式。记录写到 stdout，不带时间戳——手头有时间的调用方把它当普通属性传入。

```emo
import "slog"

const log = slog.new("web", slog.Level.info, slog.Format.logfmt)
log.info_with("listening", {"addr": slog.text("127.0.0.1:8080"), "port": slog.i64(8080)})
// level=info logger=web msg=listening addr=127.0.0.1:8080 port=8080

const cache = log.child("cache")
cache.warn_with("slow query", {"ms": slog.i64(412)})
// level=warn logger=web.cache msg="slow query" ms=412
```

attrs 是类型化值的 `Map[String, Attr]`(`slog.text`、`slog.i64`、`slog.f64`、`slog.bool`)：JSON 把文本加引号，数字和布尔裸着写出;logfmt 按自己的引号规则渲染文本，数字和布尔裸着写出。键只能是 ASCII 字母、数字、`_`、`.`、`-`，每次调用先校验键再过滤——即使记录本来不会打印，坏键也是错误。

目标：两个托管目标。参考：[`docs/zh-CN/stdlib/slog.md`](stdlib/slog.md) · 示例：`examples/slog_demo`。

## sync 包

协调包：等待组——一个一次性的倒计数，让一个进程等待 N 份工作完
成。纯 Emo 写在进程原语之上——等待组就是一个持有计数的进程，
`done` 是一条消息，`wait` 是另一条——所以在所有目标上可观察行为
完全一致。它什么也不守卫：Emo 没有可守卫的共享内存(消息是快照拷
贝)，这正是包里没有 mutex 的原因——等待组只计数。

```emo
struct WaitGroup {
  def init(n Int64)
  def done() Void
  def wait() Void
  def stop() Void
}
```

`WaitGroup.new(n)` 启动一个 `n` 份工作的倒计时并回答组的句柄;
`done` 宣告一份工作完成;`wait` 阻塞到计数清零，若已清零则立即返
回;`stop` 结束计数进程。多个进程可以在同一个组上 `wait`，每个都
会被唤醒。计数一次性设定、只减不增：等待组是一次性的。超出计数
的 `done` 在调用方抛出而非无声消失;`stop` 落下时仍泊着的 `wait`
会抛出而非悬挂。

```emo
import "sync"

const wg = sync.WaitGroup.new(3)  // 三份工作在前
do worker(wg)                // ……每个以 wg.done() 收尾
do worker(wg)
do worker(wg)
wg.wait()                    // 第三次 done 时返回
wg.stop()
```

等待组线上的每条消息都是打上 `"sync"`——包名——标签的元组，所以
组的流量永远不会撞上应用自己的消息。

目标：`["c", "wasm"]`。参考：
[`docs/zh-CN/stdlib/sync.md`](stdlib/sync.md) · 示例：
`examples/sync_demo`。

## time 包

时钟：`time.now()` 读操作系统的墙钟(UTC 纪元毫秒的 `Time`)，
`time.mono()` 读单调时钟(纳秒——流逝测量的仪器)，日历字段、格
式化和差距都是读数之上的纯 Emo,golden 能钉住的地方逐字节相同。
定时家族说秒，和 `net` 的超时一样：`time.sleep(0.25)` 泊车进程;
`time.after(0.5) -> { ... }` 把块跑一次、自己的进程;`time.tick(3)
-> { ... }` 是调用进程的心跳——每三秒、永远，块自己的 `halt()` 是停
止。

```emo
import "time"

const t = time.now()
println(t.format_iso())                  // 2026-11-13T08:30:15.123Z
println(t.format("Www, DD Mmm YYYY"))    // Fri, 13 Nov 2026
println(t.format_http())                 // Fri, 13 Nov 2026 08:30:15 GMT
println(t.weekday())                     // 5 —— 星期五

const later = time.of(year: 2026, month: 11, day: 15, hour: 8, minute: 30, second: 15, ms: 123)
println(time.days_between(t, later))     // 2
println(time.hours_between(t, later))    // 48

const start = time.mono()
time.sleep(0.25)
println(time.mono() > start)             // true
```

格式化是严格的记号排版，不是 Go 的参考时间——九个记号
(`YYYY MM DD hh mm ss mmm Mmm Www`)，其余是字面量，没拼成完整记号
的记号字母抛出并点名字节——日历永远是 UTC，所以排版的输出能进
golden。区间截断到整毫秒(诚实的下限)，其余的拒绝：负的或非有限
的区间、越过 1e9 秒上限的区间，抛出。

目标：`["c", "wasm"]`——时钟半在
wasm 上经由两个宿主导入运行，定时半在那里于调用处抛出(wasm 驱动
在一次宿主调用内同步跑完);`riscv64` 不声明。参考：
[`docs/zh-CN/stdlib/time.md`](stdlib/time.md) · 示例：
`examples/time_demo`。

## sql 包

SQL parser:SQL 文本进，抽象语法树出。纯 Emo 实现，只依赖共享
运行时——解析出的树按语法节点一类一个 struct (`Select`/`CreateTable`/`Insert`/`Update`/`Delete` 语句、`Expr`
表达式、`TableRef` 表引用)，每个节点都回答 `to_string()`，给出
规范的 SQL 渲染。

```emo
def parse(text String) (R, Stmt)
def split(text String) (R, Array[String])
```

`SELECT` 全链路——带 DISTINCT 的选择列表、带 `ON`/`USING` 的连接、
`WHERE`、`GROUP BY`、`HAVING`、`ORDER BY`、`LIMIT`、`OFFSET`——
之下是完整的表达式语法：字面量、参数(`?`、`?NNN`)、带限定的列名、
函数调用、`CAST`、`CASE`、`EXISTS`、子查询，以及按标准优先级排列的
运算符体系。`SELECT` 旁还解析并规范渲染 `CREATE TABLE`(v0 类型、
`NOT NULL`、`PRIMARY KEY`)、多行 `INSERT ... VALUES`、
`UPDATE ... SET ... [WHERE]`、`DELETE FROM ... [WHERE]` 与
`BEGIN`/`COMMIT`/`ROLLBACK`，以及 `CREATE TABLE` 的
`STORE = COLUMN` 存储尾巴;`split` 在词法器自己的分号处切分多语句
字符串。格式错误的输入返回值 `(R.error, reason)`，reason 准确说明发生了什么、在哪个
字节偏移;不 raise、没有错误码、没有 nil。

```emo
import "sql"

const (R.ok, stmt) = sql.parse("SELECT * FROM users WHERE id = ?1")
println(stmt.to_string())   // SELECT * FROM users WHERE id = ?1
```

目标：`["c", "wasm"]`。参考：
[`docs/zh-CN/stdlib/sql.md`](stdlib/sql.md) · 示例：`examples/sql_demo`、
`examples/sql_edge`。

## postgres 包

PostgreSQL 客户端：对 libpq——PostgreSQL 自家 C 库——的直接风格
绑定。`Conn` 是一条服务器连接;语句经 `PQexecParams` 执行，
`$1` 风格的占位符以 `Param` 传值，查询答出按 `(row, column)`
读取、带类型校验的 `Rows`。调用经 `foreign def` 落到包自带的
C shim,libpq 由清单的 `pkg_config` 字段解析——pkg-config 同时
供给 shim 的头文件路径和链接用的 `-lpq`。预期失败是值，走
`net` 的形状：服务器宕机、数据撞上的约束冲突，都以
`(R.error, reason)` 作答，携带服务端消息和 SQLSTATE。

```emo
def connect(options ConnOptions) (R, Conn)
def connect_info(info String) (R, Conn)
def options() ConnOptions
def text(v String) Param
def i64(v Int64) Param
def f64(v Float64) Param
def bool(v Bool) Param
def none() Param

struct Conn {
  def exec(sql String, params Array[Param]) (R, Int64)
  def query(sql String, params Array[Param]) (R, Rows)
  def close() Void
}

struct Rows {
  def count() Int64
  def columns() Int64
  def name(c Int64) String
  def index_of(wanted String) Int64
  def text(r Int64, c Int64) String
  def i64(r Int64, c Int64) Int64
  def f64(r Int64, c Int64) Float64
  def bool(r Int64, c Int64) Bool
  def is_null(r Int64, c Int64) Bool
  def finish() Void
}
```

```emo
const (R.ok, rows) = conn.query(
  "select id, name from users where age > $1", [postgres.i64(30)])
var r = 0
while r < rows.count() {
  println("row ${rows.i64(r, 0)}: ${rows.text(r, 1)}")
  r = r + 1
}
rows.finish()
```

目标：`["c"]`——调用是 foreign def，解释器拒绝(E3009)，构建期
libpq 还须经 pkg-config 解析得到。参考：
[`docs/zh-CN/stdlib/postgres.md`](stdlib/postgres.md) · 示例：
`examples/postgres_demo`。

## sqlite3 包

数据库包：对 SQLite 预备语句(prepared statement)API 的直接风格
绑定。`Database` 是一个打开的连接;`Statement` 是一条编译好的
SQL，逐行步进、按类型读取列。它是标准库第一个原生绑定包：调用经
`foreign def` 落到包自带的 C shim，系统 sqlite3 库由清单的 `link`
字段声明——消费方只需 `import`，无需 `--cclib`。

```emo
def open(path String) Database

struct Database {
  def exec(sql String) Void
  def prepare(sql String) Statement
  def last_insert_rowid() Int64
  def changes() Int64
  def close() Void
}

struct Statement {
  def bind_int(i Int64, v Int64) Void
  def bind_float(i Int64, v Float64) Void
  def bind_text(i Int64, v String) Void
  def bind_null(i Int64) Void
  def step() Bool
  def reset() Void
  def finalize() Void
  def column_count() Int64
  def column_name(i Int64) String
  def column_int(i Int64) Int64
  def column_float(i Int64) Float64
  def column_text(i Int64) String
  def column_is_null(i Int64) Bool
}
```

每个会失败的调用都抛出普通的 Emo 异常，消息指出操作并携带
SQLite 自己的错误文本;而行读到尽头是值(`step()` 回答
`false`)，不是失败。绑定下标从 1 起——它们命名 SQL 文本里的
`?NNN` 参数;列下标从 0 起。NULL 列读出为 `""`，用
`column_is_null` 区分两者。字符串过 C 边界时以 NUL 结尾，因此含
内嵌 NUL 的 String 会在边界处截断;blob 要等 `Bytes` 能过 FFI
之后再说。

目标：`["c"]`——这些调用是 foreign def，解释器拒绝执行(E3009)，
所以 `emo run` 跑不了用到这个包的程序;请用 `emo build -t c` 构建。参
考：[`docs/zh-CN/stdlib/sqlite3.md`](stdlib/sqlite3.md) · 示例：
`examples/sqlite3_demo`。

## term 包

stdin 上的终端输入：按行读取、raw mode、解码后的按键事件，以及终端
尺寸。它是标准库里另一个原生绑定包——调用是 `foreign def`，绑定到
包自带的一小段 C shim——使用它只需普通 `import`。

```emo
def is_tty() Bool
def size() (R, (Int64, Int64))
def read_line() (R, String)
def enable_raw() (R, Int64)
def restore() (R, Int64)
def read_key() (R, (Key, Int64))
```

`read_line` 保留行终止符，和 `bufio` 一样，所以空行与输入结束是两个
不同的答案。`enable_raw` 关掉行规程、回显与键盘信号;`restore` 恢复
保存的设置，进程的退出路径也会恢复。`read_key` 回答一个 `Key` 成员
加一段 code——`Key.char` 是 Unicode 标量值，`Key.ctrl` 是 `0`–`26`——
并解码方向键、Home/End、Insert/Delete、Page Up/Page Down、F1–F12、
Shift-Tab 与 Alt+按键背后的序列。raw mode 下 Ctrl-C 是按键事件，不是
信号。

目标：`["c"]`——这些调用是 foreign def，解释器拒绝执行(E3009)，
所以 `emo run` 跑不了用到这个包的程序;请用 `emo build -t c` 构建。参
考：[`docs/zh-CN/stdlib/term.md`](stdlib/term.md) · 示例：
`examples/term_demo`。

## wayland 包

纯 Emo 的 Wayland 客户端协议，骑在 `net` 的 Unix 套接字上：线格式
编解码器、接口表(核心、`wl_shm`、`xdg-shell`，opcode 写在调用点)、
状态机——handshake、"先 configure 后 commit"的纪律——都是包自己的。
一条连接、一根套接字、直接风格;fd 参数走带外队列，在流内不占字。
Emo 程序落在真实 compositor(headless sway,smoke 腿)上的第一帧，
走的就是这个包。

Targets: `c`。
参考：[docs/zh-CN/stdlib/wayland.md](stdlib/wayland.md) · 示例：
`examples/wayland_wire`、`examples/wayland_handshake`、
`examples/wayland_paint`(smoke 腿：`devtools/wayland-smoke.sh`)。

## syscall 包

EmoOS 门的用户侧：机器裸 `ecall` 之上的带类型包装，也是用户程序看得见的唯一内核边界。这不是托管的 `os`——它应答 EmoOS 内核，并且只准入 `riscv64` 目标。ABI 契约(越界方式、门的校验、应答约定)在内核的 [`projects/emo-os/docs/syscalls.zh-CN.md`](../../projects/emo-os/docs/syscalls.zh-CN.md)。

```emo
syscall.write(buf, len)                 // (R, Int64)——字节送到控制台
syscall.win_new(640, 480)               // (R, Int64)——帧号 << 32 | grant id
syscall.present(grant, 0, 0, 640, 480)  // (R, Int64)——提交一帧
syscall.input_read()                    // Int64——一个打包的输入事件
```

可失败的门应答 `(R.ok, payload)` 或 `(R.error, reason)`;门的原因是 `outside the caller's memory`、`not writable`、`bad argument`、`the kernel is out of a resource`、`no such file` 与 `broken pipe`。缓冲是调用程序自己内存里的裸地址，门在读写之前检查。`read`、`input_read` 与 `sig_pending` 改答裸 `Int64`，`exit` 从不返回。

门覆盖控制台与进程半边(`exit`、`write`、`read`、`input_read`、`spawn`、`wait`、`exec`、`execve`)、文件系统(`file_write`、`file_read`、`file_list`、`list_dir`、`file_remove`)、信号(`kill`、`sig_action`、`sig_mask`、`sig_pending`)、时钟(`time`)，以及桌面协议的合成器表面——窗口缓冲、角色、工作空间、通知、剪贴板与帧脉冲。

目标：`["riscv64"]`。参考：[`docs/zh-CN/stdlib/syscall.md`](stdlib/syscall.md) · 示例：`projects/emo-desktop/fb/apps/files/`、`projects/emo-desktop/fb/winbuf/`。

## wasm 包

用 Emo 写的 WebAssembly 运行时——解码器、验证器、解释器，正如 wazero 是用 Go 写的运行时。验收线是官方 spec 套件，而且已经到达：每条二进制 `assert_malformed` 与 `assert_invalid` 都在正确的阶段被拒绝，供应商化运行语料的每条 `assert_return` 都逐位精确。它也说 `emo build --target wasm` 发射的 WasmGC 方言，并内建 `emo` 宿主，所以 `projects/emo-wasm` 跑得了编译器自己的工件。

```emo
wasm.load(data Bytes)                     // (R, Int64)——模块句柄
wasm.instantiate(module, imports)         // (R, Int64)——宿主表骑在这里
wasm.call(inst, "fac", [wasm.i64(10)])    // (R, Array[(Int64, Int64)])
wasm.read_memory(inst, ptr, len)          // (R, Bytes)
```

一个 wasm 值骑运行时的 `(kind, bits)` 对——构造器(`i32`/`i64`/`f32`/`f64`)造一个，读取器(`as_i32` 等)读回来，编码在参考文档里一次写清。宿主表是 `(module, name, fn)` 三元组，其闭包伺候函数 import——实参进、一个值出——解析先于 register 命名空间与内建 `spectest` 宿主，并拒绝什么都没指认的条目(调用者的笔误，当场浮出，不被携带)。

目标：`["c"]`。参考：
[`docs/zh-CN/stdlib/wasm.md`](stdlib/wasm.md) · 示例：`examples/wasm_demo`。

## gc 包

GC 堆的分配器与收集器：首适配自由表与 mark-sweep 用纯 Emo 写，骑在解释器运行准入的对象模型门上([`docs/gc-heap.md`](gc-heap.md) 是设计笔记)。arena 属于宿主;刻块、带切分与合并的自由几何、追踪、sweep 属于这个包。一份源码服务三个应答相同门的宿主——解释器运行、`c` target、`riscv64` 金属——逐字节一致;其余 build target 在检查期整个家族拒绝(E4032)。

```emo
gc.arena(65536)      // 每轮一次:分配器从此刻画的 arena
gc.s_new(4)          // 四字段 struct;句柄就是槽 0 的地址
gc.collect()         // 从根标记,sweep 其余,应答收回的词数
gc.compact()         // 标记、滑动、重写引用,应答归还的尾词
```

堆词靠奇偶自描述：偶数词是标量(左移一位存储)，奇数词是引用，`0` 是 null。要被收集尊重的句柄放进根(`ref_new`);裸 `var` 里的句柄对收集器不可见，它指名的块死在下一次 `collect`。

目标：解释器运行、`c`、`riscv64`。参考：
[`docs/zh-CN/stdlib/gc.md`](stdlib/gc.md) · 示例：`examples/gc_demo`。

## lexer 包

把 Emo 源码切分成编译器自己的词法器所识别的 token，边界与拼写完全一致，并保留被丢弃的信息：每条普通注释（`Cmt`）、每个 token 前的换行数（`nl`）、token 的 1 基行号与字节列号，以及附着在 token 前的注释列表（`pre`）。指令（`// #name`、`// @name`）作为独立的 `directive` token 发出，参数跟在其后按普通 token 切分；字符串拆成 `str_open`、`chunk`、插值洞 `interp_open`/`interp_close` 与 `str_end`，不改动任何转义写法。非法输入返回 `(R.error, reason)`，`reason` 形如 `lexer: <line>:<col>: <message>`。

目标：`["c", "wasm"]`。参考：
[`docs/zh-CN/stdlib/lexer.md`](stdlib/lexer.md) · 示例：
`examples/lexer_demo`。
