# EmoOS

一个用 Emo 写成的操作系统——内核、shell、用户程序同出一门语言，从上电走到提示符。EmoOS 是一个 xv6 量级的研究与教学系统：大到能在真实（或模拟的）RISC-V 硬件上跑真程序，小到可以通读全部源码。它是 Emo 单语言闭环的证明，也是这门语言经受的最狠试金石。

状态：pre-alpha。内核可在 QEMU 下启动、驱动自己的 16550A，并在 ecall 门后以 U-mode 运行用户程序——spawn、wait、经两个服务进程的控制台 I/O、失控程序被单独击杀、每个进程的分配都记在它自己的 arena 配额上，且每个进程的内存都是内核帧分配器的一段连续块，spawn 时一次取走、死亡时逐块归还——失控进程独自烧尽自己的配额，它周围的进程则在它的死讯两侧继续花各自的配额；区域尽头之上是屏幕 carve——内核整块且只发一次的 4 MiB 显示内存，在携带 cells 页令牌的 spawn 时交给机器的第一个全屏 pass，图案经 pass 自己的表写入、再从内核的那一半读回，第二个索取者得到的是拒绝；显示驱动在跑——一个 blk 服务形状的 virtio-gpu 进程，2D 路径全须全尾（建资源、把 carve 挂作 backing、scanout 0 指向它、按请求 transfer 与 flush），模式从设备读来、绝非常量，root 的 flush 冒烟把机器的第一批像素送上了显示器，设备自己的 OK 应答就是证明；机器的输入归一个服务——一个 virtio-input 进程，同时拥有串口的字节与合并进来的设备事件流（字节在前），设备的线路经 PLIC 接通、其事件与串口一样能唤醒机器，`input_read` 是桌面段的第一个动词；桌面段的提交与枚举已上线——`present` 在授权表首个条目（carve 的持有者）之后整帧提交 grant 点名的缓冲，`output_info` 按索引枚举输出，damage rect 从第一次落地就在；窗口的缓冲是一纸 grant——`win_new` 把一段连续运行映射进客户端自己的表（活表的 `sfence`），`win_close` 释放它，`present` 按行的 owner 与范围检查——合成器在合成：一个内核服务，其状态长于其实例（重启的代号、fs 血统），其栈的动词（`win_focus`、`win_move`）上线，其 blit 把窗口帧按栈的位置送进行，两个和在线上一致，金测的眼睛把显示器读回——监视器的 screendump 拿下 PPM，786,432 个像素逐一对着合成历史的并集校验——而内核自身在 Sv39 下运行于地址空间的高半区，用的是它在第一行代码之前用 Emo 为自己建好的页表，而每个用户进程都分页跑在自己的表上——镜像的代码与数据、它自己的栈与 arena、无 U 映射的内核——上下文切换在调度器的 pick 处换 `satp`；pass 的每一次 trap 都穿过 trampoline——入口把帧铺在内核选定的锚上而不是 pass 的 `sp` 处，过渡中换 `satp`，分派跑在内核自己的表和栈上；缺页是一次击杀，不是一个提问——报告指名遍历拒绝的地址，肇事者独自死掉，没有任何东西去填这页（demand paging 按决定出局）；关闭已被钉住：用户向内核地址的 store——映射在那里、只是无 U——死于遍历拒绝的权限，报告整名内核的高半区地址；而机器的末尾，分配器仍答出一整块物理连续的 64 KiB，每帧一个模式字全部读回——M6 将要的 DMA 缓冲；块设备在跑——一个用 Emo 写成进程的 virtio-blk 驱动，它的 virtqueue 与缓冲是分配器的一整块，现代布局经 `peek`/`poke` 协商；文件系统跑在它之上——一个服务，其权威态是磁盘（带挂载表的超级块、名字表、数据扇区），其内存在每次启动时从磁盘重建，整文件经门写穿、读回、列出、删除，还有一个在服务死亡时重启它的 supervisor——文件分毫不差，因为磁盘才是权威；shell REPL 接管机器的前台——一个说门的用户进程，在控制台与文件系统两个服务之上的八个命令，`counter` 命令从提示符启动机器的程序：一个作为用户趟的 EmoUI 控制台渲染器，列、行、文本、按钮的声明式树排进字符网格，经 Elm 循环随按键重画，每个字节都过门——敲 `poweroff` 结束引导，固件控制台只保留关机。M6 已完成：单语言闭包——内核、服务、shell、UI 同为一门语言，从上电到提示符——就是这台机器。任务追踪见 [`docs/TASKS.md`](docs/TASKS.md)。

