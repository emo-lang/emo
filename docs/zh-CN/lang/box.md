# Box

`Box` 是语言唯一的可变单元格：一个只容纳单个元素的值，原地读取、原地替换。`const` 永不改变，`var` 逃不出自己的块；`Box` 是一个*内容*会变的 `const` 绑定——状态借此活得比一个块更久，闭包借此保住一个计数器。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `Box.new(v)` | `Box` | 容纳 `v` 的单元格；实参的类型就是单元格的元素类型 |
| `box.read()` | 元素 | 此刻容纳的值 |
| `box.replace(v)` | 元素 | 存入 `v` 并返回它——**新**的值 |

类型写作 `Box[T]`。操作面刻意只有这三个，再无其他：没有 `set`、没有 `swap`、也没有 `update`。

## 闭包保得住的计数器

用 `const` 绑定的 `Box` 可以被任何闭包捕获，每次调用看到的都是同一个单元格：

```emo run id=box-counter
const hits = Box.new(0)
const bump = -> () {
  return hits.replace(hits.read() + 1)
}

bump()
bump()
println(bump())
println(hits.read())
```

```output
3
3
```

尾随块同样能捕获它：

```emo run id=box-block
const total = Box.new(0)

def repeat(n Int64, f Block) {
  for var i = 0; i < n; i = i + 1 {
    f(i)
  }
}

repeat(4) -> (i Int64) {
  total.replace(total.read() + i)
}
println(total.read())
```

```output
6
```

## `replace` 返回新值

`replace` 是表达式：存储与返回一步完成，所以读—改—写只需一行。

```emo run id=box-replace
const cell = Box.new(1)
const answer = cell.replace(41)
println(answer)
println(cell.read())
```

```output
41
41
```

要留住*原来*在那里的值，先读再替换：`const old = cell.read()`。

## 别名共享同一个单元格

`Box` 是一个有许多名字的单元格。第二个绑定、函数的参数、类字段——每一处都看到最新一次 `replace`：

```emo run id=box-alias
const cell = Box.new(1)
const same = cell
same.replace(2)
println(cell.read())

def bump(c Box) Int64 {
  return c.replace(c.read() + 1)
}

println(bump(cell))
println(cell.read())
```

```output
2
3
3
```

## 回收

`Box` 拥有的单元格在无人再到达它时回收。一次 `replace` 会释放刚离开单元格的值，所以在循环里反复替换载荷时内存恒定：任一瞬间恰好只有一个载荷活着，离开单元格的数组一旦没有绑定再持有它就随之消失。当 `Box` 本身的最后一个持有者消失时，单元格与其当前载荷一同回收。

beam 目标上有两种形状活得比这更久：被闭包捕获的 `Box` 会把它的单元格钉住到闭包的生命周期结束；`raise` 展开时穿过的帧，以及 `return` 从 `receive` 分支或循环体内部离开时所在的外层帧，手里仍握着的 claim 不会被释放。解释器与原生目标两者都回收；在 beam 上它们留到进程结束。

## 类字段背后的状态

类字段在 `init` 里赋值，此后冻结。容纳 `Box` 的字段为实例的整个生命周期保住它的单元格——实例就是这样携带会变化的状态的：

```emo run id=box-field
class Counter {
  def init() {
    self.hits = Box.new(0)
  }

  def hit() Int64 {
    return self.hits.replace(self.hits.read() + 1)
  }
}

const c = Counter.new()
c.hit()
println(c.hit())
```

```output
2
```

## 盒子里能放什么

任何值——标量、字符串、数组、map、元组、另一个盒子。盒子容纳值；值自己的行为仍由它自己的规则决定，所以装进盒子的数组依然是定长、槽位可变的数组：

```emo run id=box-values
const xs = Box.new([1, 2, 3])
println(xs.read()[1])
xs.replace(xs.read().append(4))
println(xs.read())

const nested = Box.new(Box.new(7))
nested.read().replace(8)
println(nested.read().read())
```

```output
2
[1, 2, 3, 4]
8
```

## 元素类型

`Box.new(v)` 从 `v` 取元素类型，`read` 与 `replace` 都按它检查：

```emo no-run id=box-replace-refuses
const cell = Box.new(0)
cell.replace("zero")    // error[E4004]: `replace` expects Int64, got String
```

类型也可以声明在绑定上——`const cell Box[Int64] = Box.new(0)`——而裸 `Box` 表示任意元素，是单元格内容与函数无关时参数所用的拼写：`def bump(c Box) Int64`。

## 渲染与相等

`println` 把盒子渲染成 `<box>`——是单元格，从不渲染内容；要值就打印 `box.read()`。`==` 按内容比较：

```emo run id=box-equal
const a = Box.new(1)
const b = Box.new(1)
println(a == b)
b.replace(2)
println(a == b)
println(a)
println(a.read())
```

```output
true
false
<box>
1
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `Box.new()` | `` `Box.new` expects 1 argument, got 0 ``（E4009） | 检查时 |
| `Box.new(value: 1)` | `` `Box.new` takes a positional value, got `value` ``（E4009） | 检查时 |
| `cell.read(1)` | `` `read` expects no arguments, got 1 ``（E4009） | 检查时 |
| `cell.set(1)` | `` NoMethodError: `Box[Int64]` has no method `set` ``（E4001） | 检查时 |
| `cell = Box.new(1)` | `` cannot assign to `cell`; it is a const ``（E4007） | 检查时 |

盒子不变；变的是内容。要换一个单元格，绑定一个新名字。

## 跨进程

把盒子发给另一个进程，送达的是快照副本：消息里是发送那一刻的值，任何一侧的 `replace` 另一侧都永远看不到。可变性永不跨越进程边界：

```emo run id=box-send
def sender(boss Pid, cell Box) {
  boss <- cell
  cell.replace(99)
  boss <- cell
}

def take() {
  receive {
    box then { println(box.read()) }
  }
}

const me = self_pid()
do sender(me, Box.new(1))
take()
take()
```

```output
1
99
```

第一条消息是第一次发送时的值；其后的 `replace` 留在发送者手里，第二条消息带着新值，是它自己的快照。

## 什么时候用盒子

- 多个函数或分支都要修改的一个值：`Box`。
- 先进先出的一串值：`List`。按键取值：`Map`。
- 从*可能同时*运行的上下文访问的单元格——中断体与被它中断的代码：用 `Atomic`，它的每个操作各自原子。这样共享一个普通 `Box` 是未定义行为。

## 参见

- `emo man Atomic`——带同步的那一个
- `emo man List`、`emo man Map`——另外的可变容器
- `docs/intro/syntax.md` 的「可变性」一节
