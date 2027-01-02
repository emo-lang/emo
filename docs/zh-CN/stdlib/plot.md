# `plot` 包

二维绘图包，支持直接传数组和传数据表两种用法。无论哪种用法，最终都渲染同一张值图——`Figure` 持有 `Axes`，每个 `Axes` 持有 mark——输出为 SVG、终端盲文文本或 PNG 文件；全部是纯 Emo，在包声明的目标(`c` 与 `wasm`)上逐字节相同。

如果想要 pyplot 式的增量画图流程，`plot.canvas()` 建一个本地的 `Canvas` 会话对象：它的 `line`/`scatter`/`bar`/`hist` 把 mark 累加到当前面板，并返回类型化的样式句柄。纯值拼装则走 `figure()`/`axes()` 和 `with_*`。两条路都不使用进程级全局当前图。

## 使用这个包

```emo
import "plot"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "plot"` 需要在 manifest 的 `deps` 块里钉上 `"plot" = "0.1.0"`。

这个包的公开模块有：`plot`(根模块：`Canvas`、值类型、构建器和原有的数据集函数)、`plot.mark`(mark 与样式)、`plot.stat`(接收类型化 `Channels` 的同一批 14 种数据集图表)。一个 `import "plot"` 绑定 `plot`，并把 `plot.mark` 和 `plot.stat` 分别置于 `plot.mark` 与 `plot.stat` 下可用。

## `Canvas` 会话层（快捷路径）

`Canvas` 是由调用者持有的可变 `class`——它是没有 pyplot 全局当前图、格式字符串和魔法 subplot 整数的 pyplot 式表面。序列方法把 mark 按绘制顺序追加到当前面板，默认按主题调色板循环取色。

```emo
import "plot"

const c = plot.canvas()
c.line([2019.0, 2020.0, 2021.0], [30.0, 42.0, 39.0]).color(plot.blue).label("plan")
c.line([2019.0, 2020.0, 2021.0], [28.0, 46.0, 41.0]).dash(plot.dashed).label("actual")
c.title("Revenue").x_label("Year").y_label("USD m")
c.domain(2018.0, 2022.0, 0.0, 50.0)

println(c.to_terminal())
```

```emo
def canvas() Canvas
def session(fn Block[(Canvas), Canvas]) Figure
```

### `Canvas` 方法

除返回句柄的方法外，所有修改方法都返回 `self`(同一个 `Canvas`)以便链式调用：

```emo
// 序列——画进当前面板并返回样式句柄
def line(x Array[Float64], y Array[Float64]) LineHandle
def line_y(y Array[Float64]) LineHandle                       // x = 0, 1, ..., n-1
def scatter(x Array[Float64], y Array[Float64]) ScatterHandle
def bar(labels Array[String], values Array[Float64]) BarHandle    // 精确高度，不求均值
def area(x Array[Float64], y Array[Float64]) AreaHandle
def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) BandHandle
def hist(values Array[Float64]) HistHandle                    // ceil(sqrt(n)) 箱(至少 1)
def hist_bins(values Array[Float64], bins Int64) HistHandle
def box(labels Array[String], values Array[Float64]) BoxHandle    // 从原始值算 Tukey 统计
def reg(x Array[Float64], y Array[Float64]) Canvas             // 散点、OLS 线、95% 置信带
def text(x Float64, y Float64, body String) TextHandle
def annotate(body String, x Float64, y Float64, tx Float64, ty Float64) AnnotationHandle

// 装饰——除注明外作用于当前面板
def title(s String) Canvas          // 面板标题
def figure_title(s String) Canvas   // 整图标题
def x_label(s String) Canvas
def y_label(s String) Canvas
def domain(xlo Float64, xhi Float64, ylo Float64, yhi Float64) Canvas
def x_domain(lo Float64, hi Float64) Canvas
def y_domain(lo Float64, hi Float64) Canvas
def auto_domain() Canvas
def x_scale(s Scale) Canvas
def y_scale(s Scale) Canvas
def grid(on Bool) Canvas            // 仅本面板的网格线
def legend(on Bool) Canvas
def size(w Float64, h Float64) Canvas
def set_theme(t Theme) Canvas

// 面板与组合
def subplots(rows Int64, cols Int64) Canvas
def select(row Int64, col Int64) Canvas        // 0 起始的行、列下标
def share_domains(s Share) Canvas             // Share.all(默认)或 Share.none
def shared_legend(on Bool) Canvas
def add_marks(ms Array[Mark]) Canvas
def set_axes(ax Axes) Canvas
def clear_panel() Canvas
def clear() Canvas

// 导出——不可变快照与渲染
def figure() Figure
def to_svg() String
def to_terminal() String
def to_png() Bytes
```

行为要点：