English version: [`README.md`](README.md).

## 定位

- **xv6 量级——不是 FreeRTOS 量级，不是生产系统。** 软实时、协作式优先，叠加 tick 抢占（boot stub 给每个进程指派时间片；忙碌的应用不再冻住桌面）。硬实时与功能安全认证不在范围内；边界分析在 Emo 主树的 [`docs/rtos-assessment.md`](../../docs/rtos-assessment.md)。
- **核心价值是闭环。** 同一个编译器产出内核镜像与用户程序；shell 和控制台 UI 是 Emo + EmoUI。特权边界两侧没有第二门语言。

## 架构——结构化微内核

EmoOS 是 QNX 谱系的微内核：进程边界只画在故障隔离买得到的地方。

- **进程化**：设备驱动、文件系统、网络栈、shell、用户程序——大的、易崩的、第三方气质的代码。
- **不进程化**：调度器、trap 分发、分配器、syscall 分发——小而可信的核心代码，直呼函数。把它们进程化是白付消息税、买不到隔离。
- **边界可撤**。SV39 之前一切共享同一地址空间；某条服务间热路径量出来太贵，就合并回一个进程。"一切皆 IPC"的形态是缺陷不是特性——微内核的经典三病在这里都有常备解法：同地址空间下 IPC 就是函数调用加一次拷贝；记账按构造即精确；优先级经由投递每条消息的调度器流动。
- **资源记账**。内存按进程归因是构造保证的；拷入邮箱记发送方配额，拷入接收方堆记接收方；CPU 按进程计时。失控进程耗尽的是自己的配额——响亮地，且只伤自己。
- **send 时优先级捐献**。进程的有效优先级 = max(自身，所有等待者的优先级)。同步内核调用带超时；调度器掌握等待图、可检测环。
- **崩溃重启纪律**。每个服务区分权威状态与可重建状态：重启的文件系统服务从磁盘重建缓存，挂载表必须幸存。只有当"会丢什么"被显式声明时，重启才是安全的。

## 内存模型

- **每进程一个 arena 堆**。进程终止以 O(1) 回收整堆；消息跨堆拷贝。值语义可以放心分配，因为回收有界且确定。
- **内核无 GC——定案**。回收 = 进程死亡 + 有界缓存；长寿服务维持有界工作集。引入收集器只会让抢占更难，不会更容易。
- **物理内存走裸内存**。物理帧、页表、设备缓冲统一用 `Int64` 地址、`peek`/`poke` 和位掩码管理——无类型内存纪律，接受并圈养在固定层。

## 隔离路线

