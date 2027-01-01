# `wasm` 包

用 Emo 写的 WebAssembly 运行时——正如 wazero 是用 Go 写的运行时。它解码并验证二进制模块，然后执行它：一个骑在核心 spec 的 MVP 加符号扩展、饱和转换、批量内存、引用类型、多值返回五个扩展之上的解释器，同时覆盖并入 Wasm 3.0 的垃圾回收与类型化函数引用两个 proposal——递归组与子类型、struct、array、`i31`、`call_ref`，以及尾调用。这正是 `emo build --target wasm` 发射的方言，所以运行时跑得了编译器自己的工件，宿主门也在内（见下面的 `emo` 宿主）。MVP 方言的验收线是官方 spec 套件，而且已经到达：每条 `assert_malformed` 与 `assert_invalid` 的二进制用例都在正确的阶段被拒绝，供应商化的运行语料里每条 `assert_return` 与 `assert_trap` 都逐位精确应答(25135 条命令，零 pending，零 failed)。

包即边界：内脏住在 `internal/` 之下，别的包能看到的只有这个根。跨过边界的是句柄——模块句柄指认一个已加载的模块，实例句柄指认一次活的实例化——一切失败都以 `(R.error, reason)` 应答，从不 raise。

目标：`["c"]`。参考：[`docs/zh-CN/stdlib/wasm.md`](wasm.md) · 示例：`examples/wasm_demo`。

## 引入

`import "wasm"`，manifest 里钉住包：

```emo
deps {
  "wasm" = "0.1.0"
}
```

## 一条程序里的整条阶梯

```emo
case wasm.load(module_bytes(hex)) {
  (R.error, why) then { println("load " + why) }
  (R.ok, module) then {
    case wasm.instantiate(module, [("env", "log", -> (args Array[(Int64, Int64)]) {
      println("env log " + args[0][1].to_string())
      return wasm.i64(0)
    })]) {
      (R.error, why) then { println("inst " + why) }
      (R.ok, inst) then {
        case wasm.call(inst, "fac", [wasm.i64(10)]) {
          (R.error, trap) then { println("trap " + trap) }
          (R.ok, results) then {
            case wasm.as_i64(results[0]) {
              (R.ok, v) then { println("fac(10) = " + v.to_string()) }
              (R.error, why) then { println(why) }
            }
          }
        }
      }
    }
  }
}
```

## 表面

```emo
wasm.decode(data Bytes)                       // (Bool, String, Int64, String)——诊断判定
wasm.load(data Bytes)                         // (R, Int64)——验证 + 物化;模块句柄
wasm.instantiate(module Int64, imports Array[(String, String, Block)])  // (R, Int64)——实例句柄
wasm.call(inst Int64, name String, args Array[(Int64, Int64)])          // (R, Array[(Int64, Int64)])
wasm.get_global(inst Int64, name String)      // (R, (Int64, Int64))
wasm.register_instance(inst Int64, name String)  // Int64——绑进 import 命名空间
wasm.describe(module Int64)                   // String——一行计数摘要
wasm.read_memory(inst Int64, ptr Int64, len Int64)   // (R, Bytes)
wasm.write_memory(inst Int64, ptr Int64, data Bytes) // (R, Int64)——写入的字节数
```

`decode` 是判定报告者——`(ok, phase, offset, message)`，phase 是 `"malformed"` 或 `"invalid"`——给想要字节偏移写明白的工具。`load` 是执行面骑的那扇门。

## 值模型

一个 wasm 值是一对 `(kind, bits)` `Int64`——运行时自己的位模式模型，在这里一次写清：

| kind | 含义 | `bits` 携带 |
| --- | --- | --- |
| 127 | `i32` | 无符号 32 位模式 |
| 126 | `i64` | 全 64 位模式 |
| 125 | `f32` | 无符号 32 位模式 |
| 124 | `f64` | 全 64 位模式 |
| 112 | `funcref` | 函数索引，null 为 `-1` |
| 111 | `externref` | 宿主值，null 为 `-1` |
| 107 | `structref` | struct 在 GC arena 里的地址 |
| 106 | `arrayref` | array 在 GC arena 里的地址 |
| 108 | `i31ref` | 31 位值 |
| 113 | `nullref` | `-1` |