- 一个面板只有一套 x 坐标系：类别族 mark（`bar`、`box`、`strip`、`point`、`violin`、`heatmap`——坐在 `0..n` 的带位上）和连续族 mark（`line`、`scatter`、`area`、`hist`、`band`——坐在原始数值上）不能同面板。混用会在画图的调用处当场 raise，渲染时再校验一遍——共享域会把一把标尺拉长盖住两套坐标系，两边全部压扁——所以各放各的面板（`subplots` + `select`）。文本和标注 mark 是调用者定坐标的覆盖层，两族都能配。
- `line`、`scatter`、`area` 在调用时校验 `x`/`y` 等长（底层 `plot.mark.line`/`scatter`/`area` 工厂也同样校验），不等长直接 raise；`bar` 校验标签与数值等长。`Canvas.bar` 画给定的精确 `values`(不求均值);按类别求均值的是 `plot.stat.bar`。
- `Canvas.box` 从原始观测计算 Tukey 四分位数、1.5·IQR 须和离群点；标签顺序任意，水平与其他处一样按字节排序。
- `c.figure()` 快照出一份不可变 `Figure`：之后在 `c` 上的修改绝不会改动已导出的 `Figure`。
- `c.set_theme(t)` 更新画布主题并重染跟随调色板的系列；显式 `.color(...)` 的 mark 保留自己的颜色。
- `select(row, col)` 用 0 起始下标并按当前 `subplots` 网格检查范围。`clear_panel()` 把当前面板重置为默认 `Axes` 并让其上的句柄失效（给已清除 mark 的句柄调样式会 raise）；`clear()` 重置全部面板和整图标题。

### 样式句柄

句柄持有 `Canvas` 引用和一条 mark 的 id。它的方法修改那条 mark 并返回句柄自身。被 `clear_panel`/`clear`/`subplots` 移除的 mark，其句柄随之失效：给失效句柄调样式直接 raise。

| 句柄 | 方法（每个都返回该句柄） |
|---|---|
| `LineHandle` | `color(c)`、`width(w)`、`dash(d)`、`marker(m)`、`marker_size(s)`、`label(s)` |
| `ScatterHandle` | `color(c)`、`size(s)`、`marker(m)`、`label(s)`、`colors(cs)`、`sizes(ss)` |
| `BarHandle` | `color(c)`、`width(w)`、`label(s)` |
| `AreaHandle` | `color(c)`、`edge_color(c)`、`edge_width(w)`、`label(s)` |
| `HistHandle` | `color(c)`、`edge_color(c)`、`edge_width(w)`、`label(s)` |
| `BandHandle` | `color(c)`、`label(s)` |
| `BoxHandle` | `color(c)`、`edge_color(c)`、`edge_width(w)`、`width(w)`、`label(s)` |
| `TextHandle` | `color(c)`、`size(s)` |
| `AnnotationHandle` | `color(c)`、`size(s)` |

`ScatterHandle.colors` 与 `sizes` 设置逐点颜色与尺寸覆盖数组（越出短数组末端的点回落到样式值）。渲染器尚未渲染不透明度，所以句柄刻意不提供 `opacity` 方法，避免参数被悄悄忽略。

`plot` 根上提供一组短类型常量与颜色辅助：

```emo
// (Int64, Int64, Int64) sRGB 值：
plot.red  plot.blue  plot.green  plot.orange  plot.purple
plot.black  plot.white  plot.gray
// plot.mark.Dash 值：
plot.solid  plot.dashed  plot.dotted  plot.dash_dot
// plot.mark.Marker 值：
plot.circle  plot.square  plot.triangle  plot.diamond  plot.cross  plot.plus

def rgb(r Int64, g Int64, b Int64) (Int64, Int64, Int64)
def hex(s String) (Int64, Int64, Int64)   // "#rrggbb" 或 "rrggbb"；格式错误 raise
```

`session` 用有词法作用域的箭头块给出 pyplot 式的线性流程，不需要任何全局变量：它把一个新建 `Canvas` 交给块，再取 `块返回值.figure()` 作为结果 `Figure`：

```emo
const fig = plot.session() -> (cv plot.Canvas) {
  cv.line_y([1.0, 4.0, 9.0, 16.0]).color(plot.red).marker(plot.circle)
  cv.title("Squares").x_label("index")
  return cv
}
println(fig.to_svg())
```

## 声明式值表面

```emo
def figure() Figure
def axes() Axes
def svg(fig Figure) String
def terminal(fig Figure) String
def png(fig Figure) Bytes

// Figure
def with_title(t String) Figure
def with_size(w Float64, h Float64) Figure
def with_theme(t Theme) Figure
def with_grid(rows Int64, cols Int64) Figure
def with_axes(a Array[Axes]) Figure
def with_added_axis(ax Axes) Figure
def with_share(s Share) Figure
def with_shared_legend(on Bool) Figure
// 另有方法 to_svg() String、to_terminal() String、to_png() Bytes

// Axes
def with_x_label(s String) Axes
def with_y_label(s String) Axes
def with_x_scale(s Scale) Axes
def with_y_scale(s Scale) Axes
def with_x_domain(a Float64, b Float64) Axes
def with_y_domain(a Float64, b Float64) Axes
def with_auto_domain() Axes
def with_marks(m Array[Mark]) Axes
def with_mark(m Mark) Axes
def with_grid(on Bool) Axes
def with_legend(on Bool) Axes
def with_title(s String) Axes

def grid_style() GridStyle
def rgb(r Int64, g Int64, b Int64) (Int64, Int64, Int64)
```