- **特权先行，地址空间后置**。用户程序先以 U-mode 越过 ecall 门；SV39 随后关闭窗口。
- **弱隔离窗口曾如实记录，绝不遮掩——如今已关闭**。从 user profile 落地（T4.1）到 SV39（T6.2），用户与内核共用一张平坦物理图：U-mode 执行不了特权指令——ecall 门是唯一受认可的门——但它的访存够得着内核 RAM、其他进程的内存与设备。窗口存在期间护着内核的是：门对每个指针参数的 supervisor 检查、拷贝语义、每进程配额。曾有的范围与关闭它的东西的完整账目：[`docs/isolation.zh-CN.md`](docs/isolation.zh-CN.md)。
- **SV39（M5）买到**：每进程独立地址空间；野写被 MMU 当场击毙而不是被内核吸收；每个服务边界背后都有硬件强制；所有用户 ELF 共用一个固定加载地址。
- **内核住在高半区**。每个内核地址都是物理地址加 `0xffffffc000000000`；内核在启动时用 Emo 为自己建 Sv39 页表——text 为 RX，rodata 为 R，其余 RAM 为 RW，再加它驱动的两个设备，以及通往 RAM 的监管者低位窗（无 U）——并在第一行代码之前就分页运行，把低半区整个留给用户。
- **每个用户进程跑在自己的页表上**。spawn 时建（boot pass 则在 stage 时建）：镜像的各段带 U（代码 RX、数据 RW——一个镜像的各 pass 共享它的页，这是第一个用户程序以来的 spawn 语义）、该进程自己的栈与 arena 块、cell 页，以及无 U 映射的整个内核高半区——trap 在任何一张表上都找得到内核的世界，而 U-mode 只找得到它自己的。上下文切换就是调度器的 pick：来槽的 space 字经 resolve 钩子，带上 fence 的 `satp` 换手，都发生在来进程第一次访存之前。trap 入口是 trampoline：每个地址空间都映射的一页、`stvec` 的家——用户代码运行时 `sscratch` 携带该 pass 的 trap 锚，内核代码运行时持哨兵 0，于是一次交换就选好路径、不花任何寄存器；用户 trap 在锚处铺帧（栈块底部的 scratch——绝不在 pass 的 `sp` 处），入口经同一对 resolve/write 换 `satp`，分派在内核自己的表和栈上跑，直到 resume 带回 pass 的表、寄存器与它自己的 `sp`，`sret` 回家。布局见 [`docs/sv39.zh-CN.md`](docs/sv39.zh-CN.md)。
- **内核服务把权威态与可重建态分开，死亡即重启**。文件系统是第一个拥有权威态的服务，这条线在这里第一次真正划下：磁盘持有超级块（挂载表在其中）、名字表与数据扇区，此外没有任何东西是权威的；服务的内存——副本、空闲图、请求簿记——在每次启动时从磁盘推导，对其他一切概不信任。每次改动都在发起它的请求之内写穿，一次写的提交点是一次扇区写——在字节之后、旧 extent 释放之前。内核服务独自死去的方式有两种——arena 耗尽（内核没有回收器，长寿的服务终会到那一步）或自己返回——两者汇入同一套机制：运行时的死亡钩子把死 pid 投给一个 supervisor 进程，它拒绝死实例留下的停靠客户端、把下一个实例生进同一块缓存块、停靠其 pid；窗口期的请求等待下一个实例而不是空转。设计笔记：[`docs/fs.zh-CN.md`](docs/fs.zh-CN.md)。

## 内核所踩的语言原语

- **`Atomic`——Box 的同步兄弟——住在 `core`**。只有顺序一致性；不暴露 memory order 参数。第一刀只覆盖 `Int64` 与 `Bool`：`load`、`store`、`exchange`、`compare_exchange`（返回 `(Bool, Int64)`）、`fetch_*` 家族，外加 `fence()`。对标量之外的类型原子操作直接拒绝。设计笔记：[`docs/atomics.md`](../../docs/atomics.md)。
- **每目标诚实**。解释器与 TypeScript / wasm 目标是精确空操作（协作单线程——顺序一致性平凡成立）；`c` 落到 `__atomic` 内建；`ocaml` 用它的 `Atomic` 模块、位运算以 CAS 环补足；BEAM 落到运行时的 `atomics` 数组——全集，按位 `fetch_*` 以比较并交换环补足；`riscv64` 是真主场——`amoswap`、LR/SC、`fence`。
- **`peek8`/`poke8`/`peek64`/`poke64` 定义上就是 volatile**——永不消除、互不重排。字节线骑在 `Byte` 上（无符号，0–255），字线用 `Int64`；`poke` 不回答值。`riscv64` 准入——程序拥有地址空间——其余托管目标按名拒绝（E4028）。设计笔记：[`docs/raw-memory.md`](../../docs/raw-memory.md)。
- **riscv64 Stage B 是前置条件，不是优化**。动态值模型下每个 `Int64` 都是装箱的堆单元：一次 MMIO 读分配一个永远无人回收的 cell，轮询循环会烧穿堆。类型特化让 `Int64` 走寄存器，只在逃逸点装箱（容器元素、字段、闭包捕获、消息、动态调用边界）。
- **ISR 纪律：中断体内零分配**。预分配环形缓冲走裸内存；ISR 只做 ack、入队、唤醒——排水是进程的事。

