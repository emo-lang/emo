# Atomic

`Atomic` 是 `Box` 带同步的那一个：一个单元格，每个操作各自原子。从两个可能同时运行的上下文访问一个普通 `Box` 是未定义行为；`Atomic` 单元格就是为这种共享而声明的做法，也是唯一为同步付出代价的类型。

## 接口

载荷只有三种——`Atomic[Int64]`、`Atomic[Bool]` 与 `Atomic[Bytes]`。`Atomic.new(v)` 构造，实参的类型就是载荷。

`Atomic[Int64]`：

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `c.load()` | `Int64` | 读取单元格容纳的值 |
| `c.store(v)` | `Void` | 替换这个值 |
| `c.exchange(v)` | `Int64` | 替换这个值，返回替换前的值 |
| `c.compare_exchange(expected, new)` | `(Bool, Int64)` | 单元格容纳 `expected` 时换入 `new`；返回是否交换，以及无论是否交换、调用前容纳的值 |
| `c.fetch_add(v)`、`c.fetch_sub(v)` | `Int64` | 加、减；返回之前的值 |
| `c.fetch_and(v)`、`c.fetch_or(v)`、`c.fetch_xor(v)` | `Int64` | 按位一族；返回之前的值 |

`Atomic[Bool]` 以同样的形状提供 `load`、`store`、`exchange` 与 `compare_exchange`，以及逻辑版的 `fetch_and`、`fetch_or`、`fetch_xor`。算术不在 Bool 的词汇里，所以 `fetch_add` 与 `fetch_sub` 在它上面被拒绝。

`Atomic[Bytes]` 在缓冲之上提供与值无关的那四个——`load`、`store`、`exchange` 与 `compare_exchange`。读—改—写是标量字的操作，所以 `fetch_` 一族在它上面被拒绝。

表格底下的规则：

- **每个读—改—写都返回操作之前单元格容纳的值**——名字里的 `fetch_` 说的就是这件事。
- **`compare_exchange` 不匹配不是错误。** 答案是 `(false, actual)`；什么都不抛。
- **算术按 `Int64` 的规则回绕**，64 位二进制补码，在每个目标上都一样。
- **`==` 按两个单元格此刻容纳的值比较。**
- **`fence()` 是自由函数，不是方法**——对程序的内存访问（普通的与 volatile 的一样）的一道全屏障。

## Int64 单元格

```emo run id=atomic-int
const served Atomic[Int64] = Atomic.new(0)
served.store(5)
println(served.exchange(7))
println(served.fetch_add(3))
const swapped = served.compare_exchange(10, 100)
println(swapped[0])
println(swapped[1])
println(served.load())
```

```output
5
7
true
10
100
```

每个答案都是操作*之前*容纳的值：`exchange(7)` 返回 5，`fetch_add(3)` 返回 7，交换成功的 `compare_exchange` 仍然返回它替换掉的 10。

未命中是值，不是崩溃：

```emo run id=atomic-miss
const served Atomic[Int64] = Atomic.new(10)
const missed = served.compare_exchange(999, 0)
println(missed[0])
println(missed[1])
println(served.load())
```

```output
false
10
10
```

## Bool 单元格

```emo run id=atomic-bool
const flag Atomic[Bool] = Atomic.new(true)
println(flag.fetch_and(false))
println(flag.load())
println(flag.fetch_or(true))
println(flag.fetch_xor(true))
println(flag.load())
```

```output
true
false
false
true
false
```

## Bytes 单元格

单元格把这个缓冲当作一个值：`store` 与 `exchange` 整个替换，`compare_exchange` 按字节匹配。

```emo run id=atomic-bytes
const buf Atomic[Bytes] = Atomic.new("seed".to_bytes())
println(buf.load().length())
const previous = buf.exchange("swap".to_bytes())
println(previous.length())
const hit = buf.compare_exchange("swap".to_bytes(), "hit".to_bytes())
println(hit[0])
println(buf.load().length())
```

```output
4
4
true
3
```

## 算术回绕

```emo run id=atomic-wrap
const edge Atomic[Int64] = Atomic.new(9223372036854775807)
println(edge.fetch_add(1))
println(edge.load())
```

```output
9223372036854775807
-9223372036854775808
```

## 传出去的单元格是同一个单元格

发给另一个进程的 `Box` 到达时是一份快照。`Atomic` 在每个目标上都是明文的例外：拷贝值拷贝的是*句柄*，两侧拿的是同一个单元格。

```emo run id=atomic-shared
def worker(boss Pid, served Atomic) {
  served.fetch_add(10)
  boss <- "done"
}

def take() {
  receive {
    msg then { println(msg) }
  }
}

const me = self_pid()
const served Atomic[Int64] = Atomic.new(0)
do worker(me, served)
take()
println(served.load())
```

```output
done
10
```

入口进程读到 10——worker 的加法落在了同一个单元格里。裸 `Atomic` 参数接受任何载荷的单元格。

## 相等与渲染

```emo run id=atomic-equal
const a Atomic[Int64] = Atomic.new(1)
const b Atomic[Int64] = Atomic.new(1)
println(a == b)
b.store(2)
println(a == b)
println(a)
println(a.load())
```

```output
true
false
<atomic>
1
```

`println` 把单元格渲染成 `<atomic>`；要值就打印 `load()`。

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `Atomic.new(1.5)` | `` `Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `Float64` ``（E4027） | 检查时 |
| `def f(c Atomic[String])` | 同一句话，点名 `String`（E4027） | 检查时 |
| 在 `Atomic[Bool]` 上 `fetch_add` | `` `fetch_add` expects an `Atomic[Int64]`, got `Atomic[Bool]` ``（E4004） | 检查时 |
| 在 `Atomic[Bytes]` 上 `fetch_add` | `` `fetch_add` expects an Int64 or Bool cell, got Bytes ``（E3001） | 运行时 |

最后一行是检查留给运行的唯一一条拒绝；其余三条都是编译错误。

## 各目标的行为

接口是同一份契约，每个目标按自己的方式降层：`c` 上是 `__atomic` 内建函数，`riscv64` 上是 AMO 与 LR/SC，beam 上是运行时的原子数组，而在进程共用一个线程的宿主目标上是精确的空操作。`docs/atomics.md` 有矩阵与内存模型。

## 参见

- `emo lang box`——不带同步的单元格，以及什么时候该用它
- `emo lang bytes`——`Atomic[Bytes]` 容纳的缓冲
