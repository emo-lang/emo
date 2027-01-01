# `plot` 指南

如何用 `plot` 包画图——整个公开 API，按你要构建的东西分节组织。每张图最终都是一张声明式值图：`Figure` 持有 `Axes`，每个 `Axes` 持有 mark，一次调用就把整张值图渲染成 SVG、终端文本或 PNG。全部是纯 Emo，所以两个托管目标逐字节相同。

一个 `import` 背后有四种可以互相组合的入口：

- **`Canvas` 会话层（pyplot 式的快捷路径）**——`plot.canvas()` 与 `plot.session()` 建一个本地持有的可变对象；`line`、`scatter`、`bar`、`hist` 等方法往它的当前面板累加 mark，并返回类型化样式句柄。没有进程级全局当前图;
- **图值层**——不可变 struct `Figure`/`Axes` 及其 `with_*` 细化、给整张图定妆的主题、三个渲染入口（`svg`/`to_svg`、`terminal`/`to_terminal`、`png`/`to_png`）;
- **数据集层**——带校验的 `Table` 与统计图表：`plot.stat.*` 接收由 `plot.channels()` 建出的类型化 `Channels`；原有的根函数（`plot.scatter(t, ch_map)` 等）继续接收 `Map[String, String]`。两者都返回整张 `Figure`（或经 `*_axes` 返回 `Axes`）;
- **mark 层**——`plot.mark` 里的坐标 mark 与样式，供手搭 `Axes` 或 `Canvas.add_marks` 使用。

简明的参考文档见 [`docs/zh-CN/stdlib/plot.md`](stdlib/plot.md)（或 `emo man plot`）。覆盖全部已实现层、签名、规则和边界的完整英文指南由 `emo man plot_guide` 提供（源文件 [`docs/stdlib/plot_guide.md`](stdlib/plot_guide.md)）。设计笔记见 [`docs/zh-CN/visualization.md`](visualization.md);可运行程序见 `examples/plot_canvas`(`Canvas` 表面)与 `examples/plot_demo`(全部声明式和数据集图型)。

## 入门

标准库随编译器一起发布，但它的包和其他依赖一样带版本——先在 manifest 里钉上版本再 `import`：

```emo
// package.emo
deps {
  "plot" = "0.1.0"
}
```

```emo
import "plot"

const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun"]
const sales = [12.0, 18.0, 15.0, 24.0, 21.0, 30.0]

const c = plot.canvas()
c.bar(months, sales).color(plot.blue).label("sales")
c.title("Monthly sales").x_label("Month").y_label("Sales")

println(c.to_terminal())
```

要把文件写到磁盘上，在 `deps` 里钉上 `"file" = "0.1.0"` 并 `import "file"`，再自己写出返回的值即可，例如 `file.write("chart.svg", c.to_svg())`。文件 IO 放在调用者一侧，让 `plot` 本身保持纯函数、跨目标字节一致。

一个 `import "plot"` 绑定 `plot` 和 `plot.mark`，并可通过 `plot.stat.*` 使用 `plot.stat` 子模块。值 struct（`Figure`、`Axes`、mark、样式）不可变，`with_*` 返回新值；`Canvas` 这个 class 是拼装阶段的刻意例外——它只修改自己，而 `c.figure()` 返回的不可变快照不会受到后续修改影响。

## `Canvas` 会话层

`Canvas` 借的是 pyplot 的**机制**——一行画一条序列、默认调色板循环、靠追加叠加多条系列、返回句柄改线属性——而不照搬 pyplot 的全局当前图、格式字符串（Emo 里 `'r'` 是 `Char`，写不出 `'ro'`）或 `subplot(211)` 魔法整数。

### 为什么用句柄和分开的名字

Emo 没有默认参数(E4009)、没有函数重载(E4039)，命名参数还必须按声明顺序传递。所以与其设计一个十个参数的 `line` 签名，不如让绘图方法只收数据并返回句柄，样式在句柄上链式补：

```emo
const h = c.line(xs, ys)
h.color(plot.red).width(2.0).dash(plot.dash_dot).label("fit")
```

同样因为 `line(y)` 和 `line(x, y)` 不能同名共存，只给 y 的形式叫 `line_y(y)`，显式指定箱数的直方图叫 `hist_bins(values, bins)`。

### `Canvas` 方法签名

除返回句柄的方法外都返回 `self`：

```emo
// 序列——x、y 为 Array[Float64]，长度不等在调用时 raise
def line(x Array[Float64], y Array[Float64]) LineHandle
def line_y(y Array[Float64]) LineHandle                    // x = 0, 1, ..., n-1
def scatter(x Array[Float64], y Array[Float64]) ScatterHandle
def bar(labels Array[String], values Array[Float64]) BarHandle  // 精确高度，不求均值
def area(x Array[Float64], y Array[Float64]) AreaHandle
def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) BandHandle
def hist(values Array[Float64]) HistHandle                 // ceil(sqrt(n)) 箱，至少 1
def hist_bins(values Array[Float64], bins Int64) HistHandle
def box(labels Array[String], values Array[Float64]) BoxHandle  // 从原始值算 Tukey 统计
def reg(x Array[Float64], y Array[Float64]) Canvas          // 散点、OLS 拟合线、95% 置信带
def text(x Float64, y Float64, body String) TextHandle
def annotate(body String, x Float64, y Float64, tx Float64, ty Float64) AnnotationHandle
```

