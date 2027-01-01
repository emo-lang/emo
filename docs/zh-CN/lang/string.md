# String

`String` 是 UTF-8 文本：一段按字符读的字节序列;`Char` 是它的一个字符——一个 Unicode 码点，不是一个字节。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `"text"` | `String` | 字面量;`\"`、`\\`、`\n`、`\t` 是它的转义 |
| `` `"text"` `` | `String` | 反引号字面量:双引号直接写，`${}` 插值 |
| `"${expr}"` | `String` | 插值：把值拼进文本 |
| `'a'`、`'世'` | `Char` | 一个字符——一个 Unicode 码点 |
| `s.length()` | `Int64` | 字节数 |
| `s.chars()` | `Array[Char]` | 各个字符，一个码点一个 |
| `s.substring(start, length)` | `String` | 从 `start` 起 `length` 个字节 |
| `s.split(sep)` | `Array[String]` | 分隔符之间的各段 |
| `s.trim()` | `String` | 两端的 ASCII 空白去掉 |
| `s.lower()`、`s.upper()` | `String` | 折叠 ASCII 字母;其余字节原样保留 |
| `s.index_of(needle)` | `Int64` | `needle` 首次出现的字节下标，没有则 `-1` |
| `s.starts_with?(prefix)` | `Bool` | 文本是否以 `prefix` 开头 |
| `s.ends_with?(suffix)` | `Bool` | 文本是否以 `suffix` 结尾 |
| `s.contains?(str)` | `Bool` | `str` 是否出现在文本里 |
| `s.replace(needle, replacement)` | `String` | 每处出现都替换，从左往右扫 |
| `s.to_int64()` | `Int64` | 解析整段文本 |
| `s.to_float64()` | `Float64` | 把文本解析为十进制浮点字面量 |
| `s.to_bytes()` | `Bytes` | UTF-8 字节，装进可编辑的缓冲区 |
| `c.to_int64()` | `Int64` | 字符的码点 |
| `c.to_string()` | `String` | 字符作为文本 |
| `s + t` | `String` | 两个字符串相接 |
| `s == t`、`s < t` | `Bool` | 按内容判等;按字节排序 |

没有索引——`s[0]` 编译不过——因为字节走 `to_bytes()` 这道门，字符走 `chars()` 这道门。

## 字面量

```emo run id=string-literal
const greeting = "hello, world"
println(greeting)
println("")
println("quote\"inside\"")
println("back\\slash")
println("a\nb")
```

```output
hello, world

quote"inside"
back\slash
a
b
```

## 插值

`"${}"` 把值的文本拼进字符串，里面可以是一个表达式：

```emo run id=string-interpolation
const name = "ada"
const n = 2
println("hello, ${name}")
println("${n} + ${n} = ${n + n}")
```

```output
hello, ada
2 + 2 = 4
```

## 反引号字面量

反引号字符串里的双引号直接写，转义集多一个 `` \` ``；`${}` 插值和双引号字符串相同：

```emo run id=string-backtick-literal
const bar = 2
println(`"foo": ${bar}`)
println(`say "hi"`)
println(`tick \` and more`)
```

```output
"foo": 2
say "hi"
tick ` and more
```

## 长度按字节计

String 的 `length()` 是字节数，`chars()` 走码点——所以一个多字节字符是一个字符、几个字节：

```emo run id=string-bytes-vs-chars
const word = "héllo"
println(word.length())
println(word.chars().length())
const letters = "你好".chars()
println(letters[0])
println(letters[1])
```

```output
6
5
你
好
```

## substring 按字节切

`substring` 返回 `start` 到 `start + length` 之间的字节;长度为零返回空串：

```emo run id=string-substring
const word = "héllo"
println(word.substring(0, 1))
println(word.substring(1, 2))
println(word.substring(3, 2))
```

```output
h
é
ll
```

切口按字节算，切进多字节字符中间会得到该字符的原始字节——半个字符，不合法的 UTF-8，不报错。切口要跟着字符走时，遍历 `chars()`，按码点取。越界在运行时被拒绝。

## 查找与替换

`index_of` 返回 needle 首次出现的字节下标，没有则 `-1`;`split` 返回分隔符之间的各段;`replace` 从左往右扫，替换每一处出现——扫过的地方不再回头，放下的片段互不重叠。`starts_with?`、`ends_with?`、`contains?` 是按字节判断的谓词：分别判断前缀、后缀和任意位置的子串。空前缀、空后缀或空 `str` 恒匹配：

