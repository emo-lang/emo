# `term` 包

标准库的终端输入表面：按行读取、raw mode、解码后的按键事件，以及终端尺寸——全部作用在 stdin(文件描述符 0)上。它是标准库里第二个原生绑定包：调用是 `foreign def`，绑定到包自带的一小段 C shim;包声明 `targets = ["c"]`。构建会自己编译这段 shim，使用方只需普通 `import`，不用传任何标志。

解释器拒绝外来代码(E3009)，其他 target 在解析阶段就拒绝这个包，所以 `emo run` 跑不了触碰它的程序;用 `emo build -t c`。

## 使用这个包

```emo
import "term"
```

标准库随编译器发布，但它的包和别的包一样带版本：`import "term"` 需要在 manifest 的 `deps` 里写 `"term" = "0.1.0"`。

## 错误

遵循标准库的约定，失败的调用返回 `(R.ok, value)` 或 `(R.error, reason)`;reason 是一个以包名开头的 String，并点明操作——`term: enable_raw: not a terminal`、`term: size: Inappropriate ioctl for device`。输入结束不是错误：`read_line` 返回 `""`，`read_key` 返回 `Key.eof`。

## 按行读取

```emo
def read_line() (R, String)
```

从 stdin 读一行，**保留行终止符**——和 `bufio` 一样的选择，这样空行(`"\n"`)与输入结束(`""`)永远不会是同一个答案。最后一行没有终止符时按原样返回。含内嵌 NUL 的 String 会在那里截断，和每个 C 边界一样。

## 终端与尺寸

```emo
def is_tty() Bool
def size() (R, (Int64, Int64))
```

`is_tty` 在 stdin 是终端时为真。`size` 从终端驱动取 `(列, 行)`;stdin 不是终端(或驱动报不出尺寸)时返回 `(R.error, reason)`。

## Raw mode

```emo
def enable_raw() (R, Int64)
def restore() (R, Int64)
```

`enable_raw` 把 stdin 切到 raw mode：字节不缓冲、不回显，Ctrl-C 与 Ctrl-Z 是按键而不是信号。切换前设置会被保存;`restore` 恢复它。两者成功时都返回 `(R.ok, 0)`。`enable_raw` 是幂等的，raw mode 关闭时 `restore` 什么也不做。

进程退出时会自动恢复保存的设置，所以没有显式 `restore` 就返回的程序也会把终端留在可用状态。不走出退出路径就结束进程的信号(`SIGKILL`，或程序尚未处理的 `SIGTERM`)绕过这一步;恢复手段是 shell 的 `reset` 命令。

## 按键事件

```emo
enum Key {
  char, ctrl, enter, tab, back_tab, backspace, escape,
  up, down, left, right, home, end, insert, delete,
  page_up, page_down,
  f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12,
  alt, unknown, eof
}

def read_key() (R, (Key, Int64))
```

`read_key` 阻塞等待下一个按键，返回枚举成员和一段 code：

| 成员 | code |
|---|---|
| `char` | 字符的 Unicode 标量值(按 UTF-8 解码) |
| `ctrl` | Ctrl-@ 到 Ctrl-Z，记为 `0`–`26` |
| `alt` | 紧随其后的 ASCII 字节值(控制键为 `1`–`26`) |
| `unknown` | 未解码的转义序列的最后一个字节 |
| `eof` | `0` |
| 带修饰键的转义序列 | 修饰位掩码(shift `1`、ctrl `2`、alt `4`、meta `8`);未修饰时为 `0` |
| 其他成员 | `0` |

Raw mode 让按键按下即到达;不开 raw mode 时终端自己的行规程仍然生效，`read_key` 看到的是整行。只有在 raw mode 开着时，Ctrl-C 才以 `Key.ctrl`、code `3` 的形式交给程序。

解码器识别终端为方向键、Home/End、Insert/Delete、Page Up/Page Down、F1–F12、Shift-Tab 与 Alt+按键发送的序列。Esc 之后 50 毫秒内没有下一字节就是 `Key.escape`——区分单个 Esc 与序列开头，这是终端的惯例做法。修饰键参数(`Esc [ 1 ; 5 A` 之 struct)会解码进按键的 code：`Key` 成员仍是基础按键，code 携带修饰位掩码;Ctrl-Up 是 `(Key.up, 2)`，Shift-Left 是 `(Key.left, 1)`。鼠标报告与 bracketed paste 由输入事件表面(`read_event`/`poll_event`)解码;`read_key` 对它们回答 `Key.unknown`。焦点事件不解码。