`figure()` 与 `axes()` 建出默认值，`with_*` 细化一个值。struct 是不可变的，所以每个 `with_*` 返回一个新值;整张图就是一个普通的值图。`with_mark` 在已有列表后追加一条 mark，而 `with_marks` 是替换整个列表。`with_added_axis` 追加一个 `Axes`，当前网格放不下时保持列数不变自动增加行数。`with_theme` 还会重染所有携带调色板槽位的 mark（见「主题」）；显式指定颜色的 mark 保持自己的墨色。`svg(fig)`（或 `fig.to_svg()`）返回 SVG 文档(`String`);`terminal` 与 `png` 遍历同一份值图返回终端渲染与 PNG `Bytes`。

```emo
enum Scale { linear, log }
enum Domain { auto, fixed }
enum Share { all, none }
```

刻度枚举经 `with_x_scale` / `with_y_scale` 落到坐标轴上。log 轴横跨整十进位：域钳到包住数据的那两个十次方，刻度落在每十进位的 1-2-5 步上(跨度不超过两个十进位时 2 和 5 步才加入)，非正值或非正的域直接 raise——log 轴只映射正数，没有例外。

域要么是 `Domain.auto`——从每个 mark 的跨度推断，也是默认——要么经 `with_x_domain(a, b)` / `with_y_domain(a, b)` 落成 `Domain.fixed`，原样携带调用者给的两端：刻度尊重固定后的两端，倒置的域(`lo >= hi`)直接 raise。mark 在像素空间被裁剪进绘图矩形（`internal/clip`）：线段(Liang-Barsky)、多边形(Sutherland-Hodgman)、marker 中心与矩形都不会画出面板之外。本来就在矩形内的图元原样发出；自由 `Annotation` 箭头画在像素空间并指向文字锚点。

网格在面板自身的 `grid` 开关(`Axes.with_grid`，默认 `true`)与主题 `GridStyle.visible` 同时为真时画在 mark 背后：y 刻度上的横线与 x 刻度上的竖线。`GridStyle` 携带 `color`、`width`、`dash`（折线同款 `Dash` 枚举）与 `visible`。默认是宽度 1.0 的浅色实线，经 `Theme.with_grid` 细化。

## 缺失数字

缺失的数字用 presence 标签表示，不用 `NaN`——Emo 的浮点装不下它。数值列在值数组里保留自己的槽位，由一条并行的 presence 数组指出空槽：

```emo
enum Presence { present, absent }
```

统计读一列时连同它的 presence 数组一起读，跳过 `absent` 的条目，一个缺失值损失的是一个观测，而不是整列。并行的 presence 列搭载数据集层建出的 `Table` 而来(`plot.table` / `plot.table_missing`)。

## 表

数据集图读的是 `Table`——这个包拥有的唯一数据结构：列式、极简、只能从带校验的构建器来。

```emo
def table(numbers Map[String, Array[Float64]], labels Map[String, Array[String]]) Table
def table_missing(numbers Map[String, Array[Float64]], presence Map[String, Array[Presence]], labels Map[String, Array[String]]) Table
def table_builder() TableBuilder
```

`TableBuilder` 支持逐列链式拼装（`.num(name, vals)` 加全在场数值列、`.num_missing(name, vals, presence)` 加带缺失的数值列、`.cat(name, labels)` 加类别列），`build()` 先给其余数值列补齐全在场 presence 数组，再执行与 `table_missing` 完全相同的形状校验：

数值列与类别列都放在以列名作键的 map 里，所有列共享同一个行数。`table` 建出全在场的表——每个数值列旁边都配好一条 presence 数组;`table_missing` 收调用者写好的 presence 列。两者都校验形状，违例即 raise：手写的表字面量是程序员的意图，两列长度不一、一个名字被两种列同时认领、数值列没有 presence 列——或多出一条游离的 presence 列、或长度与自己的数值对不上——都是违约。

访问按列的种类走：

```emo
const tips = plot.table(
  { "total_bill": [16.99, 10.34, 21.01], "tip": [1.01, 1.66, 3.50] },
  { "time": ["Lunch", "Dinner", "Dinner"] }
)
tips.rows
tips.number("total_bill")
tips.presence("total_bill")
tips.label("time")
```

```emo
const tips = plot.table_builder().num("total_bill", bills).num("tip", tips).cat("time", times).build()
```

`number(name)` 答数值列的值，`presence(name)` 答它旁边那条并行的 presence 数组，`label(name)` 答类别列的值;`rows` 是行数。读一个表里属于另一种类的名字、或表里没有的名字，都 raise。两副空 map 是零行的表。