```emo run id=string-find
const csv = "name,city"
println(csv.split(",").length())
println(csv.index_of("city"))
println(csv.index_of("nope"))
println(csv.starts_with?("name"))
println(csv.ends_with?("city"))
println(csv.contains?("city"))
println(csv.contains?("nope"))
println(csv.replace(",", ";"))
println("aaa".replace("aa", "x"))
```

```output
2
5
-1
true
true
true
false
name;city
xa
```

分隔符一次也没出现的字符串是一段。

## 修整文本

`trim` 去掉两端的 ASCII 空白;`lower` 和 `upper` 折叠 ASCII 字母——其余字节原样保留：

```emo run id=string-shape
println("  hi  ".trim())
println("Hello".lower())
println("Hello".upper())
println("ÉCLAIR".lower())
```

```output
hi
hello
HELLO
Éclair
```

## 数字与字节

`to_int64` 解析整段文本——可选的正负号加十进制数字，旁边不能有别的东西——其余在运行时被拒绝：

```emo run id=string-convert
const n = "42".to_int64()
println(n + 1)
println("-42".to_int64())
println("007".to_int64())
println("世".to_bytes().length())
println("世".to_string())
```

```output
43
-42
7
3
世
```

`to_float64` 把整段文本解析为一个十进制浮点字面量：可选的前导负号 `-`、至少一位整数数字、可选的小数点 `.` 与小数数字、可选的 `e` 或 `E` 指数（指数符号可选）。结果必须有限——溢出成无穷大也按错误拒绝，不会返回一个值：

```emo run id=string-float
println("3.14".to_float64())
println("-0.5".to_float64())
println("1.25e2".to_float64())
println("42".to_float64())
```

```output
3.14
-0.5
125.0
42.0
```

`to_bytes` 把 UTF-8 字节交给一个 `Bytes` 缓冲区，可以就地编辑——`hex.encode` 吃的就是它，也是逐字节读一个字符串的方式。

## 一个字符

Char 字面量是一个码点。`to_int64` 把它作为数字返回，`to_string` 把它作为文本交回，`==` 比较两个字符，`case` 对着字符字面量匹配：

```emo run id=char-code-point
const c = '世'
println(c)
println(c.to_int64())
println(c.to_string())
println(c == '世')
println(c == '字')
const grade = 'b'
case grade {
  'a' then { println("got a") }
  'b' then { println("got b") }
}
```

```output
世
19990
世
true
false
got b
```

`+` 拒绝裸 Char——它只接受两个数字或两个字符串——所以字符要经过 `to_string()` 或插值才进得了文本：

```emo run id=char-into-text
const c = 'a'
println(c.to_string() + "bc")
println("${c}bc")
```

```output
abc
abc
```

## 相等与排序

`==` 比较字节，排序（`<` 及同族）逐字节比较——ASCII 字母排在比它们大的字节之下：

```emo run id=string-equal
println("abc" == "abc")
println("abc" == "abd")
println("Z" < "a")
println("abc" < "abd")
```

```output
true
false
true
true
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `s[0]` | `` String does not support indexing ``（E4004） | 检查时 |
| `s + 1` | `` operator expects two values of the same fixed-width type, got String and Int64 ``（E4004） | 检查时 |
| `"a" + 'b'` | `` operator expects two numbers or two strings, got String and Char ``（E4004） | 检查时 |
| `'a' < 'b'` | `` operator expects two strings or two numbers, got Char and Char ``（E4004） | 检查时 |
| `"abc".substring(1, 3)` | `` substring (1, 3) is out of bounds for a length-3 String ``（E3004） | 运行时 |
| `"x".to_int64()` | `` cannot parse `x` as an Int64 ``（E3007） | 运行时 |
| `"x".to_float64()` | `` cannot parse `x` as a Float64 ``（E3007） | 运行时 |
| `s.split("")` | `` the separator must not be empty ``（E3007） | 运行时 |
| `s.replace("", "x")` | `` the needle must not be empty ``（E3007） | 运行时 |

## 参见

- `emo man Bytes`——`to_bytes()` 交给你的缓冲区
- `emo man Array`——`chars()` 与 `split()` 返回什么
- `emo man Map`——键为字符串或字符的 map
