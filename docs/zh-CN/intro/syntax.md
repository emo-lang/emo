# Emo 语法

Emo 的语法推崇显式：一切皆可见其本来面目——调用长得像调用，return 写在明处，块只有一种形状。语言设计的其余部分索引在 [`README.md`](../README.md) 中——类型系统、模块与可见性、包管理、并发、网络、原生构建、测试与配置。

- **调用总是使用紧贴被调者的显式括号。** 没有可选括号调用；每个调用都可见地是调用，让初学者读得清、解析器无需消歧。括号必须紧贴被调者——`f (a)` 中间有空格是错误，绝不是静默的调用。
- **调用可以拿一个尾随块作为最后一个参数，由箭头引入。** 紧跟右括号之后，`->` 把最后一个实参交给调用：`page(title: "Home") -> { ... }` 传零参块，`list(users) -> (user User) { ... }` 传带参块。箭头必须紧贴调用，与括号一样——这就是 UI 树与回调背后的唯一记法。裸花括号绝不附着到调用上：`page(title: "Home") { ... }` 是语法错误（E2040），指向那个花括号。每个匿名函数都带着自己的箭头——附着在调用上或独立站立——函数值因此永远可见地是函数。
- **块只有一种形式**：`{ ... }` 是语句块——def 的函数体、循环体、分支体——而匿名函数永远是 `-> { ... }` 或 `-> (x Int64) { ... }`。箭头引入它；没有参数时参数列表可省略，也可留空：`-> { ... }` 与 `-> () { ... }` 意思相同。不以 `return` 结尾的块是 Void 块；返回值的块必须在每条路径上 return。
- **函数与方法用 `def` 定义**，顶层与 struct 内统一。`def` 是箭头块的具名形式：`def total(cart Cart) Decimal { ... }` 与 `const total = -> (cart Cart) { ... }` 相配。
- **绑定分 `const`（不可变）与 `var`（可变，块作用域）**——常量与变量，顾名思义。两者都能用完整模式代替名字：`const (R.ok, body) = file.read(path)` 解构元组，不匹配的模式是运行时错误——与 `case` 无分支匹配的 scrutinee 同一条规则。单独一个 `_` 作为模式就是丢弃绑定：`const _ = os.mkdir(dir)` 求值初值但不绑定任何名字——这是为副作用而调用、有意忽略结果的可见写法——而且 `_` 不绑定名字，丢弃绑定可以重复、嵌套，不构成遮蔽。`var` 绑定不能逃出其块；在比块活得久的闭包里捕获它，是编译错误。还有一条：一个函数内一个名字只有一次声明——块内的绑定不得遮蔽同一函数已声明的名字，拒绝会点名两个 span（def 的局部遮蔽模块层的名字是普通作用域，不算遮蔽）。
- **参数可按位置或按名传递。** 给定 `def hello(name String, count Int64)`，`hello("world", 3)` 与 `hello(name: "world", count: 3)` 都是合法调用，且都按参数声明顺序读：`hello(count: 3, name: "world")` 是错误，命名参数之后再写位置参数（`hello(name: "world", 3)`）同样是错误。调用末尾的块是唯一例外——它按构造就是调用的最后一个实参，跟在箭头之后、站在实参列表之外：`page(title: "Home") -> { ... }`。内置方法与内置函数同样如此，`text.split(sep: ",")` 与 `println(value: total)`：checker 对照参数名核对名字，调用按位置绑定。具名形式是 props 与选项的自然形状。
- **操作数从左到右求值。** 调用的实参、元组或数组字面量的元素、二元运算符的操作数、插值的各部分，以及命名参数，都按书写顺序求值——在所有编译目标与解释器中都是如此——因此操作数位置上的副作用（分发 id、递增计数器）按代码读到的顺序发生。
- **类型声明为后缀，以空格分隔**：参数写作 `name String`，返回类型写作 `def full_name() String`。**参数类型永远显式；返回类型可以省略，省略即声明该函数为 Void**——省略的返回类型不是无类型，而是一个签名所能做出的最强声明。`init` 例外——它返回所构造的 struct，因此不声明返回类型。箭头块（`-> (cart Cart) { ... }`）参数总是带类型声明但返回类型推断；推断失败时，编译器报错要求显式类型声明。接口方法永远声明返回类型——签名是契约。其他位置，类型声明是可选的，`const` 与 `var` 绑定可以像参数那样在绑定目标之后写上类型：`const b ArrayBuilder[String] = ArrayBuilder.new()`、`for var i Int64 = 0; ...`。初值必须与该类型相符——`const n Int64 = "x"` 是编译错误；不写类型时，绑定取初值的类型（见[类型系统](type-system.md)）。
- **谓词方法以 `?` 结尾**：`def is_older?() Bool` 在调用处读起来自然。
- **`return` 双向服从签名。** 声明了返回类型的函数必须在每条路径上以 `return` 结束——没有"最后一个表达式即返回值"的规则，编译器拒绝任何落空的路径，裸 `return` 在需要值的地方不带值。Void 函数是精确的镜像：裸 `return` 让它提前结束，带值的 `return` 被拒绝，函数体自然结束也是正常出口。裸 `return` 同样结束模块顶层的运行——无论直接写，还是写在顶层的 `if`、`case`、`receive` 或循环里——其后的语句不再运行；带值的 `return` 在顶层被拒绝——顶层不返回任何值。
- **`if` 语句只有一种形状。** `if <cond> { ... }` 加可选的 `else { ... }`——没有 `else if`、`elif` 或任何链式形式；进一步的判断是 `else` 块内可见嵌套的 `if`。与所有控制流一样，这个 `if` 是语句。
- **单行 `if` 表达式选取一个值。** `const label = if n >= 90 { "high" } else { "low" }`——两个分支各持恰好一个表达式，分支类型必须一致(`Unknown` 静默合流)，条件是 Bool，`else` 分支不可省略。整个构造必须保持在一行内：其中任何位置的换行都是语法错误，并指向出错的记号。需要多行才能算出的值，用 `if` 语句显式计算并绑定。
- **`case` 将值与模式匹配。** 分支为 `pattern then { ... }`，首中即停，分支可带守卫：`Color.red when signal.is_bright?()`。模式包括限定名的枚举成员（`Color.red`）、在 scrutinee 类型已知为某个枚举时的前导点简写（`.red`），以及按值匹配的字面量。兜底分支是保留字 **`default`**（`default then { ... }`，不带 `when` 守卫）：`case` 中拒绝无守卫的 `_ then`（改写 `default`，或带条件的 `_ when ...` 测试分支），而 `_` 仍可在 `(R.ok, _)` 这类模式内部丢弃槽位。由于裸名与枚举成员共享小写空间，枚举类型的 `case` 拒绝顶层裸名模式——`btc` 会绑定变量并匹配一切，而不是匹配成员 `btc`——成员须写作 `.btc`（或 `Symbol.btc`），兜底须写作 `default`。非枚举 scrutinee 和元组模式内部仍允许裸小写绑定模式（`text then`、`(R.error, why)`）。在可判定的枚举 scrutinee 上，除非有 `default` 分支，否则无守卫分支必须覆盖每个成员。同一枚举成员带头多个带元组载荷的分支时，各分支声明的载荷类型必须一致——`(R.ok, 1)` 挨着 `(R.ok, "x")` 是编译错误，错误点名成员与两个载荷类型；绑定或 `_` 不声明类型，与任何形状相容。与所有控制流一样，`case` 是语句：结果通过显式 `return` 或绑定离开分支。无分支匹配的 scrutinee 是运行时错误——绝不静默跳过。
- **`:` 引入一个糖形式——编译器持有的、到既有语法的改写。** 糖是没有挣得构造身份的语法：它只是缩短普通代码本就要写出的东西，所以出厂就带标记——冒号写在表面上，展开由编译器持有。冒号后的词在编译器的糖表里查找，未知的 `:name` 是编译错误；糖形式用到的词（`chain`、`from`、`foreach`、`in`）仍是普通标识符——都没有被保留。名字已是关键字的糖则借用该词（`:raise`、`:when`），不让它退回普通标识符。（`:chain` 的成功体借用 `then`——引入所有 `case` 与 `receive` 分支体的那个保留字。）
- **`:chain` 是成功链糖。** 一串每步都必须成功的步骤，首个失败共用一个出口——这正是所有 `(R.ok, ...)` 梯子背后的形状，改写为嵌套 `case`：

  ```emo
  :chain {
    step_initialize(conn)
    (R.ok, page) from step_new_page(conn)
  } then {
    return (R.ok, page.length())
  } else {
    (R.error, why) then { return (R.error, why) }
  }
  ```

  裸行期望 `(R.ok, _)` 并丢弃载荷；`pattern from expr` 行写出期望的形状，其绑定对其后的各行与 `then` 体可见。各行按序求值；第一个不合形状的值带着实际值落入 `else` 分支，链的其余部分被跳过。`then` 在每行都匹配时运行，链的值无人使用时可省略；`else` 恰在存在可能失配的行时必须有——编译器证明各分支覆盖该步已知类型能产生的每一种失配，并把任何一行都无法触达的 `else` 当死代码拒绝；没有分支接得住的失配（检查器无法定型的那一步）就是 `case` 的不命中死亡——响亮，从不静默跳过。与所有控制流一样，链的各条路径以显式 `return` 结束。
