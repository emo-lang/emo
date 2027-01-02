# `plot` 指南（完整手册页）

Emo `plot` 包的完整指南与参考，覆盖数组 `Canvas` 画图、不可变 `Figure` 与 `Axes` 值图、`Table` 驱动的统计图与分面、底层 mark、主题，以及 SVG、终端和 PNG 输出。本页的英文源文件是 `docs/guide/plot-guide.md`，即 `emo man plot-guide` 提供的内容；本中文译文（`docs/zh-CN/guide/plot-guide.md`）就是 `emo man plot-guide --cn` 提供的内容（管道输出原样打印对应源文件字节，终端上排版成 man 页）；`emo man plot --cn` 是精简包参考页的中文版。

## 能力范围与保证

`plot` 是写在共享运行时之上的纯 Emo 包，manifest 声明的 target 为 `c` 和 `wasm`，并在它能运行的每个目标上给出逐字节相同的结果——解释器、原生 `c` 二进制以及宿主下的 Wasm 把同一个 `Figure` 值渲染成同一串字节。

四层入口在同一个依赖、一次 `import` 之下互相组合：

- **`Canvas` 会话层**——`plot.canvas()` 与 `plot.session()` 提供 pyplot 的增量工作流而不带 pyplot 的全局状态：一个显式、本地持有的对象往当前面板累加 mark，并返回类型化样式句柄。
- **声明式值层**——不可变 struct `Figure` 与 `Axes` 持有 mark，通过 `with_*` 方法不可变细化；渲染是对 `Figure` 的纯调用。
- **数据集层**——带校验的列式 `Table`、类型化 `Channels`（或 `Map[String, String]`）、十四种统计图与分面。`plot.stat` 是类型化通道的入口；根上的 `plot.*` 函数保留 Map 形式。
- **mark 层**——`plot.mark` 里的坐标 mark 和按家族划分的样式 struct，都是满足结构化 `Mark` 接口的值。

`plot` 目前刻意不提供的东西：程序内共享的隐藏当前图或当前坐标轴、`'ro'` 这类格式字符串、交互式 GUI 窗口或阻塞式 `show()`、鼠标键盘事件、3D 图、动画、PDF 输出，以及 TeX/LaTeX 数学排版。不透明度（`opacity`）字段在样式 struct 上存在，但渲染器尚未绘制，因此样式句柄也不暴露它。所有输出格式都是显式的静态结果：SVG 文本、终端盲文文本或 PNG 字节。

## 使用这个包

在 manifest 的 `deps` 块中钉上 `"plot"`，然后 `import "plot"`：

```emo
// package.emo
package {
  name = "demo/charts"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "plot" = "0.1.0"
  }
}
```

```emo
import "plot"
```

`import "plot"` 绑定包短名 `plot`，并开放三个公开模块：

- `plot`——根模块（`plot.emo`）：`Canvas`、句柄、`Figure`、`Axes`、`Table`、`TableBuilder`、`Channels`、主题、常量、渲染函数，以及原有的 Map 通道数据集函数。
- `plot.mark`——mark 与样式（`mark.emo`），在 `import "plot"` 后以 `plot.mark.<name>` 访问（`plot` 包内部称 `mark.<name>`）。
- `plot.stat`——接收类型化 `Channels` 的数据集图表函数及 `*_axes` 形式（`stat.emo`），以 `plot.stat.<name>` 访问。

`plot` 自身只依赖 `bytes`、不做文件 IO，所以 `svg`/`to_svg`、`terminal`/`to_terminal` 和 `png`/`to_png` 都是纯值调用。需要写文件时，在 `deps` 加上 `"file" = "0.1.0"` 并在调用方 `import "file"`：

```emo
import "plot"
import "file"

const c = plot.canvas()
c.line_y([1.0, 4.0, 9.0, 16.0]).color(plot.red).marker(plot.circle)
c.title("Squares").x_label("index")

case file.write("squares.svg", c.to_svg()) {
  (R.ok, _)      then { println("wrote squares.svg") }
  (R.error, why) then { println("write failed: ${why}") }
}
// PNG 是二进制 Bytes；转成逐字节相同的 String 再交给 file.write：
// file.write("squares.png", c.to_png().to_string())
```

`file.write(path, contents String)` 返回 `(R.ok, 写入字节数)` 或 `(R.error, reason)`。PNG 是二进制 `Bytes`；`Bytes.to_string()` 不改字节地把字节缓冲转成 `String`，因此写 PNG 用 `file.write("squares.png", c.to_png().to_string())` 可以完整保留文件字节。

## 画同一张图的四种写法

下面四个程序都建一张带标签的折线图并渲染：

```emo
// 1. Canvas：日常最短路径，累加系列并返回句柄。
import "plot"

const years = [2020.0, 2021.0, 2022.0, 2023.0]
const plan = [42.0, 51.0, 47.0, 62.0]
const actual = [40.0, 53.0, 45.0, 66.0]

const c = plot.canvas()
c.line(years, plan).color(plot.blue).label("plan")
c.line(years, actual).color(plot.red).dash(plot.dashed).marker(plot.circle).label("actual")
c.title("Revenue").x_label("Year").y_label("USD m")

println(c.to_terminal())
println(c.to_svg().length())
```

```emo
// 2. session：线性的 pyplot 式块流程，有词法作用域、无全局状态。
import "plot"

const fig = plot.session() -> (cv plot.Canvas) {
  cv.line([2020.0, 2021.0, 2022.0], [1.0, 4.0, 9.0]).color(plot.blue)
  cv.title("Squared").x_label("n").y_label("n squared")
  return cv
}
println(fig.to_svg())
```

```emo
// 3. 声明式值图：不可变 struct 配 with_* 细化。
import "plot"

const ax = plot.axes()
  .with_x_label("Year")
  .with_y_label("Revenue")
  .with_marks([plot.mark.line([2020.0, 2021.0, 2022.0], [1.0, 4.0, 9.0])])
const fig = plot.figure().with_title("Squared").with_axes([ax])
println(fig.to_svg())
```

```emo
// 4. 由 Table 经类型化 Channels 走数据集图。
import "plot"

const meals = plot.table_builder()
  .num("bill", [16.99, 10.34, 21.01])
  .num("tip", [1.01, 1.66, 3.50])
  .cat("day", ["Sun", "Sat", "Sun"])
  .build()

const fig = plot.stat.scatter(
  meals,
  plot.channels().x("bill").y("tip").color("day"))
println(fig.to_svg())
```

## `Canvas` 会话层

`Canvas` 借用了 pyplot 好上手的机制——一行画一条序列、自动循环配色、靠累加叠加系列、当前坐标面板概念、返回对象改线属性——同时去掉了与 Emo 冲突的部分：

- 没有模块级全局当前图或当前坐标轴。状态只存在某一个 `Canvas` 实例上，两个进程或同一程序里的两个 `Canvas` 绝不会互相覆盖。没有 `gca`、`gcf`、按全局编号切换的 `figure(1)`，也没有必须靠 `close()` 释放内存的全局注册表。
- 没有 MATLAB 格式字符串（`'ro'`）。Emo 的单引号表示 `Char`，`'ro'` 根本不是字符串字面量；用类型化的 `Dash`/`Marker` 枚举和 RGB 颜色取代字符串解析的样式码。
- 没有 `subplot(211)` 魔法整数。布局用 `subplots(rows, cols)` 和 0 起始行列下标的 `select(row, col)`。
- 一个面板不混两套 x 坐标系。类别 mark（`bar`、`box`、`strip`、`point`、`violin`、`heatmap`）坐在 `0..n` 的带位上，连续 mark（`line`、`scatter`、`area`、`hist`、`band`）坐在原始数值上；两者叠加会把一把标尺拉长盖住两套坐标系，两边全部压扁，因此混用面板在画图调用处当场 raise——用 `subplots` + `select` 把两族拆到各自的面板。文本和标注 mark 是覆盖层，两族都能配。
- 没有 `setp` 字符串属性名。句柄方法全部是类型化的，设置某种 mark 没有的属性在编译期就报错。

为什么样式走句柄而不是关键字参数：Emo 没有默认参数(E4009)、没有按参数个数或类型重载(E4039)，命名参数还必须按声明顺序写。因此序列方法只收数据参数并返回句柄，句柄方法可以按任意顺序链式组合。不同元数用各自明确的函数名区分（`line` 对 `line_y`，`hist` 对 `hist_bins`）。

### 创建与导出 `Canvas`

```emo
def canvas() Canvas                                  // plot.canvas()
// Canvas.new() 构建同样的默认值。

def session(fn Block[(Canvas), Canvas]) Figure
```

`plot.canvas()`（即 `Canvas.new()`）建出的 `Canvas` 带默认浅色 `theme()`、主题默认尺寸（`640 × 480` 像素）、含一个空面板的 `1 × 1` 网格（当前选中下标 `0` 的面板）、`Share.all` 域共享，图级 `shared_legend` 默认关闭。

`plot.session(fn)` 新建一个 `Canvas`，调用 `fn(canvas)`，并返回对块返回的那个 `Canvas` 调 `figure()` 得到的不可变 `Figure`。箭头块的参数显式标类型（包外调用写 `plot.Canvas`，包内写 `Canvas`），并显式返回（`return cv`）。块执行期间没有任何东西存进全局。

导出方法不会修改 `Canvas`，也不会交出内部数组的活引用：

- `c.figure() Figure` 构造一个持有新拷贝面板数组的 `Figure`。`Figure` 和 `Axes` 是不可变 struct，存好之后的 marks 数组从不原地修改，因此之后再改 `c` 也改不到已导出的 `Figure`。
- `c.to_svg() String` 等于 `svg(c.figure())`。
- `c.to_terminal() String` 等于 `terminal(c.figure())`。
- `c.to_png() Bytes` 等于 `png(c.figure())`。

### `Canvas` 上的序列方法

每个序列方法画进当前选中的面板，并返回它的句柄（`reg` 返回 `self`）：

```emo
def line(x Array[Float64], y Array[Float64]) LineHandle
def line_y(y Array[Float64]) LineHandle
def scatter(x Array[Float64], y Array[Float64]) ScatterHandle
def bar(labels Array[String], values Array[Float64]) BarHandle
def area(x Array[Float64], y Array[Float64]) AreaHandle
def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) BandHandle
def hist(values Array[Float64]) HistHandle
def hist_bins(values Array[Float64], bins Int64) HistHandle
def box(labels Array[String], values Array[Float64]) BoxHandle
def reg(x Array[Float64], y Array[Float64]) Canvas
def text(x Float64, y Float64, body String) TextHandle
def annotate(body String, x Float64, y Float64, tx Float64, ty Float64) AnnotationHandle
```

每个方法的契约与默认值：

- **`line(x, y)`** 按数组顺序描折线，默认不盖 marker（`line_style` 的 `marker` 默认是 `Marker.none`，调用 `.marker(...)` 后才盖章）。`x` 与 `y` 必须等长，否则调用时立即 raise；允许两者同为空数组。颜色取当前面板下一个调色板槽位，线宽 `1.5`，实线，无标签。
- **`line_y(y)`** 合成 `x = [0.0, 1.0, ..., (n - 1).to_float64()]` 后委托给 `line(xs, y)`。因为 Emo 无重载，`line` 不分单双参数两个版本。
- **`scatter(x, y)`** 在每个点画 `Marker.circle`，默认尺寸 `6.0`，不连线，校验 `x`/`y` 等长，颜色取下一个调色板槽位。返回的 `ScatterHandle` 上的 `colors` 和 `sizes` 提供逐点覆盖。
- **`bar(labels, values)`** 按给定精确高度在零基线上画柱——绝不求均值。`labels.length()` 必须等于 `values.length()`（不等直接 raise）。柱落在类别 x 面的 band 中心 `0.5, 1.5, ...`，`labels` 作为刻度标签；默认带占比宽度 `0.8`，颜色取下一个调色板槽位。注意：`plot.bar(t, ch)` 是另一个函数——数据集统计 bar 图按类别求 `y` 均值。
- **`area(x, y)`** 填充折线与零基线（`0.0`）之间的多边形，负值落到零线下方；校验等长。默认填充取下一个调色板槽位，默认描边宽度 `0.0`（不设 `edge_width` 就不画边线）。
- **`band(xs, lo, hi)`** 在同一段 `xs` 上填充下曲线与上曲线之间的区域，走 `band` 工厂校验（三个数组等长、至少两点、`xs` 严格升序）。用 `band_style()` 默认样式（`(226, 233, 240)`、`opacity` `1.0`、无标签），不推进调色板循环计数。
- **`hist(values)`** 按观测 `[min, max]` 跨度分进 `ceil(sqrt(n))` 个等宽箱（至少一箱），委托给 `hist_bins`。**`hist_bins(values, bins)`** 调用 `mark.hist`（`bins < 1` 时 raise），用 `hist_style` 的白色描边（`edge_width` `1.0`），填充色取下一个调色板槽位。最大值落进最后一箱。
- **`box(labels, values)`** 按类别标签分组从原始值算 Tukey 统计（水平去重并按字节排序）：下须、`q1`、中位数、`q3`、上须（四分位两侧 `1.5 · IQR` 内的最远点），以及须外的离群点。`labels` 与 `values` 等长且非空。生成一个带 `box_style()` 默认样式的 `BoxPlot` mark；不推进调色板循环。
- **`reg(x, y)`** 校验等长和至少两点，用 `internal.stats.ols` 做最小二乘拟合，往当前面板按绘制顺序追加三个 mark：均值响应的 95% 置信带（在 `xlo` 到 `xhi` 上取 50 个网格点，标签 `"95% band"`）、散点（默认散点样式、无标签）和拟合直线（标签 `"fit"`）。返回 `Canvas` 供链式调用。`x` 列数值不铺开时拟合 raise。
- **`text(x, y, body)`** 在数据坐标 `(x, y)` 放一段 `TextMark`，默认字号 `12.0`、颜色取图主题的 `foreground` 墨色，可用 `.color` 和 `.size` 调整。不进图例。
- **`annotate(body, x, y, tx, ty)`** 把文字 `body` 放在数据坐标 `(tx, ty)`，并画一支指向数据点 `(x, y)`（箭头尖端）的箭头，箭头头部用纯向量几何计算（不需要三角函数库或字体度量）。默认字号 `12.0`，颜色取 `theme.foreground`。注意参数顺序：先文字内容，再箭头尖端 `(x, y)`，再文字位置 `(tx, ty)`；底层工厂 `plot.mark.annotate(x, y, tx, ty, body)` 则把尖端坐标放在最前。

