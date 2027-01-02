# Box 与 class：可变状态放在哪里

Emo 用类型区分不可变值与可变对象：`struct` 是不可变值类型，`class` 是带身份的可变引用对象，`Box` 是一个按引用共享的单值可变单元格。这篇指南只回答一个实际问题：**什么时候该用 `Box`，什么时候该改用 `class`？**

简短结论：

- 状态只在一个块里用、不会被活得比它久的闭包捕获，用 `var`。
- 需要**一个按引用共享的可变槽位**、由闭包或回调读取并替换、又不值得为它声明一个具名类型时，用 `Box`——闭包计数器、两个回调共享的一个 `const` 槽位、顶层函数共同增减的一个模块级值。
- 状态**有多个字段、有生命周期、有身份、或链接到其他对象**时，用 `class`——解析器游标、服务会话、带 `close()` 的资源句柄、树节点。写普通字段（`self.pos`），不要给每个字段套一个 `Box`。
- 不可变的数据用 `struct`——记录、语法树、消息、配置、Model-View-Update 的模型——以及那些只**通过已可变集合**修改内容的结构体也保持 `struct`。

| 需求 | 选择 | 原因 |
| --- | --- | --- |
| 一个块内的局部循环计数、临时累加器 | `var` | 局部重绑定，不占堆单元格，不产生别名 |
| 构造一次就不再原地重赋值的纯数据 | `struct` | 值语义，结构相等 `==`，字段在 `init` 后冻结 |
| 一个被多个闭包共享并替换的槽位 | `Box` | 绑定是 `const`，内容是可变单元格；捕获永远安全 |
| 多个相关的可变字段、生命周期方法、按身份比较 `==` | `class` | 普通可写字段（`self.x = ...`）和共享对象身份 |
| 指向另一个对象的可选链接（`T` 或不存在） | `T?` 类型的 `class` 字段 | 用 `P.none` 表示不存在；替代 `Box[Array[T]]` 绕行写法 |
| 作为字段的计数器、队列或键值表 | `Map`、`List`、`Bytes`、`ArrayBuilder`、`Array` 方法 | 它们本就原地可变；调用 `set`/`push`/槽位写不需要 `Box` |
| 会被同时运行的上下文访问的单元格（例如中断处理体） | `Atomic` | 每次操作各自原子；在那里共享普通 `Box` 是未定义行为 |

## 相等与共享因类型而异

`struct` 和 `Box` 用结构相等；`class` 用身份相等。同一个 `class` 实例的别名共享同一个对象，而两个 `Box` 比较的是盒子里的值。打印渲染也不同：结构体带 `#` 前缀，class 打印不带地址的结构摘要，而 `Box` 打印 `<box>`——要看内容请调用 `box.read()`。

```emo run id=box-class-eq-and-alias
class Node {
  def init(v Int64) {
    self.v = v
  }
}

const a = Node.new(1)
const alias = a
alias.v = 2
println(a.v)
println(a == alias)
println(Node.new(1) == Node.new(1))

const b1 = Box.new(1)
const b2 = Box.new(1)
println(b1 == b2)
println(b1)
```

```output
2
true
false
true
<box>
```

上面每一行里，`const` 冻结的都是*绑定*，不是*对象*：`const a` 和 `const hits = Box.new(0)` 禁止的是 `a = ...` 或 `hits = ...`，而不是 `a.v = ...` 或 `hits.replace(...)`。

## 什么时候用 Box

`Box` 刻意做得很小：只有 `Box.new(v)`、`box.read()`、`box.replace(v)`。没有 `set`、`swap` 或 `update` 方法。`replace(v)` 存入 `v` 并**返回新值**（即 `v` 本身），所以读—改—写一行就能写完；如果需要替换前的旧值，先 `const old = cell.read()`。元素类型由 `new` 推导（`Box[T]`）；函数只读写一个单元格、不需要指明装的是什么具名对象时，参数可以直接标裸 `Box`。

### 1. 闭包保住自己的状态

`var` 是块作用域的，如果一个箭头块的定义块在语法上包围了它声明所在的块，检查器就拒绝捕获它并报 `E4012`（确切边界见 `docs/var-escape.md`）。绑定到 `const` 的 `Box` 没有这个限制：绑定本身永不改变，被任何闭包捕获都安全，每次调用访问的都是同一个单元格。