- **`:foreach` 是元素循环糖。** `:foreach item in items { ... }` 逐个元素遍历一个 Array，改写成按下标走的 `for`：

  ```emo
  :foreach name in names {
    println(name)
  }
  ```

  被遍历的表达式在循环之前作为 `Array` 只绑定一次，因此只求值一次——绝不逐轮求值——元组等非 Array 值是编译错误（解释器在运行时遇到也会拒绝）。循环变量是元素而不是下标，每一轮都是新的只读 `const`，对它赋值是编译错误；需要下标时仍写显式 `for`。`break` 与 `continue` 与 `for` 中的行为一致，`continue` 会执行更新步。编译器生成的下标与数组绑定会避开可遍历表达式与循环体里出现过的每一个名字，因此不会遮蔽读者写下的名字。
- **`:raise` 是抛出糖。** 抛出内置异常的两种固定形状，免掉构造器的仪式——糖借用 `raise` 关键字作为自己的名字：

  ```emo
  :raise "queue drained below zero"
  :raise "connect timed out", { "op": "connect", "peer": host }
  ```

  单表达式形式改写为 `raise Exception.new(message: ...)`，双表达式形式改写为 `raise Exception.with_data(message: ..., data: ...)`。message 与逗号后的 data map 都保持在 `:raise` 所在行上，检查器像读手写的调用一样读改写后的调用——非 String 的 message 或非 Map 的 data 就是构造器的类型错误。