### `Canvas` 上的装饰与坐标轴方法

这里每个方法都修改 `Canvas` 并返回 `self`。除特别注明外只作用于当前面板：

```emo
def title(s String) Canvas          // 当前面板标题（画在绘图区上方居中）
def figure_title(s String) Canvas   // 整图标题（画一次，在网格上方）
def x_label(s String) Canvas
def y_label(s String) Canvas
def domain(xlo Float64, xhi Float64, ylo Float64, yhi Float64) Canvas
def x_domain(lo Float64, hi Float64) Canvas
def y_domain(lo Float64, hi Float64) Canvas
def auto_domain() Canvas
def x_scale(s Scale) Canvas         // Scale.linear 或 Scale.log
def y_scale(s Scale) Canvas
def grid(on Bool) Canvas            // 当前面板自己的网格线开关
def legend(on Bool) Canvas          // 当前面板自己的图例开关
def size(w Float64, h Float64) Canvas
def set_theme(t Theme) Canvas
```

行为细节：

- 设固定域（`domain`、`x_domain`、`y_domain`）把对应轴切到 `Domain.fixed`；`lo >= hi` 在渲染时 raise。`auto_domain()` 把当前面板的 x 和 y 域都重置回 `Domain.auto`。固定域外的 mark 几何会被裁剪进绘图矩形。
- `x_scale` / `y_scale` 接收类型化 `Scale` 枚举（`Scale.linear`、`Scale.log`），不收字符串。log 轴把域对齐到包住它的 10 的幂，非正的数据或域边界直接 raise。
- `grid(on)` 设置面板自身的 `grid` 标志；只有该标志与 `theme.grid.visible` 同时为真才画网格线。`legend(on)` 切换本面板图例；即便 `legend` 为 true，也至少有一条 mark 有非空标签才会画图例框。
- `size(w, h)` 设置整张图的像素尺寸。默认图是 `640 × 480`；终端渲染器每 4 像素宽折一列字符、每 8 像素高折一行，`c.size(320.0, 240.0)` 正好放进 80 列终端。
- `set_theme(t)` 替换 `Canvas` 主题，并把已有携带调色板槽位（`palette_idx >= 0`）的 mark 重染到新主题调色板；显式指定颜色的 mark（`palette_idx = -1`）保留自己的颜色。之后再画的系列也在新调色板上循环。

### `Canvas` 上的面板、组合与清理方法

```emo
def subplots(rows Int64, cols Int64) Canvas
def select(row Int64, col Int64) Canvas
def share_domains(s Share) Canvas             // Share.all(默认)或 Share.none
def shared_legend(on Bool) Canvas
def add_marks(ms Array[mark.Mark]) Canvas
def set_axes(ax Axes) Canvas
def clear_panel() Canvas
def clear() Canvas
```

- `subplots(rows, cols)` 用 `rows × cols` 个新建的空 `axes()` 按行主序替换整个面板布局。`rows` 和 `cols` 必须都至少为 `1`，否则 raise。下标 `0` 的面板成为当前面板，各面板调色板循环归零，之前的所有样式句柄失效。`share_mode` 和 `use_shared_legend` 保持不变。
- `select(row, col)` 让下标为 `row * cols + col` 的面板成为后续绘制和装饰的目标。`row` 和 `col` 用 0 起始下标（与 Emo 数组一致），必须落在当前网格内，否则 raise。
- `share_domains(Share.all)`（默认）先解析每个非空面板的域，再让每个非空面板画在自己坐标族的域并集上，面板之间用同一把标尺可比；`Share.none` 让每个面板用自己的域。并集绝不跨坐标族：固定域的面板原样保留自己的域，类别面板（带位）只与类别面板取并集，连续面板只与连续面板取并集。
- `shared_legend(true)` 在图的右侧画一份去重图例：跨面板按面板顺序首次出现顺序列出每个带标签 mark 的标签一次，图例宽度从面板网格宽度里扣除。
- `add_marks(ms)` 把已经构造好的 `mark.Mark`（例如来自 `plot.mark.*`）按数组顺序追加到当前面板，保留它们原有样式。这样加入的 mark 会分配 Canvas 内部 id 用于记账，方法返回 `self`（不返回句柄）。
- `set_axes(ax)` 用一张值 `Axes` 整体替换当前面板——这是把 `plot.stat.*_axes` 放进某个子图格位的方式。指向该面板旧内容的句柄随之失效，再调用即 raise。该格位的调色板循环计数保持不变。
- `clear_panel()` 用新建的默认 `axes()` 替换当前面板（重置其轴标签、比例尺、域、标题、`grid` 开关和图例开关），把该面板的调色板循环归零，并让指向它的句柄失效。其他面板不受影响。
- `clear()` 以当前的 `grid_rows` 和 `grid_cols` 调 `subplots`（重建所有全新面板，保留 `share_mode` 和 `use_shared_legend`），清空图题，并让所有句柄失效。

要把数据集图放进某个格位，先用它的 `*_axes` 形式建出 `Axes`，再交给 `set_axes`：

```emo
c.select(0, 1)
c.set_axes(plot.stat.scatter_axes(meals, plot.channels().x("bill").y("tip").color("day")))
```

### `Canvas` 的低层内部方法

样式句柄会直接调用 `Canvas` 上的一组记账方法。按 Emo 的结构化可见性规则它们是公开的，但普通画图代码不应调用：`cur_axes()`（当前 `Axes`）、`set_cur_axes(ax)`（替换当前面板槽位）、`store_mark(m)`（追加一条 mark 并返回新整数 id）、`get_mark(id)` 和 `put_mark(id, m)`（按 id 读或替换 mark，id 未知或已清除时 raise）、`next_cycle()`（读并推进当前面板调色板计数）以及 `drop_current_locations()`（清除当前面板的句柄定位）。句柄方法每次调用都按 id 查表，不跨 `clear`/`set_axes` 持有数组下标。

## 样式句柄

每个句柄是一个小 class，持有 `owner: Canvas` 和 `mark_id: Int64`。下面每个方法都就地修改 `Canvas` 上的那一条 mark 并返回 `self`，因此覆盖样式可以连续链写而不必重复写句柄变量名：

```emo
// LineHandle
def color(c (Int64, Int64, Int64)) LineHandle
def width(w Float64) LineHandle
def dash(d mark.Dash) LineHandle
def marker(mk mark.Marker) LineHandle
def marker_size(s Float64) LineHandle
def label(s String) LineHandle

// ScatterHandle
def color(c (Int64, Int64, Int64)) ScatterHandle
def size(s Float64) ScatterHandle
def marker(mk mark.Marker) ScatterHandle
def label(s String) ScatterHandle
def colors(cs Array[(Int64, Int64, Int64)]) ScatterHandle
def sizes(ss Array[Float64]) ScatterHandle

// BarHandle
def color(c (Int64, Int64, Int64)) BarHandle
def width(w Float64) BarHandle
def label(s String) BarHandle

// AreaHandle
def color(c (Int64, Int64, Int64)) AreaHandle
def edge_color(c (Int64, Int64, Int64)) AreaHandle
def edge_width(w Float64) AreaHandle
def label(s String) AreaHandle

// HistHandle
def color(c (Int64, Int64, Int64)) HistHandle
def edge_color(c (Int64, Int64, Int64)) HistHandle
def edge_width(w Float64) HistHandle
def label(s String) HistHandle

// BandHandle
def color(c (Int64, Int64, Int64)) BandHandle
def label(s String) BandHandle

// BoxHandle
def color(c (Int64, Int64, Int64)) BoxHandle
def edge_color(c (Int64, Int64, Int64)) BoxHandle
def edge_width(w Float64) BoxHandle
def width(w Float64) BoxHandle
def label(s String) BoxHandle

// TextHandle
def color(c (Int64, Int64, Int64)) TextHandle
def size(s Float64) TextHandle

// AnnotationHandle
def color(c (Int64, Int64, Int64)) AnnotationHandle
def size(s Float64) AnnotationHandle
```

所有句柄共有的规则：

- 在任何跟随调色板的 mark 上调用 `.color(...)` 会把样式的 `palette_idx` 重置为 `-1`，变成显式颜色，之后的 `with_theme` 或 `set_theme` 不会重染它。`.label("")` 把 mark 移出图例（非空标签进图例），图例顺序与 marks 数组顺序一致。
- `ScatterHandle.colors(cs)` 和 `sizes(ss)` 设置 `Scatter` 上的逐点数组：第 `i` 个点在 `i < cs.length()` 时用 `cs[i]`，否则用句柄基础色（`.color` 或样式色）。`marker` 为 `Marker.none` 的散点不画任何点。
- 句柄更新只重建 `Axes` 里的那一条 mark 并放进新的 marks 数组，之前已导出的 `Figure` 快照保持原样。
- mark 被 `clear_panel`、`clear`、`subplots` 或 `set_axes` 移除后，旧句柄的任何方法调用都会 raise（消息以 `plot: this mark is no longer on the canvas` 开头）。句柄只调用自己家族的方法，绝不会把另一种 mark 改错样式。

## 颜色、枚举与常量

颜色是 `(Int64, Int64, Int64)` 的 sRGB 三元组，通道范围 `0` 到 `255`；不透明度是样式上单独的 `opacity Float64` 字段（尚未渲染）。`plot` 根上的函数：

```emo
def rgb(r Int64, g Int64, b Int64) (Int64, Int64, Int64)
def hex(s String) (Int64, Int64, Int64)
```

`rgb` 校验 `0 <= channel <= 255`，越界通道 raise 并给出指明通道的 `plot:` 消息；裸三元组字面量也接受，绘制时再校验。`hex` 接受 `"#rrggbb"` 或 `"rrggbb"`（大小写十六进制字母均可），长度或字符不对直接 raise。

短常量（都是模块级 `const` 值，不是函数）：

| 常量 | 值 |
|---|---|
| `plot.red` | `(192, 57, 43)` |
| `plot.blue` | `(47, 111, 179)` |
| `plot.green` | `(85, 168, 104)` |
| `plot.orange` | `(230, 145, 56)` |
| `plot.purple` | `(148, 103, 189)` |
| `plot.black` | `(34, 34, 34)` |
| `plot.white` | `(255, 255, 255)` |
| `plot.gray` | `(136, 136, 136)` |
| `plot.solid` / `dashed` / `dotted` / `dash_dot` | `mark.Dash.solid` / `.dashed` / `.dotted` / `.dash_dot` |
| `plot.circle` / `square` / `triangle` / `diamond` / `cross` / `plus` | 对应的 `mark.Marker` 成员 |

`plot` 根与 `plot.mark` 里的枚举：

- `plot.Scale`——`linear`、`log`（如 `plot.Scale.log`）。
- `plot.Domain`——`auto`、`fixed`。
- `plot.Share`——`all`、`none`（跨面板域共享）。
- `plot.Anchor`——`start`、`middle`、`end`（`TextStyle` 用）。
- `plot.Weight`——`regular`、`bold`（`TextStyle` 用）。
- `plot.Presence`——`present`、`absent`（`Table` 缺失数字标记）。
- `plot.mark.Dash`——`solid`、`dashed`、`dotted`、`dash_dot`；`dash_array(d)` 分别映射为 SVG 描边虚线串 `""`、`"7 4"`、`"1.5 3.5"`、`"7 3 1.5 3"`。
- `plot.mark.Marker`——`none`、`circle`、`square`、`triangle`、`diamond`、`cross`、`plus`。`Marker.none` 不盖点章。
- `plot.mark.AnchorText`——`start`、`middle`、`end`（`TextMark` 的水平文字锚点）。

## 声明式值层（`Figure` 与 `Axes`）

`Figure` 是持有 `Axes` 数组的不可变 struct；`Axes` 是持有 marks 数组（`Array[mark.Mark]`，结构化接口）的不可变 struct。每个 `with_*` 方法返回新 struct，不改接收者。`Canvas` 建立在这同一批值之上，`plot.stat` 和根数据集函数返回的也是这一层的 `Figure` 或 `Axes` 值。

