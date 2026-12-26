# `slog` 包

标准库的结构化日志器：每条记录一行，logfmt 或 JSON 两种格式，按最
低级别过滤。纯 Emo 写在共享运行时之上，所以包所声明的每个目标都
回答相同的字节。

日志器是一个 `Logger` 值——`new` 构造一个，`child` 在更长的名字下
派生一个——携带名字、最低级别和格式。日志器是普通的值：幕后没有
可配置的东西，没有需要清理的东西，包里没有任何全局状态。级别和
格式都是 enum，所以日志器由一个 `Level` 成员和一个 `Format` 成员
构造，其余交给检查器——没有可以误传的句柄，也没有可以越界的级别
数字。

## 使用包

```emo
import "slog"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "slog"` 需要在 manifest 的 `deps` 块里钉上 `"slog" = "0.1.0"`。本包声明全部五个宿主目标：`ocaml`、`c`、`typescript`、`wasm`、`beam`。

收口时立下的规则是：声明今天可用的目标，缺口合上时加宽。`Map`——也就是 attrs 的类型——在 step 52(2026-10-19)到达 wasm 与 beam 运行时，清单随之加宽;示例的 golden 在 wasm 与 beam 两份名单上逐字节一致。

## 接口

```emo
enum Level { debug, info, warn, error }
enum Format { logfmt, json }
enum AttrKind { text, i64, f64, bool }

def new(name String, min Level, format Format) Logger

class Logger {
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

`new` 取名字、最低级别和格式，每个方法都在它所关心的那个日志器上
调用。只带消息的级别方法写一条没有属性的记录;`_with` 形式是那次调
用的一切再加 `attrs`(与 `http.request` / `request_with` 同一配对——
一个类每个名字只持一个 def，所以两种形式各有一个名字)：

```emo
const log = slog.new("web", slog.Level.info, slog.Format.logfmt)
log.info_with("listening", { "addr": slog.text("127.0.0.1:8080"), "port": slog.i64(8080) })
log.debug("starting up")   // 低于最低级别：什么都不打印

const db = log.child("db")
db.warn_with("slow query", { "ms": slog.i64(412) })
```

级别有序，`debug < info < warn < error`：低于日志器最低级别的记录
什么都不打印;`enabled` 在调用者构建记录之前回答同一个问题。子日
志器把名字嵌在父名之下(`web` + `db` 得到 `web.db`)，并继承级别与
格式。

## 记录

记录写到 stdout，每条一次 `println`，不带时间戳：记录格式不拥有的
戳记，会让同一条记录在不同目标、在测试里打印得不一样，确定性的输
出比这更值钱。手上有时间的调用者(`time.now()` 会回答)，把它当
作普通属性传进来即可。

logfmt 格式：

```emo
level=info logger=web msg=listening addr=127.0.0.1:8080
level=warn logger=web msg="slow query" ms=412 table=users
```

json 格式把同一条记录渲染成一行一个对象：

```emo
{"level":"info","logger":"worker","msg":"job done","job":"resize","ms":38,"ok":true}
```

两种格式都先输出 `level`、`logger`、`msg`，再按 map 顺序输出
attrs。每个 attr 按它的种类渲染：json 把 `text` 值加引号(RFC 8259
转义)，把 `i64`、`f64`、`bool` 裸着写出;logfmt 在 `text` 值的每
个字节都能裸存活于行内时(无空格、控制字节、`"`、`=`、`\`)裸着输
出，否则带转义加引号，UTF-8 文本原样通过，数字和布尔则裸着输出。
`Float64` 渲染成 `float` 包的最短往返十进制文本(`float.to_text`)，
所以同一组位在每个目标上打印同一个结果。

attrs 是 `Map[String, Attr]`，构造器是唯一的拼写：`slog.text(v
String)`、`slog.i64(v Int64)`、`slog.f64(v Float64)`、
`slog.bool(v Bool)`。没有无类型的值可供猜测，所以在 JSON 记录里按
数字过滤的消费者读到的就是数字。

## 严格性

每次调用都先验证键，再过滤——坏键就是错误，哪怕这条记录本来也不
会打印。属性键只允许 ASCII 字母、数字、`_`、`.`、`-`，一个键在两
种格式里读起来才一致。每个拒绝都抛出普通的 Emo 异常，说清失败的
到底是什么;过滤是唯一的沉默。日志器本身不需要这样的检查：日志器
是一个 `Logger` 值，级别是一个 `Level` 成员，所以误传的句柄或越界
的级别根本写不出来。

## 错误

- `slog: logger name must not be empty` —— `new` 或 `child` 传入
  空名字;
- `slog: invalid attribute key "has space"` —— 键只允许 ASCII 字
  母、数字、`_`、`.`、`-`。

## 金测

金测(`examples/slog_demo`)覆盖两种格式、级别过滤、类型化 attrs
(`text`、`i64`、`f64`、`bool`)、无属性记录、子日志器、引号与转义
(引号、`=`、空值、UTF-8)以及 `enabled`——解释器、ocaml、c、
typescript、wasm、beam 六路逐字节一致。