`Canvas.bar` 画传入的高度（pyplot 的 `bar`）；对 `Table` 按类别求均值属于 `plot.stat.bar`。`Canvas.box` 自己算四分位数、须和离群点——不需要手工整理底层 `plot.mark.box` 要的七组预计算数组。

```emo
// 装饰（除注明外作用于当前面板）
def title(s String) Canvas          // 面板标题
def figure_title(s String) Canvas   // 整图标题
def x_label(s String) Canvas
def y_label(s String) Canvas
def domain(xlo Float64, xhi Float64, ylo Float64, yhi Float64) Canvas
def x_domain(lo Float64, hi Float64) Canvas
def y_domain(lo Float64, hi Float64) Canvas
def auto_domain() Canvas
def x_scale(s Scale) Canvas         // Scale.linear / Scale.log
def y_scale(s Scale) Canvas
def grid(on Bool) Canvas            // 只开关当前面板的网格线
def legend(on Bool) Canvas
def size(w Float64, h Float64) Canvas
def set_theme(t Theme) Canvas

// 面板、组合与清理
def subplots(rows Int64, cols Int64) Canvas
def select(row Int64, col Int64) Canvas       // 0 起始的行、列
def share_domains(s Share) Canvas            // Share.all(默认)或 Share.none
def shared_legend(on Bool) Canvas
def add_marks(ms Array[mark.Mark]) Canvas    // 往当前面板追加已有 mark
def set_axes(ax Axes) Canvas                 // 把一张值 Axes 放进当前格位
def clear_panel() Canvas                     // 重置当前面板(对应 cla)
def clear() Canvas                           // 重置全部面板和图题(对应 clf)

// 不可变导出
def figure() Figure
def to_svg() String
def to_terminal() String
def to_png() Bytes
```

`subplots(rows, cols)` 按行主序建出 `rows × cols` 个空面板；`select(row, col)` 决定后续绘制与装饰落到哪一格。域默认 `Share.all`（所有面板共享解析后域的并集；若用 `set_axes` 混入独立矩阵网格，可设 `share_domains(Share.none)`）。`clear_panel` 也会作废指向该面板已清除 mark 的句柄：给失效句柄调样式会 raise，绝不静默什么都不做。

### 样式句柄

每个句柄只暴露它那种 mark 真正画的属性——属性名写错是编译期错误，不存在被静默忽略的键：

| 句柄 | 方法（全部返回该句柄自身） |
|---|---|
| `LineHandle` | `color`、`width`、`dash`、`marker`、`marker_size`、`label` |
| `ScatterHandle` | `color`、`size`、`marker`、`label`、`colors(cs)`、`sizes(ss)`（逐点覆盖） |
| `BarHandle` | `color`、`width`、`label` |
| `AreaHandle` | `color`、`edge_color`、`edge_width`、`label` |
| `HistHandle` | `color`、`edge_color`、`edge_width`、`label` |
| `BandHandle` | `color`、`label` |
| `BoxHandle` | `color`、`edge_color`、`edge_width`、`width`、`label` |
| `TextHandle` | `color`、`size` |
| `AnnotationHandle` | `color`、`size` |

颜色仍然是 `(Int64, Int64, Int64)` sRGB 三元组。短常量和辅助函数免去长路径：

- 颜色：`plot.red`、`plot.blue`、`plot.green`、`plot.orange`、`plot.purple`、`plot.black`、`plot.white`、`plot.gray`，另有 `plot.hex("#c0392b")`（也收 `"c0392b"`，格式错误 raise）和 `plot.rgb(r, g, b)`；
- 虚线：`plot.solid`、`plot.dashed`、`plot.dotted`、`plot.dash_dot`（`plot.mark.Dash` 的值）；
- marker：`plot.circle`、`plot.square`、`plot.triangle`、`plot.diamond`、`plot.cross`、`plot.plus`（`plot.mark.Marker` 的值）。

`opacity` **刻意不放进句柄**：渲染器还不绘制不透明度，提供它只会悄悄失效。

### 不用全局变量的语法糖入口

`plot.session()` 给一个新建 `Canvas` 交给箭头块执行，并回答最终不可变 `Figure`——线性顺序流、显式接收者、词法作用域：

```emo
const fig = plot.session() -> (cv plot.Canvas) {
  cv.line([1.0, 2.0, 3.0, 4.0], [1.0, 4.0, 9.0, 16.0]).color(plot.red)
  cv.x_label("x").y_label("y²").title("Squares")
  return cv
}
println(fig.to_svg())
```

要把 `Table` 驱动的统计图放进 `Canvas` 的某个格位，用 `plot.stat.*_axes` 配 `c.set_axes`：

```emo
c.select(0, 1)
c.set_axes(plot.stat.scatter_axes(meals, plot.channels().x("bill").y("tip").color("day")))
```

在 `Canvas` 上调用 `c.to_png()` 得到 PNG `Bytes`；写文件时在调用方写 `file.write("chart.png", c.to_png().to_string())`（`Bytes.to_string()` 原字节转换，`file.write` 参数类型为 `String`）。

## 图与坐标轴（声明式值层）

### 搭一张图

```emo
def figure() Figure
def axes() Axes
```

`figure()` 回答默认的图：主题的尺寸(640 × 480)、1 × 1 网格、`Share.all`、一个空 axes。`axes()` 回答默认的 axes:linear 刻度、auto 域、图例开、无标签、无 mark。两者都是起点——`with_*` 方法做细化：