- **`:when` 是单步成功糖。** 一个 `(R.ok, ...)` 步骤，只在成功时运行其主体，失败则把错误交出去、绝不丢弃——糖借用分支守卫关键字 `when` 作为自己的名字：

  ```emo
  :when load_config(path) {
    config then {
      return (R.ok, config.port())
    }
  }
  ```

  它改写为 `case load_config(path) { (R.ok, config) then { ... } (R.error, why) then { return (R.error, why) } }`，错误绑定的名字由编译器选取，避开 scrutinee、模式与主体中出现过的每一个名字。该分支的模式是完整模式——绑定、元组、`_`——其绑定到达主体的方式与在 `case` 中完全一致。

  生成的错误分支按 `:when` 所在的位置把失败交出去。在 `return` 能携带值的函数里——声明了返回类型的 def、箭头块——它把 `(R.error, why)` 返回给调用方。在其它任何地方——模块的顶层、Void def——它把原因 raise 出去，即 `:raise` 的改写：失败绝不会被丢弃，程序停在 `:when` 处：

  ```emo
  :when socket.recv_message() {
    text then {
      println(text)
    }
  }
  ```

  只允许一个分支——第二个分支属于 `case`。

- **循环是 `for` 与 `while`。** `for var i = 0; i < 100; i = i + 50 { ... }` 在头部绑定索引——作用域限于循环——并有三个以 `;` 分隔的子句：init、condition、post。三个子句都不可省略；init 必须是 `var` 声明，post 是完整写出的赋值（`i = i + 1`——没有 `+=` 或 `++`）。`while cond { ... }` 只带条件、不绑定，变量在循环前声明。两者都是语句，形态与 `if` 一样无括号；`;` 只在 `for` 头部合法。`break` 跳出最近的外层循环，`continue` 跳到下一次迭代（在 `for` 中先执行 post 子句）；两者在循环外都直接报错，而且循环永远不满足声明的返回类型——函数仍然必须以 `return` 结束。对 Array 的元素循环就是上面的 `:foreach` 糖。
- **元组是 `(a, b, c)`。** 定长、异构、不可变的值，按元素比较；类型声明形式与字面量一致——`(Int64, String)`。括号规则按内容判定，没有尾逗号形式：有逗号就是元组（`()`、`(a, b)`）；括号里是单个无运算符的值，就是一元素元组（`(a)`——给单独的值加分组没有意义）；含运算符的表达式是分组（`(sum * 3)`、`x && (y || z)`）。`(a,)` 是语法错误——一元素元组写作 `(a)`——`(` 直接接着 `(` 也不行：`((x))` 永不解析；先把内层的值绑定到名字。`Map.new(("a", 1), ("b", 2))` 的成对元组是例外——每个实参的括号就是这对元组本身，不是嵌套。逗号之后的嵌套合法且永不相邻：`(a, (b, c))`。在 `case` 模式中，括号永远是元组模式，按位置解构：`(Color.red, count) then { ... }`。
- **Map 是 `{ "key": value }`** ——可变、保持插入序的哈希表。`{}` 是空 map；键与值是任意表达式，其类型在条目间按与数组元素完全相同的规则统一；键必须是可哈希的原语类型——`String`、`Int64`、`Byte`、`Bool`、`Char`、`Float64`——可证明不可哈希的键是编译错误。`Map.new(("a", 1), ("b", 2))` 从 `(key, value)` 对构建；后出现的对覆盖先出现的。方法面：`get`（键缺失是运行时错误）、`set`（插入或替换并返回 map，`m.set("a", 1).set("b", 2)` 可链式；替换保持键的位置）、`has`、`remove`（不存在时是空操作，返回 map）、`length`、`keys`、`values`——后两者按插入序返回数组。`==` 比较条目、与顺序无关；map 发给另一个进程送达的是快照副本；`m[k]` 索引是编译错误——读取的形式是 `get`。
- **命名遵循严格的大小写约定，由编译器强制。** 所有类型以大写字母开头——内置的（`String`、`Int64`、`Bool`、`Float64`、`Char`）与用户定义的（`struct Foo`、`interface Bar`）皆然。其余一切——变量、关键字、函数名——小写，且函数名只用 snake_case；不允许 camelCase。
- **字符串有双引号与反引号两种写法，插值只有一种形式。** `"hello, ${name}"`——花括号里是任意表达式，两种写法都一样。反引号字符串里的双引号直接写：`` `"foo": ${bar}` ``——`${}` 插值相同。转义是最小集 `\n \r \t \\ \' \"`，反引号字符串内再多一个 `` \` ``。单引号表示 `Char` 类型，一个 `Char` 就是一个 Unicode 标量值——码点，绝不是字节——所以 `'a'`、`'世'`、`'😀'` 各是一个 `Char`，而 `"a"` 是长度为一的 String；`Char.to_int64()` 返回该码点的 `Int64` 值。String 是 UTF-8 字节序列：`length()` 按字节计数，`substring(start, length)` 按字节偏移切分；`chars()` 则返回 `Array[Char]`，按顺序每个码点一个元素——这才是按字符而非字节遍历的写法。`chars()` 遇到非法 UTF-8 会带字节偏移报错，绝不静默修补。排序运算符（`<`、`<=`、`>`、`>=`）按字节比较两个字符串——即码点顺序，与 `sort` 的比较同规，大写先于小写，作为前缀的短串在前——字符串对数字是编译错误；`==` 与 `!=` 对两者都按内容比较。
- **`println(value)` 输出一行**——值的普通渲染加换行：String 裸输出，不带引号也不转义，与 C 的 `printf` 在 stdout 上的输出一致。每个原语都实现 `.to_string()`；struct 实例渲染为它的结构转储（`#Point(x: 1, y: 2)`，其内字符串带引号），class 实例渲染为不带 `#` 与地址的 `Node(value: 1, next: ...)`，当前路径上重复的对象打印 `<cycle>`，各目标逐字节一致。插值与容器元素用同一渲染；REPL 自己的 `= value` 回显则用 debug 形式，字符串带引号并转义。`to_string` 是普通方法—— struct 或 class 自己定义的那个只回答显式调用，从不参与值的渲染。
- **`printf(format, data)` 提供 C 风格的格式化输出。** `printf("hello: %s\n", ("world"))`——格式是 `String`，参数装进一个元组，从左到右依次消费；`printf("100%% done\n", ())` 不输出数据；`printf("%s has %d items", ("cart", 3))` 按顺序读取元组的元素。转换符与 C 一致：`%d %i %u %o %x %X` 对应 `Int64`（无符号与十六进制形式按 64 位位模式读取）、`%c` 对应 `Char`（输出它的 UTF-8 字节——一个码点）、`Byte` 或 `Int64`（一个字节，按 C 的 unsigned char 转换）、`%s` 对应 `String`、`%f %F %e %E %g %G` 对应 `Float64`，`%%` 输出字面百分号。旗标（`-`、`+`、空格、`#`、`0`）、宽度、精度遵循 C17 §7.21.6.1——`%*d` 从元组取宽度，负的 `*` 宽度表示左对齐。所有目标上的渲染逐字节一致：浮点数半途情形按偶数舍入，`%g` 按舍入后的指数切换风格。在 Emo 中没有意义的形式一律报错而非猜测——`%n`、`%p`、十六进制浮点 `%a`、长度修饰符（`ll`、`h`、`z`……）全部拒绝。data 参数必须是元组：数组或标量在检查时被拒绝。当格式与数据都是字面量（或元组的元素类型已知）时，检查器会静态核对：转换类型错误、数量错误、格式串畸形都是编译错误；动态的格式或元组留到运行时检查，不匹配是运行时错误。
- **注释是 `//` 到行尾；没有块注释。** 一个例外承载语义：首 token 是 `#` 或 `@` 的"注释"是指令而非注释——`// #macro` 把其下的 def 声明为编译期宏，`// @name` 应用一个宏，各自独占一行、紧贴其下的声明（见[宏](macros.md)）。

