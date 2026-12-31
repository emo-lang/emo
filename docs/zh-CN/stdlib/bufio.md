# `bufio` 包

标准库的带缓冲 IO：在任意字节流前面放一块固定大小的内存缓冲，读方
用少量大读取替代大量小读取，写方把零碎写入合并成少量大写入，双方
在原始字节块之上获得整行读取和读到分隔符为止的读取。形态参照 Go
的 `bufio`：`io` 形状之上的 `Reader` 和 `Writer`，以及由调用方显式
定大小的缓冲区。

`bufio` 只包装流，从不制造流。描述符流是 `os.File`，内存流是
`bytes.Reader` 或 `bytes.Sink`，调用方自己的 struct 只要有一个匹配的
`read` 或 `write` 即可。包对它包装的东西既不开也不关，也不拥有。

包是纯 Emo，所以它运行在 `os` 运行的目标上(`c` 和
`wasm`)。

## 使用包

```emo
import "bufio"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "bufio"` 需要在 manifest 的 `deps` 块里钉上 `"bufio" = "0.1.0"`;它依赖的 `io` 由 `bufio` 自己的 manifest 带入。

## 流的形状

两个接口住在 `io`，也就是标准库的流词汇：

```emo
interface Reader {
  def read(n Int64) String
}

interface Writer {
  def write(data String) Int64
}
```

`read(n)` 返回至多 `n` 字节——只在流结束时更少——流耗尽后返回空
字符串，与 `os.read` 的约定完全一致。`write(data)` 要么收下全部字
节要么抛出。任何具有匹配方法的 struct 都按形状满足接口——带缓冲的
`Reader` 本身就是 `io.Reader`，所以读取器可以层层叠加。

标准库的流全部按结构满足它们：

- `os.File` — 描述符流，来自 `os.open_read`、`os.open_write`、
  `os.stdin`，或 `os.pipe` 的任一端
- `bytes.Reader` — 内存源，来自 `bytes.reader`
- `bytes.Sink` — 内存汇，来自 `bytes.sink`
- `bufio.Reader` — 带缓冲的源

## 如何打开一个流

`bufio` 自己不打开任何东西。流总是以已打开的状态传进来，包也从不关
闭它：`Reader` 和 `Writer` 只是包装，不拥有。描述符流来自 `os`——
文件用 `open_read`、`open_write`、`open_append`，进程内的一对用
`pipe`，进程自己的三个用 `stdin` / `stdout` / `stderr`，在 Unix
形态的宿主上程序启动前就已打开(wasm 客户机可以写 `stdout` 和
`stderr`，读 `stdin` 会被拒绝)：

```emo
import "os"
import "bufio"

const (R.ok, file) = os.open_read("notes.txt")
const r = bufio.reader(file)
const line = r.read_line()
file.close()
```

打开失败是一个值——`(R.error, reason)`，reason 带 errno 文本——所以
缺文件意味着什么由调用方决定。示例在 `bufio` 之外还导入了 `os`，它
的 manifest 也要钉上 `"os" = "0.1.0"`：`bufio` 自己的 manifest 覆盖
的是 `bufio` 的源码，不是调用方。

关闭同样归调用方：流比缓冲流活得久，所以 `Writer` 要在流关闭之前
`flush`，`Reader` 则用完即弃，不需要告别。

内存中的那一对是更宽规则的具体化：只要答得出 `read(n) String` 或
`write(data) Int64` 就是流，调用方自己的 struct 不用描述符、也不用适配器
就能加入。

## 流结束是一个值

Emo 没有错误通道，所以流结束绝不是异常：空字符串表示流结束，与
`os.read` 定下的规则相同。`raise` 只留给调用者自己的错误——负的
数量、超过缓冲区的 peek、不是单字节的分隔符——以及底层流的失败
原样穿透。

`read_line` 有意保留行终止符：终止符是数据，空行必须与流结束可区
分，而且文件的最后一行可能没有终止符。只在有终止符时剥掉它：

```emo
const line = r.read_line()
if line != "" {
  var text = line
  if bufio.window(line, line.length() - 1, 1) == "\n" {
    text = bufio.window(line, 0, line.length() - 1)
  }
  // ...
}
```

## Reader

```emo
def default_size() Int64
def reader(src io.Reader) Reader
def reader_size(src io.Reader, size Int64) Reader
```

`default_size` 是 4096。大小必须为正——零或负的缓冲在构造时抛出。

```emo
def read(n Int64) String
def read_byte() String
def read_string(delim String) String
def read_line() String
def peek(n Int64) String
def discard(n Int64) Int64
def unread_byte() Void
def buffered() Int64
def reset(src io.Reader) Void
def fill_once() Bool
def fill_until(need Int64) Void
def consume_through(delim String, acc String) String
```

- `read(n)` — 至多 `n` 字节：先出缓冲，缓冲空了再读一次流。少于
  `n` 表示流已倾其所有;空字符串表示流结束。
- `read_byte()` — 一个字节，作单字节字符串;流结束时空字符串。
- `read_string(delim)` — 读到单字节分隔符的下一次出现为止，含终
  止符，跨多次填充累积：超出一个缓冲区大小的分隔符也能完整送达。
  空字符串表示流在任何字节到达之前就结束了;没有终止符的末尾残
  行按原样返回。
- `read_line()` — `read_string("\n")` 的别名：下一行，含终止符，
  流结束时空字符串。
- `peek(n)` — 填充到至少 `n` 字节在缓冲中，然后原样交回这 `n` 个
  字节，不消费。超过缓冲区大小的 peek 永远无法满足，抛出。
- `discard(n)` — 跳过至多 `n` 字节，返回实际跳过的数量。
- `unread_byte()` — 把最近读的一个字节推回去，一次：下一次读取
  会重新交回它。读取与推回之间发生填充会丢失该字节，调用抛出。
- `buffered()` — 缓冲中就绪、未被调用者读走的字节数。
- `reset(src)` — 从头开始：缓冲清空，读取从 `src` 继续。

`fill_once`、`fill_until` 和 `consume_through` 是上面各方法共享
的填充与扫描机制;包里的一切都在表面上，所以它们也是，源码中的
文档注释写明各自的约定。

## Writer

```emo
def writer(sink io.Writer) Writer
def writer_size(sink io.Writer, size Int64) Writer
```

```emo
def write(data String) Int64
def write_byte(b String) Void
def flush() Void
def buffered() Int64
def available() Int64
def reset(sink io.Writer) Void
def push(data String) Int64
def write_rest(data String) Void
```

- `write(data)` — 缓冲字节，缓冲满时落盘。不小于整个空缓冲的写入
  直接通向 sink，不绕道缓冲。返回收下的字节数——永远是全部，否则
  抛出失败。
- `write_byte(b)` — 缓冲一个字节，作单字节字符串传入。
- `flush()` — 把缓冲中的每个字节交给 sink。sink 自身的失败原样穿
  透。
- `buffered()` — 等待下一次 flush 的字节数;`available()` — 缓冲
  自主落盘前剩余的空间。
- `reset(sink)` — 先冲刷未落盘的内容，再从 `sink` 从头开始。与
  Go 的 `Reset` 不同，这里不丢弃任何东西：会静默丢数据的包不严格。

`Writer` 必须在流结束前 `flush`——没有析构函数，缓冲里的尾巴归调
用者负责。

## 示例

`examples/bufio_demo` 端到端演练全部表面——经 `bytes` 的内存流、经
8 字节缓冲真实落盘的文件写入、再经两层叠加的读取器读回、最后经
`io.Reader` 排空——其基准输出在解释器、`c` 和 `wasm` 目标上逐字节
校验。
