# emo 工具链：CLI 的构建与安装

写于 2026-10-07。本文记录已定的事实与随仓库交付的自动化。

## CLI 由 dune 构建，而不是由 c target 构建

`emo`——命令行工具——是 OCaml 写的，而 `c` target 编译的是 *Emo*
源码到 C。编译器因此无法构建自身：整个链路里唯一需要 OCaml 工具链
的一步就是构建 `emo` 本身，而 self-hosting 明确不是目标
([`plan/README.md`](../../plan/README.md))。

所以"用 c target 构建 emo CLI"这件事不存在，这句话的含义恰恰
相反——分工是：

1. **用 dune 构建 `emo`(release profile)，仅此一次。** 产物是一个
   自包含的单一二进制：所有后端、以生成数据内嵌的标准库、以及
   C runtime 都在里面。
2. **此后的一切都不再需要 OCaml。** 装好的二进制的原生构建路径就是
   `c` target：`emo build -t c` 调用系统 `cc`，仅此而已——一台只有装好
   二进制的机器就能构建 Emo 程序，无需任何 OCaml 工具链。这一点由
   步骤 24 的验收证明(孤二进制在空目录中运行、检查、构建、安装
   依赖、发布)，并由 `emo doctor` 按 target 报告。

## justfile 自动化的正是这条链

| Recipe | 作用 |
| --- | --- |
| `just build` | 以 release profile 编译二进制——`emo` 与 `emo-lsp`，其余 recipe 共用的制品。 |
| `just install [PREFIX]` | 开发安装：在 `~/.local/bin`(默认)放置指向本树构建产物的符号链接——本树每次 `dune build` 后 `emo` 与 `emo-lsp` 立即随之更新。可重复执行;用 `emo doctor` 验证。 |
| `just install-dev` | 经 opam switch 的源码安装。 |
| `just uninstall [PREFIX]` | 移除已安装的 `emo` 与 `emo-lsp` 链接。 |
| `just package` | 把本平台的分发归档装配到 `dist/`——单平台，供快速检查;正式发布通过 `devtools/build-release.sh` 构建全部三个平台。 |
| `just release TAG` | 在本机完成整个发布：打 tag 并推送到源码托管平台，在本机构建并测试全部三个归档（macOS arm64 原生、两个 Linux 架构走 Docker——镜像用 `just release-image` 一次性构建），公证，再发布到下载站点。 |
| `just test` | 全量测试套件。 |
| `just example [FILTER]` | 逐个示例做字节级金测：同时带 `main.emo` 与 `expected.txt` 的示例在解释器上运行，其 stdout 必须与金测文件逐字节一致。`FILTER` 只跑名字包含它的示例;每次运行的 stdout 与 stderr 留在 `.emo-build/example-golden/`。 |

实现中的两个要点：dune 的产物是只读的，所以 install recipe 先拷贝
到 `emo.incoming`、strip、再 `mv` 到位(`mv` 只需要目录的写权限，
这正是重装能工作的原因);`just package` 依赖
`devtools/package-release.sh`，该脚本在进入暂存目录**之前**就把输出
目录解析为绝对路径——否则相对的 `dist` 参数会从暂存目录内解析，
必然失败。

## PATH 上只有一个 `emo`，否则整轮运行停下

PATH 上出现两个名为 `emo` 的二进制，是一种静默的失败：`~/.emo` 下的
发布版盖住了开发安装(或反过来)，它用自己的版本、自己的页面、自己的
标准库作答，命令看起来就是成功了——只要 `VERSION` 没动，这一对甚至
打印同一个版本号。所以以 `emo` 这个名字发起的运行会数一数 PATH 能
解析出几个 `emo`，达到两个及以上时，逐个点名并停在退出码 78
(EX_CONFIG)，而不是去猜：

```console
$ emo man tour
emo: PATH resolves `emo` to 2 binaries — refusing to guess which one you meant
  /home/me/.emo/bin/emo  (this one — it would run)
  /home/me/.local/bin/emo -> /home/me/src/emo/_build/default/src/emo_cli/emo.exe  (shadowed)
Remove one, or order PATH so the one you mean comes first.
```

在终端上，首行与真正会执行的那个二进制是红色，每个被遮蔽的是黄色，
于是那个错的二进制在读路径之前就一眼可见;走管道输出时是纯文本，
`NO_COLOR` 关掉颜色。(这里用不上 `--no-color`：这道检查早在 Cmdliner
解析参数之前就跑了。)

