# emo/ui_web

web 后端:把 `ui` 核心的树画到 wasm target 的 `canvas` 门上,经
[`devtools/browser-host`](../../../devtools/browser-host) 跑在浏览器里。
它是 AppKit、GTK 4、framebuffer、无头 debug 形式之外的第五个 painter,
只声明 `wasm` target。

## 它是什么

- **盒模型是 macOS 后端的走法**,原样(`box.emo`):核心的算术,单位
  是点,每个叶子从一个 diff 出发放在绝对帧上。浏览器有布局引擎,但
  每次事件都重建的树不是 CSS 布局的用武之地。
- **每帧整帧重画。** 画布不持有 widget,所以 `patch` 对 diff 布局后
  把整棵树画一遍:页面底色,然后每个叶子——先 look 的 fill(按样式
  的 radius 圆角),再它自己的绘制。scene 的 op 经一个翻译成门的
  `Painter` 落地,画布帧的原点加到每个点上。
- **文本度量是核心的 `ui.text_width`**(每字节 0.6 倍字号)——布局
  测量用的同一个数,所以标签在每个宿主上都落在它的测量指名的盒
  子里。浏览器真实字体比这个估计宽些或窄些;这个估计是让布局跨
  后端确定的东西。
- **事件沿用工具箱后端的形状。** 浏览器宿主以宿主 tag `-1` 送原
  始事件——没有任何注册能持有它,所以原始事件永不与应用自己的
  tag 相撞——后端做映射:文本或按键送到聚焦字段的 tag,按钮上的
  释放送达按钮的 tag,画布上的指针经 pointer sink 把画布自己的局
  部坐标交给它,视口上的滚轮在视口的 tag 上送达。布局就是命中表;
  绘制顺序即 z 序,所以扫描从后往前。
- **`run` 不驱动任何东西**:浏览器就是循环。应用请求的一帧经
  `canvas.frame_request` 回来,心跳经 `canvas.timer_request`,两者
  都是应用自己 tag 上的 deliver 事件。

## 收敛语料

`corpus/` 是收敛语料(`emo/ui_corpus`)的 web 入口——同一个共享应
用、同一个 `0,0,1,3=hi,3^10,2` 脚本,钉在与每个其他后端相同的
`expected.txt` 上。解释器没有宿主来发事件,所以入口经后端的步进门
(`deliver`、`deliver_text`、`deliver_key`)步进脚本,即 debug 入口
自己的拼法;浏览器宿主在编译出的工件上真实地发它们。

`update` 行在解释器、Node 宿主下的 wasm 工件、Chrome 里三者逐字
节一致。

## 为浏览器构建

```console
$ emo build main.emo --target wasm -o app.wasm
$ python3 -m http.server 8090 &
$ open 'http://127.0.0.1:8090/devtools/browser-host/index.html?wasm=/path/to/app.wasm'
```

本 README 的中文版即本文件;英文版是
[`README.md`](README.md)。
