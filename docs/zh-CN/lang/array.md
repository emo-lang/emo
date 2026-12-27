# Array

`Array` 是定长序列，元素槽位可原地修改。长度永不改变：变换数组的操作返回新数组。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `[a, b, c]` | `Array` | 字面量；`[]` 是空数组 |
| `a[i]` | 元素 | 读槽位 `i`，从 0 计数 |
| `a[i] = v` | — | 把 `v` 写入槽位 `i`；数组的每个持有者都看得见这次写入 |
| `a.length()` | `Int64` | 槽位个数 |
| `a.append(v)` | `Array` | 一个**新**数组，`v` 在末尾；接收者不动 |
| `a.sort()` | `Array` | 一个**新**的升序数组；接收者不动 |
| `a.map(f)` | `Array` | 一个**新**数组，装着块返回值；接收者不动 |
| `a.select(f)` | `Array` | 一个**新**数组，装着 `f` 返回 `true` 的元素；接收者不动 |
| `a.reduce(initial, f)` | 初始值的类型 | 从 `initial` 起从左到右用 `f(acc, element)` 折叠；空数组返回 `initial` |
| `a.join(sep)` | `String` | 用 `sep` 连接各元素得到的字符串；仅限 `Array[String]` |

类型写作 `Array[T]`，`T` 是元素类型。`Array` 没有裸拼写：数组永远只装一种已知元素类型的值，所以裸 `Array` 在检查时被拒绝。`Array[Block]` 装回调。`Array[Any]` 用顶类型作元素类型，因此在该声明下写的字面量可以混用元素类型：`const a Array[Any] = [1, "two"]`。读出的元素是 `Any`，只有在 `is` 测试窄化后才能使用。

## 读写槽位

```emo run id=array-read-write
const xs = [3, 1, 4]
println(xs.length())
println(xs[0])
xs[1] = 10
println(xs)
```

```output
3
3
[3, 10, 4]
```

`const` 固定的是绑定，不是槽位：用 `const` 绑定的数组照样能通过 `a[i] = v` 写入。索引是只有数组才有的形式——对元组或别的任何东西用，都是编译错误。

## 变换返回新数组

`append`、`sort`、`map` 与 `select` 从不动接收者：

```emo run id=array-transform
const xs = [3, 1, 4]
println(xs.append(5))
println(xs.sort())
println(xs)
```

```output
[3, 1, 4, 5]
[1, 3, 4]
[3, 1, 4]
```

`sort` 给可比较的标量排序——`Int64`、`Float64`、`String`、`Byte`、`Char`、`Bool`——而且需要知道自己在给哪一种排序。空字面量没有元素类型可读，所以在绑定上声明：

```emo run id=array-sort-empty
const a Array[Int64] = []
println(a.sort())
println(["pear", "fig", "apple"].sort())
```

```output
[]
[apple, fig, pear]
```

其他任何东西的数组——实例、没有声明类型的空字面量——在检查时被拒绝。

## 映射、筛选与归约

这三个函数式形式按顺序遍历数组，从不动它。`map` 对每个元素调用一次块，把元素作为唯一参数传入，并把返回值收进一个新数组：结果数组的元素类型就是块的返回类型，所以 `map` 能把 `Array[Int64]` 变成 `Array[String]`。`select` 接受返回 `Bool` 的块，把返回 `true` 的元素按原顺序、原元素类型收进新数组：

```emo run id=array-map-select
const xs = [1, 2, 3, 4]
const doubled = xs.map() -> (n Int64) { return n * 2 }
println(doubled)
println(xs.map() -> (n Int64) { return "item ${n}" })
println(xs.select() -> (n Int64) { return n % 2 == 0 })
println(xs.map(-> (n Int64) { return n + 1 }).select() -> (n Int64) { return n > 2 })
println(xs)
```

```output
[2, 4, 6, 8]
[item 1, item 2, item 3, item 4]
[2, 4]
[3, 4, 5]
[1, 2, 3, 4]
```

`reduce(initial, f)` 从显式的初始值开始折叠：`f` 接收两个参数——累积值和下一个元素——并返回下一个累积值，其类型必须 conform `initial` 的类型。空数组直接返回 `initial`，不调用 `f`。`f` 可以写成尾随块、内联箭头块、具名函数或 `const` 块：

