# Tuple

元组是任意类型值的固定一组——`(1, "one")`——一旦建立便不可变。它是函数一次返回多个值的办法。

## 接口

| 写法 | 是什么 |
| --- | --- |
| `(a, b, c)` | 一个元组值；每个元素可以是任何类型 |
| `t[i]` | `i` 处的元素，从 0 计数——下标是字面量，编译期检查 |
| `t.length()` | 元素个数，一个 `Int64` |
| `const (a, b) = t` | 解构：把每个名字绑定到对应的元素 |

类型写作 `(Int64, String)`——元素类型按顺序写在括号里。元组不会变：没有 `t[i] = v`，没有 `append`，也没有 `sort`。元组不是数组。

## 读元组

```emo run id=tuple-read
const pair = (1, "one")
println(pair)
println(pair.length())
println(pair[0])
println(pair[1])
```

```output
(1, "one")
2
1
"one"
```

`println` 把元组渲染成 `(a, b, c)`，元素以逗号分隔，每个 String 元素都带引号并转义。

## 解构

绑定模式一行就把元组拆开：

```emo run id=tuple-destructure
const pair = (7, "seven")
const (n, label) = pair
println(n + 1)
println(label)
```

```output
8
"seven"
```

不合元组的模式，在类型说得清时是编译错误，否则是运行时错误——`case` 的规则。

## 返回多个值

函数把多个返回值声明为元组类型，并作为一个元组返回；调用者解构：

```emo run id=tuple-return
def min_max(xs Array[Int64]) (Int64, Int64) {
  var lo = xs[0]
  var hi = xs[0]
  for var i = 1; i < xs.length(); i = i + 1 {
    if xs[i] < lo {
      lo = xs[i]
    }
    if xs[i] > hi {
      hi = xs[i]
    }
  }
  return (lo, hi)
}

const (lo, hi) = min_max([4, 1, 9, 3])
println("${lo} ${hi}")
```

```output
"1 9"
```

元组也可以整个留着——`const both = min_max([7, 2])`——按下标读。

## 类型

参数与返回值声明元组的元素类型；绑定也可以，在名字上或在模式上：

```emo run id=tuple-type
const pair (Int64, String) = (7, "seven")
const (n, label) (Int64, String) = pair

def show(p (Int64, String)) String {
  return "${p[1]}: ${p[0]}"
}

println(show(pair))
println(n.to_float64())
println(label.length())
```

```output
"seven: 7"
7.0
5
```

在声明的类型之下解构出的每个名字，带着它自己那个元素的类型。

## 嵌套

元组可以装元组与数组；读取可以直接嵌套：

```emo run id=tuple-nesting
const nested = ((1, 2), (3, 4))
println(nested.length())
println(nested[1][0])
println(nested[0])
```

```output
2
3
(1, 2)
```

## 相等

`==` 逐元素比较，先比长度：

```emo run id=tuple-equal
println((1, "a") == (1, "a"))
println((1, "a") == (1, "b"))
println((1, 2) == (1, 2, 3))
```

```output
true
false
false
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| 对两个元素 `pair[2]` | `` tuple index 2 is out of bounds for (Int64, Int64) ``（E4006） | 检查时 |
| `pair[0] = 9` | `` `a[i] = v` assigns into an Array, got (Int64, Int64) ``（E4004） | 检查时 |
| `const (a, b) = (1, 2, 3)` | `` a 2-element tuple pattern cannot match (Int64, Int64, Int64) ``（E4013） | 检查时 |
| `const one = (5,)` | `` tuples do not take a trailing comma ``（E2004） | 检查时 |
| `pair.append(3)` | `` NoMethodError: `(Int64, Int64)` has no method `append` ``（E4001） | 检查时 |
| `:foreach x in pair { ... }` | `` `:foreach` expects an Array, got (Int64, Int64) ``（E4004） | 检查时 |

元组的长度编译器知道，所以越过末尾的下标在检查时抓住——数组则要到运行时。

## 参见

- `emo man Array`——槽位可变的定长序列
- `docs/intro/syntax.md`——绑定与模式