`Table` 住在 `plot` 根上，不许长成 data-frame：以后加的数据入口(CSV 或 JSON 读取器)返回 `(R.error, reason)` 而不 raise，因为从外面读进来的数据不是程序员的意图。

## 通道

通道有两种写法：

- **`Channels`（类型化构建器）**：`plot.channels()` 的八个方法就是八个通道名——`.x(name)`、`.y(name)`、`.color(name)`、`.size(name)`、`.marker(name)`、`.dash(name)`、`.facet_row(name)`、`.facet_col(name)`。写错方法名（如 `.colour`）是**编译错误**。`plot.stat` 下的 14 个函数（`scatter`、`line`、`reg`、`hist`、`kde`、`ecdf`、`box`、`violin`、`bar`、`count`、`strip`、`point`、`heatmap`、`clustermap`）及对应的 14 个 `plot.stat.<kind>_axes` 都接收 `(t Table, ch Channels)`，分别应答 `Figure` 或 `Axes`。`ch.to_map()` 可转回 Map 形式。
- **`Map[String, String]`（根模块原形式）**：`plot.scatter(t, ch)` 等根函数与 `*_axes` 继续接收字符串键映射，少写的键就是没用到的通道：

```emo
{ "x": "total_bill", "y": "tip", "color": "time" }
```

词表是八个词——`x`、`y`、`color`、`size`、`marker`、`dash`、`facet_row`、`facet_col`——映射里出现别的词直接 raise。每个图只读它支持的通道，一张图自带支持清单，映射里出现它不读的通道同样 raise。通道的值只能是列名：常量属于 mark 样式，绝不进映射。

`color` 通道按列的种类分派，这份分派本身就是一个独立的函数：

```emo
plot.channel_colors(tips, "time", plot.theme())
```

类别列按水平的排序位置从主题 palette 取色——水平先去重、再按字节排序;数值列把在场值在自己跨度上归一化、从主题 colormap 取色，所有值都相同的列落在 map 的低端。缺席的槽位同样以低端占位，因为图表层永远不会画它。未知的列名直接 raise。

## 关系型图表

数据集图表每种一个函数：每个函数接表和通道映射，应答一整个 `Figure`——一个 axes，装着映射建出的 mark,axes 用通道的列名做标签——`svg` 渲染它，`with_*` 方法像任何图一样细化它。

```emo
def scatter(t Table, ch Map[String, String]) Figure
def line(t Table, ch Map[String, String]) Figure
def reg(t Table, ch Map[String, String]) Figure
```

`x` 与 `y` 通道必备，而且都必须是数值列——类别列在那里会经表自己的种类检查 raise。任一列缺席的行从图里剔除;一张图剔完之后没有可画的行也直接 raise。其余通道按图而异，映射里出现该图不读的通道直接 raise：

- `scatter` 读 `color`、`size`、`marker`。
- `line` 读 `color`、`marker`、`dash`。
- `reg` 只读那一对。

`color` 通道按列的种类分派，与 `plot.channel_colors` 应答的是同一份分派。类别列把行拆成每个水平一条系列——颜色按水平的排序位置取自主题 palette，图例里以该水平命名，两个分组通道共享的水平只命名一次。数值列(scatter 的)把每个点按它在列的观察跨度上的位置、经主题 colormap 取色。`size` 通道把每个点缩放到样式尺寸的一半到一倍半，归一化同样跨列的观察跨度。`marker` 与 `dash` 通道读类别列，按水平挑选点的形状——circle、square、triangle、diamond、cross、plus，绕列表循环——与描边样式——solid、dashed、dotted、dash dot。折线图按行自身的顺序画每条系列：表的行序就是意图，图不排序。类别通道分出的分组色携带调色板槽位，之后调用 `with_theme`（或 `Canvas.set_theme`）会按新主题调色板重新上色；数值列经 colormap 映射出的逐点颜色在建图时定好并保持不变。

```emo
const meals = plot.table(
  { "bill": [16.99, 10.34, 21.01, 23.68], "tip": [1.01, 1.66, 3.50, 3.31],
    "party": [2.0, 3.0, 2.0, 4.0] },
  { "day": ["Sun", "Sat", "Sun", "Sat"] }
)
plot.svg(plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "size": "party" }))
```

`reg` 在点之上拟合最小二乘直线，并在其下画出均值响应的 95% 置信带——band 先画，点落在它上面。band 是一块 `plot.mark.band`，以 band 样式填充，在保留跨度上取五十个网格点;拟合线以 `fit` 进图例，band 以 `95% band` 进图例。可画的行至少两行，x 列的值不铺开时经拟合直接 raise。

分面通道把任何图拆成面板——见下文「分面」。其余违例直接 raise：未知通道、该图不读的通道、缺 `x` 或 `y`、分组或分面通道拿到数值列、`size` 或数值 `color` 列没有在场值、图没有可画的行、`reg` 少于两行。

## 分布型图表

