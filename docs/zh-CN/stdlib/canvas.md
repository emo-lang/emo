# `canvas` 包

wasm target 的绘制表面:七个门,浏览器宿主以 Canvas 2D 调用应答,
Emo 侧一个函数对一个门。这个包就是缝本身,不叠任何层——一次调用
就是一次绘制,别的什么都不是。编译器的 Node 宿主把门接成 no-op
(画图的工件在无头运行下照常跑完),其余 target 在解析门处拒绝本包。

## 使用本包

```emo
import "canvas"
```

本包仅声明 `["wasm"]`:列出它的 manifest 只在 wasm target 上解析。
`import "canvas"` 需要 manifest 的 `deps` 块写上
`"canvas" = "0.1.0"`。

```emo
canvas.clear(0xFF131722)
canvas.rect(10.0, 20.0, 100.0, 50.0, 4.0, 0xFF336699)
canvas.text("BTCUSD", 8.0, 16.0, 13.0, 400, 0xFFD1D4DC)
```

## 单位

- **颜色是打包的 RGBA 字**:即 scene 的 `Color.to_int` 的应答——
  `a << 24 | r << 16 | g << 8 | b`,`0xFF131722` 就是不透明的
  `#131722`。与 ui 核心 `Look` 的打包一致,所以 look 的 ink 原样
  穿过门。
- **dash 是代码**:`canvas.dash_solid`(0)、`canvas.dash_dotted`
  (1)、`canvas.dash_dashed`(2)。其余数值原样传递。
- **weight 是 400 或 700**,宿主诚实携带的两个字面。
- **坐标是 `Float64`**,画布自身空间里的 CSS 像素:`x` 向右增长,
  `y` 向下增长,文本笔的 `y` 是基线。

## 门

- `canvas.clear(color)` —— 整帧填色;每帧的第一个调用。
- `canvas.rect(x, y, w, h, radius, color)` —— 填充矩形,`radius`
  圆角(0.0 是直角)。
- `canvas.line(x1, y1, x2, y2, width, dash, color)` —— 描线段。
- `canvas.text(body, x, y, size, weight, color)` —— 一段文本落在笔
  上;字体族是 `canvas.set_font` 最近一次设置的那一个。
- `canvas.set_clip(x, y, w, h)` / `canvas.clear_clip()` —— 之后所有
  op 裁剪到矩形内,再解除。调用像 save/restore 一样嵌套:每个
  `set_clip` 都要配一个 `clear_clip`。
- `canvas.set_font(family)` —— 文本门渲染所用的字体族。未知的族
  不是错误;宿主用它自己携带的应答。

## 事件半边

事件经模块恒有的两个导出再入:`deliver(tag, text, key)` 走点击、
键入文本、按键与 tick,`pointer(tag, code, x, y, dx, dy)` 走指针
——code 用 ui 核心的打包(低字节是种类,其上是修饰位:1 shift、
2 ctrl、4 alt、8 meta)。sink 是模块自己的闭包:

- `canvas.event_sink(f)` —— 注册 deliver sink;宿主的 deliver 入口
  以 `(tag, text, key)` 调它。
- `canvas.pointer_sink(f)` —— 注册 pointer sink;以
  `(tag, code, x, y, dx, dy)` 调它。

宿主以宿主 tag `-1` 送原始事件——没有任何注册能持有它,所以原始
事件永不与应用的 tag 相撞;映射是后端的事。调度门向宿主要时间:

- `canvas.frame_request(tag)` —— 一帧动画;帧到时 tag 经 deliver
  入口送回。
- `canvas.timer_request(tag, ms)` / `canvas.timer_cancel(tag)` ——
  该 tag 的周期定时器;重新请求即替换,cancel 即停止。
- `canvas.input_focus()` —— 聚焦宿主的文本中介(键入文本与按键
  所经的隐藏 input)。
- `canvas.input_caret(x, y, w, h)` —— 把输入法候选窗锚在画布上
  画出的光标所在的矩形。
- `canvas.image(src, x, y, w, h)` —— 把 `src` 处的图片画进矩形,缩放
  至合身。相对 `src` 以模块自己的 URL 解析,所以程序把图片和 wasm 放
  在一起。尚未加载的图片本帧不画;加载落地后宿主重画。
- `canvas.size(w, h)` —— 以 CSS 像素给画布命名尺寸;宿主把自己的元
  素调成同样大小,所以一个画布像素就是一个 CSS 像素,模块画的帧就
  是页面显示的帧。再次调用即改变尺寸——宿主清空元素,模块在它的
  下一帧重画。

## 流

流是宿主持有的一个 WebSocket:`canvas.stream_open(tag, url)` 连接,
每条文本消息以 deliver 事件到达该 tag,消息即其文本——模块从不
看见 socket。二进制帧丢弃(tick 是文本);关闭或错误静默结束流,
需要它们的协议在自己的消息里携带。相对 url 以模块的 URL 解析,
与图片的 src 一样。对同一 tag 以同一 url 再次命名即是命名一次;
不同的 url 替换它。`canvas.stream_close(tag)` 关闭它。`ui_web`
后端经 `ui.on_stream` 驱动这些——订阅是模型的,流随它开关。

解释器没有宿主来发事件,所以步进门手工调用已注册的 sink——这
是金色形式的路径:

- `canvas.event_deliver(tag, text, key)` /
  `canvas.event_pointer(tag, code, x, y, dx, dy)` —— 立即调用存储
  的 sink;未注册的 sink 报错并点名门。

## 像素在哪

浏览器宿主
([`devtools/browser-host`](../../devtools/browser-host))
供给表面:一块 `<canvas>`,门经 2D 上下文作画。解释器没有表面,
所以每个门把自己的 op 经 `println` 同一条输出渠道渲染成一行文本
——op 流是解释器的金色形式,浏览器的像素是编译 target 的。
