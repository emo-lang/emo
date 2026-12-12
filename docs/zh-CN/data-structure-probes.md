# 数据结构与 class 机制 —— 一份能力评估

写于 2026-12-05。本文评估语言现状能为数据结构标准库表达什么。这不是
已定的设计。凡标注*已探测*的结论，都用从 develop `8cedb768` 的源码树
构建的 `emo` 二进制(`emo --version` 答出 v0.26.1127)在 `c`
目标——原生构建——上跑过;唯一一个带到别的目标上的探测，会在
数字旁注明。凡标注*据文档*的结论，以旁边点名的页面或源码为据，没有
重跑。

英文版：[`../data-structure-probes.md`](../data-structure-probes.md)。

## 问题

Emo 只有一种用户自定义类型的记法——`class`——旁边是 `interface` 和
`enum`。这够不够让标准库提供常见的结构：栈与队列、堆、树、集合、
映射、图?

探测给出的回答：探测过的每一种结构都写得出来、跑得起来，但没有
一种能对任意元素类型只写一遍。`class` 作为记录机制是够用的;限制
在它周边的机制里。其中一条决定了整个库的形状：没有泛型定义，也没有
「任意类型的值」的名字，所以容器只能在「每种元素类型抄一份」与
「元素检查器从不审视」之间二选一。

## 探测是怎么跑的

每个探测是一个单模块的包——一个声明 `targets = ["c"]` 的
`package.emo` 和一个 `main.emo`——用 `emo check main.emo` 检查，用
`emo build -t c -o bin/main main.emo` 构建，再运行 `bin/main`。一个探测
一个包，因为 `check` 与 `build` 会加载持有 manifest 的目录里的每一个
`.emo` 文件。

诊断按消息行引用;位置，以及由第一条级联出来的错误，从略。计时是
同一台 arm64 Mac 上的 `time.mono()` 读数，只作数量级看，每个区间都
覆盖全部做过的运行。代码摘录取自探测本身，结论不依赖的成员从略。

未探测：`typescript`、`browser`、`wasm`、`beam`、`riscv64` 各目标，
以及解释器。`ocaml` 目标出现一次，在环的那个探测里。文末的探测索引
列出每个探测及其结果。

## 行得通的

### 递归类型

*已探测。* class 与 interface 可以指名自身，也可以互相指名。一个
持久化列表——和类型「要么空，要么一个头加一个尾」——是一个
interface，背后是两个不可变值类型的 class：

```emo
interface IntList {
  def length() Int64
  def sum() Int64
  def head() Int64
  def tail() IntList
  def is_empty?() Bool
}

class Cons {
  def init(head Int64, tail IntList) {
    self.head_v = head
    self.tail_v = tail
  }

  def length() Int64 {
    return 1 + self.tail_v.length()
  }

  def sum() Int64 {
    return self.head_v + self.tail_v.sum()
  }

  // head, tail, and is_empty? answer one line each.
}

class Nil {
  def init() {}

  // every member answers a constant; tail answers this Nil itself.
}
```

一个装着 0 到 9 的列表答出 10 和 45。`Cons.new(99, xs)` 答出 11，
而 `xs` 仍答出 10：新格子接在旧列表前面，旧列表原样不动。

### 经 `Box` 得到的状态、身份与环

*已探测。* class 的实例是不可变的值，但它持有的 `Box` 是一个格子，
实例的每一份拷贝共享同一个。这个格子就是节点保住身份的办法，也是
两个节点互相抵达的办法。一棵每个字段都是格子的二叉搜索树：

```emo
class BstNode {
  def init(key Int64) {
    self.key_c = Box.new(key)
    self.left_c = Box.new([])
    self.right_c = Box.new([])
    self.parent_c = Box.new([])
  }

  def left() BstNode {
    const l = self.left_c.read()
    return l[0]
  }

  def attach_left(k Int64) {
    const fresh = BstNode.new(k)
    fresh.set_parent(self)
    self.left_c.replace([fresh])
  }

  def set_key(k Int64) {
    self.key_c.replace(k)
  }

  // key answers key_c's value; parent reads parent_c the way left reads
  // left_c, and set_parent writes it; insert and inorder descend
  // through l[0] and r[0] once a child cell's array has an element.
}
```

