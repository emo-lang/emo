# Emo 浏览器宿主

编译器 Node wasm 宿主
([`src/emo_codegen/wasm/wasm_host.mjs`](../../src/emo_codegen/wasm/wasm_host.mjs))
的浏览器孪生:一个静态页面,加载 `emo build --target wasm` 产出的
WasmGC 模块,供同样的二十个 `emo` 导入,把模块的输出逐行打进页面。

## 运行

先起一个静态服务(ES 模块不能从 `file://` 加载),编一个工件,带
工件 URL 打开页面:

```console
$ emo build main.emo --target wasm -o demo-wasm.wasm
$ python3 -m http.server 8090 &
$ open 'http://127.0.0.1:8090/index.html?wasm=demo-wasm.wasm'
```

`wasm` 查询参数可以是任意 URL;缺省是页面旁边的 `module.wasm`。
状态行跟踪运行(loading → running → exited,trap 或 abort 以红色
显示),下方窗格是模块打印的每一行。

## 浏览器能应答什么

导入对象与 Node 宿主同源——协议、句文都一样:字符串以 `(ptr, len)`
进导出的线性内存,系统调用应答 `(tag, size)`,载荷等在 pending 里
供 guest 的 `fetch` 取走,`float_str` 写在固定暂存区 60000。浏览器
真正能应答的门:

- `println`、`abort`、`float_str` — 打进窗格,与 Node 宿主的输出
  逐字节一致(`%g` 格式化是同一条规则);
- `rand_bytes` — `crypto.getRandomValues`,浏览器的 CSPRNG;
- `time_now_ms`、`time_mono_ns` — `Date.now` 与 `performance.now`;
- `os.write` 到 stdout/stderr — 转打进窗格;
- `canvas` 包的绘制门 — 在窗格上方的 `<canvas>` 元素上做 Canvas 2D
  调用(`canvas.clear`、`rect`、`line`、`text`、`set_clip`/`clear_clip`、
  `set_font`;颜色是 scene 的 `Color.to_int` 应答的打包 RGBA 字),
  以及 `canvas.size`——以 CSS 像素接下模块的画布尺寸:元素的 CSS 尺寸
  照它设置,backing 则是 CSS 尺寸乘以设备像素比,retina 屏按自身分辨率
  落笔,而门坐标里的场景像素始终是一枚 CSS 像素;
- `canvas` 包的事件门 — `frame_request` 是每个 tag 一个
  `requestAnimationFrame`,`timer_request`/`timer_cancel` 是每个 tag
  一个 `setInterval`,`input_focus`/`input_caret` 落在一个隐藏的
  `<input>` 上,键入文本与按键经它通行。页面把画布的指针事件、输入
  框的文本与按键接到模块的 `deliver` 与 `pointer` 导出上,原始事件
  走宿主 tag `-1`。

其余一律按 Node 宿主不带 `--dir` 时的样子拒绝:浏览器不授予文件
系统,所有路径门应答 `not granted (no grant was given)`,除
stdout/stderr 外的描述符一律坏描述符。需要文件系统的程序本就不该
进浏览器;拒绝是诚实的回答,不是静默替代。

## 宿主要求

模块是 WasmGC,浏览器需要垃圾收集:Chrome/Edge 119+、Firefox 119+、
Safari 18.2+ 均已默认开启。同一批工件也可经编译器自带宿主在
Node 22+ 下运行。

两个宿主有意各自成文件:Node 宿主顶部就带着 `node:` 导入,页面
无法从它 import;共享的部分(交换协议、`%g` 格式化)都很小,两侧
都有金测钉住,拷贝处注明回指规则出处。