## 值类型（Structs）

`struct` 是不可变值类型的记法：方法住在 struct 体内，紧挨它们所属的类型。

```emo
struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def full_name() String {
    return self.name + " " + self.age.to_string()
  }

  def is_older?() Bool {
    return self.age > 35
  }
}
```

- **`init` 是字段赋值的唯一窗口。** 字段通过 `init` 内的 `self.x = ...` 诞生；在其他任何地方给 `self.x` 赋值都是编译错误。因此 struct 是不可变的值类型：实例在赋值时复制（底层写时复制），内容相等的两个实例即 `==`。`return` 永远不会终止一个 `init`——构造本身就是答案，裸 `return` 被拒绝（E4018），带值的 `return` 无处可带（E4038）。
- **`self` 隐式传入、显式使用**——签名里没有 `self`，但体内总是写明（`self.name`），字段永不与局部变量混淆。
- **方法在实例上运行。** `p.to_string()` 和 `Point.new(1, 2).norm()` 是调用方法；`Point.norm(...)` 是在 struct 自己的名字上调用，底下没有实例，是编译错误（E4036）——在接口的名字上同样如此。不需要状态的 def 声明在函数组里。有两种调用仍落在类型的名字上：构造器 `Point.new(...)` 和类型测试 `Point.is(p)`。
- **一个 struct 里每个名字只有一个 def。** 没有重载：def 只按名字区分，struct 体里已出现的名字再写第二个 def 会在原地被拒绝（E4039）——签名不参与区分；同一条规则也管着接口，接口里已声明的名字再写第二个 sig 同样被拒绝（E4039）；也管着模块顶层，模块里已有这个名字的 `def`（或 `foreign def`）时再写一个会被拒绝（E4039）。这道拒绝让各引擎不会在"哪个 def 应答调用"上分歧，也让 `c` 目标不会把两个 def 编成同一个 C 函数。
- **没有继承——单继承与多继承都没有。** 复用靠鸭子类型的函数、组合与接口，而不是 struct 层次。也没有 mixin 或 `include`：把另一个类型的方法拼进 struct 里，只是换了个拼写的继承，一样带来方法解析与命名冲突问题。也没有方法提升：一个 struct 的方法就是它 struct 体里定义的那些，形状不会从别的类型那里增长——这也是一个类型不会"意外满足"某个接口的原因。
- **struct 可以声明类型参数**，即名字之后用方括号括起的一列名字，每个都是独立的大写名字：

  ```emo
  struct Pair[K, V] {
    def init(key K, value V) {
      self.key = key
      self.value = value
    }

    def first() K {
      return self.key
    }

    def swap() Pair[V, K] {
      return Pair.new(self.value, self.key)
    }
  }
  ```

  类型参数只在该 struct 内部可见——它的签名，以及体内局部变量的标注——指明实例拿到的类型，正如 `Array[T]` 指明数组的元素。它们是声明词汇，不是泛型机制：没有约束，`def`、`interface`、`enum`、`emo` 函数组也都不声明它们（E2042）。同一列里重名是错误（E2041），用了内建类型名同样是错误（E4035）。

  使用这个 struct 时可以写出类型实参，每个参数一个、不多不少——标注里的 `Pair[Int64, String]`（否则 E4034）——也可以交给检查器：构造器的实参确定它们，所以 `Pair.new(1, "a")` 是 `Pair[Int64, String]`；裸名字则让它们保持开放（见[类型系统](type-system.md)）。

  `class` 也可以用同样方式声明类型参数（`class Box[T] { ... }`），作用域与检查规则相同；`?` 只用于具体 class 引用，不适用于裸类型参数 `T`。