```emo
// Figure——每个方法返回一个新的 Figure
with_title(t String)              // 画一次,在网格上方
with_size(w Float64, h Float64)   // 像素尺寸;默认 640 × 480
with_theme(t Theme)               // 同时重染跟随调色板的系列
with_grid(rows Int64, cols Int64) // 面板布局,默认 (1, 1)
with_axes(a Array[Axes])          // 替换 axes 数组,行主序
with_added_axis(ax Axes)          // 追加一个 Axes,网格满时自动加行
with_share(s Share)               // Share.all(默认)或 Share.none
with_shared_legend(on Bool)       // 图右侧的一个图例
```

`Figure` 上也有 `to_svg()`、`to_terminal()`、`to_png()` 方法，分别对应三个顶层渲染函数。

```emo
// Axes——每个方法返回一个新的 Axes
with_x_label(s String)
with_y_label(s String)
with_x_scale(s Scale)             // Scale.linear(默认)或 Scale.log
with_y_scale(s Scale)
with_x_domain(a Float64, b Float64)   // Domain.auto(默认)→ Domain.fixed
with_y_domain(a Float64, b Float64)
with_auto_domain()                // 两条轴都回到 Domain.auto
with_marks(m Array[Mark])         // 替换 mark 列表
with_mark(m Mark)                 // 追加一条 mark
with_grid(on Bool)                // 本面板网格线,默认开
with_legend(on Bool)              // 默认开
with_title(s String)              // 面板自己的标题,居中
```

```emo
const ax = plot.axes().with_x_label("Temperature").with_y_label("Ice cream").with_marks([
  plot.mark.scatter([14.0, 16.0, 18.0, 21.0, 24.0], [8.0, 12.0, 14.0, 19.0, 26.0])
])
const fig = plot.figure().with_title("Ice cream vs temperature").with_axes([ax])
println(plot.svg(fig))
```

`Axes.with_title` 是面板自己的标题，画在它的绘图区上方居中——分面层靠它给面板落标题(见「分面」)。

### 刻度：linear 与 log

```emo
enum Scale { linear, log }
```

log 轴横跨整十进位：域钳到包住数据的那两个十次方，刻度落在每十进位的 1-2-5 步上(跨度不超过两个十进位时 2 和 5 步才加入)，非正值或非正的域直接 raise——log 轴只映射正数，没有例外。

```emo
const views_ax = plot.axes().with_x_label("Day").with_y_label("Views").with_y_scale(plot.Scale.log).with_marks([
  plot.mark.line([1.0, 2.0, 3.0, 4.0], [10.0, 120.0, 900.0, 8500.0])
])
```

### 域：auto 与 fixed

```emo
enum Domain { auto, fixed }
```

`Domain.auto`——默认——从每个 mark 声明的范围推断每根轴的跨度，两根轴都缩放到画上去的东西。固定域原样携带调用者给的两端;刻度尊重它们，倒置的域(`lo >= hi`)直接 raise。mark 在像素空间被裁剪进绘图矩形（线段、marker 中心、矩形与多边形），固定域之外的数据不再画到邻近面板或文字上。

```emo
const fixed_ax = plot.axes().with_x_label("Year").with_y_label("Revenue").with_y_domain(40.0, 80.0).with_marks([
  plot.mark.line([2020.0, 2021.0, 2022.0, 2023.0], [42.0, 51.0, 47.0, 62.0])
])
```

## 输出格式

同一份图值有三条渲染路——一次 `render` 遍历，三个渲染器：

```emo
def svg(fig Figure) String       // 一份 SVG 文档
def terminal(fig Figure) String  // 给终端看的盲文文本
def png(fig Figure) Bytes        // 一个 PNG 文件
```

`svg` 把文档当作 `String` 交回;写进文件是调用者的事。这个包跑在两个托管目标上，而文件 IO 属于仅原生的 `file` 与 `os` 包——在原生目标上，`file.write("chart.svg", plot.svg(fig))`。

`terminal` 交回一行行盲文单元与字符、每行换行结尾的文本，用 `println` 就能在 CI 日志或命令行里看到图。图的每 4 个像素宽成一列、每 8 个像素高成一行：默认 640 × 480 的图打印为 160 列 × 60 行，`with_size(320.0, 240.0)` 装得进 80 列的终端。每种颜色化为一种墨——按它对主题背景的亮度反差取 0 到 8 的档——所以填充 mark 按档位半调(热图读作深浅)，线条按同一档位画实、画稀疏点、或不画。

`png` 把同一份值图栅格化到每像素 2 × 2 超采样上，文字排进 Hershey Simplex 笔画字体，再用包自己的 DEFLATE、CRC-32、Adler-32 装帧——不依赖宿主图像库。答案之所以是 `Bytes`，是因为 PNG 是二进制;`file.write` 接收 `String` 而 `Bytes.to_string()` 按原字节转换，所以用 `file.write("chart.png", fig.to_png().to_string())` 写出。

```emo
println(fig.to_terminal())
// 在 import "file" 且钉上 "file" = "0.1.0" 后：
// file.write("chart.png", fig.to_png().to_string())
```

## 表与缺失数字

数据集图读的是 `Table`——这个包拥有的唯一数据结构：列式、极简、建好后不可变。有三个带校验的入口可以建表：`table`、`table_missing` 和逐列拼装的 `TableBuilder`。

```emo
def table(numbers Map[String, Array[Float64]], labels Map[String, Array[String]]) Table
def table_missing(numbers Map[String, Array[Float64]], presence Map[String, Array[Presence]], labels Map[String, Array[String]]) Table
def table_builder() TableBuilder

enum Presence { present, absent }
```

