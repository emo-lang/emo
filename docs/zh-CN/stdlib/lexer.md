# `lexer` 包

标准库的 Emo 源码词法器：切出编译器自己的词法器所识别的 token，边界和拼写完全一致，同时保留那个词法器丢掉的信息——每条注释、每个 token 前的换行数、每个 token 的行列位置。token 的 `text` 按源码原样拷贝：数字保留 `_` 分隔符，字符串片段保留转义写法，注释保留原词。

纯 Emo 实现、零依赖，因此在 `c` 和 `wasm` 目标上逐字节一致。它是 `emo-fmt` 背后的词法器，也适合任何需要无损读取 Emo 源码的工具。

## 引入包

```emo
import "lexer"
```

`import "lexer"` 需要在 manifest 的 `deps` 块里写上 `"lexer" = "0.1.0"`。

## 接口表面

```emo
struct Cmt { text String, nl Int64 }
struct Tok { kind String, text String, line Int64, col Int64, nl Int64, pre Array[Cmt] }

def tokenize(source String) (R, Array[Tok])
def describe(t Tok) String
def is_keyword(word String) Bool
```

`Cmt` 是一条普通注释：`text` 是完整的 `// ...` 文本（去掉末尾的空格和制表符），`nl` 是前一个 token 或注释到这条注释之间的换行数。

`Tok` 字段：

- `kind` —— token 类别（见下表）。
- `text` —— 该 token 对应的源码原文切片；`eof` 为 `""`。
- `line`、`col` —— token 起始位置的 1 基行号和字节列号。
- `nl` —— 上一个片段（token 或注释）到该 token 之间的换行数。
- `pre` —— 位于上一个 token 与该 token 之间的普通注释，按原顺序排列。

指令（`// #name` 或 `// @name`，包括 `@mod.macro` 这类带点名字）会作为 `directive` token 发出，而不是注释；它后面紧跟的可选 `(arguments)` 按普通 token 词法切分。不带 `(arguments)` 的指令，在其后的下一行之前不会再有其他 token。

## token 类别

| `kind` | 含义 |
|---|---|
| `ident` | 以小写字母或 `_` 开头的名字（`true` 和 `false` 也是 `ident`），包括以 `?` 结尾的谓词名 |
| `upper` | 以大写字母开头的类型名 |
| `kw` | 保留字（`def`、`const`、`var`、`class`、`struct`、`if`、`for`、`receive`、`import` 等） |
| `num` | 数字字面量：十进制、`0x`/`0X` 十六进制、`0b` 二进制、`0o`/`0O` 八进制、`_` 分隔符、带小数部分或指数的小数、`B` 字节字面量 |
| `char` | 字符字面量 `'x'`（一个 Unicode 标量或受支持的转义） |
| `op` | 运算符或括号；`text` 就是运算符本身 |
| `str_open`、`str_end` | `"..."` 或 `` `...` `` 字符串的首尾引号；`text` 是引号字符 |
| `chunk` | 字符串中位于引号或插值之间的字面文本，转义按原样保留 |
| `interp_open`、`interp_close` | 插值的 `${` 与对应的 `}`；插值洞内部的括号和字符串可以嵌套 |
| `directive` | 一行 `// #name` 或 `// @name`，截至名字末尾（不含参数） |
| `eof` | 成功时的最后一个 token；`pre` 携带末尾的注释 |

`describe` 按编译器的诊断风格描述一个 token（`` `const` ``、`` identifier `x` ``、`end of input`），`is_keyword` 判断一个单词是否为保留字。

## 示例

```emo
import "lexer"

case lexer.tokenize("// sum\nconst n = 1_000") {
  (R.ok, toks) then {
    println(toks[0].kind)                 // kw
    println(toks[0].line)                 // 2
    println(toks[0].pre[0].text)          // // sum
    println(toks[3].text)                 // 1_000
    println(toks[toks.length() - 1].kind) // eof
  }
  (R.error, why) then { println(why) }
}
```

## 错误

`tokenize` 像编译器的词法器一样拒绝不合规的源码，返回 `(R.error, reason)`，`reason` 的格式为 `lexer: <line>:<col>: <message>`，其中 `<line>:<col>` 是出错 token 的位置或未闭合字符串的起始位置：

- 未闭合的字符串、未闭合的插值、字符串内换行，以及不支持的转义序列（支持的转义是 `\n`、`\r`、`\t`、`\\`、`\'`、`\"`，以及反引号字符串里的 `` \` ``）；
- `_` 没有夹在两个字面量进制对应的数字之间、进制前缀后没有数字，或普通 Int64 字面量带 `L` 后缀；
- `<-` 两侧没有空白；
- 谓词的 `?` 后面紧跟标识符字符；
- 字符字面量含有多于一个字符、非法转义或非法 UTF-8；
- 插值之外的 `$`，或注释之外的裸 `@`、`#`；
- 格式错误的指令：`#`/`@` 后没有名字、不在独立一行、名字与 `(arguments)` 之间有空格、或指令尾部带多余文字。

词法失败是一个值，绝不抛出异常。