## 类（Classes）

`class` 声明可变引用对象：拥有身份的值。赋值或作为参数传递会共享同一个对象；
`init` 之后字段仍可写，方法内和外部接收者（`node.left = next`）都可以赋值。

```emo
class Node {
  def init(key Int64) {
    self.key = key
    self.left Node? = P.none
    self.right Node? = P.none
  }

  def insert(k Int64) {
    if self.left == P.none {
      self.left = Node.new(k)
    }
  }
}
```

- **字段在 `init` 中诞生。** `init` 内的 `self.x = ...` 创建字段；构造之后已有
  字段可写，但 `init` 之外不能引入新字段名。`const node` 冻结的是绑定而不是
  对象。未另行声明时，字段类型取首次赋值的类型；可选类型等需要上下文的初值
  可以在首次赋值处标注：`self.left Node? = P.none`。
- **身份相等。** `==` 与 `!=` 对 class 比较身份；内容相等但对象不同的两个实例
  不相等。用户 `eq?` 方法（例如 `@eq` 生成的方法）只回答显式调用。`Box`、
  `List`、`Array` 保持结构相等；其中的 class 元素按身份比较。
- **可选引用。** `T?` 表示"`T` 或 `P.none`"，`T` 必须是具体 class 类型——
  字段、参数、返回值以及 `Array[Node?]` 等容器都可用。`P` 是只含 `P.none`
  这一成员的内置 enum；裸 `none` 仍是普通标识符。class 值不加包装地符合它的
  可选类型；`P.none` 需要可推断的可选类型上下文。用 `child == P.none`
  判断缺席，用 `if child.is(Node) { ... }` 窄化存在；`case` 模式暂不匹配可选类型。
