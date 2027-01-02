# 模块与可见性

Emo 的模块系统完全是结构化的：同包模块没有 `import`、没有 `export`、没有可见性关键字、也没有承载可见性的命名约定。**目录树即模块树：**

```
shop/
  order.emo           # 模块 shop.order
  pricing.emo         # 模块 shop.pricing
  internal/
    discounts.emo     # 模块 shop.internal.discounts —— 子树私有
  checkout.emo        # 模块 shop.checkout
```

- **树的根在 manifest 处，而 manifest 就在你站的地方。** 工作目录就是项目根，必须放着 `package.emo`；它之上的目录永不查找（E5010），不在该包树内的入口也会被拒绝（E5011）。所以上面那棵树是从 `shop/` 读的，而 `emo run order.emo` 在别处跑并不等价——它要么在那里不属于包内任何模块，要么因缺少 manifest 而停下。
- **路径即模块。** 文件自动成为其路径上的模块——无需注册、无需声明。
- **引用即限定路径。** 同包内的模块从不需要导入（`import` 只用于引入外部包——见 [package-management.md](package-management.md)）；路径直接使用，如同 URL。路径太长时，普通的模块级 `const` 绑定为**模块**起别名——没有新语法，因为模块级的 import 本来就只是别名赋值。别名在该模块路径能出现的任何地方都生效，值与类型皆是（`const st = src.set` 后可写 `st.Set.new(...)` 和 `st.Set[Int64]`），也包括声明模块内 def 与方法签名里的类型注解：

  ```emo
  const order = shop.order

  def checkout(cart Cart) Decimal {
    const total = order.total(cart)
    return total
  }
  ```

  别名指向的是模块路径（`src.set`），既不是目录命名空间（`src`），也不是单个 struct 或 class 类型。直接把 struct 或 class 类型本身绑进变量——`const st = src.set.Set` 或 `var st = src.set.Set`——会在检查阶段被拒绝（E4004），并提示改为给模块起别名；之后再写 `st[Int64]` 是语法错误（E2017），语言也没有类型别名声明。直接写 `src.set.Set[Int64]`，或者为模块起别名（`const st = src.set`，再写 `st.Set[Int64]`）。（枚举类型仍允许绑定到 `const` 来读取成员，例如 `const sym = colors.Color` 后写 `sym.green`。）

- **可见性是结构化的。** 函数与块内的定义因作用域私有；模块级定义是公开的（可按限定路径寻址）；`internal/` 目录是子树私有的，由编译器强制——`shop/internal/` 之下的 everything 可在 `shop` 及其后代内使用，在其他任何地方都是编译错误。
- **类型名与值一样，是模块路径限定的。** 类型引用就是一条路径：其他模块里的 `ui.VNode` 指向 `ui.emo` 的 `VNode`，裸名 `Order` 指本模块自己的类型，包内的相对写法与值一致（包内的 `internal.svg.Renderer`）。`is()` 能跨边界收窄，构造遵循同一条规则——`sync.WaitGroup.new(2)`、`ui.Point.new(...)`——声明类型所在的模块在首次使用时加载。因此两个模块可以有同名类型：它们是两个不同的类型，各自以模块寻址。隐私规则对类型与值同样生效：`internal/` 下声明的类型只在其子树内解析。
- **依赖图是显式的。** 路径引用就是依赖声明，带来自动模块发现、增量编译与编译期循环检测。
