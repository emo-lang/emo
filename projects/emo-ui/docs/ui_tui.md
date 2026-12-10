# The `ui_tui` Package

The terminal backend: the portable tree measured in character cells and
painted as ANSI, a real interactive frontend — mouse clicks through a
hit table, keys on the focused field, wheel scrolls, a diff repaint
that does not flicker, and the subscriptions a clock drives. It is a
package of its own — `emo/ui_tui`, pinned against `emo/ui` — and
declares `ocaml`, `c` and `typescript`. `wasm` has no `printf` and is
not a target; `beam` is out until the OTP 29.1 compiler stops looping
on the consumer module the backend compiles into (`CHECK.md`, the beam
legs).

## Using the package

```emo
import "emo/ui"
import "emo/ui_tui"
```

The package is `emo/ui_tui` version `0.1.0`; a manifest pins both it
and `emo/ui` in `deps`.

## The backend

```emo
class Options {
  def init(alt Bool, mouse Bool)
  def alt() Bool
  def mouse() Bool
}

def backend(width Int64, height Int64, input Input) ui.Backend
def backend_opts(width Int64, height Int64, input Input,
                 opts Options) ui.Backend

class Tui {
  def window() ui.Window
}
```

`backend` is the entry an application passes to `ui.run` — both
options off, which is what a scripted golden runs on and what keeps a
golden's bytes the plain frame. `backend_opts` takes what a real
terminal wants: `alt` enters the alternate screen and hides the cursor
(both restored when `run` ends), `mouse` turns on button-event mouse
tracking in the SGR encoding, so a click arrives as cells.

`mount` and `patch` paint. A first paint clears and writes the whole
grid; a repaint **diffs** the frame before it and rewrites only the
cells that changed, cursor-addressed (`ESC[y;xH`) — a timer-driven
screen moves without the flicker a clear-and-rewrite flickers with. A
resize invalidates the previous frame and falls back to the full
rewrite at the new size.

`Tui` answers `window()` — the frame's cells, one cell a unit, the
step-104 facts an application re-reads on a resize message.

## The input seam

```emo
interface Input {
  def poll(wait_ms Int64) (R, Step)
  def now_ms() Int64
}

class Step {
  def init(tag Int64, text String, key Int64, kind Int64, x Float64,
           y Float64, dx Float64, dy Float64, mods Int64)
}

def script(tags Array[Int64]) Input
def steps(xs Array[Step]) Input
def click_step(tag Int64) Step
def point_step(tag Int64, kind Int64, x Float64, y Float64, dx Float64,
               dy Float64, mods Int64) Step
def key_step(key Int64) Step
def text_step(text String) Step

def step_resize() Int64    // 7; the size rides x and y
def step_tick() Int64      // 8
```

`poll` waits at most `wait_ms` for the next event and answers one
step; a source with nothing to say by then answers a **tick** step,
which is how the clock's timers and the resize poll get their turns
while nothing is typed. A negative wait blocks. `now_ms` is the
monotonic millisecond the deadlines are measured against — the
interpreter has no wall time, so the script's is a constant and no
timer fires on it.

A step's `kind`: `0` a delivery (a click's tag, a field's typed text,
a key), `1..6` the `ui.pointer_*` events, `7` a resize, `8` a tick. A
step with a **tag of its own** (0 or more) is delivered as it stands —
what a script names. A step with a **negative tag is unresolved**: the
backend routes it.

## The routing

| Step | Where it goes |
|---|---|
| kind 0, tag ≥ 0 | `deliver(tag, text, key)` as it stands |
| kind 0, tag < 0 | the focused field's tag — typed text as `(text, 0)`, a key as `("", key)`; dropped when nothing is focused |
| pointer down, tag < 0 | hit-tested: a button **arms** (its release delivers if it comes back inside — the same convention the native backends keep), a field's press delivers on its tag (the application owns the focus it wins), a canvas or a split band starts a drag |
| pointer move, tag < 0 | a drag's only: `point(move)` to the drag target, the point local to it, the deltas since the last point |
| pointer up, tag < 0 | a drag ends; a press whose release came back inside the same button delivers |
| pointer wheel, tag < 0 | the topmost scroll or canvas under the cell turns its tag, the point local to it, the deltas riding |
| resize | the frame refits; the resize subscription's tag delivers through the loop, and the next paint is a full rewrite at the new size |
| tick | the clock's due timers fire |

The hit table is what `place` records while it lays out: a region per
button, field, canvas, viewport and split band, in draw order — a
later region paints over an earlier one, so a hit test scans from the
end. The split's band is the boundary, one cell wide; the application
adjusts its ratio from the drag's deltas.

## The frame as data

