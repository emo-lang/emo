# Bytes

`Bytes` 是定长的字节缓冲：按一个长度分配，逐字节读写，或按小端整数读写。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `Bytes.new(n)` | `Bytes` | `n` 个字节，全为零 |
| `buf.length()` | `Int64` | 字节个数 |
| `buf.get(i)` | `Int64` | `i` 处的字节，0 到 255 |
| `buf.set(i, v)` | `Int64` | 把 `v`（0 到 255）写入第 `i` 个字节，返回 `v` |
| `buf.get_u16_le(i)`、`buf.get_u32_le(i)`、`buf.get_u64_le(i)` | `Int64` | 从第 `i` 个字节起的无符号小端整数 |
| `buf.set_u16_le(i, v)`、`buf.set_u32_le(i, v)`、`buf.set_u64_le(i, v)` | `Int64` | 按小端写入 `v`，返回写入的值 |
| `buf.to_string()` | `String` | 这些字节原样组成的 `String` |
| `buf.to_hex()` | `String` | 这些字节的小写十六进制，每字节两个字符 |
| `"text".to_bytes()` | `Bytes` | 字符串的 UTF-8 字节，作为可编辑的缓冲 |

长度从不改变：`set` 替换字节，从不增长缓冲。`==` 按内容比较，别名共享这个缓冲。

## 写入字节

```emo run id=bytes-write
const buf = Bytes.new(2)
println(buf.length())
println(buf.get(0))
println(buf.set(0, 72))
buf.set(1, 105)
println(buf.get(0) + buf.get(1))
println(buf.to_string())
```

```output
2
0
72
177
"Hi"
```

`Bytes.new` 以零填充，所以新字节读出来是 0——而比内容更长的缓冲会把这些零一起带进 `to_string`，所以按它要装的东西定长度。72 与 105 是 `H` 与 `i` 的编码，`to_string` 把它们作为文本返回。

## 小端整数

多字节访问器从某个字节偏移起读写一个无符号整数，最低有效字节在前：

```emo run id=bytes-little-endian
const num = Bytes.new(4)
println(num.set_u32_le(0, 1094861636))
println(num.get_u16_le(0))
println(num.get_u16_le(2))
println(num.get_u32_le(0))
```

```output
1094861636
17220
16706
1094861636
```

一次 32 位写入就是两次 16 位读取：1094861636 是 0x41424344，读回来是 0x4244 与 0x4142。

## 从字符串来

`to_bytes` 把字符串自己的 UTF-8 字节交给一个缓冲——原始字节，这也是 String 的 `length()` 按字节计数的原因：

```emo run id=bytes-from-string
const raw = "emo".to_bytes()
println(raw.length())
raw.set(0, 69)
println(raw.to_string())
println("世".length())
println("世".to_bytes().length())
```

```output
3
"Emo"
3
3
```

## 十六进制

`to_hex` 把缓冲渲染成小写十六进制，每字节两个字符，不带 `0x` 前缀——与 `hex.encode` 返回的形式相同：

```emo run id=bytes-hex
const buf = "Hi".to_bytes()
println(buf.to_hex())

const raw = Bytes.new(3)
raw.set(0, 0)
raw.set(1, 10)
raw.set(2, 255)
println(raw.to_hex())
```

```output
"4869"
"000aff"
```

空缓冲返回空 `String`。

## 相等与别名

```emo run id=bytes-equal
println("ab".to_bytes() == "ab".to_bytes())
const a = Bytes.new(1)
const b = Bytes.new(1)
b.set(0, 7)
println(a == b)
const same = a
same.set(0, 7)
println(a.get(0))
println(a == b)
```

```output
true
false
7
true
```

`println` 把缓冲渲染成 `Bytes[n]`，只有长度；`to_string()` 才是看内容的办法。

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `buf.get("0")` | `` `get` expects an Int64 index ``（E4004） | 检查时 |
| `buf.append(1)` | `` NoMethodError: `Bytes` has no method `append` ``（E4001） | 检查时 |
| `Bytes.new(-1)` | `` `Bytes.new` needs a non-negative length, got -1 ``（E3004） | 运行时 |
| 对两个字节 `buf.get(2)` | `` index 2 is out of bounds for a length-2 Bytes ``（E3004） | 运行时 |
| `buf.set(0, 256)` | `` byte value 256 is out of range for a byte (0-255) ``（E3004） | 运行时 |
| 对三个字节 `buf.get_u32_le(0)` | `` index 0 is out of bounds for a get_u32_le read on a length-3 Bytes ``（E3004） | 运行时 |

范围检查是运行时错误：从别处读来的值，只有到运行时才知道。

## 参见

- `emo man Atomic`——`Atomic[Bytes]`，容纳缓冲的单元格
- `docs/intro/syntax.md` 的「可变性」一节