`plot` 根上的构造器与渲染入口：

```emo
def figure() Figure
def axes() Axes
def svg(fig Figure) String
def terminal(fig Figure) String
def png(fig Figure) Bytes
```

- `figure()` 返回默认图：主题尺寸（`640 × 480`）、空图题、默认浅色主题、一个默认 `axes()` 放在 `(1, 1)` 网格里、`share = Share.all`、`shared_legend = false`。
- `axes()` 返回默认坐标面板：`x_label = ""`、`y_label = ""`、两条轴 `Scale.linear`、两条轴 `Domain.auto`、`legend = true`、`title = ""`、`marks = []`、`grid = true`。

`Figure` 的字段与方法：

- 字段：`width Float64`、`height Float64`、`title String`、`theme Theme`、`axes Array[Axes]`、`grid (Int64, Int64)`（行、列）、`share Share`、`shared_legend Bool`。
- 方法（除 `to_*` 外都返回新 `Figure`）：

```emo
def with_title(t String) Figure
def with_size(w Float64, h Float64) Figure
def with_theme(t Theme) Figure          // 换主题并重染调色板槽位 mark
def with_grid(rows Int64, cols Int64) Figure
def with_axes(a Array[Axes]) Figure
def with_added_axis(ax Axes) Figure     // 追加一个 Axes；网格满时自动加行
def with_share(s Share) Figure
def with_shared_legend(on Bool) Figure
def to_svg() String
def to_terminal() String
def to_png() Bytes
```

`with_added_axis(ax)` 追加到 `self.axes`，并且仅当新的 axes 数量超过 `grid_rows × grid_cols` 时，把 `grid_rows` 增到 `ceil(count / cols)`，同时保持 `cols` 不变。`Figure.new(...)` 也公开（`init` 按 `width`、`height`、`title`、`theme`、`axes`、`grid`、`share`、`shared_legend` 顺序收参），但惯用起点是 `figure()` 加 `with_*`。

`Axes` 的字段与方法：

- 字段：`x_label String`、`y_label String`、`x_scale Scale`、`y_scale Scale`、`x_domain (Domain, Float64, Float64)`、`y_domain (Domain, Float64, Float64)`（标签为 `Domain.auto` 或 `Domain.fixed`，附低、高两端）、`legend Bool`、`title String`、`marks Array[mark.Mark]`、`grid Bool`。
- 方法（都返回新 `Axes`）：

```emo
def with_x_label(s String) Axes
def with_y_label(s String) Axes
def with_x_scale(s Scale) Axes
def with_y_scale(s Scale) Axes
def with_x_domain(a Float64, b Float64) Axes
def with_y_domain(a Float64, b Float64) Axes
def with_auto_domain() Axes         // x 和 y 都回到 Domain.auto
def with_marks(m Array[mark.Mark]) Axes  // 替换整个 mark 数组
def with_mark(m mark.Mark) Axes          // 在末尾追加一条 mark
def with_legend(on Bool) Axes
def with_grid(on Bool) Axes
def with_title(s String) Axes
```

绘制顺序就是 `marks` 数组顺序：靠前的先画，靠后的盖在上面；没有独立的 z 序字段。网格线总画在所有 mark 背后，图例最后画在最上面。

### 域推断与比例尺

每个面板在渲染时解析域：

- `Domain.auto` 下线性 x 跨所有 mark 的 `x_min`/`x_max` 原始 `[min, max]`；线性 y 从最小 `y_min` 跨到 `scale.nice_ceil(max_y_max)`（nice-number 上界）。没有 mark 时域落在 `(0.0, 1.0)` 附近。
- `Scale.log` 下自动域向下、向上对齐到包住数据的 10 的幂，刻度为十倍位对数刻度（每十倍位 `1`，跨度不超过两个十倍位时加入 `2` 和 `5` 步）；任何非正的数据最小值或固定域边界都 raise，消息以 `plot:` 开头。
- `Domain.fixed`（由 `with_x_domain`/`with_y_domain` 设置）原样携带调用者的两端，在渲染时检查 `lo < hi`（否则 raise），刻度落在固定两端内。
- 线性轴刻度用 `scale.ticks(lo, hi, 5)`。数字刻度标签经 `tick_text(x)`：等于自身向下取整的值不带 `.0` 打印（如 `"2"`），其余用浮点 `to_string()`。

固定域原样携带调用者给的两端，并把落在矩形外的数据裁掉——越界的数据不再洒到邻近面板或标签上：

```emo
const fixed_ax = plot.axes().with_x_label("Year").with_y_label("Revenue").with_y_domain(40.0, 80.0).with_marks([
  plot.mark.line([2020.0, 2021.0, 2022.0, 2023.0], [42.0, 51.0, 47.0, 62.0])
])
```

### 像素空间裁剪

mark 的数据几何绝不画出面板的绘图矩形。裁剪在数据到像素映射（`DrawContext.px` 和 `py`）之后在像素空间进行，实现在 `internal/clip.emo`，每个内置 mark 都调用它：

- 折线段（`Line`、`Point`）用 Liang-Barsky 线段裁剪；两端都在矩形内的线段按原始坐标原样发出。
- 点章（`Scatter`、`Line`、`Strip`、`Point`、箱线离群点）只在点中心位于矩形内时绘制。
- 柱和直方格（`Bar`、`Hist`、`BoxPlot` 的箱子、`Heatmap` 单元格）把矩形边界裁剪到绘图框；本来就在框内的矩形原样发出。
- 填充多边形（`Area`、`Band`、`Violin`）用 Sutherland-Hodgman 半平面裁剪，剩余顶点达到 3 个才画。

域内快路径保证本来就在框内的几何原样不动，自动域图的字节输出与不裁剪的 golden 完全一致。坐标轴线、刻度、刻度标签、轴标签、标题和图例属于外框装饰，按设计画在数据矩形之外。`Annotation` 的文字和箭头按其数据坐标映射后直接画在像素空间，因此紧固定域外的文字标注依然能显示。

### 类别面与轴标签

mark 通过 `bands()`（band 数）和 `x_labels()` / `y_labels()` 表达类别位置。当某轴不是 log 比例尺且第一个带非空 `x_labels()` 的 mark 的 `bands() > 0` 时，x 轴把刻度放在 band 中心 `0.5, 1.5, ...` 并打印这些标签而不打数字。y 轴同理取第一个带非空 `y_labels()` 的 mark（`Heatmap` 的行名）。若多个 mark 在同一轴提供类别标签，mark 顺序里的第一个拥有该轴刻度标签。

### 网格线、标题与图例

- 当 `ax.grid` 与 `theme.grid.visible` 同时为真时，在解析后的 x、y 刻度位置画网格线，样式取 `theme.grid.color`、`width` 和 `dash`（`mark.dash_array` 把虚线枚举转成描边样式串）。
- 图的 `title` 画一次在网格上方 `(64.0, 30.0)`，用 `theme.title` 样式（`size`、`anchor`、`weight`、`color`）。每个面板的 `Axes.title` 在绘图区上方居中，用 `theme.label` 样式。
- 轴标签用 `theme.axis.label_size`；x 标签在刻度标签下方居中，y 标签横排在左轴线上方。
- 面板级图例：在 `ax.legend` 为 true 且至少一条 mark 的 `legend_label()` 非空时绘制。位于面板右上角，按 `theme.spacing` 内缩，底色填 `theme.background`，行高 `20.0` 像素，每行画该族 `legend_sample` 样例和标签文字。只列标签非空的 mark，顺序为 marks 数组顺序。
- 图级共享图例：在 `fig.shared_legend` 为 true 且存在带标签 mark 时画在图右侧、与第一行齐平。跨面板按标签去重，按首次出现顺序排列。因为包不带字体度量，图例宽度按近似字宽估算（`26 + 7 × 字符数` 再加留白），宽字形下只是近似宽度。

### 主题、调色板与色图

`Theme` 是 `Figure.theme` 上的值（`Theme` struct 字段全部公开）：

- `background` 与 `foreground`（`(Int64, Int64, Int64)` 墨色）。
- `grid`（`GridStyle`）、`axis`（`AxisStyle`）、`title` 和 `label`（`TextStyle`）。
- `palette`（`Palette`）和 `cmap`（`Colormap`）。
- `spacing Float64`（面板间距、图例内缩量、共享图例间隔基准）和 `width Float64`、`height Float64`（`figure()` 读取的默认尺寸）。

构造器与 `with_*` 方法：

```emo
def theme() Theme
def dark_theme() Theme

// Theme 方法（每个返回新 Theme）：
// with_background, with_foreground, with_grid, with_axis, with_title,
// with_label, with_palette, with_cmap, with_spacing, with_size(w, h)

def grid_style() GridStyle
// GridStyle 字段：color, width, dash, visible
// GridStyle 方法：with_color, with_width, with_dash, with_visible

// AxisStyle 字段：color, width, tick_len, label_size
// AxisStyle 方法：with_color, with_width, with_tick_len, with_label_size

// TextStyle 字段：color, size, anchor (Anchor), weight (Weight)
// TextStyle 方法：with_color, with_size, with_anchor, with_weight

def palette() Palette
// Palette 方法：color(i Int64), with_colors(cs Array[(Int64, Int64, Int64)])

def viridis() Colormap
def sequential() Colormap
def diverging() Colormap
// Colormap 方法：at(t Float64), with_stops(ss)
```

- `Palette.color(i)` 按调色板长度取模循环（`i % length`）。空颜色列表在 `Palette.new` / `with_colors` 中 raise。默认 `palette()` 为 `[(47, 111, 179), (192, 57, 43), (85, 168, 104), (230, 145, 56), (148, 103, 189)]`。
- `Colormap` 存 `(position, color)` 色标，位置在 `0.0..1.0` 内且严格升序；`init`/`with_stops` 对空列表、越界位置或非升序对 raise。`at(t)` 把 `t` 钳进 `0.0..1.0`，在夹住它的两个色标间按 RGB 通道线性插值（四舍五入成整数通道）。三个内置色图各用五个色标逼近 viridis、蓝色顺序色图和红蓝发散色图。
- `dark_theme()` 保留同一调色板与 viridis 色图，但背景换为 `(24, 26, 32)`，前景墨色、网格、轴线、标题和标签样式换成适配深色底的配色。`figure()` 使用 `theme()`；`theme.width`/`height` 默认 `640.0`/`480.0`，用 `Theme.with_size` 细化（要作用到一张具体的图，用 `Figure.with_size` 最明确）。

调色板槽位重染规则（`with_theme` 如何作用于 mark）：

- 五个样式 struct 在 `color` 旁携带 `palette_idx Int64` 字段：`BarStyle`、`LineStyle`、`ScatterStyle`、`AreaStyle`、`HistStyle`。它们的工厂（`bar_style()`、`line_style()` 等）设 `palette_idx: -1`（画字面量 `color`），`with_color` 也保持 `-1`。
- `style.with_palette_slot(i, c)` 设 `palette_idx: i` 并把 `c` 存为当前回退色。`Figure.with_theme(t)` 和 `Canvas.set_theme(t)` 遍历图（或画布）上所有 mark，对这五个家族里 `palette_idx >= 0` 的 mark 把 `color` 改成 `t.palette.color(palette_idx)`。图例样例也读同一个 `style.color`，因此图例颜色与 mark 一起更新。
- 数据集图给类别通道分组色设 `palette_idx`；`Canvas` 给自动循环系列设它。显式 `with_color` 或句柄 `.color` 把 `palette_idx` 重置回 `-1`，保护用户指定的颜色。
- 来自色图而非调色板的颜色——`Scatter.colors` 里数值 `color` 通道的逐点颜色，以及预着色的 `Heatmap.colors`——在构造 mark 时算好，`with_theme` 时不重新求值。

### 面板网格与共享规则

`Figure.grid`（`(rows, cols)`）把面板按行主序排进 `fig.width × fig.height`（扣除共享图例宽度）并隔以 `theme.spacing`。超出 `axes.length()` 的尾部格子留背景色。若 `axes.length() > rows * cols` 或 `rows < 1` 或 `cols < 1`，渲染时 raise。`Figure.with_axes` 替换 axes 列表但不扩大网格；需要逐个增加时用 `with_added_axis`。

`marks.length() == 0` 的 `Axes` 是空白格：`render` 完全跳过它的网格、边框、刻度和标签绘制，也不让它进入共享域并集。`Share.all` 按轴、在同一坐标族内对非空白面板的已解析域取并集——固定域原样钉在自己的面板上，类别面板与类别面板取并集，连续面板与连续面板取并集——每个面板画在自己这族的并集上；`Share.none` 保留各面板自己的域。矩阵数据集图会在生成的图上设置 `Share.none`。

手搭的网格自己组装 axes、交给图：

