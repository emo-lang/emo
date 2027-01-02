# Emo 是什么

Emo 是一门通用编程语言，设计沿三条轴展开：**Go 的简洁、C 的速度、
Ruby 的优雅**。

## Go 的简洁

Emo 借的是 Go 的**机制**，保留的是自己的**外表**。让一门语言小而可预测
的那些机制都在这里：

- **声明只有一种写法。** 函数和方法用 `def`，不可变值类型用 `struct`，可变引用
  对象用 `class`，契约用 `interface`，封闭集合用 `enum`，无状态函数组用 `emo`。
  每个调用都有括号。
- **结构化接口，没有继承。** 一个 struct 或 class 只要方法对得上就满足接口;没有
  `implements` 子句，没有父类型，也没有方法提升。复用来自组合与鸭子类型
  的函数。
- **一套模块系统。** 目录树就是模块树;包是模块前缀;`internal/` 是唯一
  的隐私规则。没有 import 列表，没有 export 列表，也没有可见性关键字。
- **没有类型仪式。** 参数化类型是声明词汇，内建容器与 struct 自己的类型参数
  都一样;每一次使用都按它拿到的类型检查，应用很少写出类型。
- **小而全的工具链。** 一个 `emo` 二进制带着标准库与各编译器。
  `emo build -t c` 只需要系统的 C 编译器;`emo new`、`emo run`、`emo check`、
  `emo test`、`emo doctor` 与 `emo man` 组成完整
  命令集。库没有安装步骤。

Emo 不从 Go 借的是外表：语法、关键字、工具命名都是自己的。机制可以从
任何语言借;可辨认的单一来源指纹不行。

## C 的速度

`c` 目标发射 C，并用系统 `cc` 编译，所以一个程序是独立的原生
二进制——旁边没有 OCaml 运行时，也没有解释器：

- **原生代码，一次点名即可。** `emo build -t c` 目标为 `c`;另外还有
  `wasm`，以及 freestanding 的 `riscv64` 镜像。
- **保证的尾调用。** 循环与尾递归保持原生栈平坦;trampoline 是目标本身
  的一部分，不是提示。
- **直接的 C ABI。** `foreign def` 在 `c` 上经 C ABI 直接调用 C 符号，
  没有包装器生成。
- **裸机。** `riscv64` 目标假设没有 OS、没有 libc、没有默认运行时——
  语言能写到内核，EmoOS 就建在这上面。

数字在 [`benchmarks/results.md`](../../benchmarks/results.md);2026-11-09
的记录里，`fib(30)` 在 `c` 目标上是 26 ms，解释器上是 980 ms;
一千万次尾循环是 37 ms 对 6.2 s。同样的源码仍然可以构建到
WebAssembly 与裸机 `riscv64`。

## Ruby 的优雅

表达力是一条设计轴，不是装饰：

- **字符串可以插值任何表达式**(`"hello, ${name}"`)，调用可以把尾随块
  作为最后一个实参——回调、迭代与 UI 树背后的唯一记法。
- **谓词读起来就是谓词。** 名字以 `?` 结尾的方法回答 `Bool`：
  `user.is_older?()`、`ticket.available?()`。
- **值类型就是值，class 就是对象。** struct 实例不可变;"修改"一个值的方法返回新实例，
  相等是结构相等。class 实例拥有身份、可写字段，`==` 按身份比较，可选引用用 `P.none`。
- **`case` 是一门模式语言。** 枚举成员（`.red` 或 `Color.red`）、字面量与
  元组按形状匹配，`default` 兜底剩下的值，并带 `when` 守卫;糖形式(`:chain`、`:field`、`:foreach`、`:when`、`:raise`)
  缩短普通代码已经能写出的形状。
- **配置就是 Emo,UI 也是。** 配置文件是一个 Emo 表达式;一棵 EmoUI 树
  就是普通的 Emo 调用。没有模板语言，没有字符串 map，也没有另一套 DSL
  要学。

优雅在代码的形状里，不在借来的语法里：表面是 Emo 自己的，组合笔记
([`emo-ui-composition.md`](emo-ui-composition.md))记录了 Ruby 式树的想法
在哪里停下、Emo 自己的数组子节点从哪里开始。

## 文档如何组织

文档是 `docs/` 下的一棵树，中文镜像在 `docs/zh-CN/`。每页都是普通
Markdown;其中三套同时嵌入编译器二进制。