- **环不自动回收。** class 实例沿用现有引用计数对象模型；成环的对象保留到进程
  结束。没有 tracing GC，也没有所有权/借用。跨进程发送会做快照深拷贝，保留
  消息图内的别名与环；收发双方不共享对象。
- **渲染。** class 渲染为不带地址、不带 `#` 前缀的结构转储
  （`Node(key: 1, left: <cycle>)`）；当前路径上重复的对象打印 `<cycle>`，
  各目标逐字节一致。struct 仍渲染为 `#Point(...)`；class 自己的 `to_string`
  方法只回答显式调用。
- **接口与泛型。** class 按方法形状满足接口，与 struct 一样；`is(Interface)`
  和 `is(Node)` 都能窄化；类型参数规则同 struct。没有继承。

## 接口（Interfaces）

多态是结构化的：`interface` 声明一组方法签名，任何形状匹配的 struct 或 class 都满足它——无需 `implements` 声明。

```emo
interface Greeter {
  def greet() String
}

struct English {
  def greet() String {
    return "Hello"
  }
}

def welcome(g Greeter) String {
  return g.greet()
}
```

- 接口属于消费者：实现方无需知道接口的存在。
- 接口是编译期契约：检查器在带类型声明的位置验证形状，而运行时分发保持鸭子类型，零开销。
- 每个名字一个 sig：同一接口里重复声明同一个名字会被拒绝（E4039），与 struct 的 def 同一条规则。
- 窄化只走向 struct 目标：`if g.is(English)` 在分支内把 `g` 变为 struct `English`。接口目标（`g.is(Greeter)`）是运行时的形状测试——它把 `Unknown` 值窄化为该接口，而对已有类型的值保持原类型不变，因为 Emo 没有交集类型。
- 内置类型名同样是 `is` 的目标：`v.is(String)`、`v.is(Int64)`、`v.is(Map)`、`v.is(Array)` 等内置类型回答这个值是否属于该类型。这是从异构 map 里读出的值——渐进的、未经检查的——被询问"你是什么"的方式；分支内的窄化规则相同（`if v.is(String)` 在分支内把 `v` 变为 `String`）。检查器能证明不可能的检查会拒绝（E4011）；运行时每个值都会回答，不属于该类型的值回答否。

## 函数组（Function Groups）

`emo` 声明一个**函数组**：一组有名字、无状态的函数与常量。没有实例、没有 `init`、没有字段——成员就是全部，通过组名调用：

```emo
emo Math {
  const tau = 6

  def abs(x Int64) Int64 {
    if x < 0 {
      return 0 - x
    }
    return x
  }
}

Math.abs(0 - 7)   // 6
Math.tau          // 6
```

- **组不是 struct。** 没有可实例化的东西，也没有可传递的东西——它是一个函数命名空间。组自己的关键字只出现在声明处，在使用处消失：`Math.abs(7)` 从不提及它。
- **成员通过组引用**——`Math.abs(7)`、`Config.version`——而在组内它们裸写可见，如同静态方法在自己的 struct 里那样。
- **组设计上无状态**：没有 `var`、没有字段、没有 `init`。要状态，用 struct 和 `Box`。
- **`emo.` 是运行时命名空间，不是函数组。** 关键字后跟点号时，它指编译器自带的那些门——`emo.file_read(path)`，即 `file.read` 包装的实现。它是内建的：不需要 `import`，也没有依赖条目。

## 枚举（Enums）