```emo
const quarters = ["Q1", "Q2", "Q3", "Q4"]
const units_ax = plot.axes().with_x_label("Quarter").with_y_label("Units").with_marks([plot.mark.bar(quarters, [20.0, 28.0, 26.0, 34.0])])
const revenue_ax = plot.axes().with_x_label("Quarter").with_y_label("Revenue").with_marks([plot.mark.bar(quarters, [180.0, 220.0, 190.0, 260.0])])
const costs_ax = plot.axes().with_x_label("Quarter").with_y_label("Costs").with_marks([plot.mark.bar(quarters, [120.0, 160.0, 140.0, 190.0])])

plot.svg(plot.figure().with_title("Quarterly review").with_grid(2, 2).with_axes([units_ax, revenue_ax, costs_ax]))
```

每种数据集图也都有单面板的 `*_axes` 形态、只回答 `Axes`——同样的表、同样的通道，回答一个 axes 而不是一张图——正适合放进网格格位：

```emo
const ax = plot.scatter_axes(meals, { "x": "bill", "y": "tip", "color": "day" }).with_title("Weekend bills")
plot.svg(plot.figure().with_axes([ax]))
```

## 表与缺失数字

`Table` 是包内最小的列表——刻意不做成 data-frame。数值列与类别列分开存放，共享同一个行数 `rows Int64`：

- 数值列在 `t.numbers`（`Map[String, Array[Float64]]`），每列配 `t.presence` 里一条平行的 `Array[Presence]`（`Presence.present` 或 `Presence.absent`）。
- 类别列在 `t.labels`（`Map[String, Array[String]]`）。
- 读取：`t.number(name) Array[Float64]`、`t.presence(name) Array[Presence]`、`t.label(name) Array[String]`。按错误的列类读取、或读表里不存在的名字，都会 raise，错误消息带列名。

缺失数字用 presence 标签而不是 `NaN`（语言的血缘之一 BEAM/Erlang 浮点装不下 NaN；显式 presence 让缺失成为类型化值）。统计与数据集图会跳过任一必需数值输入为 `Presence.absent` 的行。`plot.observed(numbers, presence)` 把数值列过滤到 `present` 条目（两数组长度不等时 raise）。

带校验地建表：

```emo
def table(numbers Map[String, Array[Float64]], labels Map[String, Array[String]]) Table
def table_missing(
  numbers Map[String, Array[Float64]],
  presence Map[String, Array[Presence]],
  labels Map[String, Array[String]]) Table
def table_builder() TableBuilder
```

`table` 为每个数值列生成全在场 presence 数组。`table_missing` 检查：没有列名同时出现在 `numbers` 与 `labels`、每个数值列都有 presence 项、没有游离的 presence 项、每个数值/presence 对以及每个类别数组长度一致（第一个列的长度即行数）。任一违例都 raise——手写的表字面量是程序员意图，形状不符是契约错误而不是可恢复的解析错误。

`TableBuilder`（用 `plot.table_builder()` 或 `TableBuilder.new()` 创建）逐列收集并返回 `self`：

```emo
def num(name String, values Array[Float64]) TableBuilder
def num_missing(name String, values Array[Float64], present Array[Presence]) TableBuilder
def cat(name String, labels Array[String]) TableBuilder
def build() Table
```

`build()` 复制显式 presence 数组，给没有显式 presence 的数值列补上全在场数组，再交给 `table_missing` 做全部校验与 raise。对同一个名字先 `.cat` 再 `.num` 会在 `build()` 被名字重叠检查抓到。

一次 `table` 调用读起来就像它建出的数据——这里的 `meals` 在四行之上带三个数值列、两个类别列：

```emo
const meals = plot.table(
  { "bill": [16.99, 10.34, 21.01, 23.68], "tip": [1.01, 1.66, 3.50, 3.31], "party": [2.0, 3.0, 2.0, 4.0] },
  { "day": ["Sun", "Sat", "Sun", "Sat"], "time": ["Dinner", "Dinner", "Lunch", "Dinner"] }
)
```

读取走列的类型这一边——`rows` 是行数：

```emo
meals.rows                    // 4
meals.number("bill")          // 数值列的值
meals.presence("bill")        // 并行的 presence 数组
meals.label("day")            // 类别列的值
```

`Table` 上也可直接用的列辅助：

- `plot.channel_colors(t, name, theme) Array[(Int64, Int64, Int64)]`——用 `theme` 解出一列每行的颜色。数值列把观测到的 `present` 值在跨度上归一化（`hi == lo` 或条目 `absent` 时取 `0.0`）并读 `theme.cmap`；类别列把水平的排序位置经 `theme.palette.color` 映射。未知列 raise；没有任何在场值的数值列也 raise。

## 通道与 `plot.stat`

共有八个通道词：`x`、`y`、`color`、`size`、`marker`、`dash`、`facet_row`、`facet_col`。通道的值只能是列名——常量值属于样式，不进通道。

传通道有两种方式：

1. 用 `plot.channels()`（或 `Channels.new()`）建 `Channels`，方法链式返回自身，并可用 `.to_map()` 转成 Map：

```emo
def channels() Channels
// Channels 方法（都返回 self）：
// x(name), y(name), color(name), size(name), marker(name), dash(name),
// facet_row(name), facet_col(name), to_map() Map[String, String]
```

像 `.colour("day")` 这样拼错的方法名直接编译失败。`to_map()` 返回一份新的 `Map` 拷贝。`plot.stat` 模块函数接收 `(t Table, ch Channels)`：

```emo
// plot.stat 中的签名（外部调用时类型写作 plot.Table、plot.Channels 等）：
def scatter(t Table, ch Channels) Figure
def line(t Table, ch Channels) Figure
def reg(t Table, ch Channels) Figure
def hist(t Table, ch Channels) Figure
def kde(t Table, ch Channels) Figure
def ecdf(t Table, ch Channels) Figure
def box(t Table, ch Channels) Figure
def violin(t Table, ch Channels) Figure
def bar(t Table, ch Channels) Figure
def count(t Table, ch Channels) Figure
def strip(t Table, ch Channels) Figure
def point(t Table, ch Channels) Figure
def heatmap(t Table, ch Channels) Figure
def clustermap(t Table, ch Channels) Figure
```

每个都有名字后加 `_axes` 的 `Axes` 返回版本，参数相同（如 `plot.stat.scatter_axes(t, ch) plot.Axes`、`plot.stat.line_axes`，一直到 `clustermap_axes`）。即源码签名各为 `def <name>(t plot.Table, ch plot.Channels) plot.Figure` 和 `def <name>_axes(t plot.Table, ch plot.Channels) plot.Axes`。

2. 原有的根函数接收 `Map[String, String]`，为兼容原样不变：`plot.scatter(t Table, ch Map[String, String]) Figure`，同样 14 个名字（`plot.line`、`plot.reg`、`plot.hist`、`plot.kde`、`plot.ecdf`、`plot.box`、`plot.violin`、`plot.bar`、`plot.count`、`plot.strip`、`plot.point`、`plot.heatmap`、`plot.clustermap`），以及根上的 `*_axes` 形式（`plot.scatter_axes`、`plot.line_axes`、……、`plot.clustermap_axes`）。另有两个公开根辅助直接暴露分派：`plot.panel_axes(kind String, t Table, ch Map[String, String]) Axes`（为给定图型名建单个不分面面板）和 `plot.faceted(t Table, ch Map[String, String], kind String) Figure`（对图型 `kind` 运行分面组装器）。

两种形式回答同一张图——`to_map()` 负责转换：

```emo
const ch = plot.channels().x("bill").y("tip").color("day").size("party")
const f1 = plot.stat.scatter(meals, ch)
const f2 = plot.scatter(meals, ch.to_map())   // 相同的 Figure
```

两种形式的通道校验只在通道“名字”拼错在哪一步暴露上不同：`Channels` 在编译期抓错方法名，Map 形式在运行时经 `internal.channels.check` 检查键（未知词或该图不读的通道 raise）。列种类、必需通道和行形状两者都在建图时检查。`Channels` 里漏掉必需通道同样会在建图时因通道缺失而 raise。

各数据集图读取的通道（`r` 必填，`o` 可选，`-` 不读且在 Map 形式里传入即 raise）：

| 图 | `x` | `y` | `color` | `size` | `marker` / `dash` | `facet_row` / `facet_col` |
|---|---|---|---|---|---|---|
| `scatter` | r（数值） | r（数值） | o（数值或类别） | o（数值） | `marker` o（类别）、`dash` `-` | o（类别） |
| `line` | r（数值） | r（数值） | o（类别） | `-` | `marker` o、`dash` o（类别） | o（类别） |
| `reg` | r（数值） | r（数值） | `-` | `-` | `-` | o（类别） |
| `hist`、`kde`、`ecdf` | r（数值） | `-` | o（类别） | `-` | `-` | o（类别） |
| `box`、`violin` | r（类别） | r（数值） | `-` | `-` | `-` | o（类别） |
| `bar` | r（类别） | r（数值） | `-` | `-` | `-` | o（类别） |
| `count` | r（类别） | `-` | `-` | `-` | `-` | o（类别） |
| `strip` | r（类别） | r（数值） | o（类别） | `-` | `-` | o（类别） |
| `point` | r（类别） | r（数值） | `-` | `-` | `-` | o（类别） |
| `heatmap`、`clustermap` | `-` | `-` | `-` | `-` | `-` | o（类别） |

列种类不匹配（例如 `line` 的 `color` 给数值列、`box` 的 `x` 给数值列）经 `Table` 的种类检查 raise。

分组水平与美学映射顺序在所有地方都是确定的：

- 类别水平去重并按 UTF-8 字节序（逐字节字典序）排序。分面水平也按字节序排序。
- 在 `scatter`、`line`、`strip`、`hist`、`kde`、`ecdf` 中，按 `color`（类别列）、`marker` 和 `dash` 分组按展开后的升序键排列成水平笛卡尔积。每个有数据的分组出一条 mark；不分组的图出一条 mark。
- 一个分组的图例标签把启用的分组通道水平用 `", "` 连接（重复文本经 `label_with` 去重），设到 mark 样式的标签上，使图例按它列出。`box`、`violin`、`bar`、`count`、`point` 不用 `color` 分组生成图例项（默认单 mark 无标签，除非在 `plot.mark` 里单独构造）。
- 循环器辅助：`plot.marker_at(i)` 按 `i % 6` 循环 `circle, square, triangle, diamond, cross, plus`；`plot.dash_at(i)` 按 `i % 4` 循环 `solid, dashed, dotted, dash_dot`。

## 数据集图家族

下面的规则对 `plot.stat.<kind>` 与根上的 `plot.<kind>` 同样成立。每张 `Table` 图返回完整的 `Figure`（或用 `*_axes` 返回一个 `Axes`）。分组色在 mark 构建时从默认 `theme()` 的调色板/色图解析，并携带调色板槽位，因此之后 `with_theme` 可以重染类别分组色。

### 关系型图：`scatter`、`line`、`reg`

- 在分组之前，任一 `x` 或 `y` 为 `absent` 的行会被剔除；若没有可画的行剩下，图 raise。
- `scatter`：类别 `color` 列把行拆成每个水平一个系列，按水平排序位置从 `theme.palette` 取色；数值 `color` 列保持一条 mark（若同时映射了 `marker` 则按 `marker` 分组），每个点的颜色经 `channel_colors`（主题色图在全列观测跨度上归一化）给出。`size` 把观测值在 `[min, max]` 上归一化，把每个点缩到基础尺寸的 `0.5` 到 `1.5` 倍（系数为 `0.5 + fraction`；`base` 是 `scatter_style().size`，即 `6.0`；全列同值时系数为 `0.5`）。`marker` 为每个水平从六种形状中挑一种。x 和 y 轴标签默认取列名。不分组时 `scatter` 的 mark 无标签因而不画独立图例框；有分组标签的 mark 有标签，会进入默认打开的图例。
- `line`：每个分组水平一条折线，按表自身的行顺序画（行从不按 x 排序）。映射了 `color`、`marker`、`dash` 类别列时，颜色、点章形状和虚线样式各按水平的排序位置解析。标签默认取列名。
- `reg`：不分组的单面板拟合（分面仍把它拆成多面板）。对保留的 `x`/`y` 对拟合 OLS，按序画：95% 置信带（在 `[xlo, xhi]` 上取 50 个网格点，`Band` mark，标签 `"95% band"`，最先画）、散点（`Scatter`，无标签）、拟合直线（`Line`，标签 `"fit"`）。至少需要两个可画的行。

`scatter` 画 `meals`——每个 `day` 一个系列，每个点按 `party` 定大小：

```emo
plot.svg(plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "size": "party" }))
```

`line` 每个 `region` 一条系列，按表自己的行序画：

```emo
const regions = plot.table(
  { "quarter": [1.0, 2.0, 3.0, 4.0, 1.0, 2.0, 3.0, 4.0], "revenue": [12.0, 18.0, 15.0, 24.0, 9.0, 11.0, 16.0, 14.0] },
  { "region": ["west", "west", "west", "west", "east", "east", "east", "east"] }
)
plot.svg(plot.line(regions, { "x": "quarter", "y": "revenue", "color": "region", "dash": "region" }))
```

`reg` 把 `score` 拟合到 `hours` 上，把置信带画在点下：

```emo
const study = plot.table(
  { "hours": [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], "score": [52.0, 55.0, 61.0, 64.0, 66.0, 71.0, 74.0, 77.0] },
  {}
)
plot.svg(plot.reg(study, { "x": "hours", "y": "score" }))
```