| 位置 | 内容 |
| --- | --- |
| [`README.md`](../../README.md) | 项目概览、安装，以及完整的文档索引 |
| `docs/main.md` | 本页地图与阅读路径 |
| [`docs/intro/`](intro/) | 语言：语法、类型、模块、包、并发、网络、配置、测试、原生构建、宏，以及语言导览;`emo man` 输出这些页面 |
| [`docs/lang/`](lang/) | 语言的核心结构，一种一页——`Array`、`ArrayBuilder`、`Atomic`、`Box`、`Bytes`、`List`、`Map`、`String`、`Tuple`：接口、什么会被拒绝，以及跨进程时的行为;`emo man` 输出这些页面 |
| [`docs/stdlib.md`](stdlib.md)、[`docs/stdlib/`](stdlib/) | 标准库：每个包的导览，然后一包一页 API 参考;`emo man` 输出这些页面 |
| [`docs/zh-CN/guide/`](guide/) | 标准库参考页旁的指南，一项任务一页：[`plot-guide`](guide/plot-guide.md);`emo man` 输出这些页面 |
| `docs/*-guide.md` 与 [`docs/box-and-class.md`](box-and-class.md) | 面向任务的指南：[`httpd-guide`](httpd-guide.md)、[`emosh-guide`](emosh-guide.md)、[`playwright-guide`](playwright-guide.md)、[`macro-guide`](macro-guide.md)、[`emo-testing-guide`](emo-testing-guide.md)、[`box-and-class`](box-and-class.md) |
| [`docs/emo-ui/intro.md`](emo-ui/intro.md) | EmoUI 入门指南 |
| [`docs/c-backend.md`](c-backend.md)、[`demo-targets.md`](demo-targets.md)、[`runtime-and-freestanding.md`](runtime-and-freestanding.md)、[`toolchain.md`](toolchain.md)、[`toolchain-distribution.md`](toolchain-distribution.md)、[`lsp.md`](lsp.md)、[`gc-heap.md`](gc-heap.md) | 目标、运行时、工具链、编辑器支持与 GC 堆 |
| [`docs/reserved_words.md`](reserved_words.md)、[`numeric-width.md`](numeric-width.md)、[`var-escape.md`](var-escape.md)、[`raw-memory.md`](raw-memory.md)、[`atomics.md`](atomics.md) | 语言的参考脚注 |
| [`projects/`](../../projects/) | 与代码放在一起的项目文档：[EmoUI](../../projects/emo-ui/docs/README.zh-CN.md)、[EmoOS](../../projects/emo-os/README.zh-CN.md)、[Emo 桌面](../../projects/emo-desktop/README.zh-CN.md)、[EmoDB](../../projects/emo-db/README.zh-CN.md)、[Emo shell](../../projects/emo-shell/)、[playground](../../projects/emo-playground/README.zh-CN.md)、[Emo Wasm](../../projects/emo-wasm/README.zh-CN.md) |
| [`docs/emo-ui.md`](emo-ui.md)、[`emo-db.md`](emo-db.md)、[`unkernel.md`](unkernel.md)、[`industrial-software.md`](industrial-software.md)、[`sql-database.md`](sql-database.md)、[`rtos-assessment.md`](rtos-assessment.md)、[`xv6.md`](xv6.md)、[`visualization.md`](visualization.md)、[`math-netlib.md`](math-netlib.md)、[`esp32.md`](esp32.md)、[`lua-backend.md`](lua-backend.md)、[`zig-backend.md`](zig-backend.md)、[`noctalia-desktop.md`](noctalia-desktop.md)、[`noctalia-v5.md`](noctalia-v5.md) | 设计记录与可行性评估——决策背后的推理 |
| [`docs/TASKS.md`](TASKS.md)、[`plan/`](../../plan/README.md)、[`CHECK.md`](../../CHECK.md) | 实现追踪表与已定的设计决策 |
| [`docs/zh-CN/`](README.md) | 中文镜像，与 `docs/` 同构;少数内部页面只有英文 |

Markdown 页面有两个阅读通道，另外还有第三个通道渲染经编译器检查的 API 参考：

- **终端里。** `emo man` 列出二进制携带的页面，`emo man <page>` 读其中
  一页——一个包(`emo man json`)、一页介绍页(`emo man syntax`)，或一个
  核心结构(`emo man ArrayBuilder`)。在终端上页面排版成一张 man page;
  走管道时按原样输出为它本来的 Markdown。二进制带着这些页面，安装后的
  编译器身边什么都不需要。
- **网页上的指南。** <https://docs.emo-lang.cn/> 发布由本树 Markdown
  构建的页面：语言导览在 <https://docs.emo-lang.cn/guides/tour/>，语言
  参考在 `/intro/` 下，核心类型指南在 `/lang/` 下，包使用指南在
  `/stdlib/` 下（<https://docs.emo-lang.cn/stdlib/>），EmoUI 指南在
  <https://docs.emo-lang.cn/guides/emo-ui/intro>；中文页加 `/zh/` 前缀。