引用值以它的具体 kind 出现——any 层级的 null 无论静态类型是哪种可空类型，都是 `nullref` 那一行;`extern.convert_any` 的包装以偏移量的形式骑在 kind 上(`kind_name` 把它叫作 `externref`)，于是经 `any.convert_extern` 的往返就是恒等。arena 在程序的整个生命期里只增不减：没有回收，这是模块与实例句柄自己的先例。

是位模式，不是数：这是 NaN 载荷在 load、store、`reinterpret` 之间逐位存活的唯一方式。构造器造一个，读取器读回来：

```emo
wasm.i32(v Int64)          wasm.i64(v Int64)
wasm.f32(v Float64)        wasm.f64(v Float64)
wasm.i32_from_bits(bits Int64)   // 精确模式构造器,
wasm.f32_from_bits(bits Int64)   // 给 NaN 载荷与逐位精确的活
wasm.f64_from_bits(bits Int64)

wasm.as_i32(v) (R, Int64)  // 带符号读出——i32 走它的 32 位二进制补码,
wasm.as_i64(v) (R, Int64)  // 浮点走自己的模式;kind 不符即错误
wasm.as_f32(v) (R, Float64)
wasm.as_f64(v) (R, Float64)
```

## 宿主接口

`instantiate` 的第二个实参是宿主表——`(module, name, fn)` 三元组，其闭包伺候模块的函数 import。签名统一：闭包收实参数组(`Array[(Int64, Int64)]`)，应答一个值;签名无结果的 import 看到返回值被丢弃，想要多于一个结果的 import 无法由这张表伺候(链接拒绝)。

解析序：显式表最先，然后是内建宿主(`wasi_snapshot_preview1`、`spectest`、`emo`，依次)，再是 register 命名空间(`register_instance`)——所以一条 `("spectest", "print_i32")` 条目会为那个 import 覆盖内建宿主。

这张表对自身严格：每条条目必须指认被实例化模块的一个 import——什么都没指认的条目是调用者的笔误，链接会拒绝它(`host function `env.log` matches no import of this module`)，而不是默默带着它。

重入是契约的一部分：宿主闭包可以在外层调用存活期间回调进本包。每一个驱动机器的门面入口——`call`，以及 `instantiate` 的 start 段——都会在运行前保存操作数栈顶与当前实例，运行后原样交还，于是重入的调用在调用者的操作数栈顶上建自己的帧，外层调用的帧毫发无损。store 走实例的 record，从不走副本：只要实例不是正在运行的那一个，它的 record 就是当前值——离开时写回、进入时读出——于是重入到下层实例上的调用看得见外层运行已经 drop 或增长过的东西，它自己的改动也留得下来。经宿主闭包做同实例递归是最深的形状，它也能跑(`host-reentry-fixture.emo`)。

只有一个入口保持关闭：`instantiate` 的 import 解析步里不运行任何代码，在那一步提供的宿主闭包永远不会被调用——没有可以借道重入的东西。

## 内存

`read_memory` 与 `write_memory` 是宿主进出实例 0 号线性内存的门，像 store 自己的访问器一样先查边界——越界区间以 `(R.error, "out of bounds memory access")` 应答。它们是数据双向穿行而不必借道导出函数的路：demo 写下 `"EMO"`，模块的 `i32.load8_u` 读回 `'E'`;模块存到 16，`read_memory(inst, 16, 4)` 读回来。

## 句柄与寿命

模块与实例句柄是包自己表里的索引;没有东西释放它们，一个程序的 wasm 状态与程序同寿。一个模块加载一次、实例化多次;`register_instance` 把一个实例的导出发布给后来加载的模块——这正是两个模块链接的方式(语料的 `linking.wast` 家族就在考它)。

