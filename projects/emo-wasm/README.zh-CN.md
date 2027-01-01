# emo-wasm

基于标准库 [`wasm`](../../docs/zh-CN/stdlib/wasm.md) 包编写的独立
WebAssembly 运行器。它运行 `emo build --target wasm` 发射的 WasmGC 模块——
这些模块 import 的二十扇 `emo` 门内建在包里——也运行该包方言覆盖范围内的
任何核心模块。

## 构建与运行

编译为原生二进制（`c` 目标）：

```bash
cd projects/emo-wasm
emo build -t c main.emo -o emo-wasm
./emo-wasm path/to/module.wasm
```

开发时也可以直接通过解释器运行：

```bash
cd projects/emo-wasm
emo run main.emo -- path/to/module.wasm
```

## 运行编译器构建出的东西

```bash
cd examples/hello_world
emo build main.emo --target wasm -o hello-wasm.wasm
../../projects/emo-wasm/emo-wasm hello-wasm.wasm
Hello, world!
```

输出的字节与 `emo run --target wasm` 在编译器的 Node 宿主下打印的一致。运行
器是用 Emo 写的解释器：只打印的模块立刻跑完，而计算密集的循环比 V8 慢几十倍，
而不是三个数量级——模块加载时代码一次性解码为一条平坦的指令流，所以一条手写
指令约四分之一微秒，十万次装盒循环迭代约 3.6 秒。wasm 的调用栈归解释器自己
所有，不在进程栈上：装得下 262144 个栈帧——帧里打开的 block 与操作数槽各有
自己的上限——越过的调用是 trap `call stack exhausted`，而 Node 宿主早在那之前
就拒绝了。

## 用法

```text
emo-wasm [--dir HOST[::GUEST]]... <artifact.wasm> [ARG...]
```

- `--dir HOST[::GUEST]`（可重复）向模块授予一个宿主目录（guest 路径
  默认为 `/`）。该授权是整个文件系统，并且对两族门同样生效：WASI
  preview1 的 preopen 门，以及 `emo` 宿主自己的 `file`/`os` 门——落在
  授权之外的路径一律以 `not granted` 拒绝；完全不授权时模块看不到任何
  文件系统（`os.getcwd` 也一并拒绝）。授权按模块自己的绝对路径覆盖：
  plot 的 `file.write("/Users/you/Desktop/a.svg", …)` 需要
  `--dir /Users/you/Desktop`。
- `<artifact.wasm>` 之后的参数通过 WASI 的 `args_sizes_get` /
  `args_get` 传给模块（`argv[0]` 为工件文件名）。

`--dir` 的值是 `HOST[::GUEST]`：`HOST` 是你机器上的一个目录（绝对路径，
或相对运行器的路径），`GUEST` 是模块看到它的位置。两族门走同一套映射——
WASI preview1 的路径和 `emo` 宿主自己的 `file`/`os` 路径一样。
不带 `::GUEST` 时是**同位挂载**（目录出现在它自己的绝对路径上），模块写的
绝对路径与 `c` 目标同义：plot demo 的
`file.write("/Users/you/Desktop/a.svg", …)` 需要 `--dir /Users/you/Desktop`。
`::GUEST` 则是显式重定向——`--dir ./out::/` 下模块的 `/a.svg` 落在
`./out/a.svg`。

```bash
emo-wasm --dir /Users/you/Desktop plot.wasm    # 同位挂载：Desktop 写入放行
emo-wasm --dir ./out::/ plot.wasm              # 模块的 /a.svg 落到 ./out/a.svg
emo-wasm --dir ./out::/data plot.wasm          # 模块在 /data 看到宿主的 ./out
emo-wasm --dir=/Users/you/Desktop plot.wasm    # 同一授权的 = 写法
emo-wasm --dir ./out --dir ./tmp plot.wasm     # 授权可叠加，一个 --dir 一个
```

未被任何挂载覆盖的路径以各门家族的句式拒绝，并把已授权的目录拼回去——
`not granted (the grants cover ./out)`，无授权时 `no grant was given`；拒绝
发生在碰宿主之前，不泄露路径是否存在。`os.chdir` 限定在挂载内，
`os.getcwd` 回答模块自己的（guest）拼写，os 失败的原因文本也会被换回模块
请求的路径。编译器的 Node 宿主（`emo run --target wasm`）的文件门也骑同一
形状的授予、答同样的句子——`emo run --target wasm` 默认也同不带 `--dir` 的
`emo-wasm` 一样不授予任何目录：需要在 `emo run` 上显式传 `--dir`（例如
`emo run --target wasm --dir . main.emo`）才会授予。

运行器会加载、验证并实例化模块（若定义了 `start` 函数会在此运行），随后
按入口阶梯执行：

1. `_start` 导出
2. `main` 导出
3. 两者均不存在时，打印 `wasm.describe(module)` 的一行摘要

导出结果按 `value : kind` 逐行打印。WASI 的 `proc_exit` 退出码直接映射
为进程退出码，`emo` 宿主的 `abort` 也是（它向 stderr 打印 `ABORT: <message>`
并以 1 退出）；解码、验证、链接或 trap 错误输出到 stderr 并以状态码 1 退
出。
