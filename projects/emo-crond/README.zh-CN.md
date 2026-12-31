# emo-crond

emo-crond 是用 Emo 编写的 Linux cron 替代品（macOS 仅支持用户模式），编译为
单个原生二进制。它保留 cron 的模型——前台守护进程、任务列表、按用户运行——
并把 crontab 格式换成可读的配置，在一个封闭（hermetic）、带步数预算的
profile 中求值。

## 构建与测试

```console
cd projects/emo-crond
emo build -t c main.emo -o emo-crond
emo test
```

构建需要 Emo 工具链和 C 编译器。二进制除 libc 外无运行时依赖。

## 快速上手

```console
# 解释一条调度并列出未来几次运行时间（默认 UTC）
./emo-crond explain "every weekday at 02:30"
./emo-crond explain --zone Asia/Shanghai "every weekday at 02:30"

# 校验 jobs 文件并打印每个任务的调度与下次运行
./emo-crond check examples/jobs.emo

# 转换现有 crontab（或带 user 列的系统 crontab）
./emo-crond import /var/spool/cron/crontabs/alice > jobs.emo
./emo-crond import --system /etc/crontab > jobs.emo

# 前台运行守护进程
./run-fg.sh                              # ~/.config/emo-crond/jobs.emo
./emo-crond run --state-dir /tmp/emo-crond-state jobs.emo
./emo-crond run --system                 # /etc/emo-crond/jobs.emo、/var/lib/emo-crond

# 控制运行中的守护进程
./emo-crond status   --state-dir /tmp/emo-crond-state
./emo-crond run-now  --state-dir /tmp/emo-crond-state database-backup
./emo-crond reload   --state-dir /tmp/emo-crond-state
./emo-crond stop     --state-dir /tmp/emo-crond-state

# 查看某个任务（或每个任务）最近一次运行的输出日志
./emo-crond logs     --state-dir /tmp/emo-crond-state database-backup
./emo-crond logs     --state-dir /tmp/emo-crond-state
```

`status`、`reload`、`run-now`、`stop`、`logs` 也接受 `--system`，指向系统状态
目录 `/var/lib/emo-crond`。

## jobs 文件

jobs 文件是由标准库 `config` 包求值的 config-profile 表达式：没有隐藏 I/O、
无副作用，步数预算限制求值工作量。它是一条 `jobs(...)` 表达式，前面可以带
`const` 绑定。语法要点：

- `//` 注释；调用、数组、映射中不允许尾随逗号。
- 命名参数按名字寻址，顺序任意。
- 字符串支持转义（`\n`、`\t`、`\\`、`\"`）和 `${expr}` 插值。要在 shell 命令
  中写字面量 `${VAR}`，可以写 `$VAR`（由 shell 展开），或拼接
  `"$" + "{VAR}"`；crontab 导入器会自动做后者。
- 该 profile 是全的（total）：字面量、数组、字符串键映射、`const` 绑定、
  运算符、字符串/数组/映射的方法调用、构造器调用；没有循环、函数、import
  或宿主 door。

```emo
// /etc/emo-crond/jobs.emo
jobs(
  timezone: "Asia/Shanghai",
  entries: [
    job(
      name: "database-backup",
      description: "nightly dump",
      schedule: "every weekday at 02:30",
      run: "pg_dump mydb | gzip > /backup/db.gz",
      timeout: "30m",
      overlap: skip,
      on_missed: run_once
    ),
    job(
      name: "tmp-cleanup",
      schedule: "every 5 minutes",
      run: "find /tmp -mtime +7 -delete"
    )
  ]
)
```

### 任务字段