## 独立运行器：`projects/emo-wasm`

直接执行 `.wasm` 工件由独立项目
[`projects/emo-wasm`](../../../projects/emo-wasm/README.zh-CN.md)
承担，不再作为 `emo` 工具链子命令：

```bash
cd projects/emo-wasm
emo build -t c main.emo -o emo-wasm
./emo-wasm demo.wasm
```

运行器加载、验证并实例化模块——它的 start 函数在此运行，spec 就是这么说的——然后走入口阶梯：先 `_start` 导出，再 `main`，两者都不指认的模块应答一行 `describe` 摘要(初始化就是在运行它)。结果按运行时的 `value : kind` 格式逐行打印。一切失败——坏工件、链接失败(原因里带着 import 的名字)、trap——都以原因落到 stderr 并以退出码 1 收场。它跑的就是 `emo build --target wasm` 构建出的东西:`examples/hello_world` 的 `main.wasm` 在它底下打印 `Hello, world!`，与编译器的 Node 宿主打印的字节一致。

## WASI：其他工具链的模块赖以运行的一环

内建宿主长出了 `wasi_snapshot_preview1`——真实工具链(clang/wasi-sdk、`rustc --target wasm32-wasip1`)发射的表面。二十三个函数已实现;命名空间里其余一切在链接时以函数名拒绝——没有哑根：

| 函数 | 应答 |
| --- | --- |
| `args_sizes_get`、`args_get` | argv(`wasm.set_wasi_args`，`emo-wasm` 将多余实参传入并以工件文件名作为 `argv[0]`) |
| `environ_sizes_get`、`environ_get` | 空环境 |
| `proc_exit(code)` | 解卷;`emo-wasm` 将代码映射为进程退出码 |
| `fd_write` | fd 1 和 2 走进程输出通道，iovec 字节原样;已打开文件走 os 门;目录 EISDIR,fd 0 EBADF |
| `fd_read` | 按 iovec 总长做一次 os 读，字节按序散回;目录 EISDIR,fd 1/2 EBADF,fd 0 读进程 stdin |
| `fd_close` | stdio 成功;preopen 的槽位打洞(授予只是名字映射);已打开文件经 os 门关闭 |
| `fd_seek` | stdio ESPIPE;已打开文件经 `os_lseek` 门寻位(whence 0/1/2) |
| `fd_fdstat_get` | fd 0/1/2 应答字符设备带全权;目录应答 filetype 3，文件应答 filetype 4 带其 append 旗标 |
| `random_get` | 经 `rand` 包的 OS 熵(真 hello world 里 Rust 的 `RandomState` 就靠它播种) |
| `clock_time_get` | realtime 应答纪元纳秒——墙钟 door 的毫秒分辨率，末六位为零——monotonic 应答 `time.mono()` 的纳秒读数原样;未知 clock id(含 cpu 时钟)与越界结果指针 EINVAL |
| `sched_yield` | 成功 |
| `fd_prestat_get`、`fd_prestat_dir_name` | preopen 表的发现环：`{pr_type, pr_name_len}`，然后授予的 guest 名;合法但非 preopen 的 fd 回 ENOTDIR |
| `path_open` | 在目录 fd 的树内打开——只读、写(建+截断，即 stdio 的 "w" 形状)、追加，或 DIRECTORY oflag 打开目录本身(开前一次 stat，对文件答 ENOTDIR);词法解析，越出授予根即 ENOTCAPABLE;双向打开、EXCL、APPEND 之外的 fdflags 位一律 EINVAL |
| `fd_readdir` | 目录项按序列出，24 字节 dirent 加名字，整条目入缓冲;调用者的 cookie(上次见到的 d_next，0 起)续走;d_ino 0，d_type UNKNOWN——类型通道是 `path_filestat_get` |
| `fd_filestat_get` | fd 的 64 字节 filestat:filetype、append 旗标、size、三个时间(墙钟 door 毫秒分辨率放大到纳秒);stdio 答字符设备，size 0、时间 0 |
| `path_filestat_get` | 按路径 stat，同一切路径调用一样在 dirfd 下解析;lookupflags 的 symlink-follow 位必带(门不带 lstat) |
| `path_create_directory`、`path_remove_directory`、`path_unlink_file` | 突变走 os 门，与一切路径调用一样在 dirfd 下解析 |
| `path_rename` | 两侧各在自己的 dirfd 下解析，中间一扇 os rename;跨文件系统答 EXDEV |