```emo run id=array-reduce
def add(acc Int64, n Int64) Int64 {
  return acc + n
}

const xs = [1, 2, 3, 4]
println(xs.reduce(0) -> (acc Int64, n Int64) { return acc + n })
println(xs.reduce(10, add))
println(xs.reduce("", -> (acc String, n Int64) { return "${acc}${n}" }))
const empty Array[Int64] = []
println(empty.reduce(7, add))
```

```output
10
20
1234
7
```

检查器直接读取回调的参数类型与返回类型：装不下数组元素的参数类型、非 `Bool` 的 `select` 块、不返回值的 `map` 块，或与 `initial` 不一致的 `reduce` 返回类型，都会在检查时拒绝（E4004）；参数个数不对的回调、实参个数不对的方法调用以 E4009 拒绝。

## 连接字符串

`a.join(sep)` 用 `sep` 连接 `Array[String]` 的各元素并返回 `String`：空数组返回 `""`，单元素数组原样返回该元素，空分隔符则把各段直接拼起来。与 `split("")` 不同，`join("")` 合法：

```emo run id=array-join
println(["pear", "fig", "apple"].join(", "))
println(["a", "b", "c"].join(""))
println(["a", "b", "c"].join(sep: " / "))
const empty Array[String] = []
println("<" + empty.join(",") + ">")
```

```output
pear, fig, apple
abc
a / b / c
<>
```

连接与 `append`、`sort`、`reduce` 一样做成数组的实例方法：被操作的是数组，分隔符只是参数。Emo 的类型名不是命名空间——`String.join(...)` 在检查时报 `` `String` is not defined ``（E4003）——而 `emo Name { ... }` 声明的是函数组，不会给类型附加方法。只有 `Array[String]` 能 join：其他元素类型、或元素类型尚未钉死的空数组都会在检查时被拒绝（E4004）。

## 别名共享槽位

数组是一个有许多名字的对象；通过一个名字写入，所有名字都看得见：

```emo run id=array-alias
const xs = [1, 2]
const same = xs
same[0] = 9
println(xs[0])
```

```output
9
```

## 开销

`append` 与 `sort` 在每个 target 上都会把数组的槽位复制进一个新数组：用 `acc = acc.append(v)` 在循环里增长数组，n 轮下来总共复制 `1 + 2 + … + n` 个槽位——二次方开销，而且在 `beam` 目标上代价最高，因为那里的每次槽位复制都是对数组 ETS 行的一次查找加一次插入。`beam` 目标对自赋值形状 `x = x.append(v)` 在数组未被共享时（引用计数读作 1，因此没有别名、也没有不带 claim 的 `case` 模式借用能看到旧值）会原地复用数组的行；一旦有别名，就会退回复制。在循环里构建增长中的数组，或把它沿递归往下传，请改用 `ArrayBuilder`：它的 `push` 是均摊常数时间，`to_array` 只复制一次。

## 回收

数组背后的槽位在无人再到达该数组时回收。被 `Box` 换下的数组、被 `a[i] = v` 覆盖的旧值、不再被任何绑定持有的数组——最后一个 claim 落下的瞬间，它的行就归还回去，所以「边累积边丢弃」的循环内存恒定。`Map`、`List`、`ArrayBuilder` 与 `Bytes` 同理：容器的存储随引用它的值一起活。

beam 目标上有两种形状活得比这更久：被闭包捕获的数组（或停进元组、实例字段的数组）会把槽位钉住到那个项的生命周期结束；`raise` 展开时穿过的帧，以及 `return` 从 `receive` 分支或循环体内部离开时所在的外层帧，手里仍握着的 claim 不会被释放。解释器与原生目标两者都回收；在 beam 上它们留到进程结束。

## 遍历数组

```emo run id=array-loop
const xs = [10, 20, 30]
for var i = 0; i < xs.length(); i = i + 1 {
  println(xs[i])
}
```

```output
10
20
30
```

## 行与嵌套数组

元素赋值的基座只能是一个名字或字段链，所以要往行里写，先把行绑定出来——绑定出来的行就是嵌套数组本身，不是副本：