## 机器

- **Boot profile A，整个路线图期间固定**。OpenSBI 以 S-mode 在 `0x80200000` 进入内核，携带 hart id 与 DTB；非 boot hart 永久 park。单 hart；SMP 挂起。
- **QEMU `virt` 是开发环**；同一镜像可跑在真实 RISC-V 硬件上。`./run.sh` 启动镜像并 grep 串口输出。
- **内核拥有自己的控制台。** boot stub 把 Emo 驱动的 putc 停进运行时的单词 console hook，于是每个打印字节——`println`、panic——都走 `peek`/`poke` 之上的轮询 16550A 驱动；SBI 只保留 poweroff ecall。接收侧是中断驱动的：PLIC 把 UART 的中断线送进 trap shim，shim 装满预分配的环并唤醒 console 进程；reader 阻塞在普通邮箱上。
- **双运行开发**。硬件藏在结构接口后面：内核服务在 hosted 解释器 + 假设备下运行——毫秒级迭代、可直接断言——再到 QEMU 里跑真东西。两路输出必须逐字节一致。

## 项目在源码树中的位置

- 内核包名为 **`emo_os`**——扁平名（包注册表对第三方禁用 `emo` 前缀防冒充；内核本身不走发布），与 hosted 的 `os` 包相互独立。用户态 syscall stub 是独立的包——**`syscall`**，住在内置 registry，盖在裸 ecall 之上的类型化 Emo 表面（[`docs/syscalls.md`](docs/syscalls.md)）——不叫 `os`。
- EmoOS 在 [`docs/TASKS.md`](docs/TASKS.md) 独立追踪自己的工作；编译器侧任务（atomics、Stage B、镜像打包）在 Emo 主树执行、在此追踪。

## 运行

```console
$ (cd hello && emo build main.emo --target riscv64 --profile user -o ../hello.elf)
$ emo build main.emo --target riscv64
$ ./run.sh
$ ./start.sh
$ ./start.sh --proof
```

`./run.sh` 是金测一条龙;`./start.sh` 是 ride——镜像缺失或过期时先构建，然后把终端交给机器，机器的屏幕在一旁的窗口里活着。机器直接启动到桌面，途中不敲任何键，终端是它在提示符处的行。证明链是显式模式的——`./start.sh --proof` 在桌面之前跑它，金测也跑它——由 loader 写入的一个 boot word 去要。步骤的完整走法——编译器构建、两个镜像、金测一条龙、启动与证明链——见 [`docs/how-to-start-emoos.zh-CN.md`](docs/how-to-start-emoos.zh-CN.md)。

## 里程碑

