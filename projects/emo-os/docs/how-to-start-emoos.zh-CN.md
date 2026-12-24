# 如何启动 EmoOS

从干净的检出走到机器的提示符的步骤，以及提示符应答的命令。机器本身是 README 的主题、各设计笔记的题材([`shell.zh-CN.md`](shell.zh-CN.md)、[`ui.zh-CN.md`](ui.zh-CN.md)、[`fs.zh-CN.md`](fs.zh-CN.md)、[`sv39.zh-CN.md`](sv39.zh-CN.md));本页只讲怎么开它。

英文原文：[`how-to-start-emoos.md`](how-to-start-emoos.md)。

## 前提

- **`qemu-system-riscv64`**——QEMU 的 RISC-V 系统模拟器。macOS 上 Homebrew 的 `qemu` formula 自带;Linux 上发行版的 `qemu-system-misc`(或等价包)提供。
- **OCaml + dune**——构建编译器用一次。仓库钉住 opam switch `5.5.2`。
- **`riscv64-elf-gcc`**——C 的门构建用的交叉 C 编译器(macOS:Homebrew 的 `riscv64-elf-gcc` formula;Linux：发行版的 `riscv64-unknown-elf-gcc` 或等价包)。Emo 的构建仍需要编译器本来就会探测的 RISC-V binutils。

编译器是一个自包含的二进制。在仓库根目录：

```console
$ export PATH="$HOME/.opam/5.5.2/bin:$PATH"
$ eval "$(opam env --switch=5.5.2 --set-switch)"
$ dune build src/emo_cli/emo.exe
```

二进制落在 `_build/default/src/emo_cli/emo.exe`;下面的步骤按路径调它。想用 README 里更短的 `emo` 拼法，就把它放进自己的 `PATH`。

## 两个镜像

EmoOS 是同一个编译器构建的两个 Emo 程序：用户镜像(shell 与机器的程序住在里面)与内核镜像——后者在自己的构建里嵌入用户的 ELF。用户镜像在 syscall stub 之外还依赖桌面的几个包(emo-desktop A7.2:EmoUI 核心、fb backend 核心、第一帧)，而一次构建只从一个 registry 解析依赖，所以这些包要和 stub 一起先 stage 进一个目录——`start.sh` 构建前自己会做(它的 `registry` 函数就是文件清单);手动做的话，stage 同样的文件，再把 `EMO_REGISTRY` 指向该目录。在 `projects/emo-os/` 下：

```console
$ (cd hello && EMO_REGISTRY=<staged 好的 registry> \
     ../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o ../hello.elf)
$ (cd ../emo-desktop/fb/apps/counter && EMO_REGISTRY=<registry> \
     ../../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/counter.elf")
$ (cd ../emo-desktop/fb/apps/files && EMO_REGISTRY=<registry> \
     ../../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/files.elf")
$ (cd ../emo-desktop/fb/apps/editor && EMO_REGISTRY=<registry> \
     ../../../../_build/default/src/emo_cli/emo.exe build main.emo \
     --target riscv64 --profile user -o "$OLDPWD/editor.elf")
$ bash c/build.sh
$ ../../_build/default/src/emo_cli/emo.exe build main.emo --target riscv64 \
     -o main.elf
```

用户镜像先建：内核的构建要汇编 `user.S`，而它嵌入 `hello.elf`、三个应用的 ELF(emo-desktop A11.1)和 C 的门的第一份程序(`chello.elf`，EmoOS B 方案、M0)——它们都得先于内核链接存在。改了 `hello/`、应用的树、`c/`、内核自己的模块或 stage 进去的那些包之后，所有镜像都按这个顺序重建。

## 金测一条龙

```console
$ ./run.sh
```

`run.sh` 是验证，不是 ride。它把盘镜像清零并启动机器两次——第一脚遇到空盘、格式化它，第二脚挂载第一脚留下的卷，所以两脚是一个故事——第一脚用 SBI `set_timer` 兜底驱动 tick，第二脚用 `stimecmp` 传输。两脚分工如下：`legacy` 脚是 plain 启动(不带 loader 标签)，断言 tick 证明的 checksum 与判定、文件系统的格式化/安装与重启挂载、shell 往返、spinner 抢占顺序和 exit 路由的 DMA 行，并验证 `set_timer` 的多次 SBI ecall；它写入 `hello.txt`，让卷上保留第二脚期望挂载的 11 个文件。`sstc` 脚携带 proof loader 标签，跑完整条串口链(启动、各证明、启动机器程序的 shell 对话、文件系统往返、桌面会话、spinner 和 exit 路由)并断言每行的存在与顺序;缺一行或乱序即失败，其 trace 中整脚只有 1 次 SBI ecall(`supervisor_ecall`，即关机)。合成器移动后的拷贝落地时，监视器的 screendump 拿下显示器的 PPM，每个像素按合成历史的并集读回——金测不止有耳朵，还有眼睛(T8.8)。连续三轮逐字节相同，是追踪器里每个任务被要求的线。