```emo
def screen(root ui.Node, width Int64, height Int64) Array[String]
def frame_of(root ui.Node, width Int64, height Int64) Frame
def frame_runs(f Frame, y Int64, x Int64, run String, body String,
               out ArrayBuilder) ArrayBuilder
def diff_runs(prev Frame, next Frame, y Int64, x Int64, run String,
              body String, out ArrayBuilder) ArrayBuilder
```

`screen` returns the painted grid as `height` strings of `width`
columns — the layout arithmetic's answer, what a test reads without
bytes. `Frame` carries the rows beside a flat grid of each cell's SGR
parameters (the index `y * width + x`), "" when the cell is plain. The
runs are the emission's decision: `frame_runs` groups a frame's cells
into runs of equal look, `diff_runs` answers only the cells a frame
changed — what a test pins without bytes. The focused field's caret is
the one cell a terminal can paint: the value split at the caret's
byte, the cell under it reverse (`SGR 7` over the field's own look).

A look paints as SGR around a run: the ink (`38;2;r;g;b`), the fill
(`48;2;r;g;b`), a bold weight (`1`), joined by `;` — the same
parameters `sgr_body` answers for a style. A run with no look writes
no escape, so an unstyled frame is exactly the bytes it was before the
cell model, and every earlier golden keeps its bytes.

## The clock

```emo
class TuiClock {
  // ui.Effects
  def schedule(subs Array[ui.Sub], events ui.Events) Void
}

class Terminal {
  def init(width Int64, height Int64, input Input, opts Options)
  def backend() ui.Backend
  def clock() ui.Effects
  def window() ui.Window
}

def terminal(width Int64, height Int64, input Input) Terminal
def terminal_opts(width Int64, height Int64, input Input,
                  opts Options) Terminal
```

The terminal's clock is what `ui.run_subs` passes beside the backend:
the loop hands it the model's subscription set after every delivery,
and the run loop's poll is what gives it turns. A timer is due when
its deadline passes — a recurring one re-arms, a one-shot spends
itself. A frame subscription caps the wait at the terminal's frame
period (16 ms) and delivers once a wake. A resize subscription names
the tag a resize step delivers on, the way the macOS and GTK clocks
hand a resize tag to their toolkit's watcher. A channel has no
transport here, as on every other backend so far.

## The real terminal's input

```emo
import "term"

def real_input(poll_ms Int64) ui_tui.Input
```

`emo/ui_tui_term` (a c-target package beside this one) is the input
source a real terminal runs on: the standard library's `term` events
decoded into `Step`s — keys mapped onto the core's codes, a mouse
report an unresolved pointer step, a resize step when the terminal's
size changes between ticks. Its gate drives the interactive path
through a pipe and pins the frames byte for byte.

## The application shapes

```emo
// the interactive screen, no subscriptions
ui.run(view, update, model, ui_tui.backend_opts(w, h, input, opts))

// the screen with timers, frames and a resize
const t = ui_tui.terminal_opts(w, h, input, opts)
ui.run_subs(view, update, subs, model, t.backend(), t.clock())
```

## The box model

The model is in cells, unchanged by this round: a column stacks its
children downward inside its padding, one `gap` apart; a row lines
them up left to right. `grow` takes an equal share of the space left
over, and the last growing child takes the remainder so the box stays
flush. `align` places children across the other axis, `width` and
`height` fix an extent, and `padding` insets the whole box. A `Scroll`
is a vertical box whose content shifts by the model's offset and is
clipped to the viewport's frame; a `Split` divides its axis at the
ratio, its boundary a draggable band.

## Key and mouse semantics

- A key the backend does not consume rides the focused field's tag as
  `("", key)`. Tab is a key like any other; the application cycles its
  own focus order with `ui.next_focus`/`prev_focus`.
- A button activates on its **release**, inside the button — the same
  convention `ui_macos` and `ui_gtk` keep.
- The wheel's `dy` is `-1` up and `+1` down; the application applies
  it with `ui.scroll_by`.
- The mouse decodes the SGR encoding only (`ESC [ < b ; x ; y M/m`);
  a terminal without it sends nothing.
- The resize poll runs between events at the clock's quarter-second
  quantum; a terminal whose size the read cannot answer (a pipe) never
  resizes.

## The frame corpora

`golden/` is the unstyled screen, byte-identical on every target;
`colored/`, `layout/` and `text/` pin the look, the layout additions
and the wrap; `golden/mouse/` is this round's — the click, the typing,
the wheel, the resize and the tick arriving as unresolved steps, the
bytes a real terminal produces. The example `examples/tui_menu` is the
scripted menu, and `tui/term/` is the real input path's gate.