这道检查针对的是 PATH 解析，而不是磁盘上有多少份拷贝：按路径调用
——`_build/default/src/emo_cli/emo.exe`，basename 是 `emo.exe`——永远
不检查，于是构建规则与测试照旧跑它们自己构建出来的那个二进制。两个
PATH 条目解析到同一个文件，算作一个二进制;空的 PATH 条目被跳过;
不是可执行正规文件的 `emo` 不算候选。

## 每个 target 的 runtime 都随二进制携带

自步骤 25(target independence)起，每个 target 的 runtime 都以
生成数据的形式随 `emo` 二进制携带——C runtime、wasm 宿主
都是如此;不在二进制旁边、也不在宿主构建树
里查找任何东西。因此各 target 在任何安装形态下都可用——包括孤立的
release 二进制。所需的外部工具链缺席时，`emo build` 与
`emo doctor` 会点名它;没有源码安装的条件分支，也没有对随包
库的版本核对——因为根本不随包携带任何库。

## repl 的值回显

表达式行以 debug 形式回答 `= value`——`String` 带引号并转义（`= "33"`、
`= "a\nb"`），元组、数组、Map 与实例里的字符串同样带引号。回显之外的
`println` 与 `printf` 裸输出字符串，与 C 的 `printf` 写到 stdout 一致；
插值与 `.to_string()` 保持这一普通渲染。

## repl 的行编辑器

