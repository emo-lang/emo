# 各 target 的运行方式

本文用一个脚手架项目 `demo` 走遍所有编译 target，说明每个产物如何运行。解释器不是 target：`emo run` 直接把模块树交给求值器，而 `emo build` 为指定 target 产出文件——`c`、`ocaml`、`typescript`、`browser`、`wasm`、`beam`、`riscv64`。每次构建都必须点名 target：`-t`/`--target` 是必填项。

以下命令均在参考主机上端到端跑通（Node 26、OTP 29、QEMU 11.1、clang 21）。

## 脚手架

```console
$ emo new demo
created demo — next: cd demo && emo run main.emo, or emo test
```

生成的结构：

```
demo/
├── package.emo        # name、version、targets、deps
├── main.emo           # 入口:打印 src.lib.greet("world")
├── src/lib.emo        # greet——模块 `src.lib`
├── test/greet.emo
└── .gitignore         # .emo-build/
```

包根下每个 `.emo` 文件都是位于其路径上的模块，所以 `src/lib.emo` 就是模块
`src.lib`，`main.emo` 通过 `src.lib.greet` 调用它。

`package.emo` 初始为 `targets = ["ocaml", "c"]`。这个字段有两个作用：该包作为**依赖**被别人使用时，目标不在列表里的构建会在发射前被解析门拒绝；`emo emoji build` 也只构建列表里的 target。直接对项目自己的入口执行 `emo build --target X <entry>` 不受它阻挡——下面七个 target 都能用默认脚手架直接构建。要让包在所有后端可构建，就声明全部：

```emo
targets = ["ocaml", "c", "typescript", "browser", "wasm", "beam", "riscv64"]
```

构建前先按 target 检查环境：

```console
$ emo doctor
emo v0.26.1018-alpha
stdlib: embedded in the binary
c:          ok (Apple clang version 21.0.0) — compiles and runs
ocaml:      ok — ocamlfind with the unix and ssl packages found
typescript: ok (v26.12.0)
browser:    ok (v26.12.0)
beam:       ok
wasm:       ok v26.12.0 — `emo run --target wasm` runs it
riscv64:    ok (QEMU emulator version 11.1.2)
```

## 七个 target 一览

| Target | 构建 | 产物 | 运行 |
| --- | --- | --- | --- |
| 解释器（非 target） | 无 | — | `emo run main.emo` |
| `c` | `emo build --target c main.emo` | 原生可执行文件 `main` | `./main` |
| `ocaml` | `emo build --target ocaml main.emo -o demo-ocaml` | 原生可执行文件 | `./demo-ocaml` |
| `typescript` | `emo build --target typescript main.emo -o demo-ts` | 单文件 `demo-ts.ts` | `node demo-ts.ts` |
| `browser` | `emo build --target browser main.emo -o app` | `app.js` 加一个加载它的 `index.html` | 在浏览器里打开 `index.html` |
| `wasm` | `emo build --target wasm main.emo -o demo-wasm` | `demo-wasm.wasm` | 提供 `emo` imports 的 JS 宿主(`emo run --target wasm` 用随编译器走的宿主在 Node 下运行) |
| `beam` | `emo build --target beam main.emo -o demo` | `demo.core` + `demo.beam` | `erl -noshell -pa . -eval 'demo:main(), ...'` 或 `emo run --target beam` |
| `riscv64` | `emo build --target riscv64 main.emo -o demo-riscv` | freestanding ELF | `qemu-system-riscv64 ... -kernel` 或 `emo run --target riscv64` |

## 解释器

```console
$ emo run main.emo
Hello, world!
$ emo test
ok test.greet.test_greet
1 test, 1 passed
```

`emo run` 直接对模块树求值，不产生产物。文件之后的词就是程序自己的 `os.argv`——`emo run main.emo x y` 回答 `["main.emo"; "x"; "y"]`，argv[0] 是文件名，与编译产物 argv[0] 是它被调用的路径同理(开头的 `--` 是选项分隔符，会被吃掉);`--target` 的产物拿不到参数。`emo build` 的 `--target` 不是运行方式；`emo run --target` 支持 `riscv64`、`wasm` 和 `beam`。

有一个标志属于解释器自己的运行：`emo run --curfew SECONDS` 给这次求值一个墙钟截止。程序经标准库的 `time` 包读时钟，但失控的程序不必配合——所以结束它的截止住在这里、住在工具链里：求值器每 65,536 步检查一次截止，过了截止，运行以退出码 124(与 `timeout(1)` 同一个数)结束，stderr 带着裁定。`--target` 的产物不使用 curfew，而 `--curfew` 与 `--target` 同时给出会被拒绝。这个标志为 playground([`projects/emo-playground`](../../projects/emo-playground))而存在——它的服务器给每次提交一个;其余场景不被要求使用它。

