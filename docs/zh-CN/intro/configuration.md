# 配置

Emo 就是自己的配置语言：配置文件是一个 Emo 表达式——字面量、数组、映射、带命名参数的调用、字符串插值、运算符和方法调用——加载它就是把这个表达式放在受限 profile 下求值。无需学习另一种格式或 schema 语言；JSON、YAML、TOML 仍是标准库读写的交换格式。

## profile 契约

- **保证终止。** 求值在步数预算下运行——`config.eval_source` 接收预算——每个表达式、数组元素、调用和运算符都计数。越过预算的文件返回 `config: step budget exceeded (N)`。
- **求值是密闭的。** profile 不打开文件、不读取环境、不访问网络：宿主显式读入文件文本，并构建一个只含显式输入声明的 `config.Env`。结果只取决于文本与这个环境。
- **无副作用。** 求值配置只产出数据——一棵 `config.Value` 树——别无其他。profile 里没有循环、函数定义、import 或副作用；配置文件是数据。
- **严格。** 未知名字、构造器、参数，重复的键，尾逗号以及畸形值都是错误，并带上源文件的行号与列号——不猜测，不静默修复。

## 架构：普通程序如何求值配置

这个 profile 是标准库能力，而不是工具链的内部秘密：[`config`](../stdlib/config.md) 包是跑在共享运行时之上的纯 Emo，因此 `import "config"` 会把同一份求值器编进每个目标——解释器、`c`、`wasm` 和 `riscv64`——不需要按目标另写解析器，也不需要二进制之外的任何东西。

宿主提供两样东西：

1. **源文本**——显式读取，例如用 `file.read`。
2. **Schema**——普通的 Emo 代码：每个可在配置里调用的名字对应一个 `config.Ctor` struct，再加上 `config.Env` 里的常量和符号。每个构造器通过 `config` 包提供的 `(R, ...)` 辅助函数校验 `config.Args`，并返回它构造出的类型化值。因为 schema 就是普通 Emo，类型检查器会像检查程序其余部分一样检查它；不存在第二种 schema 语言。配置文件在加载时按这些构造器校验，任何构造器错误都会补上该调用的行号与列号。

于是配置文件读起来就像它字面的意思：

```emo
// service.emo
const base = "web"
server(
  host: "127.0.0.1",
  port: 8000 + 80,
  name: "${base}-api",
  labels: { "tier": "edge" }
)
```

宿主用自己的 schema 求值它（`ServerCtor` 是一个 `config.Ctor`，`VServer` 是宿主为自己的 `Server` struct 写的 `config.Value` 包装——包装的形状见 [`docs/stdlib/config.md`](../stdlib/config.md)）：

```emo
import "config"
import "file"

def load(path String) (R, Server) {
  const env = config.env().with_ctor("server", ServerCtor.new())
  case file.read(path) {
    (R.error, why) then { return (R.error, why) }
    (R.ok, text) then {
      case config.eval_source(text, env, config.default_budget) {
        (R.error, why) then { return (R.error, why) }
        (R.ok, v) then {
          if v.is(VServer) {
            return (R.ok, v.server())
          }
          return (R.error, "config: the file must evaluate to server(...)")
        }
      }
    }
  }
  return (R.error, "unreachable")
}
```

profile 承载的值有 `Bool`、`Int64`、`Float64`、`String`、`Symbol`（宿主绑定的裸标识符）、`Array` 和 `Map`；宿主值就是实现 `config.Value` 的普通 struct，带类型的访问器定义在该 struct 上。完整表面——字面量与运算符形式、方法集合、`Args` 辅助函数、位置格式和预算——见 [`docs/stdlib/config.md`](../stdlib/config.md)。

## profile 与工具链

编译器自己的受限 runner（`src/emo_eval`）用于求值 `package.emo` manifest 与编译期宏体。它们在任何程序存在之前就在工具链内部运行，所以留在工具链内部；`config` 包把同一套契约——密闭、有预算、只产出数据——带给了运行中的程序，并随二进制携带。两边遵循同样的规则；profile 产出的值是普通 Emo 数据，因此交换格式仍是导出品。