### 分布图：`hist`、`kde`、`ecdf`、`box`、`violin`

- `hist`：要求数值 `x`、可选类别 `color`（给数值 `color` 会 raise）。所有分组共享整体观测 `[min, max]` 网格和箱数 `max(1, ceil(sqrt(total_kept_rows)))`，水平之间在同一张直方图刻度上可比；每组一个 `Hist` mark，按分组水平取调色板色并以水平名作标签。y 标签默认 `"count"`。
- `kde`：要求数值 `x`、可选类别 `color`。每组计算 Silverman 带宽经验公式，在 `lo - 3h` 到 `hi + 3h` 上建 100 点密度网格，画成按组调色板槽位配色的 `Line`。某组数值为常数（无跨度）时 raise。y 标签默认 `"density"`。
- `ecdf`：要求数值 `x`、可选类别 `color`。每组排序数值，画出经过每个值累积比例的阶梯折线（y 为 `proportion`）。
- `box`：要求类别 `x`（给数值 `x` raise）和数值 `y`；不读 `color`。水平取 `y` 在场的行上的类别值（按字节排序）；没有保留行的水平不出现。对每水平算 Tukey 统计并出一条 `BoxPlot` mark。y 标签是 `y` 列名。
- `violin`：要求类别 `x` 和数值 `y`；不读 `color`。每水平在 `lo - 3h` 到 `hi + 3h` 上取 100 点做 Silverman KDE，所有密度除以整行最大密度归一化，使小提琴宽度可比。某水平 `y` 标准差为 0 或 IQR 为 0 时 raise。出一条 `Violin` mark。

同一张表，五张图——考试分数按班拆开：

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

### 类别图：`bar`、`count`、`strip`、`point`

这四个都要求类别 `x`——给数值 `x` 列会 raise（不同于直接收 `Array[String]` 标签的 `Canvas.bar`）。

- `bar`：要求数值 `y`，把每个水平的观测 `y` 聚合为**均值**，生成 `mark.bar(levels, means)`（按排序水平每水平一根柱）。y 标签是 `y` 列名。
- `count`：不需要 `y`；统计 `x` 每个排序水平的行数，画 `mark.bar(levels, counts)`，y 标签 `"count"`。标签列零行时 raise。
- `strip`：要求数值 `y`、可选类别 `color`。在 band 中心不抖动地按原始行序画原始点（重叠的点保留为数据本身），按 `color` 水平拆成多个 `Strip` mark，按水平着色和命名。y 标签是 `y` 列名。
- `point`：要求数值 `y`，像 `bar` 一样算每水平均值，画一个 `Point` mark，按排序后的 band 顺序连线并盖上 `circle` 点章（`point_style`）。y 标签是 `y` 列名。

四张图共用这张营收表：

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

### 矩阵图：`heatmap` 与 `clustermap`

`heatmap` 和 `clustermap` 把整张 `Table` 当矩阵读，而不读 `x`/`y` 通道——传 `plot.channels()`（或根 Map 形式传 `{}`）：

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18], "beta": [0.41, 1.00, 0.55], "gamma": [0.18, 0.55, 1.00] },
  { "row": ["alpha", "beta", "gamma"] }
)
plot.svg(plot.stat.heatmap(corr, plot.channels()))
plot.svg(plot.heatmap(corr, {}))   // 与上面完全相同的 Map 形式调用
```

- 矩阵的列是表的数值列（按 `Map.keys()` 顺序）；没有数值列的表 raise。行是表的行；零行 raise。
- 行名取自排除分面列之后的类别列：**恰好一个**剩余类别列给行命名；为零个或多于一个时，行名默认用 `"1"`、`"2"`、…… 。列名就是数值列的列名。
- 每个单元格的值在整张矩阵的观测跨度（`[min, max]`，常数矩阵取低端）上归一化，经 `theme.cmap`（默认 viridis）着色，生成预着色的 `Heatmap` mark。两条轴都标类别名（x 列名、y 行名）而不打数字，域固定为 `0..nc` 和 `0..nr`。
- `clustermap` 按欧氏距离做平均联接聚类（`internal.stats.cluster_order`）分别重排行与列，使相似的行和列相邻。树状图本身不画——输出的就是重排后的格子网格。
- 生成的矩阵图设 `with_share(Share.none)`（每个格子网格保自己的范围，不与其他格共享域并集）；分面时与其他图一样关掉子面板自己的图例。

### 分面

每个 `Table` 图家族都读取 `facet_row` 和 `facet_col` 类别通道：

```emo
plot.stat.scatter(meals, plot.channels().x("bill").y("tip").color("day").facet_col("time"))
plot.stat.hist(exam, plot.channels().x("score").facet_row("class"))
```

`faceted` 的行为：

- 分面列必须是类别列；数值分面列 raise。
- `facet_row` 的水平构成网格行（未用时为 `1` 行），`facet_col` 的水平构成网格列（未用时为 `1` 列）。网格按排序水平顺序排成 `rows × cols`。只用一个分面得到 `1 × N` 或 `N × 1` 条带。
- 每格把表过滤到匹配该水平对的行（`rows_of`）。空组合生成一个 `marks` 为空的 `Axes`（`title` 字段已设、`legend` 为 false）；`render` 完全跳过零 mark 的面板，所以该格画成空白背景且不进域并集。非空格子在子表上构建该图的单面板 `Axes` 并设 `with_legend(false)`。
- 有内容绘制的格子上，面板标题按水平写为 `"<facet_row_name> = <level>"`、`"<facet_col_name> = <level>"`，或两者以 `", "` 连接（`time = Lunch`、`day = Sun, time = Lunch`）。
- 轴标签只放在非空格外缘：x 标签在底行（`ri == nr - 1`），y 标签在首列（`ci == 0`），内部边轴标签置空。
- 图保持 `Share.all`（非空格之间的域并集），矩阵图强制 `Share.none`。图打开 `shared_legend(true)`，因此在图右侧一份图例按面板顺序首次出现的次序列出每个分组标签一次。
- `color`/`marker`/`dash` 的分组水平在每个面板内按该子表的可画行计算并按字节排序。每个水平都出现在每个面板里时，同一水平在各面板映射到同一调色板槽位；若某水平在某一格缺席，该格剩余水平在该格的调色板映射中占连续排序位置。当组合大量缺失但仍要求全局同水平同色时，用 `plot.mark` 显式样式或 `Canvas` 句柄逐系列指定颜色。

## mark 层（`plot.mark`）

mark 是 `plot.mark` 中实现 `Mark` 并把自己画进 `Axes` 的值。它们接收显式坐标数组（不需要 `Table` 或 `Channels`），自带家族工厂的默认样式，可通过 `with_style` 或逐字段 `with_*` 细化——全部返回新值、不改原值。绘制顺序就是 mark 在 `Axes.marks` 中的顺序。

```emo
// mark 工厂与样式工厂入口：
def bar(labels Array[String], values Array[Float64]) Bar
def bar_style() BarStyle

def line(x Array[Float64], y Array[Float64]) Line
def line_style() LineStyle

def scatter(x Array[Float64], y Array[Float64]) Scatter
def scatter_style() ScatterStyle

def area(x Array[Float64], y Array[Float64]) Area
def area_style() AreaStyle

def hist(values Array[Float64], bins Int64) Hist
def hist_style() HistStyle
def bin_index(v Float64, lo Float64, span Float64, bins Int64) Int64

def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) Band
def band_style() BandStyle

def box(labels Array[String], lows Array[Float64], q1s Array[Float64], medians Array[Float64], q3s Array[Float64], his Array[Float64], flier_xs Array[Float64], fliers Array[Float64]) BoxPlot
def box_style() BoxStyle

def violin(labels Array[String], points Int64, xs Array[Float64], density Array[Float64]) Violin
def violin_style() ViolinStyle

def strip(labels Array[String], xs Array[Float64], ys Array[Float64]) Strip
def point(labels Array[String], xs Array[Float64], ys Array[Float64]) Point
def point_style() LineStyle