枚举是一个封闭、名义的命名值集合——仅此而已。刻意排除在成员上携带数据的反模式：当一个值必须属于已知集合且携带数据时，惯用形状是装在元组里的枚举标签——内置的 `R` 正是为 ok/error 这一对而生，`(R.ok, value)` 与 `(R.error, reason)`——在 `case` 与 `receive` 中直接解构。更重的多态数据是用接口组织的 struct；失败路径是错误元组，只有契约违例才抛出。

```emo
enum Color { red, green, blue }
```

- 成员是该类型的全部值——无法从集合之外构造枚举值。
- 成员是不可变值：可 `==` 比较、可哈希、可作 map 键。
- 在 `case` 中匹配枚举必须覆盖每个成员；在类型可判定处，检查器报告缺失的成员。

## 异常（Exceptions）

错误分两类，Emo 让这条分界线可见。**预期内的失败**——文档格式错、文件不存在、连接被拒——是普通的值：调用成功返回 `(R.ok, value)`，失败返回 `(R.error, reason)`，reason 是精确说明失败原因的字符串（`json: expected array element at byte 3`）。`R` 是内置枚举，无需导入；这一对用匹配处理，而不是捕获：

```emo
case file.read(path) {
  (R.ok, body)   then { println(body) }
  (R.error, why) then { println("read failed: ${why}") }
}
```

这样的结果梯子——每一步仅在前一步成功时运行，首个失配共用一个出口——写成 `:chain` 糖：同样的匹配、同样的穷尽 `else` 证明，一层缩进替代十五层（见上文 `:chain` 一条）。

当失败不在预期之内时，绑定模式把这一点说出口——不匹配的模式是运行时错误，让进程响亮地结束：

```emo
const (R.ok, body) = file.read(path)
```

结果在调用处读取。用一个名字接住整个元组——`const result = file.read(path)`，再 `case result { ... }`——是一条警告（W4001）：状态与载荷一起待在一个没人读过的名字下。改写成 `case file.read(path) { ... }`，用绑定模式把元组拆开，或者以 `const _` 明确丢弃。警告不拒绝任何东西——程序照常编译、运行，`emo check` 通过——并且和错误一样只在可证明时报告：调用的答案必须已知是结果元组，不是结果的元组（`(Int64, String)`）照旧是可以用一个名字接住的普通值。

**违例**——被破坏的契约、bug——用抛出表达。`Exception` 是语言中唯一的异常 struct。它的构造器取 `message` String；若崩溃需要携带机器可读的上下文（对端地址、文件描述符）供崩溃报告与监督库读回，`Exception.with_data` 取 message 与 `data` Map。两者都是定元构造器——没有可选参数：

```emo
raise Exception.new(message: "queue drained below zero")
raise Exception.with_data("connect timed out", { "op": "connect", "peer": host })
```

`:raise` 糖免掉构造器的仪式，写出这两个形状（见上面的糖条目）。抛出无法被捕获——Emo 没有 catch 构造——且 `raise` 的操作数必须是 `Exception` 实例。构造器在别处一概不答应：写在 `raise` 操作数之外的 `Exception.new` / `Exception.with_data` 是编译错误（E4037）——构造出来的异常没有别的读者，没有任何东西能捕获它，`Exception` 也不是注解可以引用的类型。两个内置名字都是保留的：任何声明——无论何种形式——都不能取 `Exception`，也不能取结果枚举 `R`。未捕获的异常只杀死出错的进程，监督是库层面的事（见[并发](concurrency.md)）。没有受检异常。

## 可变性（Mutability）

可变性分层，且每层都显式。可变面是七个内置形式——`var`、`Box`、`Bytes`、`List`、`Map`、`ArrayBuilder`，以及数组的元素槽位——加上 `class` 引用对象，各自是独立的值类型，没有一个由另一个搭建；除此之外没有任何东西会原地修改。它们的修改都经别名可见——通过一个绑定做的修改，其余所有绑定都看得见——而 `==` 对 `Box`、`List`、`Array`、`ArrayBuilder`、`Map`、`Bytes` 保持结构化（内容、元素、条目与字节），对 `class` 引用则按身份比较。struct 仍是不变值类型。