`emo repl` 用一个 vendored 的
[linenoise](https://github.com/antirez/linenoise) 编辑输入——redis-cli
读行用的就是它——经 dune 的 `foreign_stubs` 编进二进制。编辑器给
会话带来：

- **跨会话的历史召回。** 每一条非空输入按原样进入历史(上限 1000
  条)，会话结束时存进 state 文件：设了 `$EMO_STATE_DIR` 则是
  `$EMO_STATE_DIR/repl-history`，否则
  `$XDG_STATE_HOME/emo/repl-history`，再否则
  `$HOME/.local/state/emo/repl-history`。上下方向键在条目间走动;
  文件系统带不动的历史在 stderr 上给一条警告、会话继续——文件缺失
  是首次会话的正常形态，一言不发。
- **多行编辑。** 长行折过终端的多行仍然可编辑;粘贴整块落地(感知
  bracketed-paste，大块粘贴在显示上折叠)。
- **续行提示按括号深度缩进。** 会话收集未闭合块时，`... ` 随每个
  仍未闭合的 `{`/`(`/`[` 长出两个空格——提示符显示出块所处的位置。
  缩进只是视觉引导;编辑器不在其外放置光标。
- **Ctrl-C 放弃而非退出。** 编辑器消费 Ctrl-C;repl 丢弃当前待输入、
  重新渲染提示符。空行上的 Ctrl-D 结束会话，与一直以来的 EOF 相同。

编辑器只在 stdin 与 stdout 都是终端时入座。管道、重定向、脚本照旧
走普通读行路径、逐字节不变——`emo repl` 的管道行为、以及驱动会话的
所有测试，都不触碰终端机制。`repl-history` 文件由库以 0600 写出;
第二个并发会话的保存会赢得该文件，这是唯一已知的局限。TAB 补全
刻意缺席——回调本身就在绑定里，但补全什么(关键字、会话内的名字、
已 require 的包)是另一项设计。

## 手册页

`emo man` 是读取二进制所携带文档的唯一入口。页面在构建时以生成数据的
形式随二进制携带，所以安装好的编译器身边什么都不需要。页面分三层：

- **标准库**——[`docs/stdlib.md`](../stdlib.md) 作为总览，名为 `stdlib`；
  [`docs/stdlib/`](../stdlib/) 下每个包一页参考页，以包名命名。
- **介绍**——[`docs/intro/`](../intro/) 下的页面，以文件名命名：语法、类型
  系统、模块、包、并发、网络、配置、测试、原生构建、宏，以及语言导览。
- **核心结构**——[`docs/lang/`](../lang/) 下的页面，每种结构一页，只按类型
  名读取(`ArrayBuilder`、`String`、`Bytes`)，页面的文件名不是它的名字。

```console
$ emo man               # 列出二进制携带的页面
$ emo man json          # 一个包的参考页
$ emo man stdlib        # 标准库总览
$ emo man syntax        # 一页介绍页
$ emo man ArrayBuilder  # 一页核心结构页
$ emo man json --cn     # 一页的中文译文
$ emo man --cn          # 按中文摘要列出各页
```

输出跟着读者走。在终端上，页面排版成一张 man page:NAME、SYNOPSIS(清单里
的版本钉与 `import`，只有包页有)、DESCRIPTION(文档自己的各小节)与
SEE ALSO——标准库在第 3 节，语言在第 7 节。渲染器读取这些页面所用的
Markdown 子集——标题、段落、围栏代码块、无序与有序列表、表格、行内代码、
链接与强调——按终端排版：正文按 man 的缩进、折行到 `COLUMNS`(未设置时
80);代码块只缩进、不折行;过宽的表格收缩到页面宽度并逐单元格折行。
在终端上，页面经分页器输出：`MANPAGER` 指向能运行的命令就用它;否则按
同样的规则看 `PAGER`;两者都没设时用 `less`(没装 `less` 则用 `more`)。
默认分页器在页面不超过一屏时直接退出，读过的内容留在回滚缓冲里;
`PAGER=cat` 表示完全不用分页器。

走管道或重定向时，`emo man <page>` 把页面按原样输出为它本来的
Markdown——这是程序读取的形式，AI harness 或脚本都一样，三层上的每一页
都相同：

```console
$ emo man concurrency | head -1
# Concurrency
$ emo man syntax --cn | head -1
# Emo 语法
```

`--cn` 在四个层架上的行为一致。在终端上它把中文镜像按同样的 man 格式排版（包页在 SYNOPSIS 保留真实清单的 `deps` 版本钉与 `import`；`plot-guide` 这类指南页没有钉版）。走管道或重定向时，原样输出中文镜像文件的字节。不带页名的 `emo man --cn` 用相同的页名列出中文摘要。页名始终是英文标识（`plot-guide`、`plot`、`Bytes`——绝不使用中文标题）。某页没有中文镜像时，`--cn` 不会静默回退英文：它在 stderr 说明缺少中文译文并以 65 退出。

页面不是手工复制的：构建时由 `devtools/gen-man-data.sh`、
`devtools/gen-guide-data.sh`、`devtools/gen-docs-data.sh` 与
`devtools/gen-lang-data.sh` 分别从
`docs/stdlib.md` 加 `docs/stdlib/*.md`、`docs/guide/*.md`、`docs/intro/*.md`、`docs/lang/*.md`
以及它们在 `docs/zh-CN/` 下的镜像生成 `pages` 与 `zh_pages` 数据列表
（dune 规则同时依赖英文与中文目录），所以改文档或译文再重新构建就是全部更新——与标准库源码走过的路径
相同(T24.2)。`just man-check`(或 `devtools/check-man-data.sh`)会把
二进制输出的每一页英文与 `--cn` 中文页都与对应文件逐字节比较，并核对两种列表的页名，
所以生成器或读取端漏掉的页面会直接报错，而不是悄悄少一页。核心结构页的每个 `run` 块都是导览检查器会
编译并运行的程序(`just lang-tour`)，`docs/zh-CN/lang/` 下的中文镜像携带
逐字节相同的代码块。未知名字会被拒绝:`emo man nope` 在 stderr 上打印
``no manual entry for `nope` `` 并以 65 退出，同时点名列出页面的那条命令。

## 参考

- [`docs/toolchain-distribution.md`](toolchain-distribution.md) ——
  分发为何是这个形状(设计记录)。
- [`plan/step-24-toolchain.md`](../../plan/step-24-toolchain.md) ——
  构建它的步骤(M7 — 工具链)。
- [`plan/step-25-target-independence.md`](../../plan/step-25-target-independence.md)
  —— 把各 target 从安装形态中解放出来的步骤(M8 — Target
  independence)。
- [`devtools/build-release.sh`](../../devtools/build-release.sh)
  —— 本地发布管线的构建环节：三个归档全部在本机构建、测试并冒烟验证。
- [`devtools/notarize-release.sh`](../../devtools/notarize-release.sh)
  与 [`devtools/publish-release.sh`](../../devtools/publish-release.sh)
  —— 把构建好的发布送过 Apple 公证、再送上下载站点的后续环节。
- [`plan/step-79-repl-linenoise.md`](../../plan/step-79-repl-linenoise.md)
  —— 给 repl 带来行编辑器的步骤(M30)。