文件系统就是 preopen 授予，而授予是显式的：`emo-wasm --dir HOST[::GUEST] app.wasm`(可重复，guest 名默认 `/`)，或嵌入方的 `wasm.set_wasi_preopens`——默认为空，不授予就没有文件系统。解析在授予内做词法走查：".." 爬不出 fd 所来自的 preopen 根(越界答 ENOTCAPABLE)，不点名任何 preopen 的绝对路径同样拒绝。每个调用骑一扇 os 门——open、read、write、seek、close、list、stat、mkdir、rmdir、unlink、rename——所以基座是 os 包自己的 POSIX 语义，不是第二套文件故事;编译到 wasm 的方向经 `wasi:filesystem`(`emo build --target wasm --wasi`)说同一套语义。

解析序：显式宿主表最先(调用者可覆盖任何 `wasi_snapshot_preview1` import)，然后 wasi 宿主，再 `spectest`，再 `emo`，再 register 命名空间。import 签名对着表逐项检查——签错的 import 什么都绑不上。errno 值是 preview1 的编号，按 `wasi/wasip1.h` 的拼法(EBADF 8、EINVAL 28、EEXIST 20、EISDIR 31、ENAMETOOLONG 37、ENOENT 44、ENOSYS 52、ENOTDIR 54、ENOTEMPTY 55、EPERM 63、ESPIPE 70、XDEV 75、ENOTCAPABLE 76)，由包的 fixture 钉死——落地文件半边的这一环同时纠正了 ENOSYS 与 ESPIPE，它们此前对真表偏了一位。

## `emo` 宿主：编译器自己的门

`emo build --target wasm` 构建的模块从名为 `emo` 的模块 import 它的运行时——也就是 [`demo-targets.md`](demo-targets.md) 的 `wasm` 一节表出的二十扇门。包把这个宿主内建了进来，沿 `spectest` 与 wasi 的先例:`src/emo_codegen/wasm/wasm_host.mjs` 是参考实现，`internal/emo_host.emo` 是它的 Emo 孪生，骑在 os、file、`rand`、`time` 几扇门上。显式宿主表仍然最先解析，所以嵌入方可以在那里覆盖任何一扇门——多结果的那些除外，表里的一值闭包伺候不了它们(链接拒绝该覆盖)。

两个宿主的文件门都骑同一张授予表——`wasm_host.mjs` 吃 `--dir HOST[::GUEST]` 旗(与 runner 同一拼法)，孪生吃 `wasm.set_wasi_preopens`;不授予就没有文件系统，路径门在触碰宿主之前以 `not granted (no grant was given)`——或点出已授什么的 `not granted (the grants cover …)`——作答。`emo run --target wasm` 只把它自己在命令行收到的 `--dir HOST[::GUEST]` 旗转给宿主——默认一个也不传，因此 `emo run` 默认与 `emo-wasm` 和直接运行 `node wasm_host.mjs` 一样以无授予拒绝。在 `emo run` 上显式传 `--dir .` 可授予当前工作目录，传 `HOST::GUEST` 可把宿主目录挂到指定 guest 路径；`--dir` 也可与 `--target wasm --wasi` 同用，此时转给 `wasmtime run`。

模块必须按编译器的样子逐一声明每扇门。未知的名字以 ``unknown import `name` `` 让链接失败;参数个数不同、kind 不同、该答一对的门只声明单个结果，或者把一扇门 import 成 global，一律应答 `incompatible import type`。