`TableBuilder` 免去手工拼几份并行 Map：`.num(name, values)` 加全在场数值列，`.num_missing(name, values, present)` 加指定缺失位置的数值列，`.cat(name, labels)` 加类别列；`.build()` 补齐剩余的全在场 presence 数组，并执行与 `table_missing` 完全相同的形状校验（遇到同样的违例 raise）。

```emo
const meals = plot.table_builder()
  .num("bill", [16.99, 10.34, 21.01])
  .num("tip", [1.01, 1.66, 3.50])
  .cat("time", ["Lunch", "Dinner", "Dinner"])
  .build()
```

数值列与类别列放在按列名作键的 map 里，每一列共享同一个行数。`table` 建全在的表;`table_missing` 接收调用者写好的 presence 列——缺失的数字在值数组里保留自己的槽位，由并行的 presence 条目指名该槽 `absent`。缺失值是 presence 标签，不是 `NaN`——Emo 的浮点装不下它。

两个构造器都校验形状、违约即 raise，因为手写字面量写出的表就是程序员的意图：两列长度不一、一个名字被两种列同时占用、数值列缺 presence 列——或多出一条 stray、或长度与数值列不符——全是契约违约。

```emo
const meals = plot.table(
  { "bill": [16.99, 10.34, 21.01, 23.68], "tip": [1.01, 1.66, 3.50, 3.31], "party": [2.0, 3.0, 2.0, 4.0] },
  { "day": ["Sun", "Sat", "Sun", "Sat"], "time": ["Dinner", "Dinner", "Lunch", "Dinner"] }
)
```

读取走列的类型这一边——`rows` 是行数;读一个表以另一类携带的名字，或它不携带的名字，直接 raise：

```emo
meals.rows                    // 4
meals.number("bill")          // 数值列的值
meals.presence("bill")        // 并行的 presence 数组
meals.label("day")            // 类别列的值
```

`plot.observed(numbers, presence)` 把一列过滤到它在场的条目——一切统计读列时走的那个地板。缺失行以同样方式从数据集图里掉出去：一个缺失值损失的是它那一行，不是整张图。

## 通道

指定通道有两种等价方式：

- **`Channels`（`plot.stat` 形式）**——链式类型化值，八个通道名就是八个方法：`x`、`y`、`color`、`size`、`marker`、`dash`、`facet_row`、`facet_col`。通道方法名拼错（如 `.colour("day")`）是**编译错误**，不会等到运行时 raise。传给 `plot.stat.scatter(t, ch)` 等 14 个 `plot.stat.*` 函数（或它们的 `plot.stat.*_axes` 双胞胎）。
- **`Map[String, String]`（根 `plot.*` 形式）**——键为通道、值为列名的映射，为兼容已有 0.1.0 代码完整保留：

```emo
const ch = plot.channels().x("bill").y("tip").color("day").size("party")
const f1 = plot.stat.scatter(meals, ch)
const f2 = plot.scatter(meals, ch.to_map())   // 相同的 Figure
```

字符串映射的词表同样只有八个词：

```emo
{ "x": "bill", "y": "tip", "color": "day", "size": "party" }
```

词汇表一共八个词——`x`、`y`、`color`、`size`、`marker`、`dash`、`facet_row`、`facet_col`——映射里出现别的词直接 raise，图表不读的通道也一样。通道的值只能是列名：常量属于 mark 样式，永远不进映射。

下表每一种图也都有对应的类型化 `Channels` 版本：`plot.stat.<name>(t, ch) Figure` 与 `plot.stat.<name>_axes(t, ch) Axes`。

每种图读什么：

| 图 | 必填 | 可选 |
|---|---|---|
| `scatter` | `x`、`y`——数值列 | `color`(数值或类别)、`size`(数值)、`marker`(类别)、两个 facet |
| `line` | `x`、`y`——数值列 | `color`、`marker`、`dash`(类别)、两个 facet |
| `reg` | `x`、`y`——数值列 | 两个 facet |
| `hist` | `x`——数值列 | `color`(类别)、两个 facet |
| `kde` | `x`——数值列 | `color`(类别)、两个 facet |
| `ecdf` | `x`——数值列 | `color`(类别)、两个 facet |
| `box` | `x`——类别，`y`——数值 | 两个 facet |
| `violin` | `x`——类别，`y`——数值 | 两个 facet |
| `bar` | `x`——类别，`y`——数值 | 两个 facet |
| `count` | `x`——类别列 | 两个 facet |
| `strip` | `x`——类别，`y`——数值 | `color`(类别)、两个 facet |
| `point` | `x`——类别，`y`——数值 | 两个 facet |
| `heatmap` | — | 两个 facet |
| `clustermap` | — | 两个 facet |

`color` 通道按列的类型分派，而这个分派本身就是一个函数：

```emo
def channel_colors(t Table, name String, theme Theme) Array[(Int64, Int64, Int64)]
```

类别列经主题调色板按 level 的排序位解析——level 各不相同、按字节序排;数值列把它观测到的值归一化到自己的跨度上、读主题 colormap，值全相同的列落在映射的低端。分组 level 也按同一个排序位挑自己的 marker 形状与笔画样式，循环使用词汇表：`plot.marker_at(i)` 轮过六个形状(circle、square、triangle、diamond、cross、plus)，`plot.dash_at(i)` 轮过四种样式(solid、dashed、dotted、dash dot)。

## 关系图：scatter、line、reg

数据集图是一种图一个函数：各自接收表与通道映射，回答一整张 `Figure`——一个 axes、按通道的列名落好标签、带着映射建出的 mark：

