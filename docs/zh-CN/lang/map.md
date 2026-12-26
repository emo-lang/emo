# Map

`Map` 是可变、保持插入序的哈希表：按键存值，顺序是各键首次插入的顺序。

## 接口

| 写法 | 返回 | 做什么 |
| --- | --- | --- |
| `{ "a": 1, "b": 2 }` | `Map` | 字面量；每一对是一个键与一个值 |
| `Map.new((k1, v1), (k2, v2))` | `Map` | 从 `(key, value)` 对构建；`Map.new()` 是空 map |
| `m.get(k)` | 值 | `k` 处的值——键不存在是运行时错误 |
| `m.set(k, v)` | `Map` | 插入或替换，返回该 map |
| `m.has(k)` | `Bool` | 键是否存在 |
| `m.remove(k)` | `Map` | 移除该键并返回 map；键不存在则什么也不变 |
| `m.length()` | `Int64` | 条目个数 |
| `m.keys()`、`m.values()` | `Array[K]`、`Array[V]` | 按插入序 |

类型写作 `Map[K, V]`。键是六种标量之一——`String`、`Int64`、`Byte`、`Bool`、`Char`、`Float64`；其他任何类型都是错误。索引被拒绝——`m["k"]` 编译不过——因为 `get` 才是决定「键不存在时怎么办」的那道门。

## 字面量

```emo run id=map-literal
const ages = { "alice": 30, "bob": 25 }
println(ages.get("alice"))
println(ages.length())
println(ages.keys())
println(ages.values())
```

```output
30
2
["alice", "bob"]
[30, 25]
```

## `set`、`has` 与 `remove`

`set` 返回 map，所以改动可以就地打印。替换保持键原来的位置：

```emo run id=map-set
const ages = { "alice": 30 }
ages.set("bob", 25)
ages.set("alice", 31)
println(ages.has("bob"))
println(ages.has("carol"))
println(ages.remove("alice"))
println(ages.remove("carol"))
```

```output
true
false
{"bob": 25}
{"bob": 25}
```

`println` 把 map 渲染成 `{key: value, ...}`，按插入序，每个 String 键和值都带引号并转义。

## 插入序

一个键在更新后仍保持首次插入的位置；被移除的键再回来，就是新键：

```emo run id=map-order
const m = Map.new(("a", 1), ("b", 2), ("c", 3))
m.remove("b")
m.set("d", 4)
m.set("a", 10)
println(m.keys())
```

```output
["a", "c", "d"]
```

## 缺失的键

对不存在的键 `get` 是运行时错误，所以只要键可能缺失，就先问 `has`：

```emo no-run id=map-missing
const ages = { "alice": 30 }
println(ages.get("bob"))    // at the run: error[E3004]: no key "bob" in this Map
```

```emo run id=map-has
const ages = { "alice": 30 }
if ages.has("bob") {
  println(ages.get("bob"))
} else {
  println("no bob")
}
```

```output
"no bob"
```

## 字符串以外的键

六种标量中的任何一种都能当键，混合键的 map 也很平常：

```emo run id=map-int-keys
const by_code = Map.new((200, "ok"), (404, "missing"))
by_code.set(500, "server error")
println(by_code.get(404))
println(by_code.keys())
```

```output
"missing"
[200, 404, 500]
```

## 遍历条目

`keys()` 返回数组，所以用 `for` 循环来遍历：

```emo run id=map-iterate
const ages = { "alice": 30, "bob": 25 }
const names = ages.keys()
for var i = 0; i < names.length(); i = i + 1 {
  println("${names[i]} is ${ages.get(names[i])}")
}
```

```output
"alice is 30"
"bob is 25"
```

## 类型

字面量从条目得出 map 的类型——`{ "alice": 30 }` 是 `Map[String, Int64]`——`set` 按它检查：

```emo no-run id=map-set-refuses
const ages = { "alice": 30 }
ages.set("bob", "twenty")    // error[E4004]: `set` expects Int64, got String
```

map 不要求值是同一个类型。值各不相同的字面量是一个任意值的 map，从它读出的值和写进它的值都不受检查：

```emo run id=map-unlike-values
const entry = { "name": "alice", "age": 30, "admin": true }
entry.set("note", "pending")
println(entry.get("name"))
println(entry.get("age") + 1)
```

```output
"alice"
31
```

异构的 Map 没有键或值的元素类型，所以 `keys()` 与 `values()` 拒绝它——数组永远只装一种已知元素类型。要枚举它，就声明 Map 的类型（`Map[String, Int64]`），或者用 `get` 逐项读取：

```emo no-run id=map-values-refuses
const entry = { "name": "alice", "age": 30 }
const vs = entry.values()    // error[E4004]: `values` needs a Map whose value type is known; declare it, e.g. `Map[String, Int64]` — a heterogeneous Map has no value element type
```

空着建出来的 map 从声明取类型——绑定的，`const ages Map[String, Int64] = Map.new()`，或参数的：

```emo run id=map-param
def bump(scores Map[String, Int64], name String) Map[String, Int64] {
  if scores.has(name) {
    return scores.set(name, scores.get(name) + 1)
  }
  return scores.set(name, 1)
}

const scores = Map.new()
println(bump(scores, "ada"))
println(bump(scores, "ada"))
println(scores)
```

```output
{"ada": 1}
{"ada": 2}
{"ada": 2}
```

map 是同一个对象：`bump` 通过参数 set 进去的，就在调用者的 `scores` 里。裸 `Map` 参数接受任何键与值。

## 经 `get` 取到的值

元素赋值的基座只能是一个名字或字段链，所以要原地修改一个值，先把它绑定出来：

```emo run id=map-nested
const table = { "rows": [1, 2] }
const rows = table.get("rows")
rows[0] = 9
println(table.get("rows"))
```

```output
[9, 2]
```

## 相等

`==` 比较条目，与顺序无关：

```emo run id=map-equal
println({ "a": 1, "b": 2 } == Map.new(("b", 2), ("a", 1)))
println({ "a": 1 } == { "a": 2 })
```

```output
true
false
```

## 什么会被拒绝

| 写法 | 诊断信息 | 时机 |
| --- | --- | --- |
| `ages["alice"]` | `` a Map does not support indexing; use `get` ``（E4004） | 检查时 |
| 在 `Map[String, Int64]` 上 `ages.get(1)` | `` `get` expects String, got Int64 ``（E4004） | 检查时 |
| `Map.new("a")` | `` `Map.new` takes (key, value) pairs, got String ``（E4009） | 检查时 |
| `ages.delete("alice")` | `` NoMethodError: `Map[String, Int64]` has no method `delete` ``（E4001） | 检查时 |
| 在开放的 map 上 `m.set([1], "x")` | `` a map key must be a String, Int64, Byte, Bool, Char, or Float64; got Array ``（E3001） | 运行时 |
| `m.get("absent")` | `` no key "absent" in this Map ``（E3004） | 运行时 |

## 跨进程

把 map 发给另一个进程，送达的是快照副本；发送者其后的修改留在它自己手里。

```emo run id=map-send
def sender(boss Pid, m Map) {
  m.set("sent", true)
  boss <- m
  m.set("after", true)
  boss <- m
}

def take() {
  receive {
    got then { println(got.keys()) }
  }
}

const me = self_pid()
do sender(me, Map.new())
take()
take()
```

```output
["sent"]
["sent", "after"]
```

## 参见

- `emo man Array`——`keys()` 与 `values()` 返回什么
- `emo man List`、`emo man ArrayBuilder`——另外的可变容器