## 启动与操作

`start.sh` 把本节收进一条命令：镜像缺失或过期时先构建，盘缺失时创建(`--fresh` 把卷换成一张空盘)，一路启动到桌面(T18.4)，途中不敲任何键——横幅与提示符抵达终端，时代自己合成，不用任何词去要它，终端就是 shell 的行。**证明链是显式模式的**：`./start.sh --proof` 在桌面之前跑它，并自动喂它的各扇窗口——与金测断言的同一批节拍。`--hand` 保留原始的 ride(QEMU 直接在终端上，没有喂键器也没有中继)，带不带 `--proof` 都可以；下面的手动步骤供任何想亲手开的人用。**dash 的 ride 是第二个字的**：`./start.sh --dash` 把第一个真正的 POSIX 程序构建进卷里，并在桌面之前跑它的验收脚本(`0x87fffff0` 上的 dash word 去要它);`EMO_DASH=1 ./start.sh` 不带 `--dash` 时构建同一个镜像，把它留给终端自己的会话——在提示符处 `exec terminal.elf` 会让 dash 骑上管道 fork 出来，窗口就是会话的玻璃(emo-desktop M38 的 A38.2)。

ride 的附加项一次一个：在 `./start.sh` 前带上 `EMO_DASH=1`、`EMO_UTILS=1` 或 `EMO_TCC=1` 就点名了这次启动的附加项，构建会把它们长出来——所选的 port 在内核嵌入之前真实构建，它编译所依赖的 musl sysroot 缺失时也会自己构建，新 checkout 无需手动跑任何 port 脚本。不带变量的 ride 启动时附加槽位为空。

盘是 8 MiB 裸镜像。文件系统在首次挂载时格式化空盘、跨启动保留文件，所以建一次，想要全新卷时再重建：

```console
$ dd if=/dev/zero of=.blk.img bs=8388608 count=1
$ qemu-system-riscv64 -machine virt -display cocoa -serial mon:stdio \
    -global virtio-mmio.force-legacy=false \
    -drive file=.blk.img,format=raw,if=none,id=emoos-blk \
    -device virtio-blk-device,drive=emoos-blk \
    -device virtio-gpu-device,xres=1024,yres=768 \
    -device virtio-keyboard-device \
    -device virtio-tablet-device \
    -kernel main.elf
```

机器的屏幕是 cocoa 窗口——金测 screendump 断言的同一块显示器(T8.8)，键盘之所以在列，是因为输入服务的扫描在缺 DeviceID 18 时响亮告终——串口控制台仍是终端(`-serial mon:stdio` 保住 `-nographic` 原有的复用;Ctrl-A C 到 QEMU 监视器)。OpenSBI 的 banner 走过，内核在自己建的表上分页启动(`sv39 8 0x…` 行)，块设备与文件系统各自报到，用户镜像暂存好(`user: staged`)——然后横幅与提示符抵达。默认启动哪里都不停。**桌面合成之前，屏幕上一直是 boot 自己的一次性渐变 flush**——那些条带颜色是机器处在内核的第一批像素与时代的第一帧之间，不是故障——时代自己合成：壁纸、顶栏、dock 与卷上的图标(emo-desktop A13)，dock 的 tile 成为应用的启动器，行仍是 shell 的，终端也是;不用任何词去要它。

    _____                      ____     ____
   | ____|  __  __    ____    / __ \   / ___|
   |  _|   |  \/  |  / __ \  | |  | |  \___ \
   | |___  | |\/| | | |  | | | |__| |   ___) |
   |_____| |_|  |_|  \____/   \____/   |____/

    emo-os>

### 证明链(`--proof`)

证明链是机器的自检，从第一道门的证明到窗口 shell 一级级长成(T1.0 … emo-desktop A9.2)，它是被要来的，从不默认。开关是内存里的一个字——boot word——在机器启动之前写入：QEMU 的通用 loader 把证明的标签放到 user cells page 的最后一个字上，

```console
-device loader,addr=0x87fffff8,data=0x50524f4f46454d4f,data-len=8
```

内核在入口处读它——它的五个读者证明(T3.7)是链的第一拍——用户镜像在自己的第一条语句处读它(它的链)。不带这个设备，这个字就是 RAM 的 0：默认启动，一个证明都不跑。`run.sh` 的 `sstc` 脚带着这个设备(完整链的金测)，`legacy` 脚不带它走 plain 启动，`start.sh` 只在 `--proof` 时加上它；手动的话，把它加进上面那条命令。既不是 0 也不是标签的字不属于任何人：内核点名它(`boot word 0x…`)，机器断电——敲错的旗标不能伪装成一次默认启动。