| 字段 | 类型 | 默认值 | 含义 |
| --- | --- | --- | --- |
| `name` | String | 必填、唯一 | 日志、状态和 `run-now` 的标识；仅字母、数字、`.`、`_`、`-` |
| `description` | String | `""` | 给人看的说明 |
| `schedule` | 短语 String、`cron("...")` 或 `schedule(...)` | 必填 | 何时运行 |
| `run` | String | 必填 | 交给 `/bin/sh -c` 执行的命令 |
| `timeout` | String（`30s`、`5m`、`2h`） | 无 | 超时后结束整个进程组（先 SIGTERM，5 秒后 SIGKILL） |
| `overlap` | `skip` / `allow` / `kill_previous` | `skip` | 上次运行仍存活时本次触发的策略 |
| `on_missed` | `skip` / `run_once` | `skip` | 守护进程曾停机时的补偿策略 |
| `cwd` | String | 守护进程 cwd；设置 `user` 时为用户 home | 子进程工作目录 |
| `env` | String 到 String 的映射 | 无 | 子进程额外环境变量 |
| `env_file` | String 路径 | `""` | 为子进程先于 `env` 加载的 dotenv 格式环境文件；相对路径按 `cwd` 解析 |
| `user` | String | `""` | 系统模式用户；子进程降权到该账号 |

`run` 始终通过 `/bin/sh` 执行，管道、重定向和 shell 语法与 crontab 一致。
`timeout` 作用于整个进程组；`overlap: skip` 是默认值，因为静默堆叠运行是
cron 常见的事故。`env_file` 读取 `KEY=VALUE` 行，支持 `#` 注释、可选
`export` 和带引号的值；文件中的变量在 `env` 之前写入子进程，同名键以显式
`env` 为准。文件缺失或格式错误会导致任务启动失败并记录日志，而不是带着不完整
的环境运行。

## 调度

三层写法，最终都产生同一个 `Schedule` 值。

**1. 自然短语**（大小写不敏感、空白归一化）：

| 短语 | 含义 |
| --- | --- |
| `every minute` | 每分钟第 0 秒 |
| `every 5 minutes` | 每 5 分钟，按整点对齐（:00、:05、…） |
| `every hour` / `every hour at :15` | 每小时 :00 或 :15 |
| `every 2 hours` | 每 2 小时整点 |
| `every day at 02:30` | 每天 |
| `every weekday at 09:00` | 周一至周五 |
| `every weekend at 10:00` | 周六、周日 |
| `every Monday at 08:00` | 单个星期 |
| `every Monday and Friday at 08:00` | 星期列表 |
| `every Monday to Friday at 08:00` | 星期范围（不允许跨周回绕） |
| `on the 1st of every month at 04:00` | 月内某天，序数形式 |
| `on days 1,15 of every month at 04:00` | 月内日期列表 |
| `every year on Jan 1 at 00:00` | 月日 |
| `on boot` | 守护进程启动时运行一次 |

时间写 `HH:MM`、`midnight` 或 `noon`；多个时间用 `and` 连接
（`every weekday at 09:00 and 18:00`）。星期和月份支持三字母及全称英文名。

**2. 命名结构化字段：**

```emo
schedule: schedule(
  weekdays: [monday, friday],
  hours: [9, 17],
  minutes: [0, 30]
)
```

同一维度内列表取 OR，不同维度之间取 AND。日期维度只能是 `days` 或
`weekdays` 之一，不能同时设置。

**3. `cron("...")` 兼容层：** 标准五字段 crontab 表达式，以及 `@reboot`、
`@yearly`/`@annually`、`@monthly`、`@weekly`、`@daily`/`@midnight`、
`@hourly` 别名。这一层保留 cron 的规则：当 day-of-month 和 day-of-week 都
被限制时二者取 OR；短语层和结构化层无法写出这种歧义。

语义：

- `every N minutes`、`every N hours` 按整点对齐，而不是从守护进程启动时刻
  算起。
- `next_after(now)` 严格晚于 `now`。
- `explain` 把任意调度翻成一句话——`every weekday, every 5 minutes during
  the 03:00 hour`——并在适用时标出 cron 的日期 OR 规则。
- 调度按 `jobs(...)` 的时区求值。春季跳过的时刻不运行；秋季折叠的时刻只
  运行一次（取较早的 UTC 时刻）。

## 守护进程

