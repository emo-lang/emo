# `json` 包

标准库的 JSON 读写器，用纯 Emo 写在共享运行时之上——字节、接口，以及
`float` 包的精确十进制转换。没有针对单个目标的运行时代码：所有能
编译这门语言的目标，回答都逐字节一致。

## 使用包

```emo
import "json"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "json"` 需要在 manifest 的 `deps` 块里钉上 `"json" = "0.1.0"`。

## 值

解码得到的文档是一个 `Json`：接口之下，每种 JSON 类别对应一个 struct ——
`JsonNull`、`JsonBool`、`JsonInt`、`JsonFloat`、`JsonString`、
`JsonArray`、`JsonObject`——由 `JsonKind` 枚举区分。标量访问器直接
挂在接口上，不必先问类别就能一步取到载荷;类别不符就抛出：

```emo
def as_bool() Bool
def as_int64() Int64
def as_float64() Float64
def as_string() String
def has(key String) Bool
```

数组与对象通过 `Json` 接口上的 `items()` 和 `entries()` 直接返回系统 `Array` 值——不需要 `is()` 收窄到包装 struct（用错种类则抛出）：

```emo
const (R.ok, doc) = json.decode(text)
println(doc.get("name").as_string())
const tags Array[Json] = doc["tags"].items()   // 普通的系统 Array[Json]
println(tags.length())
for var i = 0; i < tags.length(); i = i + 1 {
  println(tags[i].as_string())
}
```

- `Json` 接口本身在数组上应答 `items() Array[Json]`，在对象上应答 `entries() Array[(String, Json)]` 和 `get(key)`（重复键取最后、缺键抛出；用错种类一律抛出）。`JsonArray` 和 `JsonObject` 仍是这两种值背后的具体 struct，供需要 `is()` 收窄的调用方使用，但通常代码完全不必写出它们的名字。
- `has(key)` 探测键是否存在且绝不抛异常：只有对象包含 `key` 时返回 `true`，缺键或值不是对象（数组、标量、`null`）时返回 `false`。形状不固定的动态消息（例如带 `event` 的 OKX 订阅确认帧与不带它的数据推送帧）可以先 `if doc.has("event")` 判断，再在分支里调用 `get(key)` 或 `doc[key]`。`get` 和 `[key]` 保持缺键严格抛出的行为。
- 每个 `Json` 都能直接索引：对象上的 `doc["name"]` 与 `get` 相同（重复键取最后、缺键抛出），数组上的 `doc[0]` 返回该 `Int64` 下标的元素（越界抛出）。两者都返回 `Json`，所以 `doc["tags"][0]` 或 `doc["city"]["name"]` 可以直接链式读取，无需 `is()` 收窄。对标量索引、对数组用非 `Int64` 键、或对对象用非 `String` 键都会抛出。（`[k]` 调用接口的 `at(key Any) Json` 方法。）
- 每个访问器都抛出普通的 Emo 异常，写明期望什么、实际是什么;
  `is_null?()` 与 `kind()` 用于不加猜测地判别。

## 解码

```emo
def decode(text String) (R, Json)
```

严格、字节级、遵循 RFC 8259：重复键在 `get` 里后者获胜，前导零与
尾逗号拒绝，`\uXXXX` 转义连同代理对一起解码成 UTF-8。一切非法输入——
包括嵌套超过 512 层、数字超出 `Int64` 或浮点范围——都以
`(R.error, reason)` 返回，而不是凭空造一个值：reason 是 String，
写明到底哪里失败、在第几个字节——`json: expected array element at
byte 3`。能装进 `Int64` 的整数解码为 `JsonInt`;带小数或指数的一律
解码为 `JsonFloat`，只做一次舍入，就近取偶——与 `strtod` 同一答案。

## 编码

```emo
def encode(v Any) String
def encode_pretty(v Any) String
```

`encode` 和 `encode_pretty` 接收 `Any`，因此 `Map`——包括类型为 `Map[Unknown, Unknown]` 的开放映射（裸 `Map` 参数或注解）——以及 `Array` 和 `List` 都能直接编码，不必先用 `Json` 工厂搭树：

```emo
var m Map = Map.new()
m.set("name", "BTC-USDT")
m.set("count", 3)
m.set("tags", ["a", "b"])
println(json.encode(m))   // {"name":"BTC-USDT","count":3,"tags":["a","b"]}
```

`Json` 值仍由自己原样写出。普通标量按类型映射（`String`、`Int64`、`Float64`、`Bool`）；容器递归转换，里面可以混放 `Json` 值和普通值。Map 的键必须是 `String`；没有 JSON 形状的值（如 `Bytes` 或 struct）、嵌套超过 64 层（例如循环引用）或非有限浮点都会直接抛出——编码从不猜测，也不静默丢弃值。

`encode` 是紧凑形式;`encode_pretty` 用两空格缩进。字符串转义
`"`、`\` 与控制字符(`\b \f \n \r \t` 用短形式，其余用 `\u00xx`);
其余内容按其本来的 UTF-8 直通。整数走 `Int64.to_string`。浮点打印
"读回来逐位相同"的最短十进制——`0.1`、`3.141592653589793`、
`5.0e-324`——并且始终看得出是浮点(`1.0`，绝不是 `1`)，因此
编码 → 解码 → 编码是恒等变换，值与类别都不变。非有限浮点抛出：
JSON 没有它的拼法。

## 构造值

工厂函数与类别一一对应;对象的键值用显式数组传入：

```emo
const doc = json.object([
  ("name", json.string("王晓明")),
  ("age", json.int64(28)),
  ("tags", json.array([json.string("a"), json.null()])),
])
println(json.encode_pretty(doc))
```

## 错误

分界遵循标准库的约定。非法输入——数据可以是任何东西——是 `decode`
返回的值 `(R.error, reason)`，reason 是 String，写明到底哪里失败
(解码时还带字节偏移)：用 `case` 匹配它，不要猜。访问器类别不符、
键缺失、把非有限浮点交给 `encode`，是调用方对文档的错误断言——
这些抛出，终结进程。没有错误码，没有 nil。
