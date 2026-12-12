# `hex` 包

标准库的 hex 编解码器：字节进，每字节两个小写字符出，再原样返回。
纯 Emo 写在共享运行时之上，所以每个目标回答相同的字节。

## 使用包

```emo
import "hex"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "hex"` 需要在 manifest 的 `deps` 块里钉上 `"hex" = "0.1.0"`。

## 接口

```emo
def encode(data Bytes) String
def decode(text String) (R, Bytes)
```

`encode` 每字节回答两个小写字符，无前缀、无分隔符——与
`Bytes.to_hex()` 渲染的、`crypto.hex_encode` 回答的是同一形式。
`decode` 回答文本所指的精确字节，失败时以值的形式返回。

## 严格性

解码器只接受编码器能产出的东西，外加它们的大写形态——偶数个字符、
每个都是十六进制数字、大小写都收。其余以 `(R.error, reason)` 返回：

- 奇数个字符是 `(R.error, "hex: odd length 3")`；
- 数字之外的字符是
  `(R.error, "hex: expects a hex digit at byte 1")`，偏移指向第一个
  出错的字符。

不容忍空白，不接受 `0x` 前缀，不接受分隔符：带装饰的字符串由调用方
先清理再解码。每次拒绝都是普通的值，绝不是崩溃；没有错误码，
没有 nil。

## 与其他出口的关系

`Bytes.to_hex()` 在语言本身里渲染同样的文本，`crypto.hex_encode`
回答同样的字节——这个包给这一形式一个自己的名字，给讲 hex、又不想
拉进密码学世界、也不想对不属于自己的缓冲区调方法的程序。这一对只有
本包齐备：`to_hex` 只管渲染，`hex.decode` 负责读回。

## 测试向量

golden(`examples/hex_demo`)骑 RFC 4648 第 10 节的字符串编码再解码、
一个小端字的四个字节、数字的两种大小写，外加多字节 UTF-8 载荷，在
解释器、ocaml、c、typescript、wasm、beam 上逐字节一致。