在根 50 之下插入 30、70、20、40、60、80，中序遍历答出：

```
[20, 30, 40, 50, 60, 70, 80]
```

探测的其余部分，每行连同它打印的结果：

```emo
const n30 = root.left()
println(n30.key())                            // 30
println(n30.parent().key())                   // 50
n30.set_key(31)
println(root.left().key())                    // 31
println(root.left().left().parent().key())    // 31
const a = BstNode.new(7)
const b = BstNode.new(7)
println(a == b)                               // true
```

- `30` 与 `50`：从根抵达的子节点，以及经反向边回溯到的父节点。
- 第一个 `31`：`set_key` 经一个绑定写入，沿根自己那条路径读到了
  新值——格子是共享的。
- 第二个 `31`：走了一圈环。子节点的父节点，正是刚改过键的那个
  节点。
- `true`：`==` 比较的是结构，所以分别构造的两个节点相等(见下文
  缺口 2)。

### 变体

*已探测。* 一个值属于一个已知的集合、每种情形各带自己的数据时，
有两种写法。

第一种是一个 interface，每种情形一个 class。一棵由 `Leaf` 与
`Branch` 组成、藏在 `interface Tree` 背后的树能构造，能答出深度
(根带一个叶子、内层分支带两个叶子时为 3)，也能收窄：在
`if t.is(Branch)` 之内，interface 类型的 `t` 能答 `left()`;
`case` 分支的绑定在分支体内经 `is()` 同样收窄。检查器能证明不可能的
收窄会被拒绝。在一个检查器已知是 `Branch` 的绑定上写 `is(Leaf)`，
得到的是：

```
error[E4011]: `main.Branch` can never narrow to main.Leaf
```

第二种是[语法页](intro/syntax.md)为带数据的 enum 成员描述的带标签
元组：一个标签带着一个载荷装在同一个元组里，载荷形状统一，这里是
一个装着同样带标签形状的 `Array`。

```emo
enum Shape { leaf, branch }

const leaf1 = (Shape.leaf, [1])
const leaf2 = (Shape.leaf, [2])
const leaf3 = (Shape.leaf, [3])
const inner = (Shape.branch, [leaf2, leaf3])
const whole = (Shape.branch, [leaf1, inner])

def sum_tagged(node (Shape, Array)) Int64 {
  case node {
    (Shape.leaf, payload) then {
      return payload[0]
    }
    (Shape.branch, payload) then {
      const b = ArrayBuilder.new()
      for var i = 0; i < payload.length(); i = i + 1 {
        b.push(sum_tagged(payload[i]))
      }
      return fold_sum(b.to_array(), 0, 0)
    }
  }
}

def fold_sum(xs Array, i Int64, acc Int64) Int64 {
  if i == xs.length() {
    return acc
  }
  return fold_sum(xs, i + 1, acc + xs[i])
}
```

`sum_tagged(whole)` 答出 6。

### 比较器与回调

*已探测。* `Block` 指名一个函数值。比较器交给一个手写的归并排序
(`def merge_sort(items Array, less Block) Array`)，既可以作尾随块，
也可以作普通的按位置参数;它给 class 实例排序，同给数字排序一样
容易：

```emo
const asc = merge_sort([5, 3, 9, 1, 7], -> (a Int64, b Int64) { return a < b })
const desc = merge_sort([5, 3, 9, 1, 7]) -> (a Int64, b Int64) {
  return a > b
}
const by_prio = merge_sort(ts, -> (x Task, y Task) { return x.prio() < y.prio() })
```

`ts` 是四个 `Task` 实例，优先级依次为 2、1、3、0。三者分别答出
`[1, 3, 5, 7, 9]`、`[9, 7, 5, 3, 1]`，以及名字 `d`、`a`、`b`、`c`。
在 `merge_sort` 内部，比较就是调用 `less(right[j], left[i])`。

