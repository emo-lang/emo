# EmoUI

用 Emo 写的组件式 UI 框架：一棵声明式树渲染到终端、服务端页面、macOS/AppKit 窗口、GTK 4 窗口、浏览器 DOM 与鸿蒙（ArkTS）页面。Emo 的语法就是为它塑形的，原则是**没有模板语言——UI 就是普通的 Emo 代码**，与配置同一哲学。

组件树是嵌套调用，子节点是一份显式的 `Array[ui.Node]`：

```emo
def card(user User) ui.Node {
  return ui.row([
    ui.image(user.avatar(), ui.style().with_width(32.0)),
    ui.text(user.name(), ui.style())
  ], ui.style().with_gap(8.0))
}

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

子节点是一个实参，永远不是一个块：尾随块是给回调和迭代用的，它产出值时自己 `return`。要到遍历时才知道的子节点列表，用语言自带的 `ArrayBuilder` 攒起来、以 `to_array()` 交出去——这正是那两屏度量定下的容器问题(`docs/emo-ui.md` 决策 3;`spike/emo-ui-spelling`)。数组写法将来是否会再长出一种字面量拼法，仍然开放(`docs/emo-ui-composition.md`)。

## 状态

可移植的 **`ui` 核心**(T48.1)、**Elm 循环**(T48.2)、无头 **`debug` 后端及其金标**(T48.3)、终端 **`ui_tui` 后端及其脚本化输入金标**(T48.4)、服务端渲染的 **`ui_ssr` 后端**(T48.6)、原生 **`ui_macos` 后端及其自驱动语料**(T48.8)、**GTK 4 `ui_gtk` 后端**(T48.9)、浏览器 **`ui_browser` 后端及其 DOM 语料**(T48.10、T48.11)与**收敛语料**——同一个共享应用跑在每个后端上(T48.12)——都已落地;**帧缓冲 `ui_fb` 后端**是第六个运行时家族，住在 [`projects/emo-desktop`](../emo-desktop)，让同一份收敛语料经 Elm 循环跑在像素表面上——五个宿主目标加金属(emo-desktop A7–A10)。终端输入本身(T48.5)也已落地，是 `stdlib/` 里的标准库 **`term` 包**——按行读取、raw mode、解码后的按键事件与终端尺寸，形状同 `sqlite3`，普通 `import` 即可到达。`ui.emo` 是节点脊柱——一个 `Node` 接口，加上 `Column`、`Row`、`Text`、`Button`、`TextInput`、`Image`、`Spacer`、`Scroll`、`Canvas` 这些带类型化属性、由位置参数小写构造函数建起的类——以及带 `style()` 工厂与 `with_*` 拷贝的类型化 `Style`、布局词汇(`Align`，以及 style 上的 padding、gap、grow、width、height)、`Backend` 接口(`mount`/`patch`/`run`)，还有循环本身：`App`，以及事件登记 tag 用的 `Registry`。它是纯 Emo：没有平台、没有 FFI，并声明了全部五个宿主目标。

`marked_text` 是一个 `Text`，其字节区间允许后端在正文之下绘制——帧缓冲的选区高亮，也是后端唯一允许忽略的属性：选区是绘制者的关切，没有任何布局依赖它。

**画布**(step 96)承载的是一幅绘制，而不是子节点：`scene` 模块是带 alpha 的颜色上的三个操作——填充 `rect`、描边 `line`，以及落在笔位上的 `text`——`scene.paint` 把它们一次性走查进一个 `Painter`，每个后端各提供一个实现。`ui_ssr` 输出内联 `<svg>`，终端画单元格，帧缓冲画自己的表面，AppKit 用 Core Graphics 画进位图，GTK 用 cairo 画进 image surface，DOM 经 `cv_*` host 调用画 Canvas 2D。场景是值，因为闭包过不了 FFI，也因为值可以被 diff 与固定；坐标系是节点自己的 frame，从数据到像素的映射留在应用里。场景的文本与 SVG 在每个宿主 target 上逐字节一致；光栅化后的像素不一致，所以每个光栅后端各自固定自己的摘要。`chart_corpus/` 是证明——一个 K 线场景由一个函数构建，经 debug 与 SVG 两个 painter 渲染，在五个 target 上全部固定。词汇刻意只有三个操作：circle、polygon、transform 与 dash 各自等待一个命名的触发点。

**指针**(step 97)是 seam 的第二个单方法 sink：`Pointer.point(tag, code, x, y, dx, dy)` 与 `mount` 的第三个参数，kind 与四个修饰位打包进一个 `code`——核心自己的词汇，之所以是一个整数，是因为金属的动态调用含 receiver 最多八个参数。canvas 的 `event` 就是目标，坐标局部于该 canvas 的 frame——AppKit、GTK 与 DOM 从指针下的控件直接取得，帧缓冲扫描自己的 canvas frame，debug 与终端后端手动或按脚本步进。应用为每个 canvas 注册一次 `reg.on_pointer(name, make)`;工厂接收一个 `PointerEvent`，因为六个标量会撞上 `c` target 动态调用最多四个参数的上限。悬停、拖拽与滚轮是图表需要的。

**focus**(step 98)属于应用：模型命名当前聚焦的字段，`ui.focused_input(value, event, caret, style)` 标记它，顺序是应用自己的列表(`ui.next_focus`/`prev_focus`)。`key_tab` 与 `key_shift_tab` 是后端消费并转交的按键;后端把决定镜像给工具包(`makeFirstResponder`、`grab_focus`、`focus()`)，并且只在 caret 变化时应用它。读回工具包的 focus 或原生 caret，以及滚动视口，仍未完成。

**effects**(step 99)让纯循环也能启动事情：订阅是值——循环的 `timer`、一次性的 `once`、动画 `frame`、实时 `channel`，各自带一个 registry tag 与周期——`ui.run_subs` 在 `run` 之外再加一个 `subs(reg, model)` 函数与一个 clock。每次投递后循环把当前集合交给 clock，`schedule` 整体替换它，所以模型不再命名的订阅会停。tag 是应用自己的消息，经点击用同一个 sink 投递，因此 `update` 不变。浏览器用 `setInterval`/`setTimeout` 与 `requestAnimationFrame`，AppKit 用 `NSTimer`，GTK 用 `g_timeout` source，而 `ManualClock` 不靠墙钟就能步进一个测试或语料。`channel` 种类已建模，但还没有传输。

**style** 既布局也上色(step 100)：一个 `Look` 值带 ink 与 fill(打包 RGBA word)、一个字体族、可选字号、`regular`/`bold` 字重与一个边框，各由一个 `with_*` 拷贝设置。Web 后端发 CSS，终端发 truecolor SGR，AppKit 与 GTK 设置原生控件的颜色与字体，`ui.text_width` 按字号测量一段文本，于是设了 size 的标签会把盒子撑宽。什么都没设的叶子写出的字节与这一步之前相同，所以早先的金标全都不变。

**布局容器**(step 101)扩展了两个轴：`ui.overlay` 按绘制顺序把子节点叠在同一帧里，`ui.split` 按比例划分一个轴、分隔条可被指针拖拽，`ui.scrolled` 给 `Scroll` 一个模型持有的偏移，使它成为真正的视口，内容在每个后端都裁剪到帧内。layout 语料在解释器与全部五个编译 target 上逐字节一致。

**控件词表**(step 102)是一个 `widgets` 模块，用这些原语组合出函数：`checkbox`、`tabs`、`slider`、`separator`、`dropdown`、`menu`、`tooltip`、`table` 与 `dialog`。它们都不是新节点——checkbox 是一行「一个方块加一个标签」，dialog 是 overlay 里的一层遮罩加一块面板——所以每个控件在每个后端上都直接可用，状态归模型，widget 语料在解释器与全部五个编译 target 上逐字节一致。

树在每个事件后都会重建，`ui.diff`(2026-11-24)就是保留控件的后端用来判断「新树的每个节点续接的是旧树的哪一个」的办法：它把旧树与新树对照，为新树的每个槽位交回一个 `Patch`。身份是位置加种类——不带 key 的子节点续接旧列表里在无 key 兄弟中占同一位置的那个，前提是两者节点类相同——而 `ui.keyed(key, node)` 为会重排、新到达或离开的子节点用 key 取代位置。换了类的槽位是替换而不是续接;同一个节点下两个子节点用同一个 key 会报错。`debug.diff_text` 把一份 diff 渲染成文本，于是 `golden/` 像钉住树那样，在每个 target 上钉住匹配。包参考见 [`docs/ui.md`](docs/ui.md)。

一个应用就是 model、纯 `update`、纯 `view` 加一个后端：

```emo
def update(msg Msg, m Model) Model { ... }