`hist`、`kde`、`ecdf` 读一个数值列、按 `color` 的每个水平画一个 mark——拆分方式与关系型一致;`box` 与 `violin` 把数值列按类别列分组：

```emo
def hist(t Table, ch Map[String, String]) Figure
def kde(t Table, ch Map[String, String]) Figure
def ecdf(t Table, ch Map[String, String]) Figure
def box(t Table, ch Map[String, String]) Figure
def violin(t Table, ch Map[String, String]) Figure
```

`hist` 把保留值数进横跨共同范围的等宽箱——箱数取计数的平方根、至少一箱——每个水平一个直方图、共享同一套网格，水平之间可比。`kde` 每个水平画一条密度曲线，带宽由 Silverman 经验法则按该水平自己的值给出，网格两端各越过三个带宽、取一百个点。`ecdf` 每个水平画一条阶梯线，每个值的累积比例在值处抬升。三者的 y 轴标签分别是 `count`、`density`、`proportion`。

`box` 与 `violin` 落在 `x` 列的水平上——那里给数值列直接 raise，箱子落在水平上、不落在数字上。每个水平的 `y` 值经 Tukey 统计概括：`box` 画须、填充的四分位箱、中位线，以及须外盖章的离群点;`violin` 每个水平画一条镜像密度，带宽与网格形状与 `kde` 图同源，所有密度按整行归一化、小提琴之间可比。没有在场 `y` 值的水平不出现;值不铺开的水平没有密度，直接 raise。`box` 与 `violin` 目前不读 `color` 通道。

单列图需要 `x` 通道，分组对需要两个都给;缺席行照旧剔除、没有可画行的图直接 raise，未知通道、该图不读的通道、`color` 映射到数值列同样 raise。常数列没有密度：`kde` 图直接 raise，不画一根针。

## 分类型图表

`bar`、`count`、`strip`、`point` 落在 `x` 列的水平上——那里给数值列直接 raise,mark 落在水平上、不落在数字上：

```emo
def bar(t Table, ch Map[String, String]) Figure
def count(t Table, ch Map[String, String]) Figure
def strip(t Table, ch Map[String, String]) Figure
def point(t Table, ch Map[String, String]) Figure
```

`bar` 与 `point` 需要 `y` 通道，把每个水平的在场 y 值按均值聚合——每个水平一根柱;point 是沿 band 顺序行走、逐个盖章的均值连线。`count` 完全不需要 `y`：每个水平一根柱，高度是该水平的行数。`strip` 在各 band 中心画原始点，每个 `color` 水平一条系列——拆分方式与关系型一致——点不抖动、按行自身顺序画，重叠的点就是数据。`strip` 的 y 轴标签取自 `y` 列，`count` 的 y 轴标签是 `count`。

## 矩阵型图表

`heatmap` 与 `clustermap` 把整张表当矩阵读：数值列是单元格的列、行是单元格的行，一个——且仅一个——类别列给行命名;没有或有多个类别列时，行按 1 起编号。这里的通道映射不带列名、只认分面通道，所以通常为空：

```emo
def heatmap(t Table, ch Map[String, String]) Figure
def clustermap(t Table, ch Map[String, String]) Figure
```

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18], "beta": [0.41, 1.00, 0.55], "gamma": [0.18, 0.55, 1.00] },
  { "row": ["alpha", "beta", "gamma"] }
)
plot.svg(plot.heatmap(corr, {}))
```

每个单元格按它的值在全部单元格跨度上的位置经主题 colormap 取色——常数矩阵落在 map 的低端。列名标注 x 的 band、行名标注 y 的 band，两条轴都不打数字刻度。`clustermap` 画同一批单元格，但行与列各按欧氏距离做平均联接聚 struct 重排，相邻的就是相似的;树本身不画——顺序即聚 struct。没有数值列或没有行的表直接 raise。

## 分面

每个图都读 `facet_row` 与 `facet_col` 通道。两者各指一个类别列，该列的水平——去重、按字节序，与其他一切分组相同——把图拆成面板：`facet_row` 的水平向下、`facet_col` 的横向，单独一个通道就是 1 × N 或 N × 1 的条带。每格画它所持有那些行上的图，水平组合没有行的格子留白;分面列本身不参与 heatmap 的行命名规则。

```emo
plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "facet_col": "time" })
plot.hist(exam, { "x": "score", "facet_row": "class" })
```

面板之间可比：图保持 `Share.all`，每个面板画在全部面板域的并集上(矩阵图在 `Share.none` 下保持各自的格子网格);每格从它的水平获得标题——`time = Lunch`，两个分面用逗号连接;轴标签只在外缘，x 标签在底行、y 标签在首列;面板自己的图例让位给整张图右侧的一份图例——逐标签去重列出所有带标签的 mark，同一个水平在每格都是同一个颜色，因为水平在整表上排序。分面通道拿到数值列时与分组通道同样直接 raise。

这些都是普通的图值，手拼网格同样可用：`Axes.with_title` 是面板标题，`Figure.with_shared_legend` 是图级图例，而每张图的单面板形态——`scatter_axes`、`hist_axes`、`heatmap_axes` 等共十四个——对一张表应答 `Axes` 本身，随时 `with_axes`。

## 主题

主题装扮整张图：背景与前景墨色、网格、坐标轴、标题、标签样式，color 通道经过的 palette 与 colormap、面板间距，以及 `figure()` 出发的默认尺寸。`figure()` 建出默认的浅色主题，`with_theme` 把另一套换上图：

```emo
plot.figure().with_theme(plot.dark_theme())
```

```emo
def theme() Theme
def dark_theme() Theme