要了证明链，它在上来的路上会停顿等键。各扇窗口按序如下：

- **文件系统的挂载行过去之后敲五个键**——内核的五个读者证明：四个 spawn 出来的读者和根各从输入服务取一个字节(`abcde` 的应答是 `0:97` … `4:101`);
- **`gate 500500 w0 r2` 行出现后敲一个键**——读证明会在控制台上阻塞直到存在一个字节(`echo 88` 是对 X 的应答);
- **计数器的面板上了窗口之后敲它的键**——屏幕趟经 EmoUI 的 Elm 循环跑桌面的计数器(emo-desktop A8.3)：`a` 加、`b` 减，每个键重画一帧并在串口上说出它的 digest(`frame …`、`present ok`)，`q` 结束循环;键敲在串口控制台而不是窗口里，其余字节一律丢弃;
- **`keys?` 出现后敲两个键**——合并流的证明：先 `q` 再 `K`(第一个应答按键节拍，第二个应答字节节拍——线上是 `byte 75`);
- **鼠标在 QEMU 窗口里划过一次**——指针平面的第一次落位(线上 `pointer 512 384`);
- **窗口合成落定后敲 `c`**(线上 `win 0`);
- **客户端 fault 的节拍过后敲 `c`**(线上 `addr 0x20000000`，几秒后是重生客户端的帧);
- **再敲一次 `c`，然后 `client back` 之后敲 `z`**;
- **desk 时代敲 `q`**——屏幕上是两个窗口(`alpha`、`beta`);壳的退出在线上是 `desk 0`。

计数器之前的四条击杀报告是证明链在做它的工作——失控的趟独自死掉(其中一条死于自己分配器的耗尽)、机器继续——不是故障。然后横幅与提示符抵达(`O` 与 `S` 以 ANSI 青色抵达)，机器就是桌面——与默认启动落到的同一个桌面，链上的窗口一个也没留下。

在证明链的窗口之外敲的键不是简单地丢掉。OpenSBI 在自己运行时排空 UART，它剩下的字节留在 FIFO 里，直到内核的驱动收走——字节晚些时候按序冒出来，喂给下一个读者：证明链的应答变得不对，shell 的第一条命令前面缀着它们。只在窗口里敲，只敲窗口要的量。

提示符应答十二个命令，小写、精确匹配：

| 命令 | 效果 |
| --- | --- |
| `help` | 列出十二个 |
| `echo TEXT` | 把文本原样打回 |
| `ls` | 一行一个列出卷上的文件 |
| `cat NAME` | 打印文件的字节 |
| `write NAME TEXT` | 让文件成为文本的字节;成功时安静 |
| `rm NAME` | 删除文件;成功时安静 |
| `desktop` | 启动落地时桌面已经开着(T18.4)——这个词应答 `desktop: already up` |
| `counter` | 启动机器的程序——控制台渲染器：帧画在控制台上，`a`/`b` 加减，`q` 回到提示符 |
| `exec NAME.elf [ARGS…]` | 在桌面上启动一个磁盘 ELF，行的余下作为它的参数——dock 的 tile 是同一扇门的点击形态 |
| `passwd SECRET` | 把秘密的摘要写进 `lock.hash`;1 到 64 字节 |
| `lock` | 把会话锁在全屏脸面之后;下一行是秘密的校验 |
| `poweroff` | 结束机器——exit 路由的 `dma` 行与 frames 账目，然后 QEMU 自己退出 |

`write`/`ls`/`cat`/`rm` 是文件系统的往返——文件在盘上、跨 poweroff 存活。会话以别的方式结束：**Ctrl-A X** 杀掉 QEMU。

默认的 QEMU CPU 没有可委派的 Sstc，所以 tick 走 SBI `set_timer` 兜底——无需任何配置;双定时器传输是 `run.sh` 钉的。

## 接着读什么

- [`docs/TASKS.md`](TASKS.md)——追踪器：机器做什么，逐任务、各带引脚。
- [`docs/shell.zh-CN.md`](shell.zh-CN.md)——REPL：行、命令、表面携带的严格性。
- [`docs/ui.zh-CN.md`](ui.zh-CN.md)——`counter` 命令启动的控制台渲染器。
- [`docs/fs.zh-CN.md`](fs.zh-CN.md)——文件系统：磁盘布局、重启语义。
- [`docs/sv39.zh-CN.md`](sv39.zh-CN.md)——地址空间、trampoline、缺页击杀。
- [`docs/syscalls.zh-CN.md`](syscalls.zh-CN.md)——门：上面每个字节骑的动词。
