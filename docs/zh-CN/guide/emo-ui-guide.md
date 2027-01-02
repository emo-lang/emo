# EmoUI 指南

EmoUI 的完整指南。EmoUI 是用 Emo 写成的组件式 UI 框架：同一棵声明式节点树，可以由无头测试后端、macOS/AppKit 窗口、GTK 4 窗口、跑在 Wasm 上的浏览器页面或帧缓冲来渲染——而应用代码只有一份。本页的英文源文件是 `docs/guide/emo-ui-guide.md`，即 `emo man emo-ui-guide` 提供的内容；本中文译文（`docs/zh-CN/guide/emo-ui-guide.md`）就是 `emo man emo-ui-guide --cn` 提供的内容。各包的参考页在 `projects/emo-ui/docs/`，更短的入门页是 [`docs/emo-ui/intro.md`](../../emo-ui/intro.md)。

本指南里的每个程序都按文中写法实际运行过；无头示例打印出的字节与文中所示逐一致。

## 能力范围与保证

EmoUI 的全部承诺是**一份应用，每个表面**。你写一个 model、一个纯 `update`、一个构建节点树的纯 `view`；后端把树挂到它的平台上，再把事件送回循环。应用永远不点平台的名——平台只存在于后端包和一个薄入口模块里。

- **没有模板语言。** UI 就是普通的 Emo 代码，与配置同一哲学：组件树是对显式 `Array[ui.Node]` 的嵌套调用。没有标记语言、没有出现在树里的 `.new`、没有隐式子节点收集。
- **一种树类型。** `ui.Node` 是接口；`Column`、`Row`、`Overlay`、`Split`、`Scroll`、`Text`、`Button`、`TextInput`、`Image`、`Spacer`、`Canvas` 是带类型属性的 struct，通过小写构造器（`ui.column`、`ui.text`……）触达。一个名字在每个后端上都是同一个组件。
- **类型化样式。** `ui.Style` 是由 `ui.style()` 构造、用 `with_*` 方法拷贝的不可变值——没有字符串键的 Map，没有默认参数；每处矛盾（交叉的尺寸界、负的 inset）都在写下它的地方抛出。
- **Elm 状态。** 事件是在 Emo 侧注册的类型化消息，以整数 tag 交给后端；`update` 保持类型化，应用的类型从不跨过后端缝。
- **字节可比处逐字节一致。** 无头 `debug` 后端把每棵树渲染成稳定文本；同一应用经它运行，在解释器和每个宿主 target（`c`、`wasm`）上产出相同字节。这是框架自己的测试纪律，也是本指南教给你自己应用的纪律。
- **可移植靠构造。** 只用可移植原语写出的组件在所有后端上都能跑。点名了平台包的组件（比如 `ui_fb` 的选区标记），可移植范围就以那个包为界——调用点上的平台名就是可见边界。

核心包 `emo/ui` 是纯 Emo——无 FFI、无平台代码——声明 `c`、`wasm`、`riscv64` 三个 target。原生和 web 后端是它旁边的独立包。

## 搭建工程

EmoUI 是独立项目，不是捆绑标准库的包，所以它的包要通过**staged registry** 到达应用。在编译器仓库的检出里：

```console
$ scripts/stage-registry.sh "$PWD/.emo-registry"
$ export EMO_REGISTRY="$PWD/.emo-registry"
```

`stage-registry.sh` 把家族包（`emo/ui` 和它的后端）连同整套捆绑标准库复制进一个目录；`EMO_REGISTRY` 让依赖解析指向它。然后脚手架一个应用并钉住核心包：

```console
$ emo new counter
$ cd counter
```

```emo
// package.emo
package {
  name = "counter"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "emo/ui" = "0.1.0"
  }
}
```

解析并运行：

```console
$ emo deps resolve        # 写出 package.lock —— 连同 manifest 一起提交
$ emo run main.emo
```

`emo run` 在解释器上执行并拒绝外来代码（E3009），所以它能跑构建在 `emo/ui`、无头后端和帧缓冲上的应用，但永远跑不了 macOS 和 GTK 后端——那些要构建：

```console
$ emo build main.emo --target c -o app
$ ./app
```

同一份源码用 `--target wasm -o app.wasm` 构建 web 版，用 `--target riscv64` 构建金属版。

## 第一个界面：无头循环

学 EmoUI 老实的方式是无头起步。`debug` 后端——核心包自己的一个模块，经 `ui.debug` 触达——什么都不画、没有输入源：它把循环交给它的每棵树渲染成稳定文本，事件由你亲手逐步喂进循环。它是后端缝的参考实现，也是 UI 能跑进的最快循环。

```emo
// main.emo
import "emo/ui"

struct Model {
  def init(count Int64) {
    self.count = count
  }

  def count() Int64 {
    return self.count
  }
}

def update(msg Any, m Model) Any {
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  return ui.column([
    ui.text("Hello, EmoUI", ui.style())
  ], ui.style().with_padding(24.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(count: 0), backend)
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

```text
Column pad=24.0 gap=0.0 align=start grow=false w=auto h=auto
  Text "Hello, EmoUI" pad=0.0 gap=0.0 align=start grow=false w=auto h=auto
```

这种文本形式——一行一个节点，每层两个空格，节点属性后面是按固定字段序排的样式摘要——就是 **debug form**。框架自己的 golden 钉的就是它；它把一棵树按后端将看到的样子原样读给你。

几个部件：

- `import "emo/ui"` 把核心绑定为 `ui`。同包的兄弟模块随同一次 import 可达：`ui.scene`（绘图）、`ui.widgets`（复合控件）、`ui.debug`（这个后端）。
- `view` 先拿循环的 `Registry`，再拿 model，回答一个 `ui.Node`。
- `update` 拿消息和 model，回答下一个 model。
- `ui.run(view, update, model, backend)` 构建第一棵树、挂载它——对有输入源的后端——进入平台的循环。debug 后端的 `run()` 立即返回，握着后端的那只手再逐步喂事件。

加上状态和一个点击。消息是值；`view` 用 `reg.on` 注册每条消息，把返回的 tag 放到按钮上：

```emo
struct Inc {
  def init() {
  }
}