class 可以把一个块存进字段——`def init(less Block)` 配
`self.less_fn = less`——再经一个局部绑定调用它：`const f =
self.less_fn`，然后 `f(a, b)`。这样构造的一个选取器，在「大于」
比较器下从 3 和 9 中答出了 9。

*据文档。* `Array.sort()` 不接受比较器，只排可比较的基本类型
([syntax.md](intro/syntax.md)，可变性一节)，所以给其他任何东西排序
都得手写。

### 以数组为底的结构

*已探测。* 定长 `Array` 的槽位可以原地写入。这承载了并查集——一个
parent 数组加一个 rank 数组——以及二叉堆，只要先有一个可增长的向量。
这个向量是手写的：容量翻倍，存进一个 `Box`：

```emo
class Vec {
  def init() {
    self.len_c = Box.new(0)
    self.buf_c = Box.new(zeros(4))
  }

  def get(i Int64) Int64 {
    return self.buf_c.read()[i]
  }

  def set(i Int64, v Int64) {
    const buf = self.buf_c.read()
    buf[i] = v
  }

  def push(v Int64) {
    const n = self.len_c.read()
    const buf = self.buf_c.read()
    if n == buf.length() {
      const big = zeros(buf.length() * 2)
      for var i = 0; i < n; i = i + 1 {
        big[i] = buf[i]
      }
      self.buf_c.replace(big)
    }
    const cur = self.buf_c.read()
    cur[n] = v
    self.len_c.replace(n + 1)
  }

  def pop() Int64 {
    const n = self.len_c.read()
    const v = self.buf_c.read()[n - 1]
    self.len_c.replace(n - 1)
    return v
  }
}
```

`zeros(n)` 用 `n` 个零填满一个 `ArrayBuilder[Int64]`，答出
`to_array()`。

在 `Vec` 之上，一个最小堆压入 5、1、9、3、7、2，依次弹出得到
`[1, 2, 3, 5, 7, 9]`。一个六个元素的并查集对「0 与 2」、「0 与 4」、
以及——把 4 并入 0 之后——「4 与 3」依次答出 `true`、`false`、
`true`。同一个堆改用 `Map` 作按下标寻址的存储——长度放在一个 `Box`
里，不用维护容量——弹出结果相同。这些全都是为 `Int64` 写的;原因见
缺口 1。

## 语言拒绝的

### 1. 没有泛型定义，也没有「任意类型」的名字

*已探测。* class 不能带类型参数。语法层没有这种写法——对

```emo
class Stack[T] {
```

它答出：

