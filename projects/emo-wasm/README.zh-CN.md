# emo-wasm

基于标准库 [`wasm`](../../docs/zh-CN/stdlib/wasm.md) 包编写的独立
WebAssembly 运行器。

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
为进程退出码；解码、验证、链接或 trap 错误输出到 stderr 并以状态码 1 退
出。