struct Dec {
  def init() {
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Inc) {
    return Model.new(count: m.count() + 1)
  }
  if msg.is(Dec) {
    return Model.new(count: m.count() - 1)
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  // tag 取在树构建之前的独立语句里：`on` 是副作用，
  // 注册顺序决定 tag 号——inc 是 0、dec 是 1，每次运行都一样。
  const inc = reg.on(Inc.new())
  const dec = reg.on(Dec.new())
  return ui.column([
    ui.text("count = ${m.count()}", ui.style()),
    ui.row([
      ui.button("+", inc, ui.style()),
      ui.button("-", dec, ui.style())
    ], ui.style().with_gap(8.0))
  ], ui.style().with_padding(24.0).with_gap(12.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(count: 0), backend)
  backend.deliver(0)   // 点一下 "+"
  backend.deliver(0)
  backend.deliver(1)   // 点一下 "-"
  // ……像前面那样打印 backend.log()
}
```

日志里现在是四棵树，最后一棵读 `count = 1`。一次 delivery 就是循环的一圈：tag 变成它的消息，消息变成下一个 model，model 变成下一棵树，后端拿到旧树和新树。

## 应用循环

### 形状

一个 EmoUI 应用是三个函数加一个后端：

```emo
def update(msg Msg, m Model) Model { ... }
def view(reg ui.Registry, m Model) ui.Node { ... }
def main() {
  ui.run(view, update, Model.new(...), backend)
}
```

`view` 和 `update` 以 `Block` 值进入循环，model 以 `Any` 进入——循环无法叫出你的类型，类型化在你自己的签名上恢复。裸 def 名在 Emo 里就是值，所以 `view`、`update` 可以直接传。

### 消息与注册表

`Registry` 是把你的类型化消息换成后端所递整数的 tag 的对象。它属于一个正在运行的循环；循环把它交给 `view`，你自己永远不去构造它。

- `reg.on(msg)` 注册一条消息值并回答它的 tag。实例相等是结构相等，同一消息注册两次回答同一 tag——这正是按钮跨渲染需要的稳定性。
- `reg.on_input(name, make)` 在你起的名字下注册一个文本字段的**工厂**，回答一个稳定 tag。工厂是一个 `->` 闭包，拿 delivery 的 `(text String, key Int64)`，回答一条消息。
- `reg.on_pointer(name, make)` 以同样方式注册画布的指针工厂；闭包拿一个 `ui.PointerEvent`。

循环强制三条规则，每条都在缝上拒绝而不是丢掉事件：

1. **tag 取在树构建之前的独立语句里。** `on` 是副作用；独立语句让注册顺序——也就是 tag 号——在调用点可见。
2. **带值的消息不能 `on`。** 每值一条消息会在每次渲染分配一个新 tag。带值消息是工厂的事（`on_input`），tag 去重的依据是名字而不是值。空名字被拒绝。
3. **一次 delivery 恰好带一个载荷。** 点击是 `("", 0)`；打字以文本走 `(text, 0)`；工具包没消费掉的键以 `("", key)` 走。text 和 key 永不同时出现；点击 tag 上的载荷被拒绝；字段 tag 上的空 delivery 也被拒绝。

### 消息：struct 还是 enum

真实应用里两种写法都有，选择被一个事实决定：`is()` 对 enum 成员会抛。

- **只有点击**——`enum Msg` 加类型化的 `update(msg Msg, m Model)` 最好读（`case msg { Msg.inc then { ... } }`）。计算器应用就是这么写的。
- **循环里有文本字段**——字段的工厂返回它构建的东西，`update` 只能拿 `msg Any`，于是每条消息都得是 struct、用 `msg.is(...)` 判别。收敛语料就是这么写的，文件头记录了原因。

### 四个入口

```emo
ui.run(view, update, model, backend)
ui.run_subs(view, update, subs, model, backend, clock)
ui.run_raw(view, update, model, backend)
ui.run_subs_raw(view, update, subs, model, backend, clock)
```

`run_subs` 多一个 `subs(reg, model)` 函数和一个 effects 时钟——见 [Effects：定时器、帧、流与窗口尺寸](#effects定时器帧流与窗口尺寸)。`run_raw` 是没有注册表的同一循环：后端的 tag **就是**消息，原样递给 `update(tag Int64, m Model)`。它的存在理由是那些消息本来就是整数的应用——文本编辑器的按键——而且它断然拒绝载荷，因为载荷没有可以是自己的整数：

```emo
struct Model {
  def init(count Int64) {
    self.count = count
  }

  def count() Int64 {
    return self.count
  }
}

def update(tag Int64, m Model) Model {
  if tag == ui.key_enter() {
    return Model.new(count: m.count() * 10)
  }
  return Model.new(count: m.count() + 1)
}

def view(reg ui.Registry, m Model) ui.Node {
  return ui.text("count ${m.count()}", ui.style())
}

def main() {
  const be = ui.debug.Debug.new()
  ui.run_raw(view, update, Model.new(0), be)
  be.deliver(0)                 // tag 就是消息：count = 1
  be.deliver_text(0, "typed")   // 以 E3010 退出：raw 循环拒绝载荷
}

main()
```

## 节点树

### 原语

容器拿 `Array[ui.Node]`；叶子拿自己的属性。每个构造器的最后一个参数都是 `ui.Style`。

| 节点 | 构造器 | 是什么 |
|---|---|---|
| `Column` | `ui.column(children, style)` | 从上到下堆叠子节点 |
| `Row` | `ui.row(children, style)` | 从左到右排布子节点 |
| `Overlay` | `ui.overlay(children, style)` | 子节点在同一帧里按绘制顺序叠放；最后一个在最上 |
| `Split` | `ui.split(first, second, ratio, axis, event, style)` | 一个轴上的两个子节点，按 `ratio`（0..1）分割；指针拖分隔条改比例，送到 `event` |
| `Scroll` | `ui.scroll(children, style)` | 视口；内容裁剪在帧内 |
| | `ui.scrolled(children, dx, dy, style)` | 内容停在 model 的偏移上的视口 |
| | `ui.scrolled_event(children, dx, dy, event, style)` | 还接滚轮的视口，滚轮送到 `event` |
| `Text` | `ui.text(body, style)` | 一段文本 |
| | `ui.paragraph(body, style)` | 会在词间换行的文本 |
| | `ui.marked_text(body, start, len, style)` | 带字节区间的文本，后端可以把它画在正文后面（选区） |
| `Button` | `ui.button(label, event, style)` | 携带事件 tag，永远不是闭包 |
| `TextInput` | `ui.text_input(value, event, style)` | 可编辑字段；`event` 是打字和按键到达的 tag，`-1` 表示只读 |
| | `ui.focused_input(value, event, caret, style)` | 应用要求它握住键盘的字段；`caret` 是字节偏移，`-1` 表示不碰组件自己的光标 |
| `Image` | `ui.image(src, style)` | `src` 用宿主自己的拼法（路径、URL） |
| `Spacer` | `ui.spacer(style)` | 空盒子——做间隙、填充做分隔线、做把兄弟推开的生长件 |
| `Canvas` | `ui.canvas(ops, event, style)` | 一幅画，见 [指针、画布与滚动视口](#指针画布与滚动视口) |

`-1` 约定是核心的「无事件」标记：tag 为 `-1` 的 `TextInput` 只读，`-1` 的 `Canvas` 不接指针，`-1` 的 `Split` 分隔条固定。Emo 把这个数拼成 `0 - 1`。

### 子节点是参数，从来不是块

子节点列表是显式的 `Array[ui.Node]`。尾随块是给回调和迭代用的，产出值就必须 `return` 它；没有任何构造会把块的语句收集成子节点。走到一半才知道内容的列表，用语言的 `ArrayBuilder` 来建：

```emo
def inbox(users Array[User]) ui.Node {
  const rows = ArrayBuilder.new()
  for var i = 0; i < users.length(); i = i + 1 {
    rows.push(card(users[i]))
  }
  return ui.column([
    ui.text("Inbox", ui.style()),
    ui.column(rows.to_array(), ui.style().with_padding(12.0))
  ], ui.style())
}
```

### 组件就是普通 def

组件是一个回答 `ui.Node` 的 def——大写类型永远不被调用，`.new` 从不出现在树里：

```emo
def card(user User) ui.Node {
  return ui.row([
    ui.image(user.avatar(), ui.style().with_width(32.0).with_height(32.0)),
    ui.column([
      ui.text(user.name(), ui.style()),
      ui.text(user.title(), ui.style().with_role(ui.Role.muted))
    ], ui.style().with_gap(2.0))
  ], ui.style().with_gap(12.0).with_align(ui.Align.center))
}
```

### key：跨渲染的身份

树在每次事件上重建，保留组件的后端（AppKit、GTK、帧缓冲的窗口）得知道每个新节点接续哪个旧节点。身份是**位置与类别**：不带 key 的子节点接续旧列表里同位置的非键兄弟——两者同 struct 时才成立。`ui.keyed(key, node)` 覆盖位置，于是移动、到达、离开的一行保住自己的组件——列表保住滚动位置，字段保住焦点：

```emo
rows.push(ui.keyed("item-${i}", ui.row([ ... ], ui.style())))
```

同一节点下两个子节点共用一个 key 会抛；对核心不认识的 struct `keyed` 也会抛——一个不会存在的 key 不会被静默交回。规则在框架的 golden 里钉成文本；见[调和：保留 UI 如何保住组件](#调和保留-ui-如何保住组件)。

## 布局：样式词汇

`ui.style()` 回答一个每个槽都未设的样式，每个 `with_*` 拷贝设一个槽、保留其余。样式不可变，所以助手随便共享：

```emo
def title() ui.Style {
  return ui.style().with_size(18.0).with_weight(ui.Weight.bold)
}
```

### 可移植的布局事实

- `with_padding(p)`——四边统一留白；`with_insets(ui.insets(top, right, bottom, left))` 逐边说，**取代**统一 padding——两者永不混用。
- `with_gap(g)`——容器子节点之间的间隔。
- `with_align(a)`——子节点在容器交叉轴上的位置：`Align.start`、`Align.center`、`Align.end`、`Align.stretch`。
- `with_grow(true)`——子节点拿走容器主轴上的剩余空间。`grow` 是剩余的**份额**，不是等大最终尺寸的承诺。
- `with_width(w)`、`with_height(h)`——固定长度。不给时宽度随内容，叶子的高度是自己的。未设是显式的：槽是 `(R, Float64)`，`(R.error, 0.0)` 是「平台决定」，debug form 把它打成 `auto`。
- `with_min_width(w)` / `with_max_width(w)` 与高度一对，给盒子量出的东西封顶托底。交叉的一对在拷贝处抛出，把两个数都报出来。
- `with_aspect(r)` 推导样式没固定的那根轴；`r <= 0` 抛出。
- `with_clip(true)` 是容器的溢出规则：画得动的地方才画子节点。
- `with_text_align(a)`——一段文本在自己盒子里的坐法（`TextAlign.start/center/end`）；容器的 `align` 仍负责放盒子本身。

长度是**后端的逻辑单位**：macOS 上是 point，web 上是 CSS 像素，帧缓冲上是像素。数字可移植；对它的逐像素解读不可移植。

TUI 数过格子、终端教会了盒模型；那个后端已经退役，今天扛这条走的是 EmoOS 帧缓冲。

## 绘制：look、文本与主题

### look

盒子被画成什么样，装在样式里的一个 `Look` 值上：

- `with_color(packed)`——墨色（文本与描边）；`with_fill(packed)`——盒子身后的地。
- 颜色是一个打包的 RGBA 字，`0xAARRGGBB`：`0xFF3366CC` 是不透明的 `(0x33, 0x66, 0xCC)`。用 `ui.scene.rgb(r, g, b)` / `ui.scene.rgba(r, g, b, a)` 从分量造。
- `with_font(family)`——工具包解析的族名；核心里没有字体文件。
- `with_size(px)`、`with_weight(ui.Weight.regular|bold)`、`with_italic(on)`。
- `with_border(px)` 与 `with_border_color(packed)`；`with_radius(r)` 圆角；`with_opacity(a)` 淡出；`with_visible(false)` 跳过。
- `with_gradient(ui.linear(from, to, ui.GradientAxis.horizontal|vertical))`——两段渐变，设了就**取代**平填充。
- `with_shadow(ui.shadow(color, radius, dx, dy))`——帧后的模糊；偏移可指任意方向，负半径抛出。
- `with_float(x, y)`——overlay 共享帧唯一表达不了的位置：父帧里的一点，给 tooltip 和角标。

每个后端画它的平台认的那部分——web 后端把所有字段映射成 CSS，原生后端经工具包的动词带过去，帧缓冲画渐变、阴影和裁剪。样式什么都没设的叶子写出它一直写的字节。

`ui.text_width(body, size)` 按「每码点 `0.6 × size`」量一段文本——这是自declare的估计值，`size` 过的标签因此能可测量地撑宽盒子；后端真实的字体度量由它自行收紧。

### 换行

`ui.text` 把正文排在一行上（`Wrap.no_wrap`）。`ui.paragraph` 是唯一在词间换行的构造器（`Wrap.words`）；`with_wrap(ui.Wrap.ellipsis)` 把一段文本截出省略号。

### 主题

主题是一次说清的调色板：五个角色，每个是一个 `Look`。

```emo
const theme = ui.theme_light()   // 或 ui.theme_dark()
```

用 `with_role(ui.Role.ink|fill|muted|accent|danger)` 给样式标角色，在构建时解析整棵树：

```emo
def view(reg ui.Registry, m Model) ui.Node {
  const tree = ui.column([
    ui.text("Themed", ui.style().with_role(ui.Role.ink).with_size(18.0)),
    ui.button("toggle theme", flip,
      ui.style().with_role(ui.Role.accent).with_radius(6.0))
  ], ui.style().with_role(ui.Role.fill).with_padding(16.0))
  return ui.with_theme(theme_of(m.dark()), tree)
}
```

角色的颜色和地取代样式的；节点自己的字型、边框、圆角和其他都留着，角色解析后清除，走第二遍结果不变。没有级联、没有选择器、没有环境主题——读者看到的树就是后端画的树。用 `ui.theme_ink(packed)` / `ui.theme_fill(packed)` 和 `Theme.with_*` 拷贝自建调色板。

## 文本输入、按键与焦点

可编辑字段的 tag 来自 `on_input`，工具包不消费的一切都在这个 tag 上到达：打字走文本，按键走 key。工厂用「key 为零」区分两者：

```emo
const draft = reg.on_input("draft", -> (t String, k Int64) {
  if k == ui.key_enter() {
    return Submit.new()
  }
  if k == ui.key_escape() {
    return Cancel.new()
  }
  return Typed.new(text: t)
})
```

按键词汇表是核心的契约——每个后端上都是同一批数。可打印键是它自己的字节，Ctrl 组合键是 ASCII 码（`Ctrl+Q` 是 `ui.key_quit()`）；所有没有字节的键都在 255 之上：`ui.key_enter()`、`key_backspace()`、`key_tab()`、`key_shift_tab()`、`key_escape()`、`key_delete()`、方向键 `key_left()` …… `key_down()`、`key_home()`、`key_end()`、`key_page_up()`、`key_page_down()`、`key_insert()`、`key_f1()` …… `key_f12()`，以及选区延伸用的 `key_shift_*()` 移动键。

工具包消费掉的，应用永远看不见：编辑键留在原生里，握有组件的后端跨渲染保住人的击键——下一次渲染的值只在和 model 的值不同处写回，程序化写入永远不会被读成打字。聚焦字段上的 Enter 在所有后端上转发；Escape 在 GTK 上转发。

焦点是应用状态。model 说出聚焦的字段，`ui.focused_input` 标记它，顺序是应用自己的列表：

```emo
if msg.is(Tab) {
  return Model.new(focused: ui.next_focus(["name", "email"], m.focused()))
}
```

`ui.prev_focus` 反着走（后端为 Shift-Tab 交来的键是 `key_shift_tab`）。`ui.next_focus` 和 `prev_focus` 会回绕，陈旧的名字从第一个（或最后一个）条目重新开始——键盘不会被困死。`ui.text_width` 让字段的盒子随字型变宽，应用有主见时 `focused_input` 的 `caret` 把光标放到字节偏移上。

## 指针、画布与滚动视口

`Canvas` 节点携带一幅画而不是子节点：画在节点帧上的 `Array[ui.scene.Op]`。场景是**数据**，不是绘制回调——值可以被 diff、缓存、逐字节钉住，这正是闭包跨不了 FFI 的地方：

```emo
const ops = [
  ui.scene.rect(0.0, 0.0, 200.0, 80.0, ui.scene.rgb(246, 247, 249)),
  ui.scene.line(0.0, 40.0, 200.0, 40.0, 1.0, ui.scene.rgb(200, 200, 200)),
  ui.scene.rounded_rect(4.0, 4.0, 30.0, 20.0, ui.scene.rgb(51, 102, 204), 4.0),
  ui.scene.dashed_line(0.0, 60.0, 200.0, 60.0, 1.0, ui.scene.rgb(120, 123, 134),
    ui.scene.Dash.dotted),
  ui.scene.text(100.0, 40.0, "mid", 12.0, ui.scene.Anchor.middle,
    ui.scene.Weight.regular, ui.scene.rgb(20, 30, 40)),
  ui.scene.picture(8.0, 8.0, 32.0, 32.0, "logo.svg")
]
return ui.canvas(ops, chart, ui.style().with_height(80.0))
```

坐标是画布本地的——节点左上角是原点，单位是后端的。词汇刻意小：填充的 `rect`/`rounded_rect`，描边的 `line`/`dashed_line`（`Dash.solid`、`.dotted`、`.dashed`），笔尖处的 `text`，缩放适配的 `picture`。带 picture 的场景到处都渲染；画不了它的画笔就什么都不画。

画布的 `event` 是一个**指针** tag，来自 `reg.on_pointer`。工厂闭包拿一个 `ui.PointerEvent`——种类、画布本地的点、拖动或滚轮的增量、修饰位：

```emo
const chart = reg.on_pointer("chart", -> (e ui.PointerEvent) {
  return Drag.new(event: e)
})
```

种类：`ui.pointer_move()`、`pointer_down()`、`pointer_up()`、`pointer_wheel()`、`pointer_enter()`、`pointer_leave()`。修饰位按位或：`mod_shift()`、`mod_ctrl()`、`mod_alt()`、`mod_meta()`——用 `e.mods() & ui.mod_shift() != 0` 测试。

滚动视口补全整幅图。`ui.scrolled(children, dx, dy, style)` 把内容放在 model 的偏移上并裁剪；`ui.scrolled_event` 再指一个指针 tag，视口上的滚轮落在它身上。用 `ui.scroll_by(offset, dx, dy)` 移偏移，用 `ui.scroll_clamp(offset, max_x, max_y)` 钉边界——两者都拿节点携带的 `(R, (Float64, Float64))` 也回答它，算术从不开造值。

## Effects：定时器、帧、流与窗口尺寸

纯循环起不了任何事。订阅是一个值——种类、tag 和周期——`run_subs` 在每次渲染后把 model 当前的集合交给时钟。集合**整组替换**，model 不再提的订阅就停：

```emo
def subs(reg ui.Registry, m Model) Array[ui.Sub] {
  const out = ArrayBuilder.new()
  out.push(ui.every(reg.on(Tick.new()), 500))   // 每 500 ms 送达的 tag
  if m.loading {
    out.push(ui.after(reg.on(Timeout.new()), 3000))
  }
  return out.to_array()
}
```

构造器：`ui.every(tag, ms)`——循环定时器；`ui.after(tag, ms)`——一次性；`ui.on_frame(tag)`——后端画的每帧；`ui.on_resize(tag)`——窗口尺寸或缩放变了；`ui.on_channel(tag)`——宿主自源的实时馈送；`ui.on_stream(tag, url)`——宿主读的 WebSocket，model 提名时开、model 撒手时关。

tag 经点击用的同一个 sink 送达，所以 `update` 不变。时钟是后端的：macOS 和 GTK 后端各给出 `clock()`（`NSTimer`、`g_timeout` 源），web 后端是 `ui_web.effects(backend)`，测试用 `ui.ManualEffects`——它的 `fire(tag)` 和 `tags()` 不用墙钟就能驱动语料。

窗口的事实也是值：`ui.Window`（宽、高、缩放），后端经 `Screen` 接口回答。应用握着具体后端，`on_resize` 消息来了直接从它那里读新帧：

```emo
const w = backend.window()   // Debug 回答它的 ManualScreen：800 × 600
```

`ui.debug.Debug` 回答一个固定的 `ManualScreen`，`resize(w, h, scale)` 亲手重设——语料不必有工具包就能回流。

## 控件词汇

屏幕由什么控件组成，`ui.widgets` 里的组合函数已给出答案——每个都是原语之上的纯 `(state) -> Node`，没有任何后端为新节点改过一行，每个控件同时在所有后端上跑：

| 控件 | 调用 | 说明 |
|---|---|---|
| checkbox | `ui.widgets.checkbox(checked, tag, label, style)` | 勾选与取消用同一个 tag；model 翻转标志 |
| tab | `ui.widgets.tab(label, tag, selected, style)` | 选中页画成实心 |
| tabs | `ui.widgets.tabs(labels, selected, style)` | 一排 tab；**tag 就是下标 0..n-1**，所以先注册 tab 消息、按 tab 顺序 |
| slider | `ui.widgets.slider(value, tag, style)` | `value` 0..100；tag 是指针 tag（`on_pointer`） |
| separator | `ui.widgets.separator(style)` / `vseparator(style)` | 一像素分隔线 |
| dropdown | `ui.widgets.dropdown(label, open, items, tag, style)` | `open` 是 model 的标志；每项带自己的 tag |
| menu | `ui.widgets.menu(items, style)` | 节点的有框列 |
| tooltip | `ui.widgets.tooltip(target, text, style)` | overlay 里悬在目标上的填充标签 |
| table | `ui.widgets.table(header, rows, style)` | 加粗划线的表头和生长单元格；只把视内的行交给它就是虚拟化 |
| dialog | `ui.widgets.dialog(title, body, buttons, style)` | overlay 里的暗幕加面板；开合标志是 model 的 |

控件拿裸整数 tag，所以在两种循环里都能用——用 `reg.on` 注册真消息再传那些 tag，或在 raw 循环里自管编号。控件需要值就从 model 读，和别处一样；这套词汇不加 sink、不加载荷。

## 调和：保留 UI 如何保住组件

`ui.diff(old, next)` 是所有保留后端都跑的匹配：把后端上次见到的树和下一棵对齐，每个槽回答一个 `Patch`。规则：

- **身份是位置与类别。** 子节点接续旧列表中同位置的非键兄弟——同 struct 时成立；struct 变了的槽被替换，替换槽之下的一切都是新的。
- **key 覆盖位置。** `ui.keyed` 的子节点按 key 认领旧节点，无论它挪到哪里；非键兄弟不受键兄弟来去的影响。
- **同节点两个子节点共用 key 会抛。** `ui.diff` 报出 key，不猜。
- 保留容器不再点名的子节点按旧下标逆序移除（`ui.gone(p)` 报出它们），每个下标始终还是它当初那个子节点。

你通常只通过拒绝和 `keyed` 遇见 diff。但它是公开表面，`ui.debug.diff_text(patch)` 把一个 diff 渲染成文本——框架 golden 钉的就是这个形式：

```emo
const patch = ui.diff(old_tree, new_tree)
println(ui.debug.diff_text(patch))
```

## 后端：从无头到浏览器

一份应用，每个表面一个入口模块。可移植代码住在自己的应用包里（`view`、`update`、`subs`、model）；每个入口只有几行，点的只是后端的名。

### 无头 `debug` 后端

`emo/ui` 的一个模块，依赖都不用加。`ui.debug.Debug.new()` 构造；`deliver(tag)` / `deliver_text(tag, text)` / `deliver_key(tag, key)` / `point(tag, kind, x, y, dx, dy, mods)` 手动喂事件；`log()` 回答到目前为止渲染的每棵树；`render(node)` 和 `diff_text(patch)` 是两种文本形式；`resize(w, h, scale)` 设无头窗口。在解释器和每个宿主 target 上跑，逐字节一致。

### macOS（`emo/ui_macos`）

```emo
import "emo/ui"
import "emo/ui_macos"

def main() {
  ui.run(view, update, initial(),
    ui_macos.backend("Hello", 320.0, 480.0, ""))
}
```

```console
$ emo build main.emo --target c -o app && ./app
```

后端构造器拿窗口标题、帧，和一条自动测试脚本——真应用传 `""`；脚本是门的逗号分隔 tag 列表，让窗口没人守键盘也能被驱动。`ui_macos.clock()` 是 effects 时钟。包声明 `c` target 和 `AppKit`/`QuartzCore` 框架；在 Darwin 上构建。

### GTK 4（`emo/ui_gtk`）

同样的形状——`ui_gtk.backend(title, width, height, script)`、`ui_gtk.clock()`——整段打包故事就是 `pkg_config = ["gtk4"]`。GTK 4 应答的地方原生构建；仓库的门在其他情况下把同一份生成的 C 放进 `emo-ui-gtk-build` 容器（GTK 4 加 Xvfb）编译运行——macOS 宿主就是这样检查它的。

### web（`emo/ui_web`）

wasm 路径就是浏览器路径。后端把树画到 wasm 宿主的 `canvas` 门上——每帧整幅重画，不留组件——事件经模块的 `deliver`/`pointer` 导出再进来：

```emo
import "emo/ui"
import "emo/ui_web"

def main() {
  const backend = ui_web.backend(360.0, 480.0)
  ui.run_subs(view, update, subs, initial(), backend, ui_web.effects(backend))
}
```

```console
$ emo build main.emo --target wasm -o app.wasm
$ cp app.wasm <repo>/devtools/browser-host/
$ cd <repo>/devtools/browser-host && python3 -m http.server 8090
$ open "http://127.0.0.1:8090/index.html?wasm=app.wasm"
```

浏览器宿主需要 WasmGC（Chrome/Edge、Firefox 119+、Safari 18.2+）。在 Node 下，`node projects/emo-ui/wasm-runner.mjs app.wasm` 在编译器自带的宿主上跑同一个工件。`backend.set_ground(color)` 画页面之地；后端的步进门（`deliver`、`deliver_text`、`deliver_key`、`point`）和 debug 的一样把它无头驱动。

### 帧缓冲（`emo/ui_fb`）

像素表面，在 `projects/emo-desktop`——EmoOS 桌面跑的后端。一个像素是一个 `0x00RRGGBB` 字；`Surface` 是宿主实现的接口（宿主版是 `emo/ui_fb_canvas.canvas(w, h)`，一个可以取摘要的 `Bytes`），`Input` 喂事件（`ui_fb.script(tags)` 是脚本版），`raster.Strike` 是字型（`ui_fb.raster.strike(ui_fb.raster.inter(), 16)`——Inter，界面体；`mono()` 是等宽体）：

```emo
import "emo/ui"
import "emo/ui_fb"
import "emo/ui_fb_canvas"

def main() {
  const surface = ui_fb_canvas.canvas(240, 120)
  ui.run(view, update, initial(),
    ui_fb.backend(surface, ui_fb.script([0, 0, 1]), strike()))
}
```

解释器上直接跑；构建覆盖 `c`、`wasm`、`riscv64`；金属上由引导镜像在授予的帧缓冲上实现 `Surface`，同一个循环驱动桌面的窗口。`ui_fb_frame.digest(surface)` 把一帧钉成一个整数——帧缓冲的 golden 是摘要，不是字节。

### 一份应用、多个入口的形状

`projects/emo-ui/apps/calculator` 是做好的范本：应用包（`emo/ui_calculator`）携带 `view`、`update` 和 model；`debug/`、`fb/`、`gtk/`、`macos/` 各入口都是独立的包，其 `main.emo` 只有后端构造器调用。入口唯一的另一桩事是平台定尺寸——计算器的 macOS 入口包一层 `view_at(reg, m, mount.unit())`，让键盘按窗口单位量尺寸。加一个表面，就加一个入口，从不加分支。

> EmoUI 曾带过的三个表面已经退役：TUI 与 SSR 后端被移除（2026-12-10），`browser` target 及其 DOM 后端被移除（2026-12-26），让位给上面的 wasm 路径。更早写的页面——`docs/emo-ui.md` 的部分段落包括在内——仍在描述它们；本指南和 `projects/emo-ui/docs/` 给出的是现行集合。

## 测试一个界面

框架自己的纪律，拿来即用：

1. **debug golden。** 无头跑应用，用 `deliver*` 走一遍脚本，打印 `backend.log()`，把字节钉成 `expected.txt`。循环自己的语料在 `update` 里打印每次状态迁移，一条轨迹同时覆盖行为和渲染。跨 target 比对：构建 `c` 和 `wasm` 各跑一遍——字节必须一致。
2. **拒绝路径。** 核心强制的每条契约都会抛；照 `projects/emo-ui/golden/*.emo` 的样子把退出码和消息钉住。
3. **手动时钟与屏幕。** `ui.ManualEffects.fire(tag)` 不用墙钟走定时器的 tag，`tags()` 钉住活跃集合；`Debug.resize(w, h, scale)` 不用工具包回流屏幕。没有哪个测试睡觉。
4. **收敛语料。** 一份应用模块、每后端一个入口、一份 `expected.txt`——`emo/ui_corpus` 和 `emo/ui_calculator` 制度化的形状。加后端或加平台时，语料告诉你应用本身没有变。

## 完整示例

三个完整程序，由简到繁。每个都用[搭建工程](#搭建工程)里的脚手架无头运行；清单是整个文件。

### 待办清单——字段、列表、key

往字段里打字，Enter 提交，行上的按钮删除该行。字段的工厂把 Enter 变成提交消息；行带 key，删一行时其他行的组件不动：

```emo
import "emo/ui"

struct Add {
  def init() {
  }
}

struct Typed {
  def init(text String) {
    self.text = text
  }

  def text() String {
    return self.text
  }
}

struct Removed {
  def init(index Int64) {
    self.index = index
  }

  def index() Int64 {
    return self.index
  }
}

struct Model {
  def init(draft String, items Array[String]) {
    self.draft = draft
    self.items = items
  }

  def draft() String {
    return self.draft
  }

  def items() Array[String] {
    return self.items
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Add) {
    if m.draft() == "" {
      return m
    }
    return Model.new(draft: "", items: m.items().append(m.draft()))
  }
  if msg.is(Typed) {
    return Model.new(draft: msg.text(), items: m.items())
  }
  if msg.is(Removed) {
    const left = ArrayBuilder.new()
    for var i = 0; i < m.items().length(); i = i + 1 {
      if i != msg.index() {
        left.push(m.items()[i])
      }
    }
    return Model.new(draft: m.draft(), items: left.to_array())
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  const add = reg.on(Add.new())
  const draft = reg.on_input("draft", -> (t String, k Int64) {
    if k == ui.key_enter() {
      return Add.new()
    }
    return Typed.new(text: t)
  })
  const rows = ArrayBuilder.new()
  for var i = 0; i < m.items().length(); i = i + 1 {
    rows.push(ui.keyed("item-${i}", ui.row([
      ui.text(m.items()[i], ui.style().with_grow(true)),
      ui.button("done", reg.on(Removed.new(index: i)), ui.style())
    ], ui.style().with_gap(8.0))))
  }
  return ui.column([
    ui.text("Todo", ui.style().with_size(20.0).with_weight(ui.Weight.bold)),
    ui.row([
      ui.text_input(m.draft(), draft, ui.style().with_grow(true)),
      ui.button("add", add, ui.style())
    ], ui.style().with_gap(8.0)),
    ui.column(rows.to_array(), ui.style().with_gap(4.0))
  ], ui.style().with_padding(24.0).with_gap(12.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(draft: "", items: ["write the guide"]),
    backend)
  backend.deliver_text(1, "second item")   // tag 1 是草稿字段
  backend.deliver_key(1, ui.key_enter())   // Enter 提交
  backend.deliver(2)                       // 第一行的 "done"
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

两课都在 tag 上。tag 0 是 `add`（先注册），tag 1 是字段——所以脚本把文本递给 `1`；把文本递给 `0` 正是核心抛出的拒绝（「carries a payload, and no field registered it」）。每行的 `Removed.new(index: i)` 是一条自己的消息，每行的按钮带自己的 tag——`Removed` 实例按结构比较，注册表给每个下标保住一个 tag。

### 设置面板——主题、布局容器、焦点顺序

Insets、split、overlay、滚动视口，以及用 Tab 移动的焦点：

```emo
import "emo/ui"

struct Model {
  def init(focused String) {
    self.focused = focused
  }

  def focused() String {
    return self.focused
  }
}

struct Tab {
  def init() {
  }
}

struct Typed {
  def init(text String) {
    self.text = text
  }

  def text() String {
    return self.text
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Tab) {
    return Model.new(focused: ui.next_focus(["name", "email"], m.focused()))
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  const tab = reg.on(Tab.new())
  const name_field = reg.on_input("name", -> (t String, k Int64) {
    return Typed.new(text: t)
  })
  const email_field = reg.on_input("email", -> (t String, k Int64) {
    return Typed.new(text: t)
  })
  var name_input = ui.text_input("Ada", name_field, ui.style().with_grow(true))
  var email_input = ui.text_input("", email_field, ui.style().with_grow(true))
  if m.focused() == "name" {
    name_input = ui.focused_input("Ada", name_field, 0 - 1,
      ui.style().with_grow(true))
  }
  if m.focused() == "email" {
    email_input = ui.focused_input("", email_field, 0 - 1,
      ui.style().with_grow(true))
  }
  return ui.with_theme(ui.theme_light(), ui.column([
    ui.text("Settings", ui.style().with_role(ui.Role.ink).with_size(18.0)
      .with_weight(ui.Weight.bold)),
    ui.row([
      ui.text("Name", ui.style().with_width(64.0)),
      name_input
    ], ui.style().with_gap(8.0).with_align(ui.Align.center)),
    ui.row([
      ui.text("Email", ui.style().with_width(64.0)),
      email_input
    ], ui.style().with_gap(8.0).with_align(ui.Align.center)),
    ui.split(
      ui.text("general", ui.style()),
      ui.text("advanced", ui.style()),
      0.5, ui.SplitAxis.horizontal, 0 - 1, ui.style()),
    ui.overlay([
      ui.text("underneath", ui.style()),
      ui.text("on top", ui.style().with_fill(0xFFFFFFC0))
    ], ui.style()),
    ui.scrolled([
      ui.text("row one", ui.style()),
      ui.text("row two", ui.style())
    ], 0.0, 12.0, ui.style().with_height(40.0)),
    ui.button("next field (Tab)", tab, ui.style())
  ], ui.style().with_padding(16.0).with_gap(10.0).with_role(ui.Role.fill)
    .with_insets(ui.insets(16.0, 20.0, 16.0, 20.0))))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(focused: "name"), backend)
  backend.deliver(0)          // Tab 按钮：焦点移到 "email"
  println(backend.log()[1])
}

main()
```

debug form 显示每个决定做了什么：列打出 `insets=16.0,20.0,16.0,20.0`（insets 取代了 padding），点击后 email 行的输入框打出 `#2 focus`（tag：tab 0、name 1、email 2），overlay 的第二个子节点在第一个之后画——半透明填充的 `on top` 坐在 `underneath` 上面。

### 实时图表——画布、指针、定时器

一块屏幕装下整个交互表面：一根由 500 ms 订阅驱动的柱，一条跟着指针走的十字线，画布下面读出数值。`ManualEffects` 替代时钟，脚本到处能跑：

```emo
import "emo/ui"

struct Tick {
  def init() {
  }
}

struct Drag {
  def init(event ui.PointerEvent) {
    self.event = event
  }

  def event() ui.PointerEvent {
    return self.event
  }
}

struct Model {
  def init(level Float64, crosshair Float64) {
    self.level = level
    self.crosshair = crosshair
  }

  def level() Float64 {
    return self.level
  }

  def crosshair() Float64 {
    return self.crosshair
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Tick) {
    return Model.new(level: m.level() + 1.0, crosshair: m.crosshair())
  }
  if msg.is(Drag) {
    return Model.new(level: m.level(), crosshair: msg.event().x())
  }
  return m
}

def subs(reg ui.Registry, m Model) Array[ui.Sub] {
  return [ui.every(reg.on(Tick.new()), 500)]
}

def view(reg ui.Registry, m Model) ui.Node {
  const tick = reg.on(Tick.new())          // tag 0——订阅的也是它
  const chart = reg.on_pointer("chart", -> (e ui.PointerEvent) {
    return Drag.new(event: e)              // tag 1
  })
  const ops = ArrayBuilder.new()
  ops.push(ui.scene.rect(0.0, 0.0, 200.0, 80.0, ui.scene.rgb(246, 247, 249)))
  ops.push(ui.scene.line(0.0, 40.0, 200.0, 40.0, 1.0,
    ui.scene.rgb(200, 200, 200)))
  ops.push(ui.scene.rect(m.level(), 30.0, 8.0, 20.0,
    ui.scene.rgb(51, 102, 204)))
  ops.push(ui.scene.line(m.crosshair(), 0.0, m.crosshair(), 80.0, 1.0,
    ui.scene.rgb(204, 51, 51)))
  ops.push(ui.scene.text(m.crosshair() + 4.0, 12.0, "${m.crosshair()}", 10.0,
    ui.scene.Anchor.start, ui.scene.Weight.regular,
    ui.scene.rgb(204, 51, 51)))
  return ui.column([
    ui.canvas(ops.to_array(), chart, ui.style().with_height(80.0)),
    ui.text("level = ${m.level()}", ui.style())
  ], ui.style().with_padding(16.0).with_gap(8.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  const clock = ui.ManualEffects.new()
  ui.run_subs(view, update, subs, Model.new(level: 0.0, crosshair: 100.0),
    backend, clock)
  backend.point(1, ui.pointer_move(), 64.0, 20.0, 0.0, 0.0, 0)
  clock.fire(0)
  clock.fire(0)
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

每帧的画布打出五个 op；指针步进之后十字线 `Line` 立在 `64.0`，每次 `clock.fire(0)` 推进柱子和读数（`level = 1.0`，然后 `2.0`）。到了 web 上，同一个应用对着 `ui_web.effects(backend)` 和浏览器真定时器跑；在 macOS 和 GTK 上是 `ui_macos.clock()` / `ui_gtk.clock()`。

## 预期失败与抛出

核心在缝上拒绝，不丢事件、不瞎猜。消息报出 tag 和错处；每一条都被 `projects/emo-ui/golden/` 里的探针钉住。

| 你写的 | 你得到的 |
|---|---|
| 文本递到点击 tag 上 | E3010 —— "carries a payload, and no field registered it" |
| 键递到点击 tag 上 | E3010 —— 一次 delivery 只带一个载荷 |
| 一次 delivery 同时带文本和键 | E3010 —— "carries text and a key" |
| 字段 tag 上的空 delivery | E3010 —— "carries nothing" |
| 经点击 tag 的分发走指针 | E3010 —— 画布的指针 tag 不是 delivery |
| 画布指针 tag 上递一次点击 | E3010 —— delivery 不是指针 |
| 载荷走 `run_raw` | E3010 —— raw 循环的消息就是 tag 本身 |
| `run_raw` 驱动画布 | E3010 —— 指针带坐标；换 tagged 循环 |
| 同一节点两个子节点共用 key | E3010 —— `ui.diff` 报出重复的 key |
| 对核心不认识的 struct `keyed` | E3010 —— 不会存在的 key 被拒绝 |
| `with_min_width` 高过 `max_width`（或高度对交叉） | E3010 —— 消息把两个数都报出来 |
| 负的 insets 边 | E3010 —— 在 `ui.insets` 工厂处 |
| 负的阴影半径 | E3010 —— 偏移可指任意方向，模糊不可以 |
| `with_aspect(0.0)` 或更低 | E3010 —— 比例必须大于零 |
| `reg.on_input("")` / `reg.on_pointer("")` | E3010 —— 空名字命不了字段或画布 |
| `emo run` 跑带 FFI 的包（`ui_macos`、`ui_gtk`） | E3009 —— 改用 `emo build --target c` |

一个要绕着设计的打印事实：golden 要钉的文本只内插 `String`、`Int64`、`Bool`、`Float64`——enum 成员或元组在每个 target 上打出的字节不同，所以 debug form 把 enum 拆成名字，从不内插。

## 现状边界

直说，来自框架自己的缺项评估（[`docs/emo-ui-missing.md`](../emo-ui-missing.md)）：

- 处理器里的异常会终结应用；循环里没有 catch，双事件循环问题（Emo 调度器与工具包循环并存）仍未决。
- 没有虚拟化或回收列表——长列表每行都建，注册表的去重每次渲染线性走表；把视内的行交给 table 控件。
- 没有 radio 组、进度指示器、多行文本编辑。
- 核心里没有选区、剪贴板、输入法；`marked_text` 是唯一的纯绘制例外（帧缓冲的选区高亮）。
- 字体是工具包解析的族名，文本量测是 0.6 × size 的估计；后端真实的度量是它自己的。
- 原生走法不施加溢出裁剪（叶子整画），帧缓冲的单字面忽略斜体。
- 没有 Windows、没有移动端、没有无障碍表面（角色、标签、焦点播报）、没有从右到左布局、没有应用打包故事。
- `on_channel` 只有 web 上有传输（`on_stream`，WebSocket）。

## 示例与延伸阅读

接下来值得读的应用，大致由浅入深：

- `projects/emo-ui/apps/calculator/`——二十个键、一份应用、四个入口；enum 消息风格，以及把一份 `expected.txt` 钉在无头、帧缓冲、AppKit、GTK 4 四个后端上的门。
- `projects/emo-ui/apps/chart/`——拖动平移、滚轮缩放、指针读十字线、时钟推进实时蜡烛：一份可移植模块装下 EmoUI 的整个表面。
- `projects/emo-ui/web/showcase/main.emo`——最小的完整应用：web 后端的圆角、虚线和图片。
- `projects/emo-ui/web/stream/`——架在 WebSocket 上的订阅，由 model 开、由 model 关。
- `projects/emo-ui/corpus/`——每个后端原样运行的收敛语料应用。
- `projects/emo-desktop/fb/apps/`——像素表面上的桌面计数器、文件浏览器、编辑器和终端。

参考与设计记录：

- `projects/emo-ui/docs/`——各包参考页：`ui.md`（核心）、`debug.md`、`ui_macos.md`、`ui_gtk.md`、`ui_web.md`、`ui_corpus.md`、`ui_calculator.md`。
- `docs/emo-ui/intro.md`——更短的入门页。
- `docs/emo-ui.md`——设计评估及其证据（部分段落在 TUI/SSR/browser 移除之前写成）。
- `docs/emo-ui-composition.md`——为什么子节点是数组而不是块形式。
- `docs/emo-ui-missing.md`——本指南「现状边界」一节所总结的缺项。