| 里程碑 | 范围 | 状态 |
| --- | --- | --- |
| M1 — 裸机 bring-up | freestanding 镜像启动、经 SBI 控制台打印 | 完成 |
| S1 — 内存原语 | atomics + volatile `peek`/`poke` + `fence`，全目标 | 完成 |
| S2 — riscv64 Stage B | 类型化调用约定、逃逸点装箱 | complete |
| M2 — 协作内核 | 金属上的进程、调度器、中断驱动 UART | complete |
| M3 — 用户态 | U-mode、ecall 门、用户 ELF、syscall stub | complete |
| M4 — 进程内存 | arena、配额、死亡即回收、帧分配器 | complete |
| M5 — SV39 | 每进程地址空间、trampoline、fault 即击杀 | complete |
| M6 — FS、shell、EmoUI | virtio-blk 服务、shell REPL、控制台 UI | complete |
| M7 — 屏幕 | virtio-gpu 路径、screen carve、第一帧全屏、present | complete |
| M8 — 字形与指针 | 输入合并、指针平面(内核侧;字形与 Elm 循环是桌面侧的) | complete |
| M9 — 窗口 | 栈、角色与走栈、死亡侧回收、生长契约的五增量 | complete |
| M11 — 诚实的多应用 | 磁盘 ELF：`exec` 从文件系统加载镜像、每镜像段表、按进程的门检查、两个镜像的私有交接页与焦点路由（应用本体在桌面侧） | complete |
| M14 — 高清桌面 | 模式、合成器的圆角与阴影、常量填充、`win_close` 的 unmap | complete |
| M15 — 动效 | 合成器的 damage 矩形、press-at 与 move-at、缩放走栈、最小化的暂存 | complete |
| M25 — 通知 | `fs.emo` 世系的 `notify` 服务与门的动词 27–28 | complete |
| M26 — 时钟 | 板载 goldfish RTC 作为 time 动词（29） | complete |
| M27 — 工作区 | 每个栈槽的 workspace 字与走栈过滤——合成器自己的四张桌面 | complete |
| M30 — 皮肤的地基 | format 字与 alpha blit、`win_format` 与 `win_shape`——走栈的 ARGB 与形状服务 | complete |
| M34 — 剪贴板 | `clip_set`/`clip_get` 作为门自己的一对，字节在 `.emo_clip` | complete |
| M36 — 全局快捷键层 | 输入服务在每个应用之下的 Alt 组合键、流中投向面板属主的 `0x5343` 事件 | complete |
| P0 — 桌面的地基 | 显示驱动自己的 run 与 supervisor、flush 超时、value-kind 泄漏的计数之路、十分钟 soak（unkernel 路线图的 P0） | complete |
| M38 — 终端 | pipe 的 watch（动词 69）、spawn 的绑定拷贝、exec 两扇门的 0..2 管道拷贝、相对滚轮事件到焦点窗口的路由、桌面关机动词（71）与 `terminal.elf` 在 dock 的第四个应用槽位，加上编译器的 `fork_self` 与 watch 的单一座位合并——会话的内核半，先于它的消费者（桌面的 A38.2 已完成，金属侧的 pin 已采；A38.3 的光标、scrollback 与 SGR 子集已落地，tabs 未完成） | complete |

逐任务清单见 [`docs/TASKS.md`](docs/TASKS.md)。

## 相关文档

- [`docs/how-to-start-emoos.zh-CN.md`](docs/how-to-start-emoos.zh-CN.md) — 启动机器：构建、金测、手动启动、提示符。
- [`docs/sv39.zh-CN.md`](docs/sv39.zh-CN.md) — 内核的高半区布局：两个半区、内核的表、两个别名、启动。
- [`docs/fs.zh-CN.md`](docs/fs.zh-CN.md) — 文件系统服务：权威态与可重建态的分裂、磁盘布局、提交点、重启。
- [`docs/shell.zh-CN.md`](docs/shell.zh-CN.md) — shell REPL：行、七个命令、表面携带的严格性、边界。
- [`docs/EmoOS.TASKS.zh-CN.md`](docs/EmoOS.TASKS.zh-CN.md) — Linux 生态 tracker:C 的门、POSIX 底座、libc、emosh 与软件语料(B 方案，源码移植)。
- [`docs/ui.zh-CN.md`](docs/ui.zh-CN.md) — 控制台渲染器：控制台通货下的 EmoUI 脊架、帧、Elm 循环、计数器演示、边界。
- [`docs/desktop-abi.zh-CN.md`](docs/desktop-abi.zh-CN.md) — 桌面协议的稳定性契约：冻结的 ABI、可搬的实现、可加的扩展、八个接缝。桌面本身在 [`projects/emo-desktop`](../emo-desktop)。
- [`docs/atomics.md`](../../docs/atomics.md) — 原子内存模型：只有顺序一致性、操作集、每目标矩阵、数据竞争语义。
- [`docs/rtos-assessment.md`](../../docs/rtos-assessment.md) — 实时边界分析（Emo 主树）。
- [`docs/xv6.md`](../../docs/xv6.md) — xv6 量级可行性评估：Emo 替换什么、什么留在汇编。
- [`docs/runtime-and-freestanding.md`](../../docs/runtime-and-freestanding.md) — freestanding 目标拥有什么。