```emo run id=box-closure-counter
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

同一个模式也适合：闭包记住一个记忆标志、解析器保住一个前瞻槽位、生成器块在两次调用之间记住自己的位置。这种场景用 `Box` 就好，不必声明只有一个字段的 `class`。

### 2. 几个回调共享一个槽位，又不想要一个类型

两个闭包（一个事件写入方、一个读取方）只共享一个值、此外再无任何归属关系时，`Box` 比单字段包装类更轻：

```emo run id=box-two-closures-one-slot
const latest = Box.new("")
const write = -> (s String) {
  latest.replace(s)
}
const read_back = -> () {
  return latest.read()
}

write("first")
write("second")
println(read_back())
```

```output
second
```

同理适用于传给回调 API 的 `Box` 参数：调用方自己的匿名块往自己持有的单元格里累加，回调签名不必耦合调用方的会话类型。

### 3. 模块顶层的一个值由顶层函数共享

一个文件想要一个在进程内共享的计数器或槽位供顶层函数读写，可以在模块作用域绑定一个 `const`，在 `def` 里对它调用 `replace`：

```emo no-run id=box-module-level-slot
const started_at = Box.new(0 - 1)

def mark_start(ms Int64) Void {
  started_at.replace(ms)
}

def started() Bool {
  return started_at.read() >= 0
}
```

只守住**一个**单元格。一旦「模块级的一个值」变成必须一起更新的三个字段（状态、时间戳和计数），独立的几个 `Box` 就可能在提前返回时被留下更新了一半的状态；把它们收进一个 `class`，在同一个对象上更新普通字段。

### 4. 整体换绑一个值，还是原地修改内容

`Array` 是否需要 `Box`，取决于你**怎么**改它：

- `xs[i] = v` 写进已有槽位。数组的每个持有者都看得到这次写入——**仅仅为了槽位赋值不需要 `Box`**。
- `xs.append(v)` 不动 `xs` 本身，而是返回一个**新**数组。如果代码反复把共享的名字重新绑定到 `.append` 的结果上，就需要有个地方存这个新数组引用：在闭包里用 `Box`（`box.replace(box.read().append(x))`）守一块共享缓冲，或者缓冲区属于对象时放进 `class` 的普通 `Array` 字段（`self.items = self.items.append(x)`）。

不要为了共享而给 `class` 实例再套一层 `Box.new(instance)`。`class` 值本身就是引用，多一层 `Box` 只是在每次要拿对象时多一次 `.read()` 而已。

## 什么时候该用 class

### 1. 多个字段一起变化

以前常见的绕行写法是一个 `struct`，字段全叫 `pos_v`、`len_v`、`dirty_v` 之类的 `Box` 单元格，靠 `.replace(...)` 更新。它能跑，但读起来像汇编清单，还掩盖了「整个对象是一台共享状态机」这个事实。

`class` 把这些全部消掉：字段在 `init` 里诞生，此后在方法内和通过外部接收者都保持可写。只需记住命名规则：字段名只在 `init` 里*创建*，方法体内写字段必须显式写 `self.x = ...`。

```emo run id=class-cursor-fields
class Cursor {
  def init(text String) {
    self.text = text
    self.pos = 0
    self.lines = 1
  }

  def advance() Int64 {
    const ch = self.text.substring(self.pos, 1)
    self.pos = self.pos + 1
    if ch == "\n" {
      self.lines = self.lines + 1
    }
    return self.pos
  }

  def at_end?() Bool {
    return self.pos >= self.text.length()
  }
}

const c = Cursor.new("a\nb")
c.advance()
c.advance()
println(c.pos)
println(c.lines)
println(c.at_end?())
```

```output
2
2
false
```

同样结构也适合有生命周期的对象：数据库批次或文件句柄，`close()` 设 `self.closed = true` 并拒绝后续操作；守护进程持有 `states`、`last_reload` 和 `stop_requested`；UI 会话持有自己的事件汇和命中表。因为每个持有者看到的都是同一个对象，从 `find` 或列表方法取出的句柄在下一次方法调用时更新的就是那同一个实例。

`class` 没有继承，也没有 `implements` 子句：按方法形状满足接口即可；`const handle` 冻结的只是绑定，照样能调用对象方法、写对象字段。

### 2. 对象之间互相链接

树、链表和图需要「可能为空、或指向别处」的链接。在可选 class 引用出现之前，大家写 `Box[Array[Node]]`（一个可空指针套三层）再用 `[0]` 取下标。在 `class` 字段上直接把链接写成 `T?`，用 `P.none` 初始化：

- `T?` 表示「`T` 或 `P.none`」，**只用于具体 class 类型**（`Node?`、`Array[Node?]`、字段、参数或返回类型）。`T?` 不适用于 `struct`、`Box`、`Int64` 或类型参数 `T`——标量的「可选」值照旧用 `R` 结果或显式哨兵值，不要为了它引入 `Box`。
- `P` 是内置枚举，只有一个成员 `P.none`；裸 `none` 只是普通标识符。`P.none` 需要上下文提供可选类型（`self.left Node? = P.none`、参数、返回值，或赋给已经标好类型的字段）。
- 用 `child == P.none` 判断缺失，在局部绑定上用 `if child.is(Node) { ... }` 收窄类型。`case` 模式目前还不能匹配可选类型。

```emo run id=class-optional-links
class Node {
  def init(key Int64) {
    self.key = key
    self.left Node? = P.none
    self.right Node? = P.none
  }
}