- `const` 绑定永不改变；`var` 绑定在块内可变且不能逃出。
- 数组是定长值，元素槽位可原地修改：`a[i] = v` 写入该槽——数组的每个持有者都看得见这次写入——越界下标在读取和写入时同样都是运行时错误。长度从不改变：变换数组的操作（`append`、`sort`、`map`、`select`）返回新数组，而索引赋值是数组独有的形式——对元组（或其他任何类型）写 `a[i] = v` 是编译错误。`==` 按元素比较，数组发给另一个进程送达快照副本，可变性永不跨越进程边界。`sort` 返回一个升序的新数组，接收者不动：元素类型必须是可比较标量之一——`String`、`Int64`、`Float64`、`Byte`、`Char`、`Bool`——其余类型（或未标注类型的空数组）是编译错误。字符串按字节比较（即码点顺序），`Float64` 的 NaN 排在所有数之后，两个 NaN 相等。`map(f)` 返回装着块返回值的新数组（元素类型即块的返回类型），`select(f)` 返回块调用结果为 `true` 的元素组成的新数组，`reduce(initial, f)` 从 `initial` 起从左到右用 `f(acc, element)` 折叠，空数组返回 `initial`。
- `Bytes` 是定长的可变字节缓冲：`Bytes.new(n)` 分配 `n` 个字节，`get` 与 `set` 逐个寻址（旁边还有小端的多字节访问器），`to_hex` 把它们渲染成小写十六进制，`==` 按内容比较。长度终生不变——`set` 替换字节，不增长缓冲。
- Map 是可变的键值集合：`Map.new(("foo", "bar"), ("hello", 123))` 只把每个元组当作初始化来源——键和值被读进一个全新的 map，返回值就是这个 map 本身；后面的对覆盖前面的值，键保持首次插入的位置。`set` 与 `remove` 原地修改 map（各自返回 map），键在更新时保持其插入位置，`==` 比较条目而非顺序。键必须是原始类型——非原始类型的键是错误。map 发给另一个进程送达的是快照副本，map 的可变性同样永不跨越进程边界。
- struct 字段只在 `init` 内赋值，此后冻结；class 字段在 `init` 后可写，并通过对象的身份共享。
- 长寿命的可变状态——每进程一份——住在 `Box` 里：`Box.new(0)` 构造，`box.read()` 读取，`box.replace(v)` 替换——刻意没有别的。把 Box 发给另一个进程送达的是快照副本，可变性永不跨越进程边界。
- `List` 是 Box 旁边的双端队列：Box 守着一个单元格，List 在两端原地增删。`List.new([1, 2, 3])` 只把数组当作初始化来源——元素被复制进一个全新的双端队列，返回值就是这个队列本身；数组不会被保留，两者从此看不到彼此的任何修改。与数组一样，List 只装一种已知元素类型：由空数组得到的列表要声明类型，或者其首次 push 钉住一个 `const` 绑定；裸 `List` 被拒绝。`list.push_front(x)` 与 `list.push_back(x)` 在两端插入并返回该列表；`list.to_array()` 把元素从前到后拷贝进一个全新的数组，列表保持完整；`list.pop_front()` 与 `list.pop_back()` 移除并给出元素；`list.length()` 计长。对空 List 弹出是运行时错误，与越界索引同理；`==` 按元素比较。把 List 发给另一个进程送达的是快照副本——可变性永不跨越进程边界。
- `ArrayBuilder` 一次一个元素地把数组长出来。`ArrayBuilder.new()` 不取任何参数——builder 出生即空，而它是唯一一处「事先不知道长度也能建数组」的地方。`b.push(v)` 追加并返回 builder 本身，所以 push 可以连写；`b.length()` 计长；`b.get(i)` 按下标读回；`b.to_array()` 返回一份**新建的** `Array[T]`，装着此刻已 push 的元素。builder 留着自己那份元素，所以 `to_array` 之后再继续增长，不会动它已经交出去的那个数组——这与 `List.new` 恰好相反，后者是在元素**进来**时拷贝。读出已 push 前缀之外是运行时错误，`==` 按元素比较。把 ArrayBuilder 发给另一个进程送达的是快照副本。

  元素类型的确定有两种方式。绑定可以直接声明：`const kids ArrayBuilder[String] = ArrayBuilder.new()`。不声明时，由第一条参数类型已知的 `push` 钉住：`const kids = ArrayBuilder.new()` 之后接 `kids.push("a")`，就把 `kids` 钉成 `ArrayBuilder[String]`，于是 `kids.push(1)` 是类型错误。钉的是**被 push 链最底端那个 `const` 绑定**——`kids.push("a").push("b")` 一样把 `kids` 钉住——而 `var` 绑定接受任何元素类型，写在更大表达式内部的 push 什么也不钉，因为只有整条语句才是能定下绑定类型的地方。`Array` 与 `List` 对由空值起的 `const` 绑定遵守同一条钉住规则。

  `push` 以摊销常数时间追加——后备缓冲区满了就翻倍——`get` 读取一个槽位，每个目标都是如此。
