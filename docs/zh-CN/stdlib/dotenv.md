# `dotenv` 包

标准库的 `.env` 读取器与进程环境加载器：严格解析 `KEY=VALUE` 文本，
分层加载多个文件，并写入调用进程的环境变量。数据导致的失败是值——
格式错误、文件不可读、找不到环境文件链都回答 `(R.error, reason)`，
指明行列或文件——绝不猜测。

加载时进程环境优先：进程已经带有的变量在普通加载里保持不变，除非
调用方显式使用 `overload`。值是字面量，不做 `${VAR}` 展开。

## 使用包

```emo
import "dotenv"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import
"dotenv"` 需要在 manifest 的 `deps` 块里钉上 `"dotenv" = "0.1.0"`。
本包声明 `ocaml` 与 `c` 两个目标——宿主拥有可写的进程环境。解释器
同样可以运行；构建到其他目标时，包在解析阶段就被拒绝。

## 接口

```emo
def parse(text String) (R, Map[String, String])
def read(path String) (R, Map[String, String])

def load(path String) (R, Int64)
def overload(path String) (R, Int64)
def load_files(paths Array[String]) (R, Int64)
def overload_files(paths Array[String]) (R, Int64)
def load_env(environment String) (R, Int64)
```

`parse` 把一段文本变成按插入顺序排列的 `Map[String, String]`，不碰
进程环境。`read` 读取文件并解析，同样不碰进程环境；解析错误会在行列
之前带上文件名。

四个文件加载函数通过运行时的 `setenv` 写入变量：

- `load(path)` 与 `load_files(paths)` 保留进程已经带有的变量；列表中
  靠后的文件覆盖靠前的文件。
- `overload(path)` 与 `overload_files(paths)` 写入每个解析出的变量，
  同时替换靠前的文件和进程环境；靠后的文件仍然覆盖靠前的文件。
- `load_env(environment)` 只加载 `.env.<environment>`（见下文）；进程
  环境仍然优先。

每个加载函数回答实际写入进程环境的变量个数：`load` 只数新设置的变量，
`overload` 数合并后的文件集合里的每个变量。所有加载函数都先读完、解析
完全部文件再设置任何变量，所以后面某个文件格式错误时，进程环境保持
不变。

```emo
const (R.ok, loaded) = dotenv.load_env("staging")
println("loaded ${loaded} variables")
```

## 文件格式

每行一条赋值，可带小写 `export ` 前缀：

```text
# service settings

export LISTEN="localhost:1988"
MODE=staging            # trailing comment
EMPTY=
```

- 键是 POSIX shell 名字：首字节为 ASCII 字母或 `_`，其后是 ASCII 字母、
  数字或 `_`。其他形式——`1BAD`、`FOO-BAR`、`FOO.BAR`——在出错字节处
  报错。
- 键、`=` 以及无引号值两端的水平空白（空格与制表符）被忽略；值内部的
  空白保留。
- 空行以及首个非空白字节为 `#` 的行被忽略。CRLF、LF 与单独的 CR 都能
  结束一行；开头的可选 UTF-8 BOM 会被跳过。
- `export` 后跟水平空白时是前缀；`export=1` 是键 `export`，`exportx=1`
  是键 `exportx`。
- 重复的键保留第一次出现的位置和最后一次的值。
- 文件没有提到的环境变量保持不变。

### 值

- **无引号**——直到行尾，末尾的水平空白去掉。`#` 在它是 `=` 之后值的
  第一个非空白字节时（`KEY= # note` 和 `KEY=#ff0000` 都是空值加注释）
  或紧跟水平空白时（`KEY=value # note`）开启注释；其他位置是字面字符
  （`URL=http://x/#frag` 与 `HASH=a#b` 保留各自的 `#`）。必须以 `#`
  开头的值请加引号：`COLOR="#ff0000"`。
- **单引号** `'...'`——字面文本。反斜杠和 `#` 原样保留；引号内的换行
  保留为 `\n`。单引号值中不能再出现单引号。
- **双引号** `"..."`——支持转义 `\n`、`\r`、`\t`、`\"` 和 `\\`；其他
  转义都是错误。引号内的换行保留为 `\n`。
- 引号值可以跨行；无论文件用哪种换行，引号值内的换行都统一为 `\n`。
  右引号之后只允许水平空白、可选的 `#` 注释和行尾。
- 值是字面字节：不做 `${VAR}` 或 `$VAR` 展开。值里出现 NUL 字节是错误。

## 具名环境

```emo
dotenv.load_env("staging")     // 只加载 .env.staging
dotenv.load_env("production")  // 只加载 .env.production
dotenv.load_env("local")       // 只加载 .env.local
```

`load_env(environment)` 是显式的单文件入口：`load_env("staging")` 只读
`.env.staging`，不隐式加载 `.env`、`.env.local` 或 `.env.staging.local`。
与 `load` 一样，进程环境优先于文件；文件不存在是错误。环境名非空，只能
包含 ASCII 字母、数字、`_` 和 `-`；其他名字（`../x`、`a.b`、空名字）
在读取任何文件之前就被拒绝。

需要叠加多个文件时，把路径显式列出来；靠后的路径覆盖靠前的路径：

```emo
dotenv.load_files([".env", ".env.local", ".env.staging"])
```

## 错误

- ``dotenv: line 2, column 5: expected '=' after `bad` ``——`parse` 的
  格式错误，带从一开始的行列（列按字节计）。
- ``dotenv: bad.env: line 2, column 5: expected '=' after `bad` ``——同样
  的错误来自 `read` 或加载函数，会指明文件。
- `dotenv: line 1, column 3: unterminated double-quoted value`——引号值
  未闭合（位置是开引号处）。
- ``dotenv: line 1, column 7: unknown escape sequence `\q` ``——反斜杠转义
  不在支持集合内。
- `dotenv: file: cannot read notes.env: No such file or directory`——文件
  无法读取；`load_env("production")` 对应路径是 `.env.production`。
- ``dotenv: invalid environment name `../x` ``——名字超出允许的字符集。

## 目标

`["ocaml", "c"]`——宿主拥有可写进程环境的两个目标。解释器同样可以运行
本包。构建到 `typescript`、`wasm`、`beam` 或 `browser` 时，依赖在解析
阶段就被拒绝。

## 金测

金测（`examples/dotenv_demo`）解析一段覆盖注释、`export`、引号、转义、
多行值、空值与重复键的 `.env` 文本；检查解析拒绝；在私有目录里写出
`.env`、`.env.local` 与 `.env.staging`，检查 `load_env` 只读
`.env.staging`、`load_files` 按显式列表加载且进程环境仍优先、`overload`
覆盖进程环境；检查文件错误；最后清理——解释器、`ocaml` 与 `c` 三路
逐字节一致。