def view(reg ui.Registry, m Model) ui.Node {
  return ui.button("+", reg.on(Msg.inc), ui.style())
}

def main() {
  ui.run(view, update, Model.new(0), backend)
}
```

tag 登记表是循环自己持有的对象，而不是 `docs/emo-ui.md` Layer 5 草拟的模块级 `ui.on(msg)` 表：模块级 `const` 在编译目标上每次读取都会重跑初始化式，模块级 `var` 又只有 `ocaml` 支持，表放在那里等于每次读取都拿到一张新的空表(`CHECK.md`，模块级绑定)。这张表属于某一个正在跑的循环，由循环把它交给 `view`。tag 一律在建树之前用独立语句取好，而不是写在构成树的那些实参里：`on` 是副作用，独立语句让注册顺序在调用处一眼可见。操作数顺序本身不再是跨 target 的变量——语言已写明从左到右，每个 target 都遵守——曾经让两者不同的那个缺陷及其修复记在 `CHECK.md` 与 `probe/eval_order`。

**事件带着自己的文本和按键(2026-11-28)。** sink 是 `deliver(tag, text, key)`——单方法，载荷走方法自己的编组参数，因为 C→Emo 回调契约只认单方法接口，而 `String` 与 `Int64` 都在它的编组层里。点击是 `("", 0)`;字段的打字文本以 text 投递，toolkit 不消费的键以 key 投递，都在 `reg.on_input(name, make)` 登记的 tag 上：应用把一个从投递内容构造消息的**工厂**交给 registry，并给它起一个自己的名字——去重按名字而不是按值，所以字段的内容怎么变，tag 始终是那一个。带打字文本的循环，其消息是类而不是枚举(`is()` 对枚举成员直接 raise);无字段的类照样去重，因为类实例的相等是结构相等;raw 循环拒绝载荷，因为它的消息就是 tag 本身。拥有控件的后端替人留住按键：kept 字段的文本只在模型的值不同时才写回——AppKit 的 `NSTextField`、GTK 的 `GtkEntry`、DOM 的 `input`、SSR 表单的 `emo-<tag>` POST、终端的脚本化步进，处处如此——并且把 toolkit 不消费的键(Enter 处处;Escape 在 GTK 与 DOM)投到焦点字段的 tag 上。焦点保持 toolkit 内部：核心焦点模型是下一个输入模型轮。

`ui.run_raw` 是同一个循环、去掉这张表：后端的 tag 本身就是消息，到达即交给 `update`。它服务于消息本身就是整数的应用——文本编辑器的按键，一个字节一条、一种编辑操作一条——那里若用一张上百条的表并在每次渲染时线性去重，在 metal 上会比画一帧还贵。`view` 依然收到一个 `Registry`，所以两种循环共用同一个应用签名。

循环在全部五个托管 target 上都能编译并运行。裸 def 名是唯一能产出 `ui.run` 所收 `Block` 值的表达式，而 `c` 以前没有 def 当值(`Global`);T48.8 给它补上了——每个 def 一条动态 thunk，把 def 当作值时得到的是一层空捕获闭包——于是托管在 `c` 上的后端编译的是同一个循环。`wasm` 以前也拒绝同一个形状，直到 T48.6 让它的闭包长出任意参数个数：`Call_value`、`Closure` 与 `Global` 提上来的函数按参数个数分配一对函数/struct 类型(`closure_type`)，于是无论收几个参数，`Block` 值都是一等值。`probe/` 把两种写法做成一对最小对照——`def_shape/` 是已落地的写法，如今五个 target 全部可编译;`handler_shape/` 把应用那两个函数放到 `Handler` 接口后面，是同一个循环，五个 target 全部可编译，在 `c` 与 `ocaml` 上打印出的结果与 `emo run` 一致(`CHECK.md`，Elm 循环的形状)。最终选了补 target:def-as-value 是后端的缺口而非新语法，而且保住了已落地的 `ui.run` 拼写。在 `beam` 上，循环以前只是能构建、不能运行：裸 def 会变成指向未导出函数的远程 fun，`erlc` 接受但加载器让它无法调用;那个缺陷已修好，TUI 金标就是证据。
`debug.emo` 是无头后端(T48.3)：`render(node)` 把一棵树变成稳定文本——一个节点一行、每层两个空格，先节点自己的属性，再一份字段顺序固定的样式摘要——而 `Debug` 类就在这份文本之上实现 `Backend`，把循环交给它的每一棵树记进日志而不是打印出来，于是何时让文本到达 stdout 由调用方决定。它的 `run()` 什么也不驱动，因为无头就意味着没有输入源：事件由外部经 `deliver` 手工步进，投递到 `mount` 拿到的那个 sink 上。

`golden/` 就是这份文本形式要服务的东西：核心与之后每个后端都要拿它来量的那套标尺。它是一个处在消费者位置上的包——`deps { "emo/ui" = "0.1.0" }` 加一条 `import`，经关口从被测源码现场搭出的 registry 抵达核心——里面装着唯一一块界面，涵盖每个原语、`w=`/`h=` 的两个分支、全部四个 `Align` 取值、一个空字符串属性以及嵌套容器。`expected.txt` 是解释器自己的输出;`./check.sh` 在每个 target 上构建并运行这块界面，要求逐字节相同——所以一个把树渲染得不一样的后端会在这里失败，而不是在截图里。

这份文本形式比看上去要窄，原因在 target：它只插值 `String`、`Int64`、`Bool` 与 `Float64`，因为插值枚举或元组在每个 target 上产出的字节并不相同——`typescript` 会带上限定名，`beam` 干脆没有这个类别的转换——所以那份样式摘要改用解构(`align_name`、`extent`)并自己拼出要打印的名字;这处分歧连同最小对照记在 `CHECK.md` 里(`probe/enum_print`)。金标也先在建树之前用独立语句取好事件 tag，绝不写在构成树的实参表里：`on` 是副作用，独立语句让注册顺序在调用处一眼可见。操作数顺序本身不再是跨 target 的变量——语言已写明从左到右，每个 target 都遵守——`probe/eval_order` 钉住的正是这条规则。

`./check.sh` 是它的关口：包能通过类型检查、循环的四十一条断言会跑，每个 target 的构建结果——以及每一次拒绝——都在里面钉死，金标的字节——先是屏幕，再是各段 diff——也在全部五个托管 target 上逐一比对(`wasm` 产物跑在 `wasm-runner.mjs` 的宿主边界下，而后者经导出的 import 对象复用编译器自己的 `wasm_host.mjs`)。diff 的两个拒绝——重复的 key、给核心不认识的节点设 key——在解释器与 `c` 上以退出码和报错信息钉住。最后接着跑 `tui/check.sh`、`ssr/check.sh`、`macos/check.sh`、`gtk/check.sh`、`browser/check.sh`、`corpus/check.sh` 与 `apps/calculator/check.sh`、`apps/chart/check.sh`，让整个项目只留一个入口。

`tui/` 是终端后端(T48.4)，是一个自己的包——`emo/ui_tui`，对 `emo/ui` 取版本——因为它带一个核心没有的平台。终端没有原生布局引擎，所以盒模型就在这里：以字符格为单位度量核心的 `Style`，列纵向堆叠、行横向排列，`padding`/`gap`/`align`/`grow`/`width`/`height` 决定每个子节点的位置。`screen(root, w, h)` 把网格作为 `Array[String]` 交回，于是这套算术不必靠字节就能测;帧在字符旁带一张逐格 SGR 网格，首帧清屏后写整幅网格，而重画改为对前一帧做 **diff**——只按 `ESC[y;xH` 光标寻址重写变化了的格子，于是计时器驱动的界面动起来不再有清屏重写的闪烁。转义字节经 `printf("%c", [27])` 到达 stdout，因为字符串字面量的转义是最小集合、0x1b 不在其中。

这个后端现在是交互运行时：`Options`(备用屏、光标、SGR 鼠标跟踪)是 `backend_opts` 的参数，路由把真实终端的输入变成循环的投递——一个未解析步(tag 在零以下，真实输入都长这样)对着 `place` 布局时记下的命中表做命中测试，按钮在松开回到它里面时激活，输入框的点击把投递送它的 tag，canvas 与 split 带经各自的指针 tag 拖拽，滚轮转动格子下的列表;未解析按键走聚焦输入框的 tag，聚焦输入框的光标是终端唯一能画的一格——反显压在字段自己的样式上。时钟(`TuiClock`，`Terminal` 在 backend 之外携带的那个)从 poll 循环驱动订阅：timer 到点即发，frame 每次唤醒发一次，resize 步——事件之间量一次尺寸，poll 的四分之一秒节拍——把模型的 `on_resize` 命名的 tag 投递出去。

`Input`/`Script` 是脚本化事件源，形状未变，接口变成了时钟等待要用的 `poll`/`now_ms`：`run()` 按时钟的下一个节点去 poll，路由每一步，离开时把终端还原成 `mount` 进来的样子。`term` 包(T48.5，本轮长出了 `read_event`/`poll_event`/`now_ms` 与 SGR 鼠标解码)经 `emo/ui_tui_term` 提供真实源——旁边那个 c target 的包，它的 `TermInput` 把事件解码成后端的步;接入它换的是那个源，而不是那条接缝。这个包声明 `ocaml`、`c`、`typescript`;`wasm` 没有 `printf`，`beam` 在等那个让消费者模块死循环的 OTP 29.1 编译器 bug(`CHECK.md`)。`tui/golden/` 是两个包的消费者，里面一块界面由一段点击 Add、Add、Sub 的脚本驱动，它的 `expected.txt` 是解释器的输出，在 `ocaml`、`c`、`typescript` 上相同;`golden/mouse/` 是本轮的交互金样——点击、打字、滚轮、resize 与 tick 以未解析步到达，正是真实终端会产生的字节。`tui/check.sh` 是这个包的关口。用法示例在 `examples/tui_menu/`——一个由脚本化输入驱动的终端菜单——同一个关口也会检查它。

`translator/` 是 `.emoui` 的试验(2026-10-18)：一个 stdin 到 stdout 的过滤器，把树字面量——带块的容器、`list(src) -> (x T) { ... }`、`if`——降级成已定案的拼法(嵌套调用、显式 `Array[Node]` children)，让 README 的示例形态不必动编译器就能写。它的 `demo/` 把拼写 spike 的两块屏幕用字面量重写，并经 debug 后端断言生成的树与旁边手写的 A 拼法在四个模型上相等;`demo/check.sh` 是关口，重新生成已提交的产物并与翻译器 diff。语法与降级规则见 `translator/README.md`;它在 C 与 D 之争中的位置记在 [`docs/zh-CN/emo-ui-composition.md`](../../docs/zh-CN/emo-ui-composition.md)。

`ssr/` 是服务端渲染后端(T48.6)，是一个自己的包——`emo/ui_ssr`，对 `emo/ui` 取版本。它把可移植树变成 HTML 加上样式驻留出来的样式表：整份文档用 `page(title, root)`，浏览器换入的某个区域用 `fragment(root)`，只要 CSS 用 `stylesheet(root)`，三者都按先序走同一棵树，所以页面标记里的 class 就是样式表里定义的那些。节点的 class 由「基础声明 + `Style`」的驻留决定——相等的样式共用一条规则，而 `row` 与 `column` 保持区分——进入标记的每个属性值都逐字节转义，多字节字符原样穿过。交互模型是浏览器在没有客户端运行时时能做的两件事：表单提交它的字段与提交它的那个按钮的事件 tag，链接导航。有三个节点住在这里而不是核心——`form`、`link`、`field`——因为只有服务端往返才放得下它们。`Ssr` 实现 `ui.Backend`：`mount` 打印整份文档，`patch` 打印片段，`run()` 直接返回，因为服务端没有输入源;`deliver(tag)` 就是推进一个事件的那次请求。`test.emo` 用十二条断言钉住转义、规则形状、驻留与每种节点的标记，`golden/`——两个包的消费者——在全部五个托管 target 上逐字节一致。`ssr/check.sh` 是这个包的关口;用法示例在 `examples/ssr_page/`。

`macos/` 是原生后端(T48.8)，是一个自己的包——`emo/ui_macos`，对 `emo/ui` 取版本，声明 `c` target 与 `AppKit` framework。窗口同样没有核心够得着的布局引擎，所以盒模型住在这里的 `box.emo`：以 point 为单位度量核心的 `Style`，`layout(root, w, h)` 交回 `Array[Draw]`，由 `place` 施加这些位置——这套算术不必开会话，解释器就能跑;`layout_of(diff, w, h)` 交回同样的框，旁边带着各片叶子所在的槽位。`shim.m` 是十个动词的 AppKit 一侧，`ui_macos.emo` 把它们声明为 foreign def：`window_make`、`label_make`、`button_make`、`set_text`、`place`、`remove`、`connect`、`root`、`run` 与 `autotest_arm`。循环的 sink 以 `ui.Events` 这个单方法接口跨过 FFI,C ABI 交给 shim 的是一对 trampoline 与 userdata;一次点击经这对值把它的 tag 带回循环。`place` 会翻转 y，因为 AppKit 的原点在左下角。一帧保留 diff 所保留的——续接的叶子留下它的控件，原地换上新文本与新框——而 `set_text`、`place`、`remove` 就是一帧保留式更新需要的全部。`autotest_arm` 收一段逗号分隔的 tag 脚本，且只在 `EMO_GUI_AUTOTEST` 下，由一个 `NSTimer` 逐次点击每个 tag 后结束进程，所以关口既不用人守键盘，也不用截图。`corpus/` 是 macOS 进入收敛语料的入口——共享应用摆在一块界面上，脚本是 `0,0,1,2`，`expected.txt` 钉住循环的字节。`macos/check.sh` 是这个包的关口，只在 Darwin 上跑;它还读出 shim 在 `EMO_GUI_COUNT` 指定的文件里写下的数字：整段语料的四个事件里，窗口只制造了首帧的八个控件，再没有多一个。这份 shim 是 `spike/` 之外项目里唯一的 Objective-C。`c` 目标的回收已随 step 49 落地(`CHECK.md`)。

`gtk/` 是 GTK 4 后端(T48.9)，是一个自己的包——`emo/ui_gtk`，对 `emo/ui` 取版本，声明 `c` target 与 `gtk4` 这个 pkg-config 模块。形状与 macOS 包相同：`box.emo` 带 point 盒模型，`ui_gtk.emo` 是同样的十个 foreign 动词与 `Gtk` 类，`shim.c` 是 C 一侧。GTK 本来就是 C，所以 shim 更薄——Emo 命名不了的只有信号处理函数与自驱动脚本——而 `place` 原样施加 x 与 y，因为 GtkFixed 的原点本来就在左上角。保留下来的一帧与 macOS 上一样留下它的控件：`place` 会移动已在画布上的控件，按钮的处理器只连接一次，在点击落下时读取它的 tag。循环的 sink 以同一对 `ui.Events` 跨过 FFI。`corpus/` 是 GTK 4 进入收敛语料的入口——与 macOS 同一个共享应用，同样是 `0,0,1,2` 脚本与 `expected.txt`。`gtk/check.sh` 是这个包的关口：`pkg-config gtk4` 能回答时就在本机构建并运行，否则在 `emo-ui-gtk-build` 容器(GTK 4 加 Xvfb)里编译并运行同一份生成的 C——macOS 宿主就是这样检查它的;两者都没有时它明说并直接通过。

`browser/` 是 DOM 后端(T48.11)，是一个自己的包——`emo/ui_browser`，对 `emo/ui` 取版本，声明 `browser` target，经 T48.10 加进来的运行时路径抵达。浏览器自己有布局引擎，所以这个包不带盒模型：`css.emo` 把 `Style` 映射成页面自己的布局所消费的声明，而它是纯 Emo，解释器就能跑 `test.emo` 的二十七条断言。`ui_browser.emo` 是压在十六个 `dom_*` 调用上的 `Dom` 类：`mount` 设置标题、页面根声明与 sink;`build` 为每个节点建一个元素——`text` 是 span，`button` 像 `ui_ssr` 的标记那样把 tag 放进 `name`/`value` 这一对，`input` 是只读视图，`image` 是 `img`——`patch` 保留 `ui.diff` 所保留的：续接的节点的元素留在页面里，原地换上新节点的属性与样式;新的或被替换的节点得到一个新元素;只有不再续接的根才整棵重建。`dom_child`、`dom_remove` 与 `dom_insert_before` 是这项工作需要的三个调用，而一个节点的句柄只发放一次，后端就是靠比较句柄来分辨一个元素和两个元素的。`run()` 直接返回，因为事件循环归页面所有。`corpus/` 是浏览器进入收敛语料的入口——同一个共享应用、同一段 `0,0,1,2` 脚本与同一份 `expected.txt`——`page.mjs` 是关口运行它的 stub 页面：一个刚好够宿主用的 `document`/`window`，然后按顺序点击脚本里的 tag。`retained/` 是后端自己的金标：手工逐帧驱动后端，再经 `dom_child` 把页面读回来，每个元素标成上一帧已有的 `=` 或这一帧新建的 `+`。`browser/check.sh` 是这个包的关口;`emo build --target browser` 的打包步骤需要 Node >= 22.13，缺失时它明说并直接通过。

`corpus/` 就是收敛语料本身(T48.12)，包名 `emo/ui_corpus`。它是每个后端都跑的那一个应用：状态是计数器，表单是显示计数的一个输入框与一个提交按钮，列表是可滚动列表，另有 `view` 注册的三个 tag。`update` 打印每次状态转移，所以 `expected.txt` 是循环的字节而不是某次渲染，同一份文件钉在每个入口上。只有后端包与入口模块提到平台——`corpus/debug`、`corpus/ssr` 与 `corpus/tui` 在本包的 `check.sh` 下，`macos/corpus`、`gtk/corpus` 与 `browser/corpus` 在各自后端的关口下。debug 与 SSR 入口在全部五个托管 target(`ocaml`、`c`、`typescript`、`wasm`、`beam`)上逐字节相同;终端入口在它声明的三个上相同(`beam` 在等 OTP 29.1 编译器 bug，`CHECK.md`)，并按其名钉住 `wasm` 与 `beam` 的拒绝。共享入口还找出了一个 `wasm` codegen 缺陷：以值的形式出现的 def 是一个 `ref.func`，而声明式 element 段里只有隐藏闭包，所以校验器一直拒绝这份语料，直到把所有已定义的函数都声明进去(`CHECK.md`)。

`apps/` 是应用住的地方。每个应用都是一个独立的项目——一个独立的应用，写一次，跑在每个后端上——从这里开始，它们就是 EmoUI 设计往前走的方式：一个应用说不出的东西，就是核心的下一个问题。第一个是 [`apps/calculator`](apps/calculator/README.zh-CN.md)(2026-11-24)：一台十九个键的四则计算器，一个应用包，每个平台一个入口，它的门禁在无头、服务端渲染、终端、帧缓冲、AppKit、GTK 4 与浏览器这些后端上，钉住每次按键之后同样的显示。它需要的只有每个后端都递交的那一种事件——一次点击;它需要而 EmoUI 没有对应的词的东西——带单位的长度、节点的均分、颜色、键盘——它的 README 把它们记作留给核心的问题。

第二个是本里程碑的验收，[`apps/chart`](apps/chart/main.emo)(2026-11-29)：一张 K 线图，拖拽平移、滚轮缩放、从指针读十字光标、在 clock 上推进一根实时 K 线——整块 EmoUI 表面浓缩在一屏里。它的 model、`update`、`view` 与 `subs` 都可移植，每个后端一个两行入口，语料(`chart_app_corpus/`)把 debug 形式与 SVG 在解释器与全部五个编译 target 上固定;它自己的闸门构建服务端渲染、终端与浏览器入口，并把它们的字节钉到解释器上。

终端后端现在是真正的交互运行时(2026-12-09)：真实的键盘与鼠标经 `emo/ui_tui_term` 驱动它——点击经命中表落到格子下的按钮，按键走聚焦输入框的 tag，滚轮滚动列表，重画改为对前一帧做 diff 而不是清屏，终端的 resize 与模型的订阅(timer、frame)在 `emo/ui_tui` 里有了真实传输。交互金样是 `tui/golden/mouse/`，beam 的腿在等一个 OTP 29.1 编译器 bug(`CHECK.md`)。各包的参考文档在 [`docs/`](docs/README.zh-CN.md)，每个包一页。设计与证据：

- [`docs/`](docs/README.zh-CN.md) —— 各包的参考文档，每个包一页。
- [`docs/zh-CN/emo-ui.md`](../../docs/zh-CN/emo-ui.md) —— 设计背后的评估与证据。
- [`docs/zh-CN/emo-ui-composition.md`](../../docs/zh-CN/emo-ui-composition.md) —— 一棵树怎么写出来：子节点为什么是数组而不是块式写法。
- [`plan/step-48-emo-ui.md`](../../plan/step-48-emo-ui.md) —— 执行计划，T48.1–T48.13。
- [`spike/emo-ui-spelling/`](../../spike/emo-ui-spelling/) —— 定下写法的两屏度量，以及这个核心所自来的原型。
- [`spike/emo-ui-probe/`](../../spike/emo-ui-probe/)、[`spike/components/`](../../spike/components/)、[`spike/macos-gui/`](../../spike/macos-gui/)、[`spike/gtk/`](../../spike/gtk/) —— 语言特性与原生工具包两方面的证据。

## 这个目录的位置

EmoUI 是一个**独立项目**，不是标准库包：标准库以生成数据的形式内嵌在编译器二进制里，而一个带着每平台原生 shim 的 UI 框架不该放在那儿。它活在编译器仓库的 `projects/emo-ui/` 下，以它将来可以拆分出去的仓库命名，好让 `git subtree split -P projects/emo-ui` 之后能带着历史得到那个独立仓库(`CHECK.md`，in-tree 项目布局)。

这个目录由它自己的 `package.emo` 生根——也就是可移植核心的那份，其中 `ui.emo` 就是 `import "emo/ui"` 绑定的那个模块——而仓库根没有 manifest，所以这个包的模块按它自己的程序来检查，编译器的构建也不会把它们扫进来。`debug` 后端是这个包的一个*模块*，而不是下面那类包，因为它不带平台、也不带原生代码：`debug.emo` 就坐在 `ui.emo` 旁边，这也让核心自己的测试能用上它。后面每个后端都是它自己的包：一个带自己 `package.emo` 的子目录，模块遍历会把它整个排除在这个包之外，和 `spike/emo-ui-spelling/mismatch/` 完全一样。`golden/` 是这类包里的第一个——它是消费者而不是后端，但同样出于这个理由自成一体，而且正是它那条 `deps` 在演练各平台包将来要用的 registry 流程。

scope 就是 `emo`，和本仓库每个包用的那一个相同：`deps` 的键是一个字符串字面量，所以包名是数据，不必是词法层面能接受的东西(T11.9)。