## `c`

```console
$ emo build --target c main.emo  # 输出名默认取入口的文件名 stem：main
built main
$ ./main
Hello, world!

$ emo build --target c main.emo -o demo-c
$ ./demo-c
```

产物是独立原生二进制，不需要 OCaml runtime，唯一要求是系统 `cc`。生成的 `main.c`、`emo_c_runtime.c/.h` 和按内容哈希命名的缓存都在 `.emo-build/` 下；程序未变时复用 `cache-*` 并报告 `(cached)`。

## `ocaml`

```console
$ emo build --target ocaml main.emo -o demo-ocaml
built demo-ocaml
$ ./demo-ocaml
Hello, world!
```

该 target 需要 OCaml 工具链：`ocamlfind` 加 `unix`、`ssl` 两个包（opam switch 具备）。`emo` 把 `main.ml` 和 `emo_ocaml_runtime.ml` 写进 `.emo-build/`，先编译 runtime，再用 `-open Emo_ocaml_runtime` 链接程序。它是唯一在 `cc` 之外还需要另一套工具链的 target。

## `typescript`

```console
$ emo build --target typescript main.emo -o demo-ts
built demo-ts.ts
$ node demo-ts.ts
Hello, world!
```

产物是一个自包含的 `.ts` 文件：TypeScript runtime 前导加程序本身。没有 `tsc` 步骤，也没有 `package.json`；由 Node 自带的类型剥离运行（Node 22.6 起可用 `--experimental-strip-types`，23.6 起默认开启）。运行时是 Node 宿主——进程、socket、HTTP 都可用——而 `dom_*` 系列会被按名拒绝。

## `browser`

```console
$ emo build --target browser main.emo -o app
built app.js
wrote ./index.html
$ open index.html
```

构建会在 bundle 旁边写出 `index.html`：它挂载 `#emo-root`，按 bundle 自己的文件名引入它，所以产物可直接在浏览器打开。若目录里已有 `index.html`——自定义样式的页面或测试用的页面——那是作者的，保持原样不改写。

它写出的就是最简页面，也是自己写页面时照抄的形状：

```html
<!doctype html>
<html>
  <body>
    <div id="emo-root"></div>
    <script src="app.js"></script>
  </body>
</html>
```

- 产物是普通脚本：没有 `import`、没有 `require`、不碰 `process`。用 `<script>` 引入即执行。
- 页面宿主提供 `document`/`window`、按行缓冲的 `console` 输出，以及十六个 `dom_*` 调用。挂载点是 `#emo-root`，没有则退回 `document.body`。
- 构建需要 Node >= 22.13，用 `module.stripTypeScriptTypes` 剥掉 bundle 里的类型；浏览器本身不需要任何东西。
- 进程（`do`、`<-`、`receive`）和 `dom_*` 之外的 runtime 能力都会在发射时以点名诊断拒绝。服务端渲染走 `ui_ssr`，不需要这个 target。

## `wasm`

```console
$ emo build --target wasm main.emo -o demo-wasm
built demo-wasm.wasm
$ ls demo-wasm.*
demo-wasm.wasm
```

产物是一个 **WasmGC** 模块（值用 GC struct/array 表示）。它不是 WASI 可执行文件：打印、异常、浮点格式化和文件系统都是宿主 import，模块恰好有这些：

