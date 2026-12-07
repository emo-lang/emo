# emo-wasm

基于标准库 [`wasm`](../../docs/zh-CN/stdlib/wasm.md) 包编写的独立
WebAssembly 运行器。它运行 `emo build --target wasm` 发射的 WasmGC 模块——
这些模块 import 的二十扇 `emo` 门内建在包里——也运行该包方言覆盖范围内的
任何核心模块。

## 构建与运行

编译为原生二进制（默认 `c` 目标）：

```bash
cd projects/emo-wasm
emo build main.emo -o emo-wasm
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
emo build main.emo --target wasm -o hello-wasm
../../projects/emo-wasm/emo-wasm hello-wasm.wasm
Hello, world!
```

输出的字节与 `emo run --target wasm` 在编译器的 Node 宿主下打印的一致。运行
器是用 Emo 写的解释器：只打印的模块立刻跑完，而计算密集的循环大约只有 V8
的千分之一速度。wasm 的调用栈归解释器自己所有，不在进程栈上：装得下
262144 个栈帧——帧里打开的 block 与操作数槽各有自己的上限——越过的调用是
trap `call stack exhausted`，而 Node 宿主早在那之前就拒绝了。

## 用法

```text
emo-wasm [--dir HOST[::GUEST]]... <artifact.wasm> [ARG...]
```

- `--dir HOST[::GUEST]`（可重复）通过 WASI preview1 preopen 向模块授予
  宿主目录（guest 路径默认为 `/`）。默认不授予任何目录，不授予则无文件
  系统。
- `<artifact.wasm>` 之后的参数通过 WASI 的 `args_sizes_get` /
  `args_get` 传给模块（`argv[0]` 为工件文件名）。

运行器会加载、验证并实例化模块（若定义了 `start` 函数会在此运行），随后
按入口阶梯执行：

1. `_start` 导出
2. `main` 导出
3. 两者均不存在时，打印 `wasm.describe(module)` 的一行摘要

导出结果按 `value : kind` 逐行打印。WASI 的 `proc_exit` 退出码直接映射
为进程退出码，`emo` 宿主的 `abort` 也是（它向 stderr 打印 `ABORT: <message>`
并以 1 退出）；解码、验证、链接或 trap 错误输出到 stderr 并以状态码 1 退
出。
