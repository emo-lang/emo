# `bytes` 包

标准库的内存流：字符串字节之上的 `Reader`，以及累积写入内容的
`Sink`。这一对让带缓冲的 IO 在身后空无一物时也能使用——也把
`bufio.Writer` 变成字符串构造器。

## 使用包

```emo
import "bytes"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "bytes"`
需要在 manifest 的 `deps` 块里钉上 `"bytes" = "0.1.0"`。

## 表面

```emo
def reader(data String) Reader
def sink() Sink
```

`reader` 通过 `io.Reader` 形状提供字符串的字节;空字符串结束流。具体
类型保留完整表面，所以它可以原样交给 `bufio.reader`：

```emo
const r = bufio.reader_size(bytes.reader("one\ntwo\n"), 4)
println(r.read_line())   // one
println(r.read_line())   // two
println(r.read_line())   // "" — 流结束
```

`Sink` 累积写方交给它的内容。`to_string` 交回累积内容而不排空——可
重复调用，之后的写入会延长同一份累积：

```emo
const sink = bytes.sink()
const w = bufio.writer_size(sink, 4)
w.write("memory")
w.write_byte("!")
w.flush()
println(sink.to_string())   // memory!
```

`Sink` 按块累积：一次写入的成本是写进去的字节，`to_string` 只拼接
一次，所以通过它构建大文档是线性的而不是平方级的。`Sink` 按形状满足
`io.Writer`。

## 目标

全部五个托管目标——`ocaml`、`c`、`typescript`、`wasm` 和 `beam`。
包是纯 Emo，没有运行时调用，所以每个目标的答案都相同。