| Import | 签名 | 用途 |
| --- | --- | --- |
| `emo.println` | `(i32 ptr, i32 len) -> ()` | 从线性内存打印一行 |
| `emo.abort` | `(i32 ptr, i32 len) -> ()` | 未捕获异常 / abort |
| `emo.float_str` | `(f64) -> (i32 ptr, i32 len)` | 按 `%g` 规则把浮点格式化进内存（scratch 固定在 60000） |
| `emo.file_read` | `(i32 ptr, i32 len) -> (i32 tag, i32 size)` | 读整个文件；应答等 `fetch` 取走 |
| `emo.file_write` | `(i32 ptr, i32 len, i32 dptr, i32 dlen) -> (i32 tag, i64 count)` | 写文件；应答等 `fetch` 取走 |
| `emo.fetch` | `(i32 buf, i32 cap) -> i32` | 把暂存的应答拷进 guest 的缓冲 |
| `emo.os_open` | `(i32 ptr, i32 len, i32 mode) -> (i32 tag, i64 fd)` | 打开描述符（0 读、1 写、2 追加） |
| `emo.os_read` | `(i64 fd, i64 n) -> (i32 tag, i32 size)` | 读至多 n 字节；空串即文件尾 |
| `emo.os_write` | `(i64 fd, i32 dptr, i32 dlen) -> (i32 tag, i64 count)` | 向描述符写 |
| `emo.os_close` | `(i64 fd) -> (i32 tag, i64 zero)` | 关闭描述符 |
| `emo.os_list_dir` | `(i32 ptr, i32 len) -> (i32 tag, i32 size)` | 列目录；NUL 分隔的名字流，按字节序排序 |
| `emo.os_mkdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | 建目录 |
| `emo.os_rmdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | 删目录 |
| `emo.os_unlink` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | 删文件 |
| `emo.os_rename` | `(i32 optr, i32 olen, i32 nptr, i32 nlen) -> (i32 tag, i64 zero)` | 重命名 |
| `emo.os_getcwd` | `() -> (i32 tag, i32 size)` | 工作目录 |
| `emo.os_chdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | 切换工作目录 |
| `emo.rand_bytes` | `(i64 n) -> (i32 tag, i32 size)` | 从宿主熵源（Node 的 CSPRNG）取 n 字节，经 `fetch` 取走 |

每个 syscall 都回答 `(tag, …)`——tag 0 成功、tag 1 出错——并把 payload（文件内容，或整条错误原因 `file: cannot read …: …` / `os: …: …`，由宿主拼好）暂存起来，等 guest 的 `fetch` 调用把它拷进 guest 自己 bump 出来的缓冲。描述符由宿主持有；0/1/2 是 stdio，文件从 3 起。

导出只有 `main`（入口，实例化后调用）和 `mem`（宿主解码字符串所需的线性内存；guest 的 bump 分配器从 65536 起，页 0 留给宿主）。因此运行它意味着自己提供 `emo` 宿主——或者直接 `emo run --target wasm main.emo`：构建后在 Node 里用随编译器走的宿主运行（`emo doctor` 会报告 Node 是否在位）。

```console
$ emo run --target wasm main.emo
Hello, world!
```

文件系统各门**骑在授予门后**——随编译器走的宿主吃 `--dir HOST[::GUEST]` 旗（与 runner 同一拼法：`HOST` 是同位挂载，`HOST::GUEST` 是改道），每个路径门在触碰 Node 之前就以 `not granted (no grant was given)`——或点出已授什么的 `not granted (the grants cover …)`——拒绝。`emo run --target wasm` 传给它 `--wasi` 那条腿给 wasmtime 的同一个授予：工作目录挂在 guest 根上（`--dir <cwd>::/`），模块的相对路径就地在运行处解析，绝对路径也出不了这棵树;`wasm` 包里的 Emo 孪生骑同一张表，答同样的句子。

用 Emo 写的运行时不用 Node 也能跑同一个工件：`wasm` 包内建 `emo` 宿主，它的独立运行器是 `projects/emo-wasm`。

```console
$ cd projects/emo-wasm && emo build --target wasm main.emo -o emo-wasm
$ ./emo-wasm /path/to/demo-wasm.wasm
Hello, world!
```

手写宿主只需实现上面的 import；最小的那版只覆盖每个模块都需要的三个（`run-wasm.mjs`）：

```js
import { readFile } from "node:fs/promises";

