# ArrayBuilder

`ArrayBuilder` 一次一个元素地把 `Array` 长出来。它是唯一一处事先不知道长度也能建数组的地方：收集沿途所见的循环、要到结束才知道数量的遍历。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `ArrayBuilder.new()` | `ArrayBuilder` | 出生即空的 builder；不取任何参数 |
| `b.push(v)` | `ArrayBuilder` | 把 `v` 追加到末尾，返回 builder 本身，所以 push 可以连写 |
| `b.length()` | `Int64` | 到目前为止 push 的元素个数 |
| `b.get(i)` | 元素 | 读回下标 `i` 处的元素，从 0 计数 |
| `b.to_array()` | `Array` | 一份**全新的**数组，装着到目前为止 push 的元素 |

类型写作 `ArrayBuilder[T]`，`T` 是元素类型。builder 只增长：没有 `pop`、没有 `set`、也没有 `clear`——除 push 以外的一切，都要等 `to_array()` 返回数组之后再做。

## 把数组长出来

`push` 返回 builder 本身，所以 push 可以在一行里连写：

```emo run id=array-builder-grow
const b = ArrayBuilder.new()
println(b.length())
b.push("a")
b.push("b").push("c")
println(b.length())
println(b.get(0))
println(b.get(2))
println(b.to_array())
```

```output
0
3
"a"
"c"
["a", "b", "c"]
```

`println` 把 builder 渲染成 `ArrayBuilder[...]`，元素以逗号分隔，每个 String 元素都带引号并转义：

```emo run id=array-builder-render
const b = ArrayBuilder.new()
println(b)
b.push("a")
b.push("b")
println(b)
```

```output
ArrayBuilder[]
ArrayBuilder["a", "b"]
```

## `to_array` 交出的是副本

builder 留着自己那份元素。`to_array` 之后再继续增长，不会动它已经交出去的那个数组——这正是交出去的数组可以放心保存的原因：

```emo run id=array-builder-copy
const b = ArrayBuilder.new()
b.push("a")
const first = b.to_array()
b.push("b")
println(first)
println(b.to_array())
```

```output
["a"]
["a", "b"]
```

这与 `List.new` 恰好相反，后者是在元素**进来**时拷贝。

## 在循环里收集

负责构建的函数返回 builder，或者返回 builder 交出的数组：

```emo run id=array-builder-collect
def squares(n Int64) ArrayBuilder[Int64] {
  const out = ArrayBuilder.new()
  for var i = 1; i <= n; i = i + 1 {
    out.push(i * i)
  }
  return out
}

const b = squares(4)
println(b.to_array())
println(b.length())
```

```output
[1, 4, 9, 16]
4
```

## 元素类型

元素类型有两种确定方式，而一旦确定，此后的每一条 `push` 都按它检查。

**在绑定上声明。** 类型写在绑定目标之后，与参数的写法一样：

```emo run id=array-builder-declared
const b ArrayBuilder[String] = ArrayBuilder.new()
b.push("a")
b.push("b")
println(b.to_array())
```

```output
["a", "b"]
```

**或者由第一条 push 钉住。** 没有声明类型的绑定，由第一条参数类型已知的语句级 `push` 钉住——`const kids = ArrayBuilder.new()` 之后接 `kids.push("a")`，就把 `kids` 钉成 `ArrayBuilder[String]`：

```emo no-run id=array-builder-pin-refuses
const kids = ArrayBuilder.new()
kids.push("a")
kids.push(1)    // error[E4004]: `push` expects String, got Int64
```

钉住遵循的规则：

- 钉的是被 push 链最底端那个 `const` 绑定——`kids.push("a").push("b")` 一样把 `kids` 钉住——写在 `if` 或循环体里的 push 同样钉住外层绑定。
- `if` 的两个分支共同为其后的代码确定钉住：任一分支里的 push 都钉住外层绑定，两个分支推入同一种元素类型就是那种类型，两种不同的元素类型则是 `if` 处的一条错误——`error[E4004]: the branches of this \`if\` pin \`b\` to two types: ArrayBuilder[String] in one, ArrayBuilder[Int64] in the other`。以 `return`、`raise`、`break` 或 `continue` 结尾的分支不计入：`if` 之后的代码不会在它的路径上运行。
- `var` 绑定接受任何元素类型，除非它自己声明了一个：`var b ArrayBuilder[String]` 的检查与上面的 `const` 相同。
- 写在更大表达式内部的 push 什么也不钉——只有一整条语句才是能确定绑定类型的地方：`println(b.push("a"))` 让 `b` 保持开放。
- 钉住按绑定各自进行。通过函数自己的参数 push，按该参数的类型检查；裸 `ArrayBuilder` 参数接受任何元素。