交换协议照旧是编译器的那一套：字符串实参以 `(ptr, len)` 进入导入方实例的内存，syscall 应答 `(tag, size)`——tag 0 成功、tag 1 出错——它的 payload(内容，或整条原因文本)等着 guest 的 `fetch(buf, cap)`，后者按缓冲装得下的量拷贝。没有东西在等时调用 `fetch` 是 trap `fetch without a pending answer`;落在内存之外的字符串区间是 `out of bounds memory access`。描述符是宿主自己的，经一张表来看:0、1、2 是进程的 stdio，文件从 3 起计数且号码从不复用，未知的那类应答 `os: read: Bad file descriptor` 诸如此类——os 与 file 门自己的原因，正是参考宿主拼出的那些文本。`float_str` 把答案写在固定暂存区 60000(guest 的 bump 分配器从 65536 起)，拼法与解释器、`c` target 及参考宿主一致。`abort` 向 stderr 打印 `ABORT: <message>`，并以 `emo-wasm` 转成退出码 1 的退出信号作答。

`emo-host-fixture.emo` 钉住这个宿主:手工编码的 guest 走遍每扇门、各种拒绝，以及一次覆盖。

live check：`rustc --target wasm32-wasip1` 的 hello world——真 wasi-libc——经运行时打印，argv 计数与 `process::exit` 的退出码一路骑通;播种 HashMap 的模块经 `random_get` 应答。WASI 的 stdout 就是进程输出通道：先打印再退出(或 trap)的模块，字节照样送达。

## 一致性

供应商化的 spec 套件随包同住：

```bash
cd stdlib/registry/wasm/0.1.0
dune test          # 两个语料的 smoke 切片
dune build @wasm_spec   # 全部 3456 条二进制模块用例(解码器/验证器)
dune build @wasm_runs   # 全部 25135 条运行命令(解释器,约 1 分钟)
```

`devtools/vendor-wasm-spec` 从钉住版本的 spec checkout 重出用例清单;钉住的修订与许可证住在包的 `testdata/README.md` 里。这个版本早于垃圾回收与函数引用两个 proposal，所以这两样由包自己的 fixture 钉住——`gc-fixture.emo` 钉类型模型，`emo-host-fixture.emo` 钉宿主——再加上真正要紧的那个证明:`projects/emo-wasm` 跑 `emo build --target wasm` 构建出的东西，打印的就是 Node 宿主打印的东西。

## 它不是什么

- **不回收。**struct 与 array 住在一片只增不减的 arena 里，与程序同寿——这是模块与实例句柄自己的规则。无界分配的长跑程序随之增长。
- **没有异常处理、SIMD 执行、线程、memory64、多内存。** 异常处理、线程、memory64 与多内存仍在解码处拒绝，`exn` 堆类型也在其列。GC 语料的向量数组会用到 `v128` 值类型和 `i32x4.extract_lane`，这两项可以解码与验证；向量指令的执行本身仍不在范围内。
- **宿主侧看不到 GC 对象的内部。**struct 或 array 结果以它的 `(kind, bits)` 对跨过边界;没有供宿主读字段的访问器。
- **解释器，解释器的速度。** 模块加载时其代码一次性解码为一条平坦的指令流——不再重扫，也不再每步新建 reader——所以一条手写指令约四分之一微秒，编译器构建的程序其装盒循环迭代约 0.04 毫秒（十万次这样的迭代在笔记本上约 3.6 秒）。
- **调用栈有上限。** 解释器把 wasm 的调用栈——栈帧、帧里打开的 block、操作数槽——放在自己的 arena 里，所以 wasm 程序的深度不再是宿主的：在 `projects/emo-wasm` 下，262136 帧深的普通递归能跑到底，而 Node 宿主早就拒绝了。这些 arena 有界——262144 个栈帧、524288 个打开的 block、16777216 个操作数槽——越过的调用是 trap `call stack exhausted`，绝不是段错误。
- **只有 `["c"]`，诚实声明。** 解释器在它跑的任何地方消费这个包;编译 target 是逐字节验证过的(demo 的金测逐字节一致)。