```
error[E2001]: expected `{`, found `[`
```

在类型标注里，`Unknown` 与 `Any` 都是未知类型：

```emo
def pass_unknown(v Unknown) Unknown {
  return v
}

def pass_any(v Any) Any {
  return v
}
```

```
error[E4005]: unknown type `Unknown`
error[E4005]: unknown type `Any`
```

各报两条，每个标注一条。

唯一能解析到检查器开放类型的名字是 `Block`
(`src/emo_check/emo_check.ml` 中的 `decl_to_type`：
`Ast.Named_type "Block" -> Unknown`)，而 `Block` 类型的参数接收任意
值：

```emo
def pass_block(v Block) Block {
  return v
}

println(pass_block(7))
println(pass_block("seven"))
```

```
7
seven
```

所以元素类型无关的容器是写得出来的。一个以 `List` 为底的栈，带
`def push(v Block) List` 和 `def pop() Block`，收下了 `1`、`"two"`、
`true`，又原样交回。代价是元素类型：从容器读出的值没有类型，对它的
错误使用只会在运行期被发现。那个栈顶上是 `"two"` 时：

```emo
const n = s.pop()
println(n.length())
println(n + 1)
println(n.substring(0, 1))
```

`emo check` 以 0 退出。程序打印 `3`，然后停下：

```
runtime error: operator `+` expects two numbers or two strings, got String and Int64
```

*据文档，未探测。* 宏补不上这个缺口。`Syntax` API 能构造
def——`Syntax.new_def`，签名用 `Syntax.new_param` 与
`Syntax.named_type`——也能用 `Syntax.with_methods` 给 class 追加方法。
它没有构造 class 的手段([macro-guide.md](macro-guide.md))。

### 2. 没有可空引用，身份只能显式给

*已探测。* `BstNode.new(7) == BstNode.new(7)` 答出 `true`：实例上的
`==` 是结构比较，所以相等性说不出两个绑定是否抵达同一个节点。并且
「没有子节点」没有直接的写法。上面那棵树用一个装着空
`Array[BstNode]` 的格子来表达「没有左子节点」——一个 `Box`、一个
`Array`、再加元素：为一个可空指针包了三层。

*据文档。* `dom` 包用的是同样的形状。元素的父节点是持在一个 `Box`
里的 `parent_e Array[Node]`，数组为空时 `parent()` 答出
`(R.error, reason)`;节点的 `nid` 是「两个节点借以比较的身份」
(`stdlib/registry/dom/0.1.0/dom.emo`)。而类型解析器没有任何表示
缺席值的词：`decl_to_type` 一个也解析不到。

### 3. 没有可增长、又能随机访问的序列

*已探测。* 两个可增长的序列各差一步操作。`ArrayBuilder` 能增长、
能按下标读，但不能写：

```emo
const b ArrayBuilder[Int64] = ArrayBuilder.new()
b.push(3)
b.set(0, 9)
b[0] = 9
```

```
error[E4001]: NoMethodError: `ArrayBuilder[Int64]` has no method `set`
error[E4004]: `a[i] = v` assigns into an Array, got ArrayBuilder[Int64]
```

`List` 能在两端增长、能弹出，但不能按下标读：

```emo
const q = List.new([1, 2, 3])
println(q.get(1))
```

```
error[E4001]: NoMethodError: `List[Int64]` has no method `get`
```

动态数组、定义域会增长的堆、原地排序——每一个都需要一个既增长又能
寻址自身元素的序列，而这样的序列不存在。上面的 `Vec` 是替身;它的
代价在下文量过。

### 4. Map 的键只有六种基本类型

*已探测。* 实例作键会被拒绝。编译期，当键的类型可证明时：

```emo
const m = {Point.new(1, 2): "a"}
```

```
error[E4020]: map keys must be String, Int64, Byte, Bool, Char, or Float64; got main.Point
```

运行期，当 map 是渐进类型时——`Map.new()`，然后 `set`。这时
`emo check` 以 0 退出，程序停下并打印：

```
runtime error: a map key must be a String, Int64, Byte, Bool, Char, or Float64
```

文档里的规则对每个 map 都是同样六种类型([syntax.md](intro/syntax.md)，
Maps 一节);探测的是实例这种情形。以其他任何东西为键的哈希映射或
集合，没有直接的写法。

### 5. `case` 拆不开 class

*已探测。* 模式匹配 enum 成员、字面量、元组和 `_`。class 的形状
不在其中：

```emo
case t {
  Branch(l, r) then {
    println(l + r)
  }
}
```

```
error[E2007]: enum members are matched by qualified name
```

模式下面的标注写的是「write `Color.red`, not a bare type name」。
实例要经它的方法拆开，前面先来一次 `is()` 收窄。

## `c` 目标在运行期的表现

### 环不会被回收 —— 运行时的模型就是这么定的

*已探测，在 `c` 与 `ocaml` 上。* 探测的每次迭代构造两个节点，把
`a` 链到 `b`;环形的形式下再把 `b` 链回 `a`。迭代过后什么都不留：

```emo
def churn(n Int64, cyclic Bool) Int64 {
  var last = 0
  for var i = 0; i < n; i = i + 1 {
    const a = Node.new(i)
    const b = Node.new(i)
    a.set_peer(b)
    if cyclic {
      b.set_peer(a)
    }
    last = a.key()
  }
  return last
}
```

`Node.set_peer` 把 `[p]` 写进 `init` 里创建的一个 `Box`——就是缺口 2
那种可空链接的形状。峰值常驻内存，取自 `/usr/bin/time -l`：

| 丢弃的对数 | `c`，单向 | `c`，环形 | `ocaml`，单向 | `ocaml`，环形 |
| --- | --- | --- | --- | --- |
| 200 000 | 10.3 MB | 68.1 MB | — | — |
| 2 000 000 | 10.3 MB | 588.7 MB | 6.5 MB | 6.6 MB |

在 `c` 上，单向的形式保持平稳，环形的形式每丢弃一对就增长约 290
字节。在 `ocaml` 上两种都平稳。有一个读数变过：`c` 环形一格在
200 万对时，六次运行里五次是 588.7 MB，一次是 436.0 MB;探测没有
追查这个差别。

这是已记录的模型，不是缺陷。`c` 运行时带着「the
reference-counting discipline over the identity-bearing objects」
([c-backend.md](c-backend.md)，运行时一节)，而
[gc-heap.md](gc-heap.md) 直接写明了后果：「引用计数永远收不回环」。
`gc` 包正是为这个诉求而生——一个用 Emo 写的 mark-sweep 堆，其收集器
能走环——但只有解释器运行、`c` 与 `riscv64` 接纳它的门;其余目标都在
检查期拒绝(E4032)。探测补上的是测量，以及目标之间的一处差别：
探测的这两个里，`c` 留着环，`ocaml` 不留。

于是，一种结构的全部意义就在反向边上的——双向链表、带父指针的
树、图——在 `c` 上有三条路：任由丢弃的部分留下，代价如上所量;住进
能走环、但只被三个目标接纳的 `gc` 堆;或者铺成按下标寻址的平行数组，
让任何引用都闭不成环。探测只链接了这一种形状。按同一个模型，一棵
解析出来的 `dom` 文档也是一个环——它的父节点格子指回持有该子节点的
元素——这种情形没有测。

### 递归的上限

*已探测，在 `c` 上。* 一个用循环构造的 `n` 格列表，再用第一段摘录
里那个非尾递归求和——`self.head_v + self.tail_v.sum()`，每格一帧。
`n` = 350 000 能跑到头;`n` = 400 000 以状态 139(`SIGSEGV`)退出，
标准输出与标准错误上什么都不打印。

探测没有检查崩溃本身。边界随递归深度变化，这指向原生栈;换一台
机器或一个目标，上限会落在别处。不变的是这份沉默。库无法限定深度的
遍历——用户的树有多高、用户的列表有多长——必须写成迭代;而递归版本
的失败，没给用户留下任何可读的诊断。

### 节点的代价，与手写向量的代价

*已探测，在 `c` 上。* 一个 30 万格的列表，用循环构造、用递归求和;
对照一个用 `ArrayBuilder` 构造、用循环求和的 `Array`。七次运行：

| | 格子 | `Array` |
| --- | --- | --- |
| 构造 | 20–23 ms | 7–10 ms |
| 遍历 | 25–29 ms | 1 ms |

手写的 `Vec` 对照内置，一百万个元素。八次运行：

| | `Vec` | 内置 |
| --- | --- | --- |
| 追加 | 218–238 ms | `ArrayBuilder.push`：23–27 ms |
| 按下标读 | 41–45 ms | `a[i]`：3–4 ms |

一个二叉堆，30 万次伪随机压入接 30 万次弹出：基于 `Vec` 用时
3.3–3.5 s，基于 `Map` 存储用时 5.3–5.6 s。

这些数字不是反对用 Emo 写结构的论据——30 万次堆操作三秒钟，对很多
用途是够的。但在这条路径上，内置序列抵得上大约十个手写的，而这就是
缺口 3 的代价。探测没有剖析时间花在哪里。

## 发现了，但没有修

这些探测里有一项发现，无法用已记录的决定来解释：

| 发现 | 证据 |
| --- | --- |
| `c` 目标的栈溢出是静默的 | 约 35 万个非尾递归帧处以 139 退出，输出为空 |

`CHECK.md` 与 `CHECK.done.md` 里没有哪一行提到它——两者都按
「stack overflow」「recursion depth」「recursion ceiling」「recursion
limit」「deep recursion」搜过。环的行为不在此列：它是上文的已记录
模型。渐进 map 的键在运行期才报错也不在此列，它遵循检查器的规则：
诊断只在可证明之处报告([type-system.md](intro/type-system.md))。

## 这对标准库意味着什么

这是评估，不是决定。

- **建在定长 `Array` 上的结构，语言现状就能承载。** 并查集与二叉堆
  已探测。树状数组(Fenwick tree)或线段树会落在同样两样东西上——
  构造时定好尺寸的数组，和原地的槽位写入。六种基本类型键的集合，
  就是一个配占位值的 `Map`(未探测)。
- **想要带反向边的节点的结构，先要做布局决定。** 有序映射或有序
  集合、跳表、双向链表、LRU 缓存、图：每一个都撞上缺口 2，在 `c`
  上还撞上环的模型。两者都避开的布局是按下标寻址的 arena——节点是
  平行数组的行，链接是一个 `Int64`，缺席的链接是一个哨兵值——而它
  又依赖缺口 3 里缺的那个序列。
- **以基本类型之外的东西为键的结构没有直接的写法**(缺口 4)。键的
  字符串编码，或一张 id 到行的表，可以顶替。
- **元素类型能被检查器检查、且对任意元素类型都成立的容器，写不
  出来**(缺口 1)。今天的选项是每种元素类型抄一份，或者用
  `Block` 类型的元素并放弃检查。

## 留给之后的决定

1. **先做哪个：在限制之内写结构，还是先给语言加机制。** 现在的
   限制允许今天先落一批以数组为底的结构。缺口 1 闭合之前，泛型
   容器不存在。
2. **`ArrayBuilder` 是否增加 `set` 与 `pop`**，这会闭合缺口 3，给
   堆、动态数组和原地排序一个内置序列。
3. **「任意类型的值」是否得到一个自己的名字**，让容器不必再为它
   借用 `Block`。
4. **静默的栈溢出记在哪里**：`CHECK.md` 里的一行、上限处的一条
   诊断，或者两者都要。

## 探测索引

| 探测 | 展示什么 | 结果 |
| --- | --- | --- |
| `class Stack[T]` | class 上的类型参数 | E2001 |
| `Unknown`、`Any` 标注 | 声明一个开放类型 | E4005 |
| `Block` 类型的参数 | 接收任意值的参数 | 能跑;读出的值不被检查，误用是运行期错误 |
| cons 列表 | 递归的 interface 藏在两个值类型的 class 之后 | 能跑;新格子不改动旧列表 |
| `Box` 格子搜索树 | 经 `Box` 得到的身份与环;结构性的 `==` | 能跑，中序正确;两个节点 `==` |
| `ArrayBuilder.set`、`b[0] = 9` | 写 builder 的槽位 | E4001、E4004 |
| `List.get` | 按下标读 list | E4001 |
| class 作 `Map` 的键 | 键的规则 | 可证明时 E4020;渐进 map 下是运行期错误 |
| 带 `Block` 的归并排序 | 比较器、存在字段里的块、给实例排序 | 能跑 |
| `Leaf`/`Branch`、带标签元组 | 两种变体写法;`is()` 收窄 | 能跑;不可能的收窄报 E4011 |
| `Branch(l, r)` 模式 | 在 `case` 里拆 class | E2007 |
| `Vec`、堆、并查集 | 以数组为底的结构 | 能跑，结果正确 |
| 以 `Map` 为底的堆 | `Map` 作按下标寻址的存储 | 能跑，结果正确 |
| 递归深度 | `c` 上非尾递归的上限 | 35 万能跑;40 万以 139 退出，静默 |
| 节点churn | `c` 与 `ocaml` 上的环回收 | `c` 随环增长，`ocaml` 平稳 |
| 向量吞吐 | `Vec` 对照 `ArrayBuilder` 与 `Array` | 追加约慢 9 倍，读约慢 12 倍 |