const root = Node.new(10)
root.left = Node.new(5)
root.right = Node.new(15)

if root.left == P.none {
  println("missing")
} else {
  const l = root.left
  if l.is(Node) {
    println(l.key)
  }
}
println(root.right.is(Node))
```

```output
5
true
```

链接对象有两点要牢记：

- **身份即相等。** `child == root.left` 问的是两个表达式是否指向同一个节点；如果你想要值比较，可以显式定义并调用自己的 `eq?` 方法。
- **环不会被自动回收。** `class` 实例按引用计数回收。只有 `next` 向前指没问题，只有父节点向下指的树也没问题；但子节点再用 `parent` 指回去就会形成环，这个环会一直活到进程结束。`Box` 和 `class` 互相引用成环同理。

### 3. 调用字段里存的 `Block`

字段里存的 `Block` 值不能写成 `self.step(...)` 来调用——那种写法意思是「调用名为 `step` 的方法」，会过不了类型检查。可以走字段的 `.call(...)` 方法调用，或者先把字段读进一个局部 `const`（`const f = self.step`）再调用 `f(...)`；两种写法的参数检查都与普通 `Block` 调用一致：

```emo run id=class-block-field-local-alias
class Runner {
  def init(step Block) {
    self.step = step
  }

  def run(n Int64) Int64 {
    var acc = 0
    for var i = 0; i < n; i = i + 1 {
      acc = self.step.call(acc + i)
    }
    return acc
  }
}

def add_one(x Int64) Int64 {
  return x + 1
}

const r = Runner.new(add_one)
println(r.run(3))
```

```output
6
```

不带 `.call` 直接写成 `self.step(1)`，编译器仍会按 `Runner` 缺少方法报错：

```emo no-run id=no-run-call-block-field-directly
class Runner {
  def init(step Block) {
    self.step = step
  }

  def run() Int64 {
    return self.step(1)
  }
}
```

```text
error[E4001]: NoMethodError: `Runner` has no method `step`
```

## 什么时候保持 struct

### 纯值就应该保持值

记录、语法树节点、命令、消息、配置、Elm 风格循环里的模型，都是构造一次之后到处传递的数据。让它们保持 `struct`：赋值和传参复制值，`==` 按字段比较，任何调用方都无法从背后改掉你的那份副本。`init` 之后再给字段赋值，哪怕是针对 `const` 绑定指向的值，也是编译错误：

```emo no-run id=no-run-struct-field-after-init
struct Point {
  def init(x Int64) {
    self.x = x
  }
}

const p = Point.new(1)
p.x = 2
```

```text
error[E2016]: struct fields are assigned only inside `init`
```

不可变更新不想用 `Box` 时，构造下一个值就好（用改过的字段调用 `init`，或写一个显式返回新 `struct` 的辅助函数），而不是把可变藏进共享单元格。这也是为什么 MVU 的 `Model` 类型属于 `struct`，即使程序每一拍都在换模型：`update` 每次返回下一个新值。

### 改容器的内容不需要 Box

`Map.set`、`Bytes.set`、`ArrayBuilder.push`、`List` 的操作、`Array` 槽位写都是原地改接收者。持有这些容器的字段可以直接调用它们的方法——即使在 `struct` 方法里也一样——因为没有字段被*重新赋值*。为了给 `Map` 或 `Bytes` 调个 `set` 而套 `Box`，只会让每一行平白多一次 `.read()`。

```emo run id=struct-in-place-containers
struct Tally {
  def init() {
    self.counts = Map.new(("a", 1))
    self.buf = Bytes.new(4)
    self.slots = [10, 20]
  }