const bytes = await readFile(process.argv[2]);
const module = await WebAssembly.compile(bytes);
let mem;
const dec = new TextDecoder();
const instance = await WebAssembly.instantiate(module, {
  emo: {
    println: (ptr, len) => {
      process.stdout.write(dec.decode(new Uint8Array(mem.buffer, ptr, len)) + "\n");
    },
    abort: (ptr, len) => {
      console.error("ABORT: " + dec.decode(new Uint8Array(mem.buffer, ptr, len)));
      process.exit(1);
    },
    float_str: (f) => {
      const encoded = new TextEncoder().encode(String(f));
      new Uint8Array(mem.buffer, 60000, encoded.length).set(encoded);
      return [60000, encoded.length];
    },
  },
});
mem = instance.exports.mem;
instance.exports.main();
```

```console
$ node run-wasm.mjs demo-wasm.wasm
Hello, world!
```

要点：

- 宿主必须支持 **WasmGC**（Node 22+ 的 V8 默认支持）。只支持 MVP 或只有 WASI 的运行时跑不了这个模块。
- `mem` 在实例化之后才存在，而 `start` 段在实例化期间执行。宿主回调要放在闭包变量后面，等 `WebAssembly.instantiate` 完成后再赋值。
- **文件系统就是宿主自己的**：`file`、`os` 的 fd/目录半边、`bufio` 与 `rand` 经 syscall 运行，错误原因与 `ocaml`、`c` target 逐字节一致——在授予之内；落在授予之外的路径在触碰宿主之前以 `not granted` 拒绝。没有 argv、也没有网络——需要 socket（`net`、`http`）或 FFI（`sqlite3`）的包仍被解析门拒绝；`os` 的进程半边（`fork`、`execv`、`waitpid`、`pipe`、`getpid`、`getppid`、`_exit`）在调用点 raise 并点名能力：WasmGC 模块没有进程可 fork。
- **第二个引擎为形状背书**：每个 wasm golden 都经 wasmtime CLI 编译验证（`devtools/wasmtime-smoke.sh`——cranelift 的验证器走完整模块：GC 类型层级、multi-value 签名、块嵌套）。执行宿主仍是 Node；wasmtime CLI 供不了非 WASI 模块需要的自定义 `emo` import。
- 仓库里的 `wasm` 包是这个 Node 宿主的 Emo 孪生：跑同一套 WasmGC 方言的解释器，二十扇 `emo` 门内建。`projects/emo-wasm` 是它的独立运行器，输出与本页各次运行一致。

## `wasm --wasi`（标准运行时之门）

```console
$ emo build --target wasm --wasi main.emo -o demo-wasi
built demo-wasi.wasm
$ wasmtime run -S cli -W component-model-more-async-builtins=y --dir .::/ demo-wasi.wasm
Hello, world!
```

`--wasi` 把同一个 WasmGC 模块包进 **WASI 0.3 command component**——一个真正的 `wasi:cli/run@0.3.0` 组件，任何 WASI 0.3 运行时都能执行（wasmtime 46+；`-S cli` 打开 CLI 宿主，`-W component-model-more-async-builtins=y` 打开 stdio 循环所依赖的同步 stream 内建）。Node 彻底退出舞台：打印、abort、退出码都走标准 `wasi:cli` 的 stdio/exit 门与原生 stream。

导入表从二十个 `emo.*` 门缩减为 **30 个标准门**：

| 导入 | 用途 |
| --- | --- |
| `wasi:cli/stdout` + `stderr` | `write-via-stream`——每行打印走一个完整 stream 循环 |
| `wasi:cli/exit` | `exit-with-code`——退出码传递给 shell |
| `wasi:filesystem/types` | descriptor 资源、open-at、目录项流、单字符串目录变更 |
| `wasi:filesystem/preopens` | `get-directories`——路径解析所锚定的 preopen 表 |
| `wasi:random/random` | `get-random-bytes`（短返回自动循环） |
| `wasi:cli/environment` | `get-environment`、`get-arguments`、`get-initial-cwd` |
| `wasi:clocks/system-clock` | `now`——`instant` 记录（s64 秒、u32 纳秒），墙钟的毫秒由它合成 |
| `wasi:clocks/monotonic-clock` | `now`——mark，一个平铺的 u64 纳秒 |

外加 canon ABI 供给的 guest 侧内建：`stream.new`/`read`/`read-dir-entries`/`write`/`drop-*`、`future.read`/`drop-readable`，以及 descriptor 的 `resource.drop`。

注意：

- 宿主**必须**是 `wasmtime run -S cli`（或任何带 WASI 0.3 CLI 宿主的运行时）；`--dir` 授予文件系统。没有 `-S cli` 时门能链接但列表返回空。
- **guest 侧 `%g` 浮点格式化器完整渲染所有浮点**：node 宿主的 `floatStr`/`g6` 规则以 wat 级移植——整值 `x.0` 形式、1e-4 到 1e6 之间六位有效数字的 fixed 形式、区间外带符号两位指数的 exp 形式——与 Node 和 c 目标逐字节一致。
- **文件链端到端可用**：经 preopen 表到 `open-at` 的路径解析、stream 读/写循环、目录项扫描——`file`、`bufio`、`os` 的 fd/目录半区与 Node 和 c 目标逐字节一致。把项目目录映射为 guest 根(`--dir <dir>::/`;`emo run` 会替你做)：WASI 0.3 没有 cwd 概念——`get-initial-cwd` 在 wasmtime 下答 none——preopen 根是相对路径唯一的锚。
- `os` 的进程半边与 Node 宿主一致，调用即 raise。
- 金测：`test/emo_cli/emo_cli_test.ml` 的 `wasi_examples`(67 个 demo 与 Node 金测逐字节一致)，`devtools/wasmtime-smoke.sh` 的第二个 rung 执行同一清单。

## `beam`

```console
$ emo build --target beam main.emo -o demo
built ./demo.beam
$ ls demo.*
demo.beam  demo.core
```

- 编译器发射 Core Erlang 文本（`demo.core`），再调用系统 `erlc` 汇编成 `demo.beam`。`erlc` 必须在 `PATH` 上。
- BEAM 金测在 `PATH` 上的 `erl` 低于 OTP 25 时跳过：Ubuntu 22.04 的 Erlang/OTP 24 下编译出的程序会挂起（运行永不返回，由测试套件的 deadline 杀掉）。介于其间的 OTP 25..28 未验证；参考机为 OTP 29。
- **模块名是输出文件的 stem**（`erlc` 要求 `.core` 的 stem 等于模块 atom），且必须是合法的 BEAM atom：小写字母开头，后接字母、数字、`_` 或 `@`。用 `-o demo`，不要用 `-o demo-beam`；后者会以 65 退出并解释这条规则。
- 入口是导出的 `main/0`，这样运行：

```console
$ erl -noshell -pa . -eval 'demo:main(), erlang:halt(0).'
Hello, world!
```

`-pa .` 把当前目录加入 code path（所以 `demo.beam` 要在那里），`-noshell` 不进入交互 shell，`erlang:halt(0)` 显式结束 VM——没有它 `erl` 会一直挂着。BEAM 金测用的就是这条命令。

也可以一条命令构建并运行：

```console
$ emo run --target beam main.emo
```

它把模块写到 `.emo-build/emo_run.beam`（模块 atom 是 `emo_run`），然后执行上面的 `erl` 命令。

- 产物就是标准 `.beam`，可以直接放进 release，或被其他 Erlang/Elixir 模块调用 `demo:main()`。CLI 不生成 escript 或 release。
- Emo 的进程模型映射到 BEAM 原生进程（`do` → `spawn`、`<-` → `!`、`receive` → selective receive），所以这个 target 上的并发是真并发。`foreign def` 和 net/http 包目前会被拒绝；纯 Emo 的标准库包（包括 `slog`）都能跑。

## `riscv64`

```console
$ emo build --target riscv64 main.emo -o demo-riscv
built demo-riscv.elf
$ qemu-system-riscv64 -machine virt -nographic -kernel demo-riscv.elf
... OpenSBI 启动信息 ...
Hello, world!
```

或者一条命令完成“构建 + 启动”：

```console
$ emo run --target riscv64 main.emo
```

它把 ELF 写到 `.emo-build/emo_run.elf`，再执行上面的 QEMU 命令。

- 产物是 freestanding ELF：无 OS、无 libc、无默认 runtime。`println` 走 SBI console ecall。
- 运行时拒绝会打印 `emo runtime: …` 并让这次运行失败：镜像经 `virt` 机器的 test finisher 结束 QEMU，因此 `emo run --target riscv64`（以及手工执行的 `qemu-system-riscv64 … -kernel`）以 70 退出，与解释器上程序失败的退出码相同。在没有 finisher 的板子上，同一次拒绝经 SBI 关机。
- 构建需要 GNU cross binutils：`riscv64-unknown-elf-as`/`-ld` 或 `riscv64-elf-as`/`-ld`。开发循环需要 `qemu-system-riscv64`。
- 同一镜像能在真实 RISC-V 硬件上启动，OpenSBI 由板子提供；QEMU 只是开发循环的默认 runner，不属于 target 本身。
- 调用 `foreign def` 会在构建期以清晰诊断拒绝，标准库 `import` 同样被拒（E5014）：kernel profile 只在 `core` 之上构建。进程与 `Map` 也都会 lower 到金属端——`do`、`<-`、`receive` 跑在镜像自己的 green thread 上。

## 两个容易踩的坑

1. `.emo-build/` 是构建缓存目录。每次 `-o` 只是把缓存里的产物拷出来；如果改动没有生效，先删掉这个目录（脚手架已把它写进 `.gitignore`）。
2. `emo build --target typescript|browser|wasm|beam|riscv64` 不检查入口项目自己的 `targets` 列表，但会检查每个被 `import` 的**依赖**——没声明该 target 的包会在发射前以解析错误被拒绝。
