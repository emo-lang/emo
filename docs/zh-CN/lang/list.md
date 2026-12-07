# List

`List` 是原地修改的双端队列：两端都能 push、都能 pop。`ArrayBuilder` 只增长、只交出数组，`List` 则是元素会再离开的容器——队列、栈、工作清单。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `List.new(array)` | `List` | 把数组的元素从前到后拷贝进一个全新的双端队列 |
| `q.push_front(x)`、`q.push_back(x)` | `List` | 在一端插入并返回该列表，所以可以连写 |
| `q.pop_front()`、`q.pop_back()` | 元素 | 移除该端的元素并返回它 |
| `q.length()` | `Int64` | 元素个数 |

类型写作 `List[T]`，`T` 是元素类型。两端就是全部接口：没有索引——`q[0]` 是编译错误——也没有 `get`。

`List` 在每个宿主目标上都能跑；`riscv64` 目标尚未支持。

## 队列

先进先出：从后端进，从前端出。

```emo run id=list-queue
const q = List.new([])
q.push_back("a")
q.push_back("b")
q.push_back("c")
println(q.pop_front())
println(q.pop_front())
println(q)
```

```output
a
b
List[c]
```

## 栈

后进先出：进出都是同一端。

```emo run id=list-stack
const s = List.new([1, 2, 3])
println(s.pop_back())
s.push_back(4)
println(s.pop_back())
println(s)
```

```output
3
4
List[1, 2]
```

## 工作清单

`List` 是一个有许多名字的对象，所以循环可以原地把它清空：

```emo run id=list-worklist
const todo = List.new([3])
todo.push_front(2).push_front(1)
println(todo)
while todo.length() > 0 {
  println(todo.pop_back())
}
```

```output
List[1, 2, 3]
3
2
1
```

`println` 把列表渲染成 `List[...]`，元素以逗号分隔。

## 数组只是来源

`List.new` 只取一次数组，之后不保留它的任何东西：两者永远看不到彼此的修改。这与 `ArrayBuilder.to_array` 恰好相反，后者是在元素*出去*的路上拷贝。

```emo run id=list-copy
const src = [1, 2]
const q = List.new(src)
q.push_back(3)
println(src)
println(q)
```

```output
[1, 2]
List[1, 2, 3]
```

## 元素类型

`List.new([1, 2])` 从第一行起就是 `List[Int64]`，每一条 push 都按它检查：

```emo no-run id=list-push-refuses
const q = List.new([1, 2])
q.push_back("x")    // error[E4004]: `push_back` expects Int64, got String
```

由空数组得到的列表还没有元素类型，它的 push 不受检查，直到有声明确定它——在绑定上，`const q List[Int64] = List.new([])`，或在参数上，`def drain(q List[Int64])`。裸 `List` 参数接受任何元素。

列表不要求元素是同一个类型：由空数组出生的列表接受任何种类的元素。`List.new` 读取的那个数组是数组字面量，只认一个元素类型，所以元素种类不同的列表从空列表开始，逐个 push 进去：

```emo run id=list-unlike
const q = List.new([])
q.push_back(1)
q.push_back("two")
println(q)
```

```output
List[1, two]
```

## 相等与别名

`==` 逐元素比较，别名看得见每一次 push 与 pop：

```emo run id=list-equal
const a = List.new([1, 2])
const b = List.new([1, 2])
println(a == b)
b.push_back(3)
println(a == b)
const same = a
same.push_back(3)
println(a == b)
```

```output
true
false
true
```

通过参数 pop 的函数，清空的是调用者的列表：

```emo run id=list-drain
def drain(q List[Int64]) Int64 {
  var sum = 0
  while q.length() > 0 {
    sum = sum + q.pop_front()
  }
  return sum
}

const q = List.new([1, 2, 3])
println(drain(q))
println(q.length())
```

```output
6
0
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `List.new()` | `` `List.new` expects 1 argument, got 0 ``（E4009） | 检查时 |
| `List.new("nope")` | `` `List.new` expects an Array, got String ``（E4004） | 检查时 |
| `q[0]` | `` List[Int64] does not support indexing ``（E4004） | 检查时 |
| `q.get(0)` | `` NoMethodError: `List[Int64]` has no method `get` ``（E4001） | 检查时 |
| 对空列表 `q.pop_front()` | `` `pop_front` on an empty List ``（E3004） | 运行时 |

对空列表 pop 是唯一的运行时错误：先测 `q.length() > 0`，就像上面的工作清单与清空函数那样。

## 跨进程

把列表发给另一个进程，送达的是快照副本；发送者其后的 push 留在它自己手里。

```emo run id=list-send
def sender(boss Pid, q List) {
  q.push_back(2)
  boss <- q
  q.push_back(3)
  boss <- q
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, List.new([1]))
take()
take()
```

```output
List[1, 2]
List[1, 2, 3]
```

## 选择容器

- 收集元素、作为一个数组交出去：`ArrayBuilder`。
- 一串按自己的顺序离开的值——队列、栈、工作清单：`List`。
- 按位置访问的固定一组：`Array`。

## 参见

- `emo man array_builder`——会增长的那个
- `emo man array`——`List.new` 读取的定长数组