## 输入事件

```emo
enum EventKind { key, mouse_down, mouse_up, mouse_move, wheel_up,
                 wheel_down, paste, resize, tick }

struct Event {
  def init(kind EventKind, key Key, code Int64, button Int64, x Int64,
           y Int64, mods Int64, text String)
  def kind() EventKind
  def key() Key
  def code() Int64
  def button() Int64
  def x() Int64
  def y() Int64
  def mods() Int64
  def text() String
}

def read_event() (R, Event)
def poll_event(ms Int64) (R, Event)
def now_ms() Int64
```

`read_event` 阻塞等下一个输入事件并返回解码结果：按键事件携带与 `read_key` 相同的 `(Key, code)` 对——带修饰键的转义序列在 code 里是修饰位掩码，`mods` 重复这些位，`Key.alt` 的 `mods` 为 `4`;鼠标事件携带按键(0 左键、1 中键、2 右键，滚轮或单纯移动为 0)、事件落点的 0-based 格子，以及修饰位 shift 1、ctrl 2、alt 4、meta 8，与 `emo/ui` 指针事件共用同一套词汇。鼠标同时解码 SGR 编码(`ESC [ < b ; x ; y M/m`)与 X10 回退编码(`ESC [ M Cb Cx Cy`)，即程序打开鼠标跟踪后终端回报的格式;坐标以 1-based 到达，以 0-based 返回。X10 不指明释放的是哪个键，因此它的释放回答最近按下的键。xterm 鼠标协议只有一位 Meta/Alt，报告为 alt `4`;meta `8` 留给能区分两者的协议。bracketed paste(`ESC [ 200 ~ ... ESC [ 201 ~`)是一个 `paste` 事件，整段内容放在 `text` 里;bracketed-paste 模式需要程序自己在终端上打开。`resize` 事件在 `x` 与 `y` 里携带新的列数与行数，来自第一次 `read_event` 或 `poll_event` 安装 SIGWINCH 处理后的信号。输入已经结束时返回 `(R.error, …)`——这是给调用方的停止信号，与 `read_line` 的 `""` 同一个约定。

`poll_event` 最多等 `ms` 毫秒;等空了返回一个 kind 为 `tick` 的事件，输入已经结束则返回 `(R.error, …)`——在死掉的输入上不停空转是调用方的错，错误信息会说明这一点。

`now_ms` 是毫秒单调钟——永不回退，这是它唯一不依赖墙上时钟的事实。

解码样本是 `examples/term_events`：管道喂入的鼠标报告与按键字节，以及 `read_event` 对它们的回答。

## 边界与限制

- **只读 stdin。** 包读文件描述符 0，也就是 TUI 绘制的那个终端。读第二个终端，或由调用方指定文件描述符，不在范围内。
- **Unix 终端。** 包只支持 `c` target，使用 POSIX termios;Windows 控制台不是目标。
- **resize 事件需要 SIGWINCH。** `size()` 按需回答当前尺寸;第一次 `read_event` 或 `poll_event` 安装 SIGWINCH 处理并启动 self-pipe 之后，`resize` 事件到达。
- **Esc 的时序。** Esc 之后那 50 毫秒的等待是包里唯一的时序。远程或很慢的终端若把一个转义序列的字节拆得比这更开，就会先看到 `Key.escape`，再看到剩下的字节。

## 示例

```emo
import "term"

def main() {
  const (R.ok, _) = term.enable_raw()
  var more = true
  while more {
    const (R.ok, key) = term.read_key()
    case key {
      (term.Key.ctrl, 3) then { more = false }
      (term.Key.enter, _) then { println("enter") }
      (term.Key.char, code) then { println("char ${code}") }
      default then {}
    }
  }
  term.restore()
}
```

可运行的示例是 `examples/term_demo`，它一直按行读到输入结束。