def text(x Float64, y Float64, body String) TextMark
def annotate(x Float64, y Float64, tx Float64, ty Float64, body String) Annotation
```

`Heatmap` 没有独立工厂函数——用 `plot.mark.Heatmap.new(col_names: ..., row_names: ..., values: ..., colors: ...)` 构造，或用 `plot.stat.heatmap` / `heatmap_axes`（它们也会设好匹配的域）。

各 mark 的直通方法（除 `Heatmap`、`TextMark`、`Annotation` 外，每个 mark 也有 `with_style(s)`）：

| Mark struct | 逐字段 `with_*` 拷贝方法（另加 `with_style`） |
|---|---|
| `Bar` | `with_color`、`with_width`、`with_label` |
| `Line` | `with_color`、`with_width`、`with_dash`、`with_marker`、`with_marker_size`、`with_label` |
| `Scatter` | `with_color`、`with_size`、`with_marker`、`with_label`、`with_colors`、`with_sizes` |
| `Area` | `with_color`、`with_edge_color`、`with_edge_width`、`with_label` |
| `Hist` | `with_color`、`with_edge_color`、`with_edge_width`、`with_label` |
| `Band` | `with_color`、`with_label` |
| `BoxPlot` | `with_color`、`with_edge_color`、`with_edge_width`、`with_width`、`with_label` |
| `Violin` | `with_color`、`with_width`、`with_label` |
| `Strip` | `with_color`、`with_size`、`with_marker`、`with_label` |
| `Point` | `with_color`、`with_width`、`with_dash`、`with_marker`、`with_label` |
| `TextMark` | `with_color`、`with_size`（无 `with_style`；要设 `anchor` 用 `TextMark.new` 构造） |
| `Annotation` | `with_color`、`with_size`（无 `with_style`） |
| `Heatmap` | 无（固定预着色单元格） |

样式工厂及其样式方法（样式上的所有 `with_*` 都返回新样式 struct）：

| 样式工厂 | 字段（含默认值） | `with_*` 方法 |
|---|---|---|
| `bar_style()` | `color (47,111,179)`、`width 0.8`、`opacity 1.0`、`label ""`、`palette_idx -1` | `with_color`、`with_palette_slot`、`with_width`、`with_label` |
| `line_style()` | `color (192,57,43)`、`width 1.5`、`dash Dash.solid`、`marker Marker.none`、`marker_size 6.0`、`opacity 1.0`、`label ""`、`palette_idx -1` | `with_color`、`with_palette_slot`、`with_width`、`with_dash`、`with_marker`、`with_marker_size`、`with_opacity`、`with_label` |
| `scatter_style()` | `color (85,168,104)`、`size 6.0`、`marker Marker.circle`、`opacity 1.0`、`label ""`、`palette_idx -1` | `with_color`、`with_palette_slot`、`with_size`、`with_marker`、`with_opacity`、`with_label` |
| `area_style()` | `color (148,103,189)`、`edge_color (74,51,95)`、`edge_width 0.0`、`opacity 1.0`、`label ""`、`palette_idx -1` | `with_color`、`with_palette_slot`、`with_edge_color`、`with_edge_width`、`with_opacity`、`with_label` |
| `hist_style()` | `color (230,145,56)`、`edge_color (255,255,255)`、`edge_width 1.0`、`opacity 1.0`、`label ""`、`palette_idx -1` | `with_color`、`with_palette_slot`、`with_edge_color`、`with_edge_width`、`with_opacity`、`with_label` |
| `band_style()` | `color (226,233,240)`、`opacity 1.0`、`label ""` | `with_color`、`with_opacity`、`with_label` |
| `box_style()` | `color (47,111,179)`、`edge_color (34,34,34)`、`edge_width 1.0`、`width 0.5`、`opacity 1.0`、`label ""` | `with_color`、`with_edge_color`、`with_edge_width`、`with_width`、`with_opacity`、`with_label` |
| `violin_style()` | `color (85,168,104)`、`width 0.9`、`opacity 1.0`、`label ""` | `with_color`、`with_width`、`with_label` |

`point_style()` 返回一个 `LineStyle`：`color (47, 111, 179)`、`width 1.5`、`dash Dash.solid`、`marker Marker.circle`、`marker_size 6.0`、`opacity 1.0`、`label ""`、`palette_idx -1`。

每个 mark 画什么、校验什么：

- **`Bar`**（`Bar.new(labels, values, style)`）：类别面上的柱。柱中心经 `ctx.px(i + 0.5)` 映射，每根柱的像素宽度为 `style.width * (ctx.plot_w / values.length())`，因此与自动 x 域（`0..n`）搭配是设计意图。`bands()` 为 `values.length()`，`x_labels()` 为 `labels`，`y_min` 包含 `0.0`。底层 `mark.bar` 工厂本身不检查 `labels.length() == values.length()`（需要调用时校验用 `Canvas.bar`）。
- **`Line`**：相邻 `(x[i], y[i])` 间的描边线段加每点 marker；线段做 Liang-Barsky 裁剪，图外 marker 跳过。工厂在 `x` 与 `y` 长度不等时 raise。
- **`Scatter`**：只盖 marker、不连线。`style.marker` 默认 `circle`；`colors` 和 `sizes` 按索引覆盖 `style.color` 与 `style.size`（越过覆盖数组长度的点用样式字段）。`x_min`/`x_max`/`y_min`/`y_max` 取 `x` 和 `y` 的极值（空数组返回 `0.0`）。`x`/`y` 不等长时 raise。
- **`Area`**：折线向下闭到基线 `y = 0.0` 的多边形（负值探到基线下方），填 `style.color`；当 `style.edge_width > 0.0` 时用 `edge_color` 和 `edge_width` 描折线。多边形经 Sutherland-Hodgman 裁剪。`x`/`y` 不等长时 raise。
- **`Hist`**：携带预算好的 `counts`、起点 `lo` 和箱宽 `width`（`Hist.new(counts: ..., lo: ..., width: ..., style: ...)`，或用 `mark.hist(values, bins)` 从原始值计数）。`mark.hist` 在 `bins < 1` 时 raise；`bin_index` 把值映射到 `floor((v - lo)/span * bins)` 并钳进 `0 .. bins-1`（零跨度映射到最后一箱）。柱从基线 `0.0` 铺起；`edge_width > 0.0` 时用 `edge_color` 描每个柱的边。
- **`Band`**：上曲线正向、下曲线反向拼成的填充多边形。工厂检查 `lo.length() == xs.length() == hi.length()`、`xs.length() >= 2` 且 `xs` 严格升序（`xs[i] > xs[i-1]`），否则 raise。
- **`BoxPlot`**：每个标签在 band 中心画下须、上须、从 `q1` 到 `q3` 的填充四分位箱、中位线，以及 `flier_xs`/`fliers` 处的圆点离群点。工厂检查五个统计数组与 `labels.length()` 相同、两个离群点数组彼此等长。`x_min`/`x_max` 跨 band 数，y 范围包含 lows、highs 和离群点。
- **`Violin`**：每个标签一条镜像密度多边形；`xs` 和 `density` 是按 `points` 个点一段平铺的数组，`density` 值在 `0.0..1.0`（band 半宽的比例）。工厂检查 `xs.length() == labels.length() * points` 且 `density` 同长。
- **`Strip`**：在类别 `labels` 上按 band 坐标 `xs` 画原始点，样式为 `ScatterStyle`。工厂检查 `xs.length() == ys.length()`。
- **`Point`**：每个标签一个均值/数值放在 band 中心，按 `LineStyle` 连线并盖 marker。工厂检查 `xs.length() == ys.length() == labels.length()`。
- **`Heatmap`**：`init(col_names, row_names, values, colors)` 要求至少一行一列，且 `values` 与 `colors` 恰好有 `cols * rows` 个条目（行主序）。画预先着好色的单元格矩形（mark 本身不算色图）。把 `col_names` 提供为 `x_labels`、`row_names` 提供为 `y_labels`，因此同时标注两条类别轴；`legend_label()` 为 `""`，没有样式字段。在手搭 `Axes` 上配 `.with_x_domain(0.0, col_count).with_y_domain(0.0, row_count)`（`heatmap_axes` 和 `clustermap_axes` 已替你做好）。
- **`TextMark`**：在 `(ctx.px(x), ctx.py(y))` 以 `size`、`color` 和水平 `anchor`（`plot.mark.AnchorText.start` / `middle` / `end`）常规字重画 `body`。跨度方法返回它的 `(x, y)` 坐标，所以域内文字不会撑大自动域。`text(x, y, body)` 初始为字号 `12.0`、颜色 `(34, 34, 34)`、锚点 `AnchorText.start`。
- **`Annotation`**：在中间锚点 `(ctx.px(tx), ctx.py(ty) - 0.4 * size)` 画文字 `body`，再从文字稍下位置向箭头尖端 `(ctx.px(x), ctx.py(y))` 画线，并填充长 `7.0`、半翼宽 `3.5` 像素的三角箭头头（全是纯向量几何）。`x_min`/`x_max`/`y_min`/`y_max` 跨度方法报告尖端坐标 `(x, y)`。

`Mark` 接口有十个方法（结构化满足，不需要 `implements` 关键字）：

```emo
def draw(ctx internal.ctx.DrawContext) Void
def x_min() Float64
def x_max() Float64
def y_min() Float64
def y_max() Float64
def bands() Int64
def x_labels() Array[String]
def y_labels() Array[String]
def legend_label() String
def legend_sample(r internal.svg.Renderer, x Float64, y Float64) Void
```

`draw` 和 `legend_sample` 的参数类型来自 `internal/`，而 `internal/` 子树仅对 `plot` 内部可见——因此外部包通过组合内置 mark（以及 `Axes`/`Figure` 值）来建图，而不是针对私有渲染器类型去实现 `Mark`。所有内置 mark 都满足 `Mark`，可以在同一个 `Array[mark.Mark]` 或 `with_marks([...])` 字面量里自由混放。对已有形状的逐点颜色或尺寸自定义，`Scatter.colors`/`sizes` 和逐系列显式 mark 已能覆盖大多数需求。

## mark 用法配方

上文参考部分讲了每个 mark 画什么、校验什么。本节演示如何把它们组合成完整的图表。每段代码都构建一个 `Axes`，在 `import "plot"` 之下即可直接运行：用 `plot.svg(...)`、`plot.terminal(...)` 或 `plot.png(...)` 渲染构建出的 `Figure`。同样的配方也适用于 `Canvas`：系列捷径（`c.line`、`c.scatter`、`c.bar`、`c.area`、`c.band`、`c.hist`、`c.box`、`c.text`、`c.annotate` 等）返回可继续细化刚画 mark 的句柄，`c.add_marks([...])` 则把预算好的 `plot.mark` 值连同样式一起放进当前面板。

### 先分清两个坐标家族

每个 mark 都坐在两种 x 坐标系之一里，而一个面板只容纳一种：

- **类别（categorical）**——`Bar`、`BoxPlot`、`Violin`、`Strip`、`Point`、`Heatmap`。每个类别占一个 band，点坐在 band 中心 `0.5, 1.5, ..., n - 0.5`，x 域为 `0..n`，mark 的 `labels` 数组成为 x 轴刻度标签。
- **连续（continuous）**——`Line`、`Scatter`、`Area`、`Hist`、`Band`。坐标是原始数值，轴上标数字刻度。

同一家族内可以自由叠加——`box` + `strip`、`bar` + `point`、`band` + `line` 是经典组合。把两个家族混进一个面板会拉伸同一把尺度、两头都走样，所以会 raise：在 `Canvas` 上是绘制调用即抛，在手搭 `Axes` 上是渲染时抛。`TextMark` 和 `Annotation` 是叠加层，两个家族都能进。

### `Bar`：类别面上的柱

`plot.mark.bar(labels, values)` 每个值画一根柱、高度即值本身、落在零基线上——它从不聚合（数据集图 `plot.bar(t, ch)` 按水平求均值，是另一个入口）。`Canvas.bar(labels, values)` 是带校验的日常形式。`width` 是每根柱占 band 的比例（默认 `0.8`；调小留出缝隙）；负值向下画，`y_min` 含 `0.0`，正负混合的柱状图直接可用：

```emo
const ax = plot.axes().with_x_label("Month").with_y_label("Sales")
  .with_marks([plot.mark.bar(["Jan", "Feb", "Mar", "Apr"], [12.0, 18.0, 15.0, 24.0])
    .with_color(plot.blue).with_width(0.6)])
plot.svg(plot.figure().with_title("Sales").with_axes([ax]))
```

分组柱来自「每个类别×系列一根柱」的交错排法——`Bar` 没有第二系列的偏移：

```emo
plot.mark.bar(["Q1 plan", "Q1 actual", "Q2 plan", "Q2 actual", "Q3 plan", "Q3 actual"],
              [20.0, 23.0, 28.0, 26.0, 34.0, 37.0])
```

柱中柱对比（整根实际值，计划值叠在里头）来自同一组 labels 上的两根 `Bar`：先画宽的，再画窄的盖上去——后画的 mark 盖住先画的：

```emo
const ax = plot.axes().with_y_label("Units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [23.0, 26.0, 37.0, 31.0]).with_width(0.8),
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 34.0, 28.0])
    .with_color(plot.black).with_width(0.4)
])
```

### `Line`：多系列叠加与增长曲线

`plot.mark.line(x, y)` 按行序描折线，只有设了 marker 才会盖章（`line_style` 默认 `marker` 为 `Marker.none`）。每系列叠一条 `Line`，用 `label` 驱动图例；光靠颜色分不清时再加 `dash`（灰度打印也认得出）或不同 marker：

```emo
const years = [2020.0, 2021.0, 2022.0, 2023.0, 2024.0]
const ax = plot.axes().with_x_label("Year").with_y_label("USD m").with_marks([
  plot.mark.line(years, [42.0, 51.0, 47.0, 62.0, 71.0])
    .with_color(plot.blue).with_label("plan"),
  plot.mark.line(years, [40.0, 53.0, 45.0, 66.0, 75.0]).with_style(
    plot.mark.line_style().with_color(plot.red).with_dash(plot.mark.Dash.dashed)
      .with_marker(plot.mark.Marker.circle).with_marker_size(5.0).with_label("actual"))
])
plot.svg(plot.figure().with_title("Revenue").with_axes([ax]))
```

在 `Canvas` 上同一张图写作 `c.line(x, y)` 或只给 y 的 `c.line_y(y)`（自动合成 `x = 0..n-1`），用返回的句柄上色——`.color(plot.blue).dash(plot.dashed).marker(plot.circle).label("actual")`——省略 `.color` 时自动轮换调色板。

跨数量级的增长曲线在 log 轴上更好读（遇非正数值或边界会 raise）：

```emo
const ax = plot.axes().with_y_scale(plot.Scale.log).with_y_label("views").with_marks([
  plot.mark.line([1.0, 2.0, 3.0, 4.0, 5.0], [10.0, 120.0, 900.0, 8500.0, 91000.0])
    .with_marker(plot.mark.Marker.circle)
])
```

### `Scatter`：分组、气泡与逐点覆盖

`plot.mark.scatter(x, y)` 只盖章 marker、不连线。每组叠一个 `Scatter` 来分组，颜色不够用时就一组一个 marker 形状：

```emo
const ax = plot.axes().with_marks([
  plot.mark.scatter([1.0, 2.0, 3.0], [1.0, 2.0, 3.0])
    .with_color(plot.blue).with_marker(plot.mark.Marker.circle).with_label("control"),
  plot.mark.scatter([1.0, 2.0, 3.0], [1.4, 1.8, 3.6])
    .with_color(plot.red).with_marker(plot.mark.Marker.triangle).with_label("treated")
])
```

逐点覆盖成就气泡图：`with_colors` 逐点着色（把列按观测跨度归一化后读色图——`Colormap.at(t)` 把 `t` 钳进 `0..1`），`with_sizes` 逐点缩放；越过覆盖数组长度的点回退到样式的颜色或尺寸：

```emo
const effort = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
const value = [2.0, 3.5, 3.0, 5.0, 4.5, 6.5]
const weight = [10.0, 40.0, 25.0, 70.0, 55.0, 90.0]
var fills = []
var radii = []
for var i = 0; i < 6; i = i + 1 {
  fills = fills.append(plot.viridis().at(weight[i] / 100.0))
  radii = radii.append(4.0 + 12.0 * (weight[i] / 100.0))
}
const ax = plot.axes().with_x_label("effort").with_y_label("value").with_marks([
  plot.mark.scatter(effort, value).with_colors(fills).with_sizes(radii)
])
```

marker 为 `Marker.none` 的 `Scatter` 什么都不画。`plot.stat.scatter(t, ch)` 会替你从 `Table` 读分组、色图和尺寸通道。

### `Area`：填充、描边与手搭堆叠层

`plot.mark.area(x, y)` 把折线到零基线之间的多边形填色（负值探到基线下方）。不设 `edge_width` 就没有上沿描边；用同色调描一条，轮廓更清晰：

```emo
const hours = [0.0, 3.0, 6.0, 9.0, 12.0, 15.0, 18.0, 21.0]
const load = [120.0, 80.0, 60.0, 210.0, 480.0, 350.0, 190.0, 90.0]
const ax = plot.axes().with_x_label("hour").with_y_label("requests").with_marks([
  plot.mark.area(hours, load)
    .with_color(plot.blue).with_edge_color(plot.blue).with_edge_width(1.5)
])
```

面积图按层叠加，后画的盖先画的——先画后面的系列。没有堆叠原语：把上沿系列自己累加出来，让「总计」垫在「基数」后面：

```emo
var total = []
for var i = 0; i < load.length(); i = i + 1 {
  total = total.append(load[i] + 20.0 + i.to_float64())
}
const ax = plot.axes().with_marks([
  plot.mark.area(hours, total).with_color(plot.blue).with_label("total"),
  plot.mark.area(hours, load).with_color(plot.green).with_label("base")
])
```

不透明度存了但还没渲染，重叠填充是遮挡而非混色——层次顺序要自己排好。

### `Hist`：分箱选择与共域对比

`plot.mark.hist(values, bins)` 把原始值数进观测 `[min, max]` 跨度上的等宽箱（最大值计入最后一箱）。`Canvas.hist(values)` 自动取 `ceil(sqrt(n))` 箱；`Canvas.hist_bins(values, bins)` 和 `mark.hist` 显式给箱数：

```emo
const scores = [62.0, 70.0, 75.0, 81.0, 88.0, 94.0, 58.0, 66.0, 73.0, 79.0, 85.0, 91.0]
const ax = plot.axes().with_x_label("score").with_y_label("students").with_marks([
  plot.mark.hist(scores, 5)
])
```

`hist_style` 画白色描边（`edge_width 1.0`），相邻箱读得开；`with_edge_color` / `with_edge_width` 可调。如果你的代码已经数好了，直接携带计数——`lo` 是首箱左沿，`width` 是共用箱宽：

```emo
plot.mark.Hist.new(counts: [2.0, 5.0, 8.0, 4.0, 1.0], lo: 55.0, width: 9.0,
  style: plot.mark.hist_style())