## 传递 builder

builder 是一个有许多名字的对象：函数通过参数 push 进去的，就在调用者的 builder 里。

```emo run id=array-builder-param
def fill(b ArrayBuilder[Int64], n Int64) {
  for var i = 0; i < n; i = i + 1 {
    b.push(i)
  }
}

const out = ArrayBuilder.new()
fill(out, 3)
out.push(7)
println(out.to_array())
```

```output
[0, 1, 2, 7]
```

参数的元素类型是契约的一部分——另一个元素类型的 builder 在调用处被拒绝：

```emo no-run id=array-builder-argument-refuses
def total(b ArrayBuilder[Int64]) Int64 {
  return b.length()
}

println(total(ArrayBuilder.new().push("x")))
// error[E4004]: argument `b` expects ArrayBuilder[Int64], got ArrayBuilder[String]
```

## 相等与别名

`==` 逐元素比较，从不按身份；别名就是同一个 builder，所以每一次 push 它都看得见：

```emo run id=array-builder-equal
const a = ArrayBuilder.new()
a.push(1)
a.push(2)
const b = ArrayBuilder.new()
b.push(1)
b.push(2)
println(a == b)
b.push(3)
println(a == b)
const same = a
same.push(3)
println(a == b)
```

```output
true
false
true
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `ArrayBuilder.new(1)` | `` `ArrayBuilder.new` expects no arguments, got 1 ``（E4009） | 检查时 |
| `b.push()` 或 `b.push(1, 2)` | `` `push` expects 1 argument, got 0 ``（E4009） | 检查时 |
| `b.get("0")` | `` `get` expects Int64, got String ``（E4004） | 检查时 |
| `b.length(1)` | `` `length` expects no arguments, got 1 ``（E4009） | 检查时 |
| `b.pop()` | `` NoMethodError: `ArrayBuilder[Unknown]` has no method `pop` ``（E4001） | 检查时 |
| 对两个元素 `b.get(2)` | `` index 2 is out of bounds for a length-2 ArrayBuilder ``（E3004） | 运行时 |

读已 push 前缀之外的位置——负下标同理——是运行时错误，与越界的数组下标一样。

## 跨进程

把 builder 发给另一个进程，送达的是快照副本：消息里是发送那一刻 builder 的内容，发送者继续增长自己的：

```emo run id=array-builder-send
def sender(boss Pid, b ArrayBuilder) {
  b.push(1)
  boss <- b
  b.push(2)
  boss <- b
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, ArrayBuilder.new())
take()
take()
```

```output
ArrayBuilder[1]
ArrayBuilder[1, 2]
```

第一条消息是第一次发送时的 builder；其后的 push 留在发送者手里，第二条消息带着增长后的 builder，是它自己的快照。可变性永不跨越进程边界。

从信箱取出的值没有静态类型。在 `wasm` 目标上，`to_array` 与 `push` 在这样的值上没有分发——`get`、`length` 和打印都可以——所以把它交给一个参数声明了类型的函数，那里每个方法都可用：

```emo run id=array-builder-send-typed
def sender(boss Pid, b ArrayBuilder) {
  b.push("a")
  boss <- b
}

def show(b ArrayBuilder) {
  println(b.to_array())
}

def take() {
  receive {
    got then { show(got) }
  }
}

const me = self_pid()
do sender(me, ArrayBuilder.new())
take()
```

```output
["a"]
```

## 开销

`push` 在末尾追加——底层缓冲填满时翻倍——所以构建 n 个元素的数组开销是 O(n)，`get` 读一个槽位。`to_array` 拷贝一次，每次调用一次。

要在循环里增长数组就该用这个拼写：`Array` 的 `append` 返回新数组，每次调用都复制接收者的槽位，所以用 `acc = acc.append(v)` 累积是二次方的——在 `beam` 目标上代价最高，那里按值语义组织的行通过 ETS 逐槽位复制（它的自赋值形式在数组未共享时会原地复用，但一旦有别名就会退回复制）。

## 参见

- `emo man Array`——`to_array` 返回的定长数组
- `emo man List`——原地修改的双端队列
- `docs/intro/syntax.md` 的「可变性」一节：可变值的封闭集合