def palette() Palette
def viridis() Colormap
def sequential() Colormap
def diverging() Colormap
```

`Theme` 携带 `background` 与 `foreground`(sRGB 三元组)、`grid`(一个 `GridStyle`)、`axis`(一个 `AxisStyle`：轴线颜色与宽度、刻度线长度、x/y 轴标签字号)、`title` 与 `label`(两个 `TextStyle`：颜色、字号、锚点、字重)、`palette`、`cmap`、`spacing` 与 `width`/`height`。每个字段都有对应的 `with_*` 拷贝方法：`with_background`、`with_foreground`、`with_grid`、`with_axis`、`with_title`、`with_label`、`with_palette`、`with_cmap`、`with_spacing`、`with_size`。

`Palette` 包一组颜色，`color(i)` 按列表取模应答。`Colormap` 把 stops 钉在 0.0–1.0 的位置上，`at(t)` 把 `t` 钳进该区间、按夹住它的两个 stops 在 `Float64` 里插值应答;空列表、越界位置或倒序位置直接 raise。内置的都是起点：`palette()` 列出五个 mark 族的默认色，`viridis()`/`sequential()`/`diverging()` 各用五个 stops 逼近各自的目标。

样式里 `palette_idx` 为 `-1` 时（所有默认 mark 样式以及显式 `with_color` 之后）画自己的 `style.color`；`palette_idx >= 0` 时（`Canvas` 自动配色和类别通道分组色）在 `Figure.with_theme` 或 `Canvas.set_theme` 之后改画新主题调色板对应槽位的颜色。

## 面板网格

`Figure.grid` 把图里的 axes 排成 rows × cols 的面板，面板之间隔主题间距;`with_grid(rows, cols)` 负责设置，默认的 `(1, 1)` 就是一块全尺寸面板。格子按行优先填充，格子多于 axes 时尾部留空;axes 多于格子直接 raise，行或列数小于 1 同样 raise。图题坐在网格上方，只画一次。

`Share.all`——默认——先把每个面板自己的域解出来，再让每个面板都画在并集上，面板与面板因此共享同一把标尺;`Share.none` 让各面板各用各的。并集只在同一坐标族的面板之间生效，且按轴分开：固定域是调用者钉死的跨度，不进并集；类别面板的带位只与类别面板取并集，原始数值只与原始数值取并集——一把标尺拉长盖住两套坐标系，两边都会压扁。

```emo
plot.figure().with_title("Quarterly review").with_grid(2, 2)
  .with_axes([units_ax, revenue_ax, costs_ax])
```

没有 mark 的 axes 是一个空白格：什么也不画、也不进共享域。`with_shared_legend(true)` 在整张图右侧画一份图例——逐标签去重列出所有面板中带标签的 mark——并从网格宽度里让出那一列;它旁边，面板自己的图例通常关掉。把一份数据按某列的水平拆成多块是图表层的工作——见「分面」——图携带网格，图表函数往里填。

## mark

mark 在 `plot.mark` 子模块里——包的子模块以包的短名为前缀寻址。柱状、折线、散点、面积、直方图五个 mark 是 T0 的，`band` 为回归图加入：

```emo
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

mark 也是值。除了 `with_style(s)`，mark 上还直接提供对应样式字段的 `with_*` 直通方法（`Bar` 有 `with_color`/`with_width`/`with_label`；`Line` 另有 `with_dash`/`with_marker`/`with_marker_size`；`Scatter` 另有 `with_size`/`with_colors`/`with_sizes`；其余类推），每个方法都返回新拷贝、不改原值：

```emo
plot.mark.bar(months, sales).with_style(
  plot.mark.bar_style().with_color((192, 57, 43)).with_width(0.6))
```

折线沿 `(x, y)` 点画一条描边折线，并在每个数据点盖上 marker 形状。`LineStyle` 携带 `color`、`width`、`dash`(`Dash.solid`/`dashed`/`dotted`/`dash_dot`)、`marker`(`Marker.none`/`circle`/`square`/`triangle`/`diamond`/`cross`/`plus`)、`marker_size`、`opacity` 与 `label`，用同一套 `with_*` 拷贝方法细化：

```emo
plot.mark.line(years, revenue).with_style(
  plot.mark.line_style().with_dash(plot.mark.Dash.dashed)
    .with_marker(plot.mark.Marker.circle))
```