```emo run id=array-nested
const rows = [[1, 2], [3]]
const row = rows[1]
row[0] = 30
println(rows)
println(rows[0][1])
```

```output
[[1, 2], [30]]
2
```

读取可以直接嵌套，`rows[0][1]`；写入则要求一个名字。

## 元素类型

字面量从元素得出数组的类型——`[1, 2]` 是 `Array[Int64]`——写入与 `append` 都按它检查：

```emo no-run id=array-write-refuses
const xs = [1, 2]
xs[0] = "one"    // error[E4004]: cannot assign String into an Int64 element
```

数组只装一种元素类型的值，而且这个类型在静态上已知。字面量的元素必须共享一个类型：取元素类型中第一个所有元素都 conform 的那个，所以 `[3, 1, 4]` 是 `Array[Int64]`。两个类型不同的标量、标量与实例并列、没有共同接口的两个类，以及元素类型不一致的两个容器，都在检查时被拒绝：

```emo no-run id=array-mixed
const mixed = [1, "two"]    // error[E4004]: an array's elements must share one type: the 2nd is String, the 1st is Int64
const nested = [[1, 2], ["a"]]    // error[E4004]: an array's elements must share one type: the 2nd is Array[String], the 1st is Array[Int64]
```

conform 同一个接口的类共享那个接口类型——`[Circle.new(), Square.new()]` 的每个元素都 conform `Shape` 时就是 `Array[Shape]`；元素共享不止一个接口时，要声明元素类型。检查器无法定型的值同样不能作为元素——先用 `is` 窄化再让它进数组。不同类型的一组固定值是元组。

空字面量 `[]` 没有元素可供定型：声明类型来定——绑定上（`const xs Array[Int64] = []`）、参数上（`def total(xs Array[Int64]) Int64`），或返回类型上——由空字面量起的 `const` 绑定则由它的第一次 `append` 钉死：

```emo run id=array-empty-pin
const xs = []
const ys = xs.append(1)
println(ys)
```

```output
[1]
```

在声明类型之前，开放数组的槽位不能写入，`sort` 也拒绝它。凡有为字面量声明类型的地方，每个元素还会对照声明的元素类型读一遍。

## 相等

`==` 逐槽位比较，先比长度：

```emo run id=array-equal
println([1, 2] == [1, 2])
println([1, 2] == [2, 1])
println([1, 2] == [1, 2, 3])
```

```output
true
false
false
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| 对两个槽位 `xs[2]` | `` index 2 is out of bounds for a length-2 Array ``（E3004） | 运行时 |
| 对两个槽位 `xs[2] = 3` | 同一句话（E3004） | 运行时 |
| 对元组 `pair[0] = 9` | `` `a[i] = v` assigns into an Array, got (Int64, Int64) ``（E4004） | 检查时 |
| `const xs Array = []` | `` `Array` takes one type argument: Array[T] ``（E4005） | 检查时 |
| `rows[1][0] = 30` | `` invalid assignment target ``——基座只能是一个名字或字段链（E2015） | 检查时 |
| `xs.push(2)` | `` NoMethodError: `Array[Int64]` has no method `push` ``（E4001） | 检查时 |
| `xs.select(-> (n Int64) { return n })` | `` `select` block must return Bool, got Int64 ``（E4004） | 检查时 |
| `[1, 2].join(",")` | `` `join` expects String elements, got Int64 ``（E4004） | 检查时 |

越界下标在读取与写入时同样是运行时错误。

## 跨进程

把数组发给另一个进程，送达的是快照副本；发送者其后的写入留在它自己手里。

```emo run id=array-send
def sender(boss Pid, xs Array[Int64]) {
  xs[0] = 9
  boss <- xs
  xs[1] = 8
  boss <- xs
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, [1, 2])
take()
take()
```

```output
[9, 2]
[9, 8]
```

## 增长数组

数组的长度是固定的。要事先不知道长度就建一个数组，用 `ArrayBuilder` 增长，再调用 `to_array()`。

## 参见

- `emo man ArrayBuilder`——会增长的那个
- `emo man Tuple`——不变动的固定一组