- **网页上的 API 参考。** <https://docs.emo-lang.cn/zh/api/>（英文：
  <https://docs.emo-lang.cn/api/>）覆盖全部 43 个标准库包的公开函数、
  方法、struct、class、interface 和 enum，给出参数类型、返回值类型、
  字段类型、用法示例和精确到行的源码链接。内建函数、核心类型方法与内置
  `emo` 命名空间在 <https://docs.emo-lang.cn/zh/api/core/>。`projects/` 目录下的
  可复用包与项目模块树的 API 单独放在 <https://docs.emo-lang.cn/zh/projects/>
  （英文：<https://docs.emo-lang.cn/projects/>）。站点构建时
  （`just docs-site`）签名直接从编译器 AST 提取并经 `Emo_check` 检查；
  `just api-docs-check` 校验示例与全站链接。

## 从语言导览开始

[`docs/intro/tour.md`](intro/tour.md) 是从"我听说过 Emo"到"我能写程序"
的最短路径。它是一份可以读、也可以跑的程序：每个 `run` 块都会编译成
Wasm，并由 `just tour` 逐字节比较输出，所以正文不会和语言脱节。

它从十分钟的快速开始进入，然后是十章短章：

- 值与绑定、字符串;
- 控制流;
- 函数、箭头块与元组;
- struct 与结构化接口;
- 枚举与 `case`;
- 集合(`Array`、`ArrayBuilder`、`Map`);
- 错误即值：`(R.ok, ...)` / `(R.error, ...)`;
- 模块、包与标准库的 `json`;
- 进程与消息传递;
- 一个把它们合在一起的小业务切片。

三种读法：在编辑器里读 [`docs/intro/tour.md`](intro/tour.md);在终端里
`emo man tour`;或在网页上读 <https://docs.emo-lang.cn/guides/tour/>
(中文：<https://docs.emo-lang.cn/zh/guides/tour/>)。

## 然后用 EmoUI 写界面

[`docs/emo-ui/intro.md`](emo-ui/intro.md) 是 EmoUI 的入门指南。它从零
构建两个应用，并给出完整代码：

1. **Hello, World**——一个空窗口，里面一行文字，展示最小的应用：
   一个 `view`、一个 `update` 与 `ui.run`。
2. **Counter**——一个数字与两个按钮，展示循环的事件 tag、`update` 返回
   新 model，以及一行等宽按钮。

指南里两者都跑在 macOS/AppKit 窗口上;同一份 `view` 与 `update` 换个
后端就搬到 GTK 4 窗口——这条接缝在指南和
[`projects/emo-ui/README.md`](../../projects/emo-ui/README.zh-CN.md) 里
解释。完整的演算应用、四个后端入口共享一个 app 模块，在
[`projects/emo-ui/apps/calculator/`](../../projects/emo-ui/apps/calculator/)。

读它：[`docs/emo-ui/intro.md`](emo-ui/intro.md)，或网页
<https://docs.emo-lang.cn/guides/emo-ui/intro>(中文：
<https://docs.emo-lang.cn/zh/guides/emo-ui/intro>)。

## 阅读路径

| 如果你想…… | 读 |
| --- | --- |
| 开始学这门语言 | [`docs/intro/tour.md`](intro/tour.md)，然后 [`docs/intro/syntax.md`](intro/syntax.md) |
| 在 `Box`、`class` 与 `struct` 之间做选择 | [`docs/box-and-class.md`](box-and-class.md)、[`docs/lang/box.md`](lang/box.md) |
| 做一个用户界面 | [`docs/emo-ui/intro.md`](emo-ui/intro.md)，然后是 calculator，再是 [`projects/emo-ui/docs/ui.md`](../../projects/emo-ui/docs/ui.md) |
| 使用标准库 | [`docs/stdlib.md`](stdlib.md)、[Web API 参考](https://docs.emo-lang.cn/zh/api/) 与 `emo man <package>` |
| 研究目标与系统 | [`docs/c-backend.md`](c-backend.md)、[`docs/runtime-and-freestanding.md`](runtime-and-freestanding.md)、[`docs/demo-targets.md`](demo-targets.md)，以及 EmoOS 项目 |
| 理解某个设计决策 | `docs/` 下的记录——[`emo-ui.md`](emo-ui.md)、[`emo-db.md`](emo-db.md)、[`unkernel.md`](unkernel.md) |
| 跟进实现 | [`docs/TASKS.md`](TASKS.md) 与 [`plan/`](../../plan/README.md) 下的步骤计划 |