散点在每个 `(x, y)` 点盖上 marker，不连任何线。`ScatterStyle` 携带 `color`、`size`、`marker`、`opacity` 与 `label`——marker 词汇与折线用的是同一个 `Marker` 枚举，`Marker.none` 的散点什么都不画。散点还带逐点的颜色与尺寸覆盖——正是数据集图表读取 `color` 与 `size` 通道的那两个数组;越过覆盖数组末端的点画样式的值。

面积填充折线与零基线之间的闭合区域，负值落到基线下方。`AreaStyle` 携带 `color`(填充)、`edge_color` 与 `edge_width`(沿曲线本身的描边;默认 `0.0` 宽度不画边)、`opacity` 与 `label`。

直方图把值数进横跨数据的等宽箱，把箱子作为柱子铺在零基线上。等于最大值的数落进最后一箱;全同值跨度塌缩为零，也堆进最后一箱。`bins < 1` 是契约违例，直接 raise。`HistStyle` 携带 `color`(填充)、`edge_color` 与 `edge_width`(柱子描边;默认白色、宽度 1.0)、`opacity` 与 `label`。

band 在同一段升序 `xs` 上填充下曲线与上曲线之间的区域——一个多边形，上曲线正向读、下曲线反向读——回归图的置信带画的就是它。工厂检查低、高数组与 xs 等长且 xs 升序。`BandStyle` 携带 `color`(填充)、`opacity` 与 `label`。

箱线一排落在类别面上——每个标签一个箱、在它的 band 中心：须、填充的四分位箱、中位线、须外盖章的离群点。五个统计数组与 labels 等长，离群点两个数组彼此等长;工厂都检查。`BoxStyle` 携带填充与边缘 `color`、`edge_width`、band 占比 `width`、`opacity` 与 `label`。

小提琴一排按标签镜像密度——网格与密度都是扁平数组，每个标签一段 `points` 个点，密度是 band 半宽的分数。`ViolinStyle` 携带 `color`(填充)、band 占比 `width`、`opacity` 与 `label`。

strip 是类别面上的散点：原始点落在各 band 中心，xs 是 band 坐标、两个数组等长。point 一排沿 band 前进——每个标签一个值、按 band 顺序连线并以样式的 marker 盖章;它的样式是 `LineStyle`(线连接、marker 盖章)，strip 的样式是 `ScatterStyle`。

`TextMark` 在 `(x, y)` 画自由文字（默认 12 pt，`with_color`/`with_size` 可调）；`Annotation` 把文字放在 `(tx, ty)`、用箭头指向数据点 `(x, y)`（箭头头部用纯向量几何计算，不需要 TeX 或字体引擎）——两者都不进图例。`plot.mark.box` 与 `plot.mark.violin` 是预计算几何工厂：手里是原始观测值时请用 `Canvas.box(labels, values)` 或 `plot.stat` 的 box/violin 图。

heatmap 是一格预先着色的单元格网——值按行主序排在横向的列名与纵向的行名之上，每格颜色由图表层递入，mark 对 colormap 一无所知。它是唯一同时标注两条轴的 mark：列名走类别 x 面，行名走 y 面。它不带样式、不进图例。

**颜色是 `(Int64, Int64, Int64)` 的 sRGB 三元组**，每通道 0–255。`plot.rgb(r, g, b)` 构造经过范围检查的三元组——越界通道直接 raise;裸三元组也接受，在绘制时校验。不透明度是样式上单独的 `Float64`，绝不煍进三元组。它随每个样式携带，但**尚未渲染**——渲染器图元还没有不透明度旋钮。

mark 通过 `Mark` 接口把自己画进坐标轴——`draw`，加上它要求坐标轴覆盖的数据跨度：连续的 x、y 范围走 `x_min`/`x_max`/`y_min`/`y_max`，类别的 x 面走 `bands` 和 `x_labels`，类别的 y 面走 `y_labels`(除 heatmap 外全是空)——还要喂养图例：`legend_label()` 应答样式上的 label，`legend_sample` 画该族自己的样例。新增一种 mark 就是新增一个满足该形状的 struct。

`legend` 开着时(默认)，带 label 的 mark 列进绘图区右上角的图例——按 marks 数组序、最后绘制，背后垫一块主题背景色的面板、按主题间距内缩。label 为空的 mark 不进图例。条目的偏移用近似的单字符宽度估算，因为这个包不带字体度量。

## 完整例子

```emo
import "plot"

const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun"]
const sales = [12.0, 18.0, 15.0, 24.0, 21.0, 30.0]

const ax = plot.axes().with_x_label("Month").with_y_label("Sales").with_marks([plot.mark.bar(months, sales)])
const chart = plot.figure().with_title("Monthly sales").with_axes([ax])

println(plot.svg(chart))
println(plot.terminal(chart))
```

`examples/plot_demo` 就是这段程序，只是长到了每一种图：它把每张图打印成 SVG，再把其中四个同样的图值经 `terminal` 再打印一遍。`examples/plot_canvas` 演示 `Canvas`、样式句柄、`session`、`TableBuilder`、`Channels` 与 `plot.stat` 这一整套新入口。