```emo
def scatter(t Table, ch Map[String, String]) Figure
def line(t Table, ch Map[String, String]) Figure
def reg(t Table, ch Map[String, String]) Figure
```

必填列缺席的行从图里掉出去;掉到没有可画的行，直接 raise。

**`scatter`** 每个分组 level 盖一个 mark，映射不分组时一个。类别 `color` 列把点按 level 拆成一组一个系列，颜色取 level 在主题调色板里的排序位，图例以 level 名之;数值 `color` 列按每一点在观测跨度上的位置、经主题 colormap 上色。`size` 通道把每个点在样式尺寸的 0.5 到 1.5 倍之间、按其列的观测跨度缩放;`marker` 通道给每个 level 盖自己的形状。

```emo
plot.svg(plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "size": "party" }))
```

**`line`** 每个分组 level 画一条描边系列，按行自己的顺序——表的行序就是意图，图不排序。`color`、`marker`、`dash` 通道各自点名类别列时，level 的颜色、点章、虚线样式都按 level 的排序位解析。

```emo
const regions = plot.table(
  { "quarter": [1.0, 2.0, 3.0, 4.0, 1.0, 2.0, 3.0, 4.0], "revenue": [12.0, 18.0, 15.0, 24.0, 9.0, 11.0, 16.0, 14.0] },
  { "region": ["west", "west", "west", "west", "east", "east", "east", "east"] }
)
plot.svg(plot.line(regions, { "x": "quarter", "y": "revenue", "color": "region", "dash": "region" }))
```

**`reg`** 在点上拟合最小二乘直线，并把均值的 95% 置信带画在点下——带先画，点坐在带上。带在留下的跨度上按五十个格点采样;拟合线以 `fit` 入图例，带以 `95% band`。两行可画是底线。

```emo
const study = plot.table(
  { "hours": [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], "score": [52.0, 55.0, 61.0, 64.0, 66.0, 71.0, 74.0, 77.0] },
  {}
)
plot.svg(plot.reg(study, { "x": "hours", "y": "score" }))
```

分组色携带调色板槽位，`with_theme`（以及 `Canvas.set_theme`）会按新主题调色板重新给分组色上色；数值列经 colormap 得到的逐点颜色在建图时按观察跨度解析好并保持不变。

## 分布图：hist、kde、ecdf、box、violin

`hist`、`kde`、`ecdf` 读一个数值列、每个 `color` level 画一个 mark——拆分方式与关系图相同。`box` 与 `violin` 用一个类别列给数值列分组：

```emo
def hist(t Table, ch Map[String, String]) Figure
def kde(t Table, ch Map[String, String]) Figure
def ecdf(t Table, ch Map[String, String]) Figure
def box(t Table, ch Map[String, String]) Figure
def violin(t Table, ch Map[String, String]) Figure
```

**`hist`** 把留下的值数进横跨它们共同范围的等宽桶——桶数是值数的平方根、至少一——每个 level 在共享网格上一个直方图，level 之间可比。y 轴自动落标 `count`。

**`kde`** 每个 level 画一条密度曲线，带宽由 Silverman 经验法则按该 level 自己的值得出，网格每端外推三个带宽、一百个点。y 轴落标 `density`。常数列没有密度——图直接 raise，不画尖峰。

**`ecdf`** 每个 level 画一段阶梯，每个值的累计比例在该值处踏上一级。y 轴落标 `proportion`。

**`box`** 坐在 `x` 列的 level 上——那里给数值列直接 raise——并用 Tukey 统计汇总每个 level 的 `y` 值：须在四分位距 1.5·IQR 之内最远的值上，填充的四分位箱、中位线，越出须端的盖点。没有观测 `y` 值的 level 不出现。

**`violin`** 每个 level 画一条镜像密度，带宽与网格形状与 `kde` 图相同，整行归一化让 violin 之间可比。值不散开的 level 直接 raise。

```emo
const exam = plot.table(
  { "score": [62.0, 70.0, 75.0, 81.0, 88.0, 58.0, 66.0, 73.0, 55.0, 68.0, 77.0, 83.0] },
  { "class": ["A", "A", "A", "A", "A", "A", "B", "B", "B", "B", "B", "B"] }
)
plot.svg(plot.hist(exam, { "x": "score", "color": "class" }))
plot.svg(plot.kde(exam, { "x": "score", "color": "class" }))
plot.svg(plot.ecdf(exam, { "x": "score", "color": "class" }))
plot.svg(plot.box(exam, { "x": "class", "y": "score" }))
plot.svg(plot.violin(exam, { "x": "class", "y": "score" }))
```

## 类别图：bar、count、strip、point

四者都坐在 `x` 列的 level 上——那里给数值列直接 raise;`bar`、`strip`、`point` 还需要旁边的 `y` 数值列：

```emo
def bar(t Table, ch Map[String, String]) Figure
def count(t Table, ch Map[String, String]) Figure
def strip(t Table, ch Map[String, String]) Figure
def point(t Table, ch Map[String, String]) Figure
```

**`bar`** 每个 level 一根柱，高是该 level 观测 `y` 值的均值。**`count`** 完全不需要 `y`：每个 level 一根柱，高是该 level 携带的行数，y 轴落标 `count`。**`strip`** 把原始点画在各自带中心，每个 `color` level 一个 mark，不抖动、按行自己的顺序——重叠的点就是数据。**`point`** 每个 level 一个盖章的、连线的均值，按 level 的排序序走过各带。