```

两张直方图直接叠加效果差——填充柱互相盖住——比较分布应改用共 x 域的多面板；默认 `Share.all` 下两个面板解析到同一并集域，箱宽可直接比：

```emo
const class_a = plot.axes().with_title("class A").with_x_label("score").with_y_label("students")
  .with_marks([plot.mark.hist([62.0, 70.0, 75.0, 81.0, 88.0, 94.0], 5)])
const class_b = plot.axes().with_title("class B").with_x_label("score").with_y_label("students")
  .with_marks([plot.mark.hist([55.0, 68.0, 77.0, 83.0, 90.0, 97.0], 5)])
plot.svg(plot.figure().with_grid(2, 1).with_axes([class_a, class_b]))
```

想在同一个面板里比分组，把表交给 `plot.hist(t, ch)`——它按水平着色，在共享分箱网格上每水平一条 `Hist`。

### `Band`：置信包络与区间带

`plot.mark.band(xs, lo, hi)` 填一个多边形——`hi` 曲线正向读、`lo` 曲线反向读——要求 `xs` 严格升序且至少两点。先画它，其余都盖在其上。回归三件套（带、拟合线、点）是它最经典的形状：

```emo
var grid = []
var lo_band = []
var hi_band = []
for var i = 0; i < 10; i = i + 1 {
  const gx = 1.0 + i.to_float64()
  grid = grid.append(gx)
  lo_band = lo_band.append(48.0 + 4.0 * gx - 3.0)
  hi_band = hi_band.append(48.0 + 4.0 * gx + 3.0)
}
const ax = plot.axes().with_x_label("hours").with_y_label("score").with_marks([
  plot.mark.band(grid, lo_band, hi_band).with_color((226, 233, 240)).with_label("95% band"),
  plot.mark.line([1.0, 10.0], [52.0, 88.0]).with_color(plot.red).with_label("fit"),
  plot.mark.scatter([1.0, 2.0, 3.0, 4.0, 5.0], [52.0, 55.0, 61.0, 64.0, 66.0]).with_size(5.0)
])
```

同一个 mark 也承载任何不确定区间——每日最低/最高温，均值线描在其上。`band_style()` 安静的灰色 `(226, 233, 240)` 用 `with_color` 换色；数组长度不符、少于两点或 `xs` 非升序时工厂 raise：

```emo
const days = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0]
const ax = plot.axes().with_x_label("day").with_y_label("deg C").with_marks([
  plot.mark.band(days, [12.0, 11.0, 14.0, 13.0, 15.0, 16.0, 14.0],
                     [21.0, 23.0, 22.0, 25.0, 24.0, 26.0, 25.0]).with_label("min-max"),
  plot.mark.line(days, [16.5, 17.0, 18.0, 19.0, 19.5, 21.0, 19.5])
    .with_color(plot.red).with_label("mean")
])
```

`plot.reg(t, ch)`（或 `Canvas.reg(x, y)`）从原始观测直接建回归三件套；包络自己算好了就用 `mark.band`。

### `Box`：从原始行算摘要，或直接携带统计量

对原始观测，`Canvas.box(labels, values)` 按水平算 Tukey 五数摘要——`labels` 是每行一个标签、与 `values` 平行——并追加一个 `BoxPlot`：须触及四分位 `1.5 · IQR` 内最极端的点，之外落成圆点离群值：

```emo
const c = plot.canvas()
c.box(["A", "A", "A", "A", "A", "B", "B", "B", "B", "B"],
      [62.0, 70.0, 75.0, 81.0, 88.0, 55.0, 68.0, 77.0, 83.0, 90.0])
c.title("Scores by class").y_label("score")
```

统计量已经算好时，`mark.box` 直接携带——五个数组与 `labels` 平行，离群值给 band 坐标加数值（`width` 调箱占 band 的比例，默认 `0.5`）：

```emo
plot.mark.box(["A", "B"],
  [62.0, 55.0],    // 下须
  [66.5, 65.25],   // q1
  [72.5, 80.0],    // 中位数
  [80.25, 85.75],  // q3
  [88.0, 90.0],    // 上须
  [],              // 离群值 band 坐标
  [])              // 离群值数值
```

招牌搭配是 box + strip——箱扛摘要，strip 保住原始行的可见性。两者都是类别家族，叠在一个面板上（离群值数组给空即可）：

```emo
const ax = plot.axes().with_y_label("score").with_marks([
  plot.mark.box(["A", "B"], [62.0, 55.0], [66.5, 65.25], [72.5, 80.0],
    [80.25, 85.75], [88.0, 90.0], [], []),
  plot.mark.strip(["A", "B"],
    [0.5, 0.5, 0.5, 0.5, 0.5, 1.5, 1.5, 1.5, 1.5, 1.5],
    [62.0, 70.0, 75.0, 81.0, 88.0, 55.0, 68.0, 77.0, 83.0, 90.0])
    .with_color(plot.gray).with_size(3.0)
])
```

### `Violin`：数据集层的密度，或自备网格

数据集入口从原始行算齐一切——Silverman 带宽、每水平 100 点密度网格、宽度按整行归一化让小提琴可比：

```emo
const exam = plot.table(
  { "score": [62.0, 70.0, 75.0, 81.0, 88.0, 94.0, 58.0, 66.0, 73.0, 79.0,
              55.0, 68.0, 77.0, 83.0, 90.0, 61.0, 72.0, 85.0, 64.0, 91.0] },
  { "class": ["A", "A", "A", "A", "A", "A", "A", "A", "A", "A",
              "B", "B", "B", "B", "B", "B", "B", "B", "B", "B"] }
)
plot.svg(plot.stat.violin(exam, plot.channels().x("class").y("score")))
```

`mark.violin` 是预计算形式，数组形状是唯一要拿准的东西：`xs` 和 `density` 是按 `points` 个点一段平铺的行主序网格，各标签共用一份 y 顺序；每个 density 条目是该点宽度占 band 半宽的比例，务必留在 `0.0..1.0`（按整行最宽的密度归一化），否则小提琴会挤进邻座。`internal.stats` 的 KDE 只对包内可见，所以手搭小提琴要配一条手算的网格——核函数、平滑直方图，都行：

```emo
var grid = []
var dens = []
for var g = 0; g < 20; g = g + 1 {
  const v = 50.0 + g.to_float64() * 2.5
  grid = grid.append(v)
  dens = dens.append(1.0 - (v - 70.0) * (v - 70.0) / 900.0)
}
for var g = 0; g < 20; g = g + 1 {
  const v = 50.0 + g.to_float64() * 2.5
  grid = grid.append(v)
  dens = dens.append(1.0 - (v - 80.0) * (v - 80.0) / 900.0)
}
const ax = plot.axes().with_y_label("score").with_marks([
  plot.mark.violin(["A", "B"], 20, grid, dens),
  plot.mark.strip(["A", "B"], [0.5, 0.5, 0.5, 1.5, 1.5],
    [66.0, 70.0, 74.0, 78.0, 84.0]).with_color(plot.black).with_size(3.0)
])
```

strip 压 violin 是这个 mark 的经典搭配。不想手滚密度、只想给数据集小提琴加原始点时，先建图的 `Axes` 再追加一条 `Strip`：`plot.stat.violin_axes(t, ch).with_mark(plot.mark.strip(...))`。

### `Strip` 与 `Point`：原始行与每类摘要

两者都是类别散点形状——点坐在 `labels` 的 band 中心——侧重不同。`Strip` 盖原始观测（`ScatterStyle`：圆点、尺寸 6），不抖动、按行序；重叠点原样保留为数据。`Point` 每个标签画一个值（`LineStyle`：连线、圆点），按 band 顺序相连——分组均值、目标值，每类一个摘要。strip 垫底、point 压顶就是「原始行 + 摘要」的搭配：

```emo
const ax = plot.axes().with_y_label("revenue").with_marks([
  plot.mark.strip(["west", "east"],
    [0.5, 0.5, 0.5, 0.5, 1.5, 1.5, 1.5, 1.5],
    [12.0, 18.0, 15.0, 24.0, 9.0, 11.0, 16.0, 14.0]).with_color(plot.gray).with_size(4.0),
  plot.mark.point(["west", "east"], [0.5, 1.5], [17.25, 12.5])
    .with_color(plot.red).with_label("mean")
])
```

`Point` 也压在柱子上——两者都是类别家族——充当目标线。它的 `xs` 数组是 band 坐标（每标签 `i + 0.5`）；跨类别连线是 `Point` 的职责，`Line` 需要连续 x：

```emo
const ax = plot.axes().with_y_label("units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 26.0, 34.0]).with_width(0.5),
  plot.mark.point(["Q1", "Q2", "Q3", "Q4"], [0.5, 1.5, 2.5, 3.5],
    [21.0, 29.0, 27.0, 35.0]).with_color(plot.black).with_label("target")
])
```

`plot.stat.strip` / `plot.stat.point` 从 `Table` 直接建两者（含按水平求均值）。

### `Heatmap`：矩阵、自定色带与格子标注

对 `Table`，`plot.stat.heatmap(t, ch)` 读整个矩阵——数值列作格子的列，行作格子的行，剩余类别列恰有一列时命名行——把每格按观测跨度归一化，经主题色图着色（默认 `viridis`），并固定 `0..nc` / `0..nr` 域：

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18], "beta": [0.41, 1.00, 0.55], "gamma": [0.18, 0.55, 1.00] },
  { "row": ["alpha", "beta", "gamma"] }
)
plot.svg(plot.stat.heatmap(corr, plot.channels()))
```

颜色想自己定——发散色带、阈值分段——就手搭：每格算一个颜色，`values` 和 `colors` 按 `cols × rows` 行主序传入；并给 mark 配固定域 `0..col_count` / `0..row_count`（数据集入口替你做了，裸 `axes()` 不会）。行 `r` 自下而上占数据 y `r..r+1`，所以第一个行名印在最底下：

```emo
const vals = [1.00, 0.41, 0.18, 0.41, 1.00, 0.55, 0.18, 0.55, 1.00]
var cells = []
for var i = 0; i < 9; i = i + 1 {
  cells = cells.append(plot.diverging().at((vals[i] + 1.0) / 2.0))
}
const ax = plot.axes().with_x_domain(0.0, 3.0).with_y_domain(0.0, 3.0).with_marks([
  plot.mark.Heatmap.new(
    col_names: ["alpha", "beta", "gamma"],
    row_names: ["alpha", "beta", "gamma"],
    values: vals,
    colors: cells)
])
```

在格子中心叠 `TextMark` 就能把数值标进网格。marks 数组要显式标注 `Array[plot.mark.Mark]`——不带类型的字面量会推断成首元素的类型：

```emo
var marks Array[plot.mark.Mark] = [plot.mark.Heatmap.new(
  col_names: ["alpha", "beta", "gamma"],
  row_names: ["alpha", "beta", "gamma"],
  values: vals,
  colors: cells)]
for var r = 0; r < 3; r = r + 1 {
  for var cc = 0; cc < 3; cc = cc + 1 {
    marks = marks.append(plot.mark.TextMark.new(
      x: cc.to_float64() + 0.5, y: r.to_float64() + 0.5,
      body: "${vals[r * 3 + cc]}", size: 11.0, color: (34, 34, 34),
      anchor: plot.mark.AnchorText.middle))
  }
}
const ax = plot.axes().with_x_domain(0.0, 3.0).with_y_domain(0.0, 3.0).with_marks(marks)
```

### `TextMark`：自由文本与锚点

`plot.mark.text(x, y, body)` 把文本放在数据坐标上，字号 `12.0`、颜色 `(34, 34, 34)`、锚点 `start`（文本从坐标起笔、向右读）。`TextMark.new` 设其余——`AnchorText.middle` 以坐标居中（格子标注），`AnchorText.end` 右对齐（从点左侧标注）。文本从不进图例、也从不撑大自动域（它的跨度就是单独一个点）；构造后只有 `with_color` / `with_size` 能细化，改锚点要重建新值：

```emo
const ax = plot.axes().with_x_label("x").with_y_label("y").with_marks([
  plot.mark.scatter([1.0, 2.0, 3.0], [1.0, 4.0, 9.0]),
  plot.mark.TextMark.new(x: 3.0, y: 9.0, body: "peak", size: 12.0,
    color: (34, 34, 34), anchor: plot.mark.AnchorText.start),
  plot.mark.text(1.0, 1.0, "start")
])
```

### `Annotation`：带指向箭头的文本