## 输出

`svg`（以及方法 `fig.to_svg()`）交出 `String` 文档;写进文件是调用方的事。`plot` 自身只依赖 `bytes`、保持无 IO 的纯函数渲染；钉上 `"file" = "0.1.0"` 并 `import "file"` 后，写 SVG 用 `file.write("chart.svg", chart.to_svg())`（返回 `(R, Int64)`）。

文本交给查看器：每个标签都是 SVG `<text>` 元素，所以这个包不带字体引擎。坐标与数值用解释器的浮点渲染来格式化，这正是各目标字节相同的原因。

`terminal` 把同一张图交成给终端看的文本——一行行盲文格子与字符，每行以换行结束——于是一张图用 `println` 就能出现在 CI 日志或命令行里。图的像素空间映射到字符网格上：四个像素宽为一列、八个像素高为一行，所以每格是两个盲文点宽、四个点高，具有终端字形的长宽比，默认的 640 × 480 图打印为 160 列 × 60 行;`with_size` 可以改尺寸——`with_size(320.0, 240.0)` 正好放进 80 列的终端。颜色只有一种墨：每个颜色按它对主题背景色的亮度对比变成 0 到 8 的墨级——一格八点中点亮多少点——于是填充的 mark 按墨级半色调着墨(heatmap 读起来是深浅不同的色阶)，纸色填充就是涂纸，线按同一墨级画成实线、稀疏点线或不画;虚线三点亮两点灭。标签用网格自身的字符按锚点排在点之上;文字的字号与字重不渲染，线永远一点宽。输出与 SVG 一样在每个目标上逐字节相同。

`png` 把同一张图交成一个 PNG 文件——8 位真彩、过滤扫描线、包自带的 DEFLATE、CRC-32 与 Adler-32，不依赖任何宿主图像库。栅格化器把每个 mark 画到 2 倍超采样的网格上——每像素取其 2 × 2 样本的平均——矩形、圆与多边形走扫描线填充，边与线是与线宽同宽的 Bresenham 线，文字用 Hershey Simplex 笔画字体排出(95 个可打印 ASCII 字形;可打印区之外的码落回空格)，按大写高为字号 0.7 缩放、按每个标签的锚点排布。返回的是 `Bytes` 而非 `String`，因为 PNG 是二进制。`file.write` 接收 `String` 参数，而 `Bytes.to_string()` 按原字节转成 `String`（不做有损重编码），所以写文件用 `file.write("chart.png", fig.to_png().to_string())`。输出与 SVG、终端一样在每个目标上逐字节相同。

## 目标与已落地部分

目标：包声明的两个托管目标——`c`、`wasm`。这份清单是包的，不是语言的：解释器直接求值程序、不产生产物;完整的构建目标集合还有 freestanding 的 `riscv64`，后者因为拒绝 `Map` 而留在这份清单之外。逐个目标的完整故事见 [`demo-targets.md`](../../demo-targets.md)。

T0——今天已有的——是柱状、折线、散点、面积、直方图 mark、带 nice-number 刻度的线性坐标轴、标题、轴标签、刻度线、网格、装扮这一切的主题、数据集图表读取的带校验的 `Table`、通道词表与 `color` 通道的种类分派、关系型图表——`scatter`、`line`、`reg`，`band` mark 为回归图加入 `plot.mark`——分布型图表——`hist`、`kde`、`ecdf`、`box`、`violin`，`box` 与 `violin` mark 随之加入 `plot.mark`——分类型图表——`bar`、`count`、`strip`、`point`，`strip` 与 `point` mark 随之加入 `plot.mark`——矩阵型图表——`heatmap`、`clustermap`，`heatmap` mark 与类别 y 面随之加入 `plot.mark`——还有 SVG 输出、终端输出与 PNG 输出。两条轴都按 mark 声明的跨度定标：y 域覆盖每个 mark 的范围，x 轴在没有 mark 提供类别标签时打数字刻度。分面随每张图：一个分面通道的排序水平把它拆成共享域上的多面板，各自从水平获得标题，整图一份图例。mark 与坐标轴都经内部的 `Renderer` 接口绘制——`DrawContext` 携带的是一个 `Renderer`，不是具体的 SVG struct ——终端与 PNG 渲染器就是它的第二、第三个实现：`svg`、`terminal` 与 `png` 经同一个 `render` 遍历同一张图，只差构造的渲染器，所以别的后端也能以同样的方式接上，不扰动图与 mark。

另见：由 `emo man plot-guide` 提供的指南页（英文原文位于 [`docs/guide/plot-guide.md`](../../guide/plot-guide.md)，中文译文 [`docs/zh-CN/guide/plot-guide.md`](../../zh-CN/guide/plot-guide.md)）、`examples/plot_canvas`、`examples/plot_demo`、`examples/png_demo`，以及设计笔记 [`docs/zh-CN/visualization.md`](../visualization.md)。
