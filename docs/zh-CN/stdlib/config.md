# `config` 包

配置 profile：配置文件是一个 Emo 形态的表达式，在密闭、带步数预算的条件下求值为数据。引擎是跑在共享运行时之上的纯 Emo，因此每个托管目标都携带同一份实现，逐字节给出相同答案。

## 使用该包

```emo
import "config"
```

标准库随编译器发布，但包像其他包一样带版本：`import "config"` 需要在 manifest 的 `deps` 块里写 `"config" = "0.1.0"`。

## profile

一份配置源是一个表达式，前面可选地有 `const name = value` 绑定，最后是结果表达式。它的表面是 Emo 的严格子集：

- 字面量：`Int64`、`Float64`、`Bool`、`String`（Emo 转义与 `${}` 插值）、数组 `[a, b]`、以字符串为键的映射 `{ "key": value }`；
- 标识符：解析到宿主 `Env` 里的常量与符号；
- 构造器调用 `name(位置参数, key: value)`：名字解析到宿主的 `Ctor` 实现（命名参数是按名键控的数据，可任意顺序书写；位置参数在前）；
- 运算符 `+ - * / % < <= > >= == != && || !` 与 `(` `)`；
- `String`（`length`、`upper`、`lower`、`trim`、`split`、`starts_with`、`index_of`、`replace`）、`Array`（`length`、`append`、`join`）和 `Map`（`length`、`has`、`get`、`keys`、`values`）上的方法调用；
- `//` 注释。

profile 里没有循环、函数定义、import 和副作用：配置文件是数据。`eval_source` 接收一个预算，每个表达式、元素、调用和运算符都计数；越过预算返回 `(R.error, "config: step budget exceeded (N)")`。未知名字、构造器、参数，重复的键，尾逗号，畸形数字和字符串都是带行号列号的错误——不猜测，不修复。

profile 自己不打开文件、不读环境：宿主显式读取文本（`file.read`），交给 `eval_source`，并通过 `Env` 提供所有输入。因此求值是密闭的——结果只取决于源文本和宿主显式给的绑定。

## 值

`config.Value` 是覆盖各种值种类的接口：

```emo
enum Kind { k_bool, k_int, k_float, k_string, k_symbol, k_array, k_map, k_host }

interface Value {
  def kind() Kind
  def show() String
}
```

`VBool`、`VInt`、`VFloat`、`VString`、`VSymbol`、`VArray`、`VMap` 承载 profile 自己的数据；`VArray.items()` 是 `Array[Value]`，`VMap.entries()` 是按源顺序排列的 `Array[(String, Value)]`。构造辅助函数负责造它们：`config.bool`、`config.int`、`config.float64`、`config.string`、`config.symbol`、`config.array`、`config.map`。

宿主值就是实现 `Value` 的普通类：`kind()` 回答 `config.Kind.k_host`，`show()` 为诊断渲染文本；带类型的访问器直接定义在该类上。用 `is` 收窄类型前先把值绑定到名字：

```emo
class VService {
  def init(s Service) { self.s = s }
  def kind() config.Kind { return config.Kind.k_host }
  def show() String { return "service(${self.s.name()})" }
  def service() Service { return self.s }
}

const item = items[i]
if item.is(VService) {
  println(item.service().name())
}
```

## Schema

schema 就是普通 Emo 代码：每个可在配置里调用的名字一个类，实现

```emo
interface Ctor {
  def call(args Args) (R, Value)
}
```

以及一个把名字绑定到构造器和常量的 `Env`：

```emo
def env() config.Env
def Env.with_ctor(name String, c Ctor) Env
def Env.with_const(name String, v Value) Env
def Env.with_symbol(name String) Env
def Env.with_symbols(names Array[String]) Env
```

配置源里的裸标识符解析为 `Env` 的常量或符号（`skip`、`monday` 等）；调用名字则解析到对应 `Ctor`。未知名字是错误，所以哪些符号可用完全由宿主决定。`with_const` 与 `with_ctor` 拒绝重复名字。

`Args` 给构造器提供带类型、可返回错误的访问器，于是校验就是一串普通的 `(R, ...)` 检查：

```emo
def has(name String) Bool
def find_named(name String) (R, Arg)      // Arg 带 name、value、position
def value(name String) (R, Value)
def string(name String) (R, String)       // 还有 int64、float64、bool、symbol、array
def string_or(name String, fallback String) (R, String)
def int64_or(name String, fallback Int64) (R, Int64)
def bool_or(name String, fallback Bool) (R, Bool)
def symbol_or(name String, fallback String) (R, String)
def at_value(index Int64) (R, Value)      // 位置参数；还有 at_string、at_int64、at_symbol
def positional_count() Int64
def named_count() Int64
def only_named(allowed Array[String]) (R, Int64)    // 拒绝位置参数与未知名字
def only_positional(expected Int64) (R, Int64)
```

构造器返回的 `(R.error, reason)` 会被求值器加上调用的行号与列号：
`config: line 3, column 5: job: missing argument name`。

因为 schema 就是普通 Emo，编译器的类型检查器像检查程序其余部分一样检查它——不存在第二种 schema 语言。配置文件在加载时按这些构造器校验。

## 求值

```emo
def parse(source String) (R, Program)
def eval(program Program, environment Env, budget Int64) (R, Value)
def eval_source(source String, environment Env, budget Int64) (R, Value)
const default_budget = 100000
```

`parse` 回答可复用的语法树，`eval` 对某个 `Env` 运行它，`eval_source` 一次完成解析与求值。负预算会 raise `Exception`（契约违反）。

```emo
import "config"
import "file"

const (R.ok, source) = file.read("service.emo")
case config.eval_source(source, env(), config.default_budget) {
  (R.ok, v) then {
    if v.is(VService) {
      println(v.service().name())
    }
  }
  (R.error, why) then { println(why) }
}
```

## 目标

`["ocaml", "c", "typescript", "wasm", "beam"]`——纯 Emo，因此每个托管目标答案一致。指南：[`docs/zh-CN/intro/configuration.md`](../intro/configuration.md) · 示例：`examples/config_demo`。编译器自己的受限 runner（`src/emo_eval`，用于 `package.emo` manifest 与编译期宏）遵循同样的原则，但运行在工具链内部、在任何程序存在之前。