  def step() Void {
    self.counts.set("b", 2)
    self.buf.set(0, 65)
    self.slots[0] = self.slots[0] + 5
  }
}

const t = Tally.new()
t.step()
println(t.counts.get("b"))
println(t.buf.get(0))
println(t.slots[0])
```

```output
2
65
15
```

### 小心 struct 里放 Box

`struct` 字段放 `Box` 是合法的，结构体的副本们共享那一个单元格，而 `==` 仍按盒子内容比较。这会造出一种「看起来是值拷贝、却能隔空改到另一份副本内部状态」的类型。给值形态的句柄藏一个很小的共享记忆单元格时它偶尔有用；但拿它做一般对象状态，只会带来难查的别名 bug。如果共享可变性本来就是你的意图，声明 `class`，让共享在类型名和 `==` 身份比较上都看得见。如果你要的是互相独立的值，就让 `struct` 保持没有 `Box` 字段。

在裸机 `riscv64` 目标上，把热路径数据放在 `struct` 里还有一层理由：字段简单的值结构体、配合完全类型化的顶层 `def` 里的像素循环，可以避免方法繁多的可变对象带来的堆开销。把紧循环放进 typed 顶层 `def`，把外围句柄 `struct` 保持小巧不可变。

## 对 Box 和 class 都成立的边界规则

### 跨进程：快照副本，永不共享修改

用 `<-` 消息发送 `Box` 或 `class` 实例，送达的是**快照副本**。发送之后发送方再 `replace`，接收方看不到；接收方的 `replace` 也永远不会写回发送方。`class` 快照是带 memo 表的深拷贝，消息图*内部*的别名和环会保留，但发送方和接收方绝不共享对象。要做跨进程缓存或计数器，用消息传递，或把状态放在拥有它的那个进程里。

### 跨 C ABI：两者都过不了 `foreign def`

`foreign def` 只编组标量、`Bytes`、`String`、单方法接口和结构体形状。`Box` 参数在检查阶段就被 `E4200` 拒绝，`class` 引用同样不能作为参数或返回类型跨过 C ABI。

```emo no-run id=no-run-foreign-box-param
foreign def box_abs(b Box) Int64 = "abs"
```

```text
error[E4200]: foreign parameter `b` must be Float64, String, Bool, Int64, Bytes, a single-method interface, or a struct shape (a tuple of marshaling types, or a carrier struct) on this target
```

包装 C 资源（数据库句柄、批次、窗口）时，把 C 指针或编号放进 `class` 拥有者对象的 `Int64` 字段，调用 `foreign def` 时传 `self.handle`。这样 `class` 在 Emo 侧提供安全的共享和 `closed` 标志，跨进 C 的却只有普通标量。

### 回收与紧循环

`Box` 和 `class` 都按引用计数。替换 `Box` 内容时，只要旧内容没有别的持有者就会被释放，所以紧循环里连续 `box.replace(...)` 在常量内存下运行。`class` 字段指向无环对象时，最后一个引用消失同样会释放对象；只有环里的对象才会互相扣住不放手。

## 五问速查清单

1. **这个值完全活在一个函数或块里吗？** 用 `var`（永不变就用 `const`）。不需要 `Box`。
2. **它是构造一次、之后只读的数据吗？** 用 `struct`——需要原地改内容时，让它的 `Map`/`Bytes`/`ArrayBuilder` 字段直接调自己的方法。
3. **它是一个需要被闭包或回调通过一个 `const` 名字换绑的槽位吗？** 用 `Box[T]`。这就是 `Box` 的主场。
4. **有多个字段要一起更新、有 `close()` 式生命周期、按身份共享、或者 `T?` 对象链接吗？** 用带普通可写字段和 `T?`/`P.none` 链接的 `class`。
5. **单元格会被与你的代码同时运行的上下文（比如中断）触碰吗？** 用 `Atomic`，别用 `Box`。

## 参见

- [`docs/lang/box.md`](lang/box.md)——`Box` 参考页：接口、诊断、渲染和消息传递示例。
- [`docs/intro/syntax.md`](intro/syntax.md)——`struct`、「类（Classes）」与「可变性」各节。
- [`docs/var-escape.md`](var-escape.md)——为什么 `var` 捕获会被拒绝，以及 `Box` 和 `class` 如何绕开这个问题。
- [`docs/atomics.md`](atomics.md)——供会被同时运行的上下文访问的单元格使用的 `Atomic`。
