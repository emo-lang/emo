# The `term` Package

The standard library's terminal-input surface: line reads, raw mode,
decoded key events, and the terminal's size, all on stdin (file
descriptor 0). It is the second native-binding package in the standard
library — the calls are `foreign def`s against a small C shim the
package carries in its own tree — and it declares `targets = ["c"]`.
The build compiles the shim by itself: consuming the package is plain
`import`, with no flags to pass.

The interpreter refuses foreign code (E3009) and the other targets
refuse the package at resolution, so `emo run` cannot execute a
program that touches it; build with `emo build -t c`.

## Using the package

```emo
import "term"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "term"` needs `"term" = "0.1.0"` in
the manifest's `deps` block.

## Errors

Following the standard library's convention, every failing call
answers `(R.ok, value)` or `(R.error, reason)`, the reason a String
that begins with the package name and names the operation —
`term: enable_raw: not a terminal`, `term: size: Inappropriate ioctl
for device`. End of input is not an error: `read_line` answers `""`
and `read_key` answers `Key.eof`.

## Line input

```emo
def read_line() (R, String)
```

One line from stdin, **terminator included** — the same choice
`bufio` makes, so an empty line (`"\n"`) and the end of the input
(`""`) are never the same answer. A last line without a terminator is
returned as it is. A String carrying an embedded NUL truncates there,
as at every C boundary.

## Terminals and size

```emo
def is_tty() Bool
def size() (R, (Int64, Int64))
```

`is_tty` is true when stdin is a terminal. `size` answers
`(columns, rows)` from the terminal driver, or `(R.error, reason)`
when stdin is not a terminal (or the driver reports no size).

## Raw mode

```emo
def enable_raw() (R, Int64)
def restore() (R, Int64)
```

`enable_raw` puts stdin in raw mode: bytes arrive unbuffered, echo is
off, and Ctrl-C and Ctrl-Z are keys rather than signals. The previous
setting is saved; `restore` puts it back. Both answer `(R.ok, 0)` on
success. `enable_raw` is idempotent, and `restore` with raw mode off
is a no-op.

The saved setting is restored automatically when the process exits, so
a program that returns without an explicit `restore` leaves the
terminal usable. A signal that ends the process without running its
exit path (`SIGKILL`, or `SIGTERM` before the program handles it)
bypasses that; the shell's `reset` command is the recovery.

## Key events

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

`read_key` blocks for the next key and answers the enum member plus a
code:

| Member | Code |
|---|---|
| `char` | the character's Unicode scalar value (UTF-8 decoded) |
| `ctrl` | Ctrl-@ through Ctrl-Z as `0`–`26` |
| `alt` | the following ASCII byte's value (`1`–`26` for a control key) |
| `unknown` | the final byte of an escape sequence the package does not decode |
| `eof` | `0` |
| modified escape key | the modifier bitmask (shift `1`, ctrl `2`, alt `4`, meta `8`); `0` when unmodified |
| every other member | `0` |

Raw mode is what makes keys arrive as they are pressed; without it the
terminal's own line discipline still applies, and `read_key` sees
whole lines. Ctrl-C reaches the program as `Key.ctrl` with code `3`
only while raw mode is on.

The decoder recognizes the sequences a terminal sends for the arrow
keys, Home/End, Insert/Delete, Page Up/Page Down, F1–F12, Shift-Tab,
and Alt+key. `Esc` followed by nothing within 50 ms is `Key.escape` —
the conventional way to tell a lone Esc from the start of a sequence.
Modifier parameters (`Esc [ 1 ; 5 A` and friends) are decoded into the
key's code: the `Key` member stays the base key and the code carries
the modifier bitmask; Ctrl-Up is `(Key.up, 2)` and Shift-Left is
`(Key.left, 1)`. Mouse reports and bracketed paste are decoded by the
input-event surface (`read_event`/`poll_event`); `read_key` answers
`Key.unknown` for them. Focus events are not decoded.

## Input events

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

`read_event` blocks for the next input event and answers it decoded:
a key event carries the same `(Key, code)` pair `read_key` packs — a
modified escape key's code is the modifier bitmask, `mods` repeats
those bits, and `mods` is `4` for `Key.alt`; a mouse event carries the
button — 0 left, 1 middle, 2 right, 0 for a wheel or a bare motion —
the 0-based cell it landed on, and the modifier bits, shift 1, ctrl 2,
alt 4, meta 8, the vocabulary `emo/ui`'s pointer events share. The
mouse decodes both the SGR encoding (`ESC [ < b ; x ; y M/m`) and the
X10 fallback (`ESC [ M Cb Cx Cy`), what a terminal answers when the
program has turned mouse tracking on; the coordinates arrive 1-based
and are answered 0-based. X10 does not name the released button, so
its release answers the last button pressed. The xterm mouse protocol
carries a single Meta/Alt bit, which is reported as alt `4`; meta `8`
is reserved for a protocol that distinguishes them. A bracketed paste
(`ESC [ 200 ~ ... ESC [ 201 ~`) is one `paste` event carrying its whole
run in `text`; the program turns bracketed-paste mode on at the
terminal itself. A `resize` event carries the new columns and rows in
`x` and `y`; it arrives from SIGWINCH after the first `read_event` or
`poll_event` installs the handler. An input that has ended answers
`(R.error, …)` — a stop for the caller, the way `read_line`'s `""` is.

`poll_event` waits at most `ms` for the next event and answers it
decoded; a wait that runs out with nothing to read answers an event
whose kind is `tick`, and an input that has ended answers
`(R.error, …)` — a poll that keeps spinning on a dead input is the
caller's mistake, and the error says so.

`now_ms` is the monotonic clock in milliseconds — never goes back,
which is the one fact about it that does not depend on the wall.

The decoded sample is `examples/term_events`: the pipe-fed mouse
reports and key bytes and what `read_event` answers for each.

## Boundaries and limitations

- **stdin only.** The package reads file descriptor 0, the terminal a
  TUI paints to. A program reading a second terminal, or a file
  descriptor chosen by the caller, is out of scope.
- **Unix terminals.** The package is `c`-target only and uses POSIX
  termios; Windows consoles are not a target.
- **Resize events need SIGWINCH.** `size()` answers the current size on
  demand; a `resize` event arrives after the first `read_event` or
  `poll_event` installs the SIGWINCH handler and starts its self-pipe.
- **Esc timing.** The 50 ms wait after Esc is the only timing in the
  package. A remote or very slow terminal that delivers one escape
  sequence's bytes further apart than that sees `Key.escape` followed
  by the remaining bytes.

## Example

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

The runnable demo is `examples/term_demo`, which reads lines until the
end of the input.