```emo
const regions = plot.table(
  { "revenue": [12.0, 9.0, 18.0, 11.0, 15.0, 16.0, 24.0, 14.0] },
  { "region": ["west", "east", "west", "east", "west", "east", "west", "east"],
    "kind": ["store", "store", "online", "online", "store", "online", "online", "store"] }
)
plot.svg(plot.bar(regions, { "x": "region", "y": "revenue" }))
plot.svg(plot.count(regions, { "x": "region" }))
plot.svg(plot.strip(regions, { "x": "region", "y": "revenue", "color": "kind" }))
plot.svg(plot.point(regions, { "x": "region", "y": "revenue" }))
```

## 矩阵图：heatmap、clustermap

`heatmap` 与 `clustermap` 把整张表读成矩阵：数值列是格子的列、行是格子的行，恰好一个类别列给行命名;一个没有、或有好几个，行就从 1 编号。通道映射在这里不携带列名、只有两个 facet 通道，所以通常是空的：

```emo
def heatmap(t Table, ch Map[String, String]) Figure
def clustermap(t Table, ch Map[String, String]) Figure
```

每个格子按自己的值在全部格子自己跨度上的位置、经主题 colormap 取色——常数矩阵落在映射的低端。列名落 x 轴的带、行名落 y 轴的带，两根轴都不刻数字。`clustermap` 画同样的格子，行与列各自按欧氏距离的平均连接聚 struct 重排，相邻的就是相近的;树本身不画——顺序就是聚 struct。

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18, -0.12], "beta": [0.41, 1.00, 0.55, 0.02],
    "gamma": [0.18, 0.55, 1.00, 0.33], "delta": [-0.12, 0.02, 0.33, 1.00] },
  { "row": ["alpha", "beta", "gamma", "delta"] }
)
plot.svg(plot.heatmap(corr, {}))
plot.svg(plot.clustermap(corr, {}))
```

无数值列的表、或零行的表，直接 raise。

## 分面

每种图都读 `facet_row` 与 `facet_col` 通道。各自点名一个类别列，列的 level——各不相同、与其他分组一样按字节序——把图拆成面板：`facet_row` 的 level 纵向排、`facet_col` 的横向排，单个通道就是 1 × N 或 N × 1 的一条。每格画自己持有的行上的那种图，所以某组 level 组合没有行的格子保持空白。

```emo
plot.svg(plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "facet_col": "time" }))
plot.svg(plot.hist(exam, { "x": "score", "facet_row": "class" }))
```

面板之间可比：图保持 `Share.all`，每格画在全部面板域的并集上(矩阵图在自己的格子网格上保持 `Share.none`);每格的标题来自它的 level——`time = Lunch`，两个 facet 用逗号相连;轴标签只落外缘，x 标签在最底行、y 标签在第一列;各格自己的图例让位给整张图右侧的一个图例，把每个带标签的 mark 按 label 列一次。同一个 level 在每格同色，因为 level 是在整张表上排序的。facet 通道交给数值列会 raise，与分组通道一样。

## 手搭面板网格

图携带网格;图表函数去填。手搭的网格自己组装 axes：

```emo
const quarters = ["Q1", "Q2", "Q3", "Q4"]
const units_ax = plot.axes().with_x_label("Quarter").with_y_label("Units").with_marks([plot.mark.bar(quarters, [20.0, 28.0, 26.0, 34.0])])
const revenue_ax = plot.axes().with_x_label("Quarter").with_y_label("Revenue").with_marks([plot.mark.bar(quarters, [180.0, 220.0, 190.0, 260.0])])
const costs_ax = plot.axes().with_x_label("Quarter").with_y_label("Costs").with_marks([plot.mark.bar(quarters, [120.0, 160.0, 140.0, 190.0])])

