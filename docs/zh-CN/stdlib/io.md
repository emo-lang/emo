# `io` 包

标准库的流词汇：两个单方法接口，命名字节源和字节汇长什么样。包没有
实现，也没有依赖——它是所有搬运字节的包共同回答的共享形状。

## 使用包

```emo
import "io"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "io"`
需要在 manifest 的 `deps` 块里钉上 `"io" = "0.1.0"`。

## 形状

```emo
interface Reader {
  def read(n Int64) String
}

interface Writer {
  def write(data String) Int64
}
```

`read(n)` 返回至多 `n` 字节——只在流结束时更少——流耗尽后返回空
字符串，与 `os.read` 的约定完全一致。`write(data)` 要么收下全部字节
要么抛出;返回值是收下的字节数。

满足关系是结构化的：具有匹配方法的类就是流，不必写出接口名。正因
如此，一套词汇覆盖整个标准库——以及调用方自己的类——而无需任何声明：

- `os.File` — 描述符流
- `bytes.Reader` — 内存源
- `bytes.Sink` — 内存汇
- `bufio.Reader` — 带缓冲的源，本身也是 `io.Reader`，所以读取器可以
  层层叠加

```emo
import "os"
import "io"
import "bufio"

def first_line(src io.Reader) String {
  return src.read(64)
}

const (R.ok, file) = os.open_read("notes.txt")
println(first_line(bufio.reader(file)))
file.close()
```

`io` 从不打开、关闭或拥有流，也不提及缓冲：它只陈述两个形状，别的
什么都没有。打开是 `os` 的事(`os.open_read`、`os.stdin`……)，内存的
打开是 `bytes` 的事;缓冲是 `bufio` 的事。

## 目标

全部五个托管目标——`ocaml`、`c`、`typescript`、`wasm` 和 `beam`。
包是纯 Emo，没有运行时调用，所以每个目标的答案都相同。