`Canvas.annotate(body, x, y, tx, ty)` 画文本加箭头：箭头尖指向 `(x, y)`，文本以中锚点坐在文本位置 `(tx, ty)` 稍上方，连线穿行其间。注意参数顺序——两个入口都是尖端在前，工厂写法是 `plot.mark.annotate(x, y, tx, ty, body)`：

```emo
const c = plot.canvas()
c.line_y([1.0, 4.0, 9.0, 16.0]).label("squares")
c.annotate("quadratic growth", 3.0, 16.0, 1.5, 13.0).color(plot.red)
c.title("Squares")
```

```emo
const ax = plot.axes().with_y_label("units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 26.0, 34.0]),
  plot.mark.annotate(3.5, 34.0, 1.5, 38.0, "best quarter")  // 尖端 (3.5, 34)，文本在 (1.5, 38)
])
```

箭头头是纯向量几何（头长 `7` 像素、半翼 `3.5` 像素）——不依赖三角函数库，也不量字体——且两个端点直接映射到像素空间，所以文本一端落在紧固定域外也照画。`with_color` / `with_size`（或 `Canvas` 句柄的 `.color` / `.size`）同时改文本和箭头的样式。

### 叠加顺序、图例与主题

- **绘制顺序即数组顺序。** mark 在 `Axes.marks` 里从后往前（`Canvas` 上按绘制顺序）回到底前；网格线垫在一切之下，图例盖在最上。填充型 mark（area、band、violin、heatmap、bar）相互遮挡，层次要自己排。
- **图例只收带标签的 mark。** 任何 mark 的非空标签（mark 上的 `with_label`、句柄上的 `.label(...)`）按 marks 顺序进面板图例。`Heatmap`、`TextMark`、`Annotation` 永不进。
- **调色板槽位与显式颜色。** `with_color` / `.color` 钉死显式颜色，`with_theme` 换主题也不动它。五个带调色板槽位的样式（`BarStyle`、`LineStyle`、`ScatterStyle`、`AreaStyle`、`HistStyle`）有 `with_palette_slot(i, color)`；走槽位的 mark 在图换主题时随之重染——数据集图与 `Canvas` 自动轮换正是这样保持主题感知。跟主题走的叠加层用槽位，品牌固定色用显式颜色。
- **家族规则在所有路径上都成立。** `Canvas` 画出混搭对时当场 raise；手搭的混搭 `Axes` 在渲染时 raise。想把类别视图与连续视图放在一起，就各给一个面板——`subplots(1, 2)` 加 `select`，或一张双 `Axes` 图。

## 输出格式

同一张图值经一次 `render(r, fig)` 走过内部 `Renderer` 接口（`rect`、`circle`、`line`、`polygon`、`text`、`finish`）——三个输出函数只是构造不同的渲染器。`Figure` 的 `to_svg`、`to_terminal`、`to_png` 方法是包在这三个函数外的薄方法，`Canvas` 同名方法同理。

### SVG：`svg(fig)` 或 `fig.to_svg()`（`Canvas.to_svg()`）

返回完整的独立 SVG 文档 `String`，`width`、`height` 和 `viewBox` 设为图像素尺寸：

- 背景矩形填 `theme.background`，网格线与 mark 图元输出为 `<rect>`、`<circle>`、`<line>`、`<polygon>` 和 `<text>` 节点，带显式 `rgb(r,g,b)` 颜色、线宽、虚线数组、字号和字重。
- 文字交给查看程序的字体（`font-family="sans-serif"`），包内不内嵌字体引擎。标签是普通 `<text>` 节点，可在 SVG 编辑器中修改。
- 纯字符串构造；在解释器、`c`、`wasm`（含 WASI 和 Node 运行）上逐字节相同。

### 终端文本：`terminal(fig)` 或 `fig.to_terminal()`（`Canvas.to_terminal()`）

返回一行行 Unicode 盲文格与字符、每行换行结尾的 `String`，可直接 `println` 到终端、CI 日志或 REPL：

- 图像素每 4 像素宽成一列字符、每 8 像素高成一行（每格一个 `2 × 4` 盲文点阵）。默认 `640 × 480` 打印为 `160` 列 × `60` 行；要放进 80 列终端，在 `Figure` 上用 `with_size(320.0, 240.0)`，或在 `Canvas` 上用 `size(320.0, 240.0)`。
- 每种画出的颜色按对 `theme.background` 的亮度反差映射到 `0..8` 墨级（反差越大，点亮盲文点越多）。填充 mark 按墨级半色调；纸色填充留背景；线条按该墨级描点；虚线三点亮两点灭交替。
- 标签按各自锚点写进字符网格、盖在点之上。字号与字重不改变终端字形大小，线宽不随像素宽度变化、恒为一个点宽。

### PNG 字节：`png(fig)` 或 `fig.to_png()`（`Canvas.to_png()`）

返回完整的 8 位真彩 PNG 文件 `Bytes`：

- 纯 Emo 字节级编码：自带的 DEFLATE 流（压缩块）、CRC-32 与 Adler-32，装帧成 PNG 签名与各数据块。不链接宿主图像库或 C 依赖。
- 按每像素 `2 × 2` 超采样栅格化，并把四个样本平均成一个输出像素。形状走扫描线填充，描边用带虚线样式的加宽 Bresenham 线，文字用内置 Hershey Simplex 笔画字体（覆盖 95 个可打印 ASCII 字符；其他码点画成空格），大写高缩放为 `0.7 × size`，按每个文字锚点排布。
- 用 `Bytes` 而非 `String` 是因为 PNG 是二进制；有 `file` 可用时写 `file.write("chart.png", fig.to_png().to_string())`。各目标输出逐字节相同。

## 预期失败与 raise 的分界

遵循 Emo 标准库约定：`plot` 的函数与方法在契约违约（程序员错误）时 raise，抛出以 `plot: ` 为前缀消息的 `Exception`（未捕获的 raise 以退出码 `1` 结束进程）。渲染纯值没有可恢复 IO 失败模式；只有经 `file.write` 写文件返回 `(R.ok, n)` / `(R.error, reason)` 元组。

会 raise 的情况：

- **建表与读表**——列名同时出现在数值与类别两个 map、列长度不一、数值列缺 presence 列、多出 stray presence 列、presence 长度不符、`number`/`label` 列类读错、列名不存在。
- **通道与映射**——`Map` 映射里未知通道键或该图不支持的通道、缺必需 `x` 或 `y`、类别通道给数值列（`line` 的分组 `color`、`size`、`marker`、`dash`、`facet_row`、`facet_col`，`box`/`violin`/`bar`/`count`/`strip`/`point` 的类别 `x`）、`hist`/`kde`/`ecdf`/`count` 缺 `x`。
- **数据集数据形状**——剔除 `absent` 后零可画行、数值 `color` 或 `size` 列零观测值、`reg` 少于 `2` 个保留行或 `x` 不铺开、`kde`/`violin` 某水平零跨度、矩阵图无数值列或零行、`Canvas.box` 标签与值不等长或为空、`Canvas.bar` 标签与值不等长。
- **mark 与数组长度**——`Canvas.line`/`scatter`/`area` 和 `plot.mark.line`/`scatter`/`area` 的 `x`/`y` 不等长、`mark.hist` 的 `bins < 1`、`band` 长度不符或少于两点或 `xs` 非严格升序、`box` 统计数组长度不符、`violin` 平铺数组大小不符、`strip`/`point` 长度不符、`Heatmap.new` 维度为空或单元数组大小不符、`observed` 的 presence 长度不符。
- **`Canvas` 结构与句柄生命周期**——`subplots` 行或列小于 `1`、`select(row, col)` 越出当前网格、对 mark 已被清除或替换的旧句柄调用任何方法。
- **几何、域、网格与比例尺**——固定域 `lo >= hi`、log 轴或 log 域遇到非正数、`Figure` 网格行列小于 `1` 或 `Axes` 多于格数、在 log 轴上映射非正数点（经 `DrawContext.px` 或 `py`）。
- **颜色、调色板、色图与构建器**——`rgb` 通道越出 `0..255`、渲染器校验裸三元组通道越界、`hex` 长度或字符错误、`Palette` 颜色列表为空、`Colormap` 色标为空或位置越出 `0..1` 或非升序、`Table` 列读取种类错误。

有些校验发生在不同时刻：`Table`、通道与 mark 工厂的校验在构造调用时执行；`Domain.fixed` 边界、网格容量、最终 log 域的正数性以及 `Axes` 布局在 `render` 遍历图（调用 `svg`/`to_svg`、`terminal`/`to_terminal` 或 `png`/`to_png`）时执行。

## 其他公开的根辅助与内部入口

按模块结构规则，`plot.emo` 里的顶层 `def` 大多是公开的。除上面正文已讲到的入口外，下列辅助也可以直接调用（上层函数本身就用它们）：

- `plot.observed(numbers, presence)`——去掉数值列里 `Presence.absent` 槽位。
- `plot.channel_colors(t, name, theme)`——一列的逐行颜色（见「表与缺失数字」）。
- `plot.marker_at(i)` 与 `plot.dash_at(i)`——确定性的 marker、虚线循环器。
- `plot.panel_axes(kind, t, ch)` 与 `plot.faceted(t, ch, kind)`——从根 Map 通道映射建一个不分面 `Axes` 或一张分面 `Figure`（`kind` 支持 `"scatter"`、`"line"`、`"reg"`、`"hist"`、`"kde"`、`"ecdf"`、`"box"`、`"violin"`、`"bar"`、`"count"`、`"strip"`、`"point"`、`"heatmap"`；其他字符串会落到 `clustermap` 分支——请传确切的受支持图型名）。
- `plot.tick_text(x)`——整数值浮点不带 `.0`，其余浮点用 `to_string`。
- `plot.resolved_x(ax)` / `plot.resolved_y(ax)`——返回渲染器将为一个 `Axes` 使用的 `(lo, hi)` 域（适合在渲染前查看范围；执行与 `render` 相同的检查）。

`Canvas` 的记账方法（`cur_axes`、`set_cur_axes`、`store_mark`、`get_mark`、`put_mark`、`next_cycle`、`drop_current_locations`）以及 `redress_marks_palette` / `redress_axes_theme` 用于支撑样式句柄与主题重染，行为已在对应小节说明。

## 当前能力边界

以下是当前的明确分层边界或渲染器缺口，写清楚以免 API 行为出人意料：

- **只有静态输出。** 没有窗口、GUI 事件循环、缩放/平移、悬停拾取或动画。终端输出是盲文文本，SVG 与 PNG 是由你自行写盘或展示的文本/字节。
- **不透明度存了但不画。** `opacity` 字段与样式 `with_opacity` 方法为向前兼容存在，渲染器忽略它们。`Canvas` 句柄完全不提供 `opacity`。
- **文字与排版限制。** SVG 文字依赖查看器字体，图例宽度靠估算；PNG 文字用可打印 ASCII 的 Hershey 字形（非 ASCII 码点画成空格；非 ASCII 文本在 SVG 的普通 `<text>` 和终端网格字符里正常工作）。刻度标签是数字字符串，暂不支持自定义刻度格式器、自定义刻度位置或旋转标签布局；也没有 TeX/数学排版（`annotate` 和 `text` 画普通字符串）。
- **比例尺与坐标轴。** 内置 `Scale` 只有 `linear` 和 `log`（无 symlog 或 logit）。域范围用 `with_x_domain`/`with_y_domain` 固定或用 `Domain.auto` 推断。marker 按点中心在图外跳过（边界处 marker 的圆半径不做圆形裁剪）。
- **分面子表上的分组色索引。** 如「分面」一节所述，标签分组的调色板索引按每个面板子表里的在场水平解析。另外 `Canvas.line`/`scatter` 画数值 `Array[Float64]` 的 x 数组——类别标签 x 的直接入口在 `Canvas.bar`、`Canvas.box`、`Strip`、`Point` 以及数据集图（`plot.stat.bar`、`count`、`box`、`violin`、`strip`、`point`）上；想用折线连类别上的数值 y，可自己构造 band 坐标 `i + 0.5`，或用 `plot.stat.point`。
- **mark 工厂校验各不相同。** 底层预计算工厂（`mark.box`、`mark.violin`、`mark.Heatmap.new`）收的是你已经算好的数组；手里是原始观测值时优先用 `Canvas.box` 或 `plot.stat.*`，除非确实需要自定义预计算几何。

## 仓库示例与相关手册页

仓库中的示例：

- `examples/plot_canvas`——演示 `Canvas`、句柄、`subplots`/`select`、`annotate`、`session`、`line_y`、`TableBuilder`、`Channels`、`plot.stat` 与 `with_theme` 调色板槽位，在解释器、`c` 和 Wasm golden 上逐字节比对。
- `examples/plot_demo`——原有的声明式与 `Table` 数据集图目录（覆盖每种 mark 与数据集图家族、分面、log 与固定域、深色主题、终端输出）。
- `examples/png_demo`——PNG `Bytes` 长度、文件头字节与终端渲染 golden（托管目标）。

包背后的设计笔记见 [`docs/zh-CN/visualization.md`](../visualization.md)。相关手册页：运行 `emo man plot` 看精简包参考页，`emo man stdlib` 看包索引与通用约定，`emo man modules-and-visibility` 看包子模块与 `internal/` 可见性规则。