plot.svg(plot.figure().with_title("Quarterly review").with_grid(2, 2).with_axes([units_ax, revenue_ax, costs_ax]))
```

格子按行主序填。格子多于 axes 时尾部留空;axes 多于格子直接 raise，行数或列数低于 1 也一样。没有 mark 的 axes 是一个空白格——什么都不画、也不进共享域，所以留个稀疏的格子不花任何代价。`Share.all`——默认——先把每格自己的域解出来、再让每格画在并集上，面板在同一把尺上可比;`Share.none` 让每格各用各的。`with_shared_legend(true)` 在整张图右侧画一个图例——全部面板、每个带标签的 mark、按 label 一次——并把那一列从网格宽度里扣掉;通常同时把各格自己的图例关掉。

每种数据集图都有一个单面板形态、只回答 `Axes`，正适合手搭网格：`scatter_axes`、`line_axes`、`reg_axes`、`hist_axes`、`kde_axes`、`ecdf_axes`、`box_axes`、`violin_axes`、`bar_axes`、`count_axes`、`strip_axes`、`point_axes`、`heatmap_axes`、`clustermap_axes`——同样的表、同样的通道映射，回答一个 axes 而不是一张图，`Axes.with_title` 就是面板标题。

```emo
const ax = plot.scatter_axes(meals, { "x": "bill", "y": "tip", "color": "day" }).with_title("Weekend bills")
plot.svg(plot.figure().with_axes([ax]))
```

## 主题、调色板与 colormap

主题给整张图定妆：背景与前景的墨、网格、轴、标题与标签的样式、`color` 通道解析所经的调色板与 colormap、面板间距、`figure()` 起始的默认尺寸。

```emo
def theme() Theme
def dark_theme() Theme
```

`figure()` 建默认浅色主题;`with_theme` 换上一个：

```emo
plot.svg(plot.figure().with_theme(plot.dark_theme()).with_axes([dark_ax]))
```

`Theme` 逐字段细化——`with_background`、`with_foreground`、`with_grid`、`with_axis`、`with_title`、`with_label`、`with_palette`、`with_cmap`、`with_spacing`、`with_size`——落在字段 `background`、`foreground`、`grid`、`axis`、`title`、`label`、`palette`、`cmap`、`spacing` 与 `width` / `height` 之上。部件样式：

```emo
def grid_style() GridStyle   // color、width、dash、visible——各有 with_*
```

`GridStyle` 画 mark 背后的网格线——y 刻度上的横线、x 刻度上的竖线;`with_visible(false)` 完全不画网格。`AxisStyle` 是坐标轴框——底边脊线的 `color` 与 `width`、刻度线的 `tick_len`、x/y 轴标签的 `label_size`——经 `with_color`、`with_width`、`with_tick_len`、`with_label_size` 细化。`TextStyle` 给一段图上文本定妆——`color`、`size`、`anchor`(`Anchor.start` / `middle` / `end`)、`weight`(`Weight.regular` / `bold`)——经 `with_color`、`with_size`、`with_anchor`、`with_weight` 细化。

类别调色板：

```emo
def palette() Palette   // 五个 mark 家族的默认色
```

`Palette` 包一列颜色，`color(i)` 按表长回绕;`with_colors` 换掉它。空表直接 raise。

连续 colormap：

```emo
def viridis() Colormap
def sequential() Colormap
def diverging() Colormap
```

`Colormap` 在 0.0–1.0 的位置上钉 stop，`at(t)`——钳进这个跨度——用 Float64 插值夹住它的两个 stop 的通道;`with_stops` 换掉它们。空表、越界位置、或降序位置直接 raise。三个内置图各用五个 stop 逼近它们的目标。

**颜色是 `(Int64, Int64, Int64)` 的 sRGB 三元组**，每通道 0–255：

```emo
def rgb(r Int64, g Int64, b Int64) (Int64, Int64, Int64)
```

`plot.rgb` 建一个并查范围——越界通道直接 raise——裸三元组也可用，画的时候再校验。`plot.hex("#c0392b")`（或 `"c0392b"`）解析十六进制色，`plot.red`、`plot.blue`、`plot.green`、`plot.orange`、`plot.purple`、`plot.black`、`plot.white`、`plot.gray` 是现成的 sRGB 三元组。不透明度是样式上一个独立的 `Float64`;它搭载在每个样式上，但尚未渲染。跟随调色板的样式(`palette_idx >= 0`)随 `with_theme` 与 `Canvas.set_theme` 换色；显式 `with_color` 的样式带 `palette_idx = -1`，保持自己的墨色。

## mark：没有表时的画法

`plot.mark` 是图表层底下的那一层：一个 mark 是一个值，知道自己怎么画进一个 axes、自己的数据跨多大。数据已经在数组里——或图表层不画你想要的东西——时就自己搭 mark：

```emo
def bar(labels Array[String], values Array[Float64]) Bar
def line(x Array[Float64], y Array[Float64]) Line
def scatter(x Array[Float64], y Array[Float64]) Scatter
def area(x Array[Float64], y Array[Float64]) Area
def hist(values Array[Float64], bins Int64) Hist
def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) Band
def box(labels Array[String], lows Array[Float64], q1s Array[Float64], medians Array[Float64], q3s Array[Float64], his Array[Float64], flier_xs Array[Float64], fliers Array[Float64]) BoxPlot
def violin(labels Array[String], points Int64, xs Array[Float64], density Array[Float64]) Violin
def strip(labels Array[String], xs Array[Float64], ys Array[Float64]) Strip
def point(labels Array[String], xs Array[Float64], ys Array[Float64]) Point
```

每个工厂校验自己的数组、回答一个携带默认样式的 mark。除了 `with_style(s)`，mark 上现在也有常用选项的直通 `with_*` 方法（`Line` 有 `with_color`、`with_width`、`with_dash`、`with_marker`、`with_label`；`Scatter` 还有 `with_size`、`with_colors`、`with_sizes`，其余类推），改一个选项不必再单独写 `line_style()`。所有调用仍然只返回拷贝、不做原地修改：

```emo
plot.mark.line(years, revenue).with_style(
  plot.mark.line_style().with_dash(plot.mark.Dash.dashed).with_color(plot.rgb(47, 111, 179)))