`emo-crond run` 是前台进程，可交给 systemd、容器或终端。每个 tick 回收已结束
的子进程、执行超时、触发到期任务并保存状态。tick 之间守护进程在控制 socket
上等待，超时取下一个调度期限，因此控制请求会立即得到应答。日志是 stdout
上的 `slog` logfmt 行（journald 收集），每行带 `time=`（RFC 3339，UTC）时间
戳，另有每次运行一个日志文件在 `<state-dir>/logs/`。`emo-crond logs <name>`
打印该任务最近一次运行的输出捕获；不带名字时打印每个运行过的任务最近一次的
输出捕获，每个任务一段 `== <name> <run-time> ==`。运行时间是该次运行启动时刻
的 UTC ISO 时间戳，精确到毫秒。它直接读取日志目录，因此守护进程是否在运行
都可以使用。

状态目录包含：

- `emo-crond.pid` —— 单实例 pidfile；
- `state.tsv` —— 下次到期时间，用于跨重启的 `on_missed` 补偿；
- `emo-crond.sock` —— `status`、`reload`、`run-now`、`stop` 的 Unix 域控制 socket；
- `logs/` —— 每次运行的 stdout/stderr 捕获（`<job>-<start-ms>-<seq>.log`）。

控制面是 `<state-dir>/emo-crond.sock` 上的 Unix 域 socket，创建为仅属主可访问
（`0600`）；状态目录权限是权限边界（系统模式仅 root）。每条控制命令打开一条
连接、发送一行命令、读取 `ok`/`error` 应答后断开。`stop` 让守护进程优雅退出
并释放 pidfile。jobs 文件也每 5 秒重读一次，内容变化时应用；解析或校验失败
则保留旧任务并记录日志。

## 系统模式

```console
sudo ./emo-crond run --system
```

`--system` 默认使用 `/etc/emo-crond/jobs.emo` 和 `/var/lib/emo-crond`，要求
root。带 `user` 的任务在加载时对照 `/etc/passwd` 校验；子进程在切换目录和
exec 之前通过 `initgroups` + `setgid` + `setuid` 降权。用户任务的 cwd 默认
为该账号的 home，并补充 `HOME`/`USER`/`LOGNAME`（除非任务自己的 `env` 或
`env_file` 设置了它们）。非 root 守护进程会拒绝包含 `user` 的 jobs 文件。

`install-linux.sh` 安装编译好的二进制、样例 jobs 文件和 systemd unit
（`packaging/systemd/emo-crond.service`）。`packaging/Dockerfile` 构建带时区
数据库与样例文件的容器镜像。

## macOS（用户模式）

macOS 不在系统模式的支持范围内：`--system` 和 `install-linux.sh` 不适用，
任务的 `user` 字段也无法解析（账户不在 `/etc/passwd` 中）。用户模式沿用
同一个二进制。`install-macos.sh` 把二进制装到 `~/.local/bin`，生成默认的
`~/.config/emo-crond/jobs.emo`（时区取自 `/etc/localtime`，不含 `user`
字段），并加载 `LaunchAgent`（`com.emo-lang.emo-crond`）在登录时启动守护
进程：

```console
./install-macos.sh
emo-crond check ~/.config/emo-crond/jobs.emo
emo-crond status
```

遗留 pidfile 通过 `kill(pid, 0)` 存活探测在启动时清理，不依赖 `/proc`。

## 从 cron 迁移

`emo-crond import` 把 crontab 翻译成 jobs 文件，每一行原始内容保留为注释。
环境变量行会作为 `env` 映射应用到后续任务；`@` 别名转成可读短语；五字段
表达式保留为 `cron("...")`；输出 `overlap: allow` 以保留 cron 行为；时区
初始为 `UTC`，可自行编辑。

已知限制：

- 只使用 TZif 的显式 transition；超出最后一个显式 transition 的 POSIX-TZ
  footer 规则（例如 slim tzdata 中纽约 2037 年之后）尚未求值。
- `SIGTERM` 使用默认处置；需要优雅退出并释放 pidfile 时请用
  `emo-crond stop`。
- 控制 socket 位于 `<state-dir>/emo-crond.sock`；Unix 域 socket 路径较短（约
  104 字节），因此过深的 `--state-dir` 会在启动时被拒绝。
- 导入器不解释 cron 的 `%` 换行/转义约定，命令中的 `%` 按字面保留。
- 邮件投递（`MAILTO`）和秒级调度不在范围内；每次运行的日志与 `status`
  取代邮件。

设计记录和里程碑历史见 [`PLAN.md`](PLAN.md)。