```

### bar

`bar(labels, values)` 每个 label 在它的带中心画一根柱，坐在零基线上。`BarStyle` 携带填充 `color`、带占比 `width`(默认 0.8)、`opacity`、`label`，经 `with_color`、`with_width`、`with_label` 细化。

### line

`line(x, y)` 沿点描一条折线，并在每个点盖上它的 marker 形状。`LineStyle` 携带 `color`、`width`、`dash`、`marker`、`marker_size`、`opacity`、`label`——经对应的 `with_*` 方法细化：

```emo
enum Dash { solid, dashed, dotted, dash_dot }
enum Marker { none, circle, square, triangle, diamond, cross, plus }
```

### scatter

`scatter(x, y)` 在每个点盖章、互不相连。`ScatterStyle` 携带 `color`、`size`、`marker`、`opacity`、`label`;`Marker.none` 的 scatter 什么都不画。scatter 还携带逐点的颜色与尺寸覆盖——数据集图读 `color` 与 `size` 通道所经的那两个数组;超出覆盖数组长度的点画样式值：

```emo
plot.mark.Scatter.new(x: xs, y: ys, style: plot.mark.scatter_style(), colors: point_colors, sizes: point_sizes)
```

### area

`area(x, y)` 填充折线与零基线之间的闭合区域，负值沉到基线下。`AreaStyle` 携带填充 `color`、`edge_color` 与 `edge_width`(沿曲线本身的一笔描边;默认 `0.0` 不描边)、`opacity`、`label`。

### hist

`hist(values, bins)` 把值数进横跨数据的等宽桶、在零基线上铺成柱。等于最大值的落进最后一桶;全部相同的值也堆进最后一桶，因为它们的跨度塌成零。`bins < 1` 直接 raise。`HistStyle` 携带填充 `color`、柱描边的 `edge_color` 与 `edge_width`(默认白、宽 1.0)、`opacity`、`label`。`bin_index(v, lo, span, bins)` 回答一个值落进哪个桶——计数规则单独拆出来。

### band

`band(xs, lo, hi)` 填充同一串 xs 上、下两条曲线之间的区域——一个多边形，上曲线正向读、下曲线反向读。工厂检查 low、high 数组与 xs 等长、且 xs 严格升序。`BandStyle` 携带填充 `color`、`opacity`、`label`。

### box 与 violin

`box(labels, lows, q1s, medians, q3s, his, flier_xs, fliers)` 每个 label 在它的带中心画一个箱——须、填充的四分位箱、中位线、越出须端的盖点。五个统计数组与 labels 等长，flier 两数组彼此等长;工厂检查。`BoxStyle` 携带填充与描边的 `color`、`edge_width`、带占比 `width`(默认 0.5)、`opacity`、`label`。

`violin(labels, points, xs, density)` 每个 label 画一条镜像密度：网格与密度都是平铺的、每个 label 一段 `points` 个条目，密度是带的半宽的分数(0.0 到 1.0)，数组必须恰好 `labels × points` 个条目，否则工厂 raise。`ViolinStyle` 携带填充 `color`、带占比 `width`(默认 0.9)、`opacity`、`label`。

`plot.mark.box` 和 `plot.mark.violin` 是**预计算几何**工厂：手里是原始观测值、还没有 Tukey 统计量或密度网格时，请用 `Canvas.box(labels, values)`（内部自己算 Tukey 统计）或 `Table` 上的 `plot.stat.box`/`plot.stat.violin`。

### text 与 annotate

`plot.mark.text(x, y, body)` 在数据坐标处放一段自由文字（默认 12 号深色字，用 `.with_color(c)`、`.with_size(s)` 细化），不进图例。`plot.mark.annotate(x, y, tx, ty, body)` 把 `body` 放在 `(tx, ty)`，并用纯向量几何算出的箭头指向数据点 `(x, y)`（不需要 TeX 或字体引擎）。在 `Canvas` 上对应的方法是 `c.text(x, y, body)` 和 `c.annotate(body, x, y, tx, ty)`。

### strip 与 point

`strip(labels, xs, ys)` 是类别面上的 scatter：原始点落在各带中心，xs 是带坐标(0.5、1.5、……)，两数组等长;样式是 `ScatterStyle`。`point(labels, xs, ys)` 走过各带——每个 label 一个值、按带序连线并盖样式的 marker;样式是 `LineStyle`(线连、章盖)，`point_style()` 给出该默认。

### heatmap

heatmap mark 是一个预先着色的格子网格——值按列名横、行名纵、行主序排，每个格子的颜色由调用者递进来，mark 对 colormap 一无所知：

```emo
plot.mark.Heatmap.new(col_names: cols, row_names: rows, values: vals, colors: cell_colors)
```

它是唯一一个给两根轴都落标签的 mark——列名落类别 x 面、行名落 y 面。它不带样式、也不进图例。

### Mark 接口

一个 mark 经一个接口自画——`draw`，加上它请坐标轴覆盖的数据跨度：连续 x、y 范围经 `x_min` / `x_max` / `y_min` / `y_max`，类别 x 面经 `bands` 与 `x_labels`，类别 y 面经 `y_labels`(除 heatmap 外所有内置 mark 都为空)，以及图例对 `legend_label` / `legend_sample`。一个新的 mark 家族就是满足这个形状的一个新 struct，像别的 mark 一样进 `with_marks`。

图例开着时(默认)，带标签的 mark 按数组顺序列进绘图区右上角的图例——最后画。label 为空的 mark 不进。

## 什么会 raise

这个包遵守标准库的约定：预期的失败是值，违约才 raise——raise 即进程结束。raise 都是契约违约，消息都带 `plot:` 前缀：

- **表形状**——一个名字被两种列同时占用、各列长度不一、数值列缺 presence 列、多出 stray presence 列、或其长度与数值列不符;
- **表读取**——未知的列名，或表以另一类携带的名字;
- **通道**——未知通道、图表不读的通道、缺 `x` 或 `y`、分组或 facet 通道交给数值列、`color` / `size` 的数值列没有观测值;
- **图形状**——没有可画的行、`reg` 不足两行、`kde` 或 `violin` 撞上不散开的值、矩阵图无数值列或零行;
- **mark 工厂**——数组长度不符、band 的 xs 不升序、`hist` 桶数低于 1;
- **图的组装**——网格低于 1 × 1、axes 多于格子、固定域 `lo >= hi`、log 轴撞上非正值;
- **颜色**——`rgb` 通道越出 0–255、空调色板、colormap 的 stop 为空、越界、或非升序。

数据来自程序之外而不是字面量时，先把读取理顺再建表——读数据这一步属于读取方，一张自相矛盾的表永远是调用方的 bug。
