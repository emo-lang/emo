# The EmoUI Guide

The complete guide to EmoUI. EmoUI is the component-based UI framework
written in Emo: one declarative tree of nodes is rendered by a headless test
backend, a macOS/AppKit window, a GTK 4 window, a browser page over Wasm, or
a framebuffer — from the same application code. This page is what `emo man
emo-ui-guide` serves (`emo man emo-ui-guide --cn` serves its Chinese mirror);
`projects/emo-ui/docs/` carries the per-package references and points back
here, and [`docs/emo-ui/intro.md`](../emo-ui/intro.md) is the shorter
getting-started page.

Every program in this guide was run against the sources as written; the
headless listings print exactly the bytes shown.

## Scope and guarantees

EmoUI's whole contract is **one application, every surface**. You write a
model, a pure `update`, and a pure `view` that builds a tree of nodes; a
backend mounts that tree on its platform and delivers events back into the
loop. The application never names a platform — the platform lives in the
backend package and in a thin entry module.

- **No template language.** The UI is plain Emo code, with the same
  philosophy as configuration: a component tree is nested calls over an
  explicit `Array[ui.Node]`. There is no markup, no `.new` in a tree, no
  implicit child collection.
- **One tree type.** `ui.Node` is an interface; `Column`, `Row`, `Overlay`,
  `Split`, `Scroll`, `Text`, `Button`, `TextInput`, `Image`, `Spacer` and
  `Canvas` are structs with typed props, reached through lowercase
  constructors (`ui.column`, `ui.text`, …). A name means the same component
  on every backend.
- **Typed styles.** `ui.Style` is an immutable value built by `ui.style()`
  and copied with `with_*` methods — no stringly maps, no default
  parameters, and every contradiction (a crossed size bound, a negative
  inset) raises where it is written.
- **Elm state.** Events are typed messages registered Emo-side and delivered
  to the backend as integer tags; `update` stays typed, and the application's
  types never cross the backend seam.
- **Byte-identical where bytes can be compared.** The headless `debug`
  backend renders every tree into a stable text form, and the same
  application run through it produces identical output on the interpreter and
  on every hosted target (`c`, `wasm`). That is the framework's own test
  discipline, and it is the one this guide teaches for your app too.
- **Portability by construction.** A component built from the portable
  primitives runs on every backend. A component that names a platform
  package (`ui_fb`'s selection marks, say) is portable exactly as far as
  that package is, and the platform name at the call site is the visible
  boundary.

The core package `emo/ui` is pure Emo — no FFI, no platform code — and
declares the targets `c`, `wasm` and `riscv64`. The native and web backends
are packages of their own beside it.

## Setting up a project

EmoUI is a project of its own, not a bundled standard-library package, so
its packages reach an application through a **staged registry**. From a
checkout of the compiler's repository:

```console
$ scripts/stage-registry.sh "$PWD/.emo-registry"
$ export EMO_REGISTRY="$PWD/.emo-registry"
```

`stage-registry.sh` copies the family packages (`emo/ui` and its backends)
and the whole bundled standard library into one directory; `EMO_REGISTRY`
points dependency resolution at it. Then scaffold an application and pin the
core:

```console
$ emo new counter
$ cd counter
```

```emo
// package.emo
package {
  name = "counter"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "emo/ui" = "0.1.0"
  }
}
```

Resolve and run:

```console
$ emo deps resolve        # writes package.lock — commit it beside the manifest
$ emo run main.emo
```

`emo run` executes on the interpreter and refuses foreign code (E3009), so
it runs applications built on `emo/ui`, the headless backend and the
framebuffer, but never the macOS or GTK backends — those are built:

```console
$ emo build main.emo --target c -o app
$ ./app
```

The same sources build for the web with `--target wasm -o app.wasm` and for
the metal with `--target riscv64`.

## Your first interface: the headless loop

The honest way to learn EmoUI is headless. The `debug` backend — a module of
the core package, reached as `ui.debug` — paints nothing and has no input
source: it renders every tree the loop hands it into stable text, and you
step events into the loop by hand. It is the reference implementation of the
backend seam, and the fastest loop a UI can run in.

```emo
// main.emo
import "emo/ui"

struct Model {
  def init(count Int64) {
    self.count = count
  }

  def count() Int64 {
    return self.count
  }
}

def update(msg Any, m Model) Any {
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  return ui.column([
    ui.text("Hello, EmoUI", ui.style())
  ], ui.style().with_padding(24.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(count: 0), backend)
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

```text
Column pad=24.0 gap=0.0 align=start grow=false w=auto h=auto
  Text "Hello, EmoUI" pad=0.0 gap=0.0 align=start grow=false w=auto h=auto
```

That text form — one node per line, two spaces per level, the node's props
then a style summary in a fixed field order — is the **debug form**. It is
what the framework's own goldens are pinned against, and it reads a tree
back to you exactly as a backend will see it.

The pieces:

- `import "emo/ui"` binds the core as `ui`. Its sibling modules ride the
  same import: `ui.scene` (drawing), `ui.widgets` (composite controls),
  `ui.debug` (this backend).
- `view` takes the loop's `Registry` first, then the model, and returns a
  `ui.Node`.
- `update` takes the message and the model and answers the next model.
- `ui.run(view, update, model, backend)` builds the first tree, mounts it,
  and — for a backend with an input source — enters the platform's loop.
  The debug backend's `run()` returns immediately, and the hand that holds
  the backend steps events in.

Add state and a click. Messages are values; `view` registers each one with
`reg.on` and puts the returned tag on a button:

```emo
struct Inc {
  def init() {
  }
}

struct Dec {
  def init() {
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Inc) {
    return Model.new(count: m.count() + 1)
  }
  if msg.is(Dec) {
    return Model.new(count: m.count() - 1)
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  // Tags are taken in statements of their own, before the tree is built:
  // `on` is a side effect, and the registration order is what fixes the
  // tag numbers — inc is 0, dec is 1, on every run.
  const inc = reg.on(Inc.new())
  const dec = reg.on(Dec.new())
  return ui.column([
    ui.text("count = ${m.count()}", ui.style()),
    ui.row([
      ui.button("+", inc, ui.style()),
      ui.button("-", dec, ui.style())
    ], ui.style().with_gap(8.0))
  ], ui.style().with_padding(24.0).with_gap(12.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(count: 0), backend)
  backend.deliver(0)   // a click on "+"
  backend.deliver(0)
  backend.deliver(1)   // a click on "-"
  // ... print backend.log() as before
}
```

The log now holds four trees, and the last one reads `count = 1`. One
delivery is one lap of the loop: the tag becomes its message, the message
becomes the next model, the model becomes the next tree, and the backend is
handed the old tree and the new one.

## The application loop

### The shape

An EmoUI application is three functions and a backend:

```emo
def update(msg Msg, m Model) Model { ... }
def view(reg ui.Registry, m Model) ui.Node { ... }
def main() {
  ui.run(view, update, Model.new(...), backend)
}
```

`view` and `update` arrive at the loop as `Block` values and the model as
`Any` — the loop cannot name your types, so typing resumes at your own
signatures. A bare def name is a value in Emo, which is why `view` and
`update` pass directly.

### Messages and the registry

The `Registry` is the object that turns your typed messages into the integer
tags a backend delivers. It belongs to one running loop; the loop hands it
to `view`, and you never build one yourself.

- `reg.on(msg)` registers a message value and answers its tag. Equality on
  instances is structural, so registering the same message twice answers the
  same tag — the stability a button needs across renders.
- `reg.on_input(name, make)` registers a text field's *factory* under a name
  of your choosing and answers one stable tag. The factory is a `->` closure
  taking the delivery's `(text String, key Int64)` and returning a message.
- `reg.on_pointer(name, make)` registers a canvas's pointer factory the same
  way; its closure takes one `ui.PointerEvent`.

Three rules the loop enforces, each refusing at the seam rather than
dropping the event:

1. **Tags are taken in statements of their own, before the tree is built.**
   `on` is a side effect; a statement of its own keeps the registration
   order — and so the tag numbers — visible at the call site.
2. **A message that carries a value cannot be `on`'d.** A distinct message
   per value would allocate a tag per render. The value-carrying message is
   the factory's job (`on_input`), and the name — not the value — is what
   the tag dedups on. An empty name is refused.
3. **A delivery carries exactly one payload.** A click is `("", 0)`; typing
   rides as the text `(text, 0)`; a key the toolkit did not consume rides as
   `("", key)`. Text and a key are never both set, a payload on a click tag
   is refused, and an empty delivery on a field's tag is refused.

### Messages: structs or enums

Both spellings are used in real applications, and the choice is forced by
one fact: `is()` raises on an enum member.

- **Clicks only** — an `enum Msg` with a typed `update(msg Msg, m Model)`
  reads best (`case msg { Msg.inc then { ... } }`). The calculator app is
  written this way.
- **A loop with a text field** — the field's factory returns whatever it
  builds, so `update` takes `msg Any` and every message must be a struct
  discriminated with `msg.is(...)`. The convergence corpus is written this
  way, and its header records why.

### The four entry points

```emo
ui.run(view, update, model, backend)
ui.run_subs(view, update, subs, model, backend, clock)
ui.run_raw(view, update, model, backend)
ui.run_subs_raw(view, update, subs, model, backend, clock)
```

`run_subs` adds a `subs(reg, model)` function and an effects clock — see
[Effects](#effects-timers-frames-streams-and-resize). `run_raw` is the same
loop without the registry: the backend's tag **is** the message, handed to
`update(tag Int64, m Model)` as it arrives. It exists for applications whose
messages are already integers — a text editor's keys — and it refuses a
payload outright, because a payload has no integer to be:

```emo
struct Model {
  def init(count Int64) {
    self.count = count
  }

  def count() Int64 {
    return self.count
  }
}

def update(tag Int64, m Model) Model {
  if tag == ui.key_enter() {
    return Model.new(count: m.count() * 10)
  }
  return Model.new(count: m.count() + 1)
}

def view(reg ui.Registry, m Model) ui.Node {
  return ui.text("count ${m.count()}", ui.style())
}

def main() {
  const be = ui.debug.Debug.new()
  ui.run_raw(view, update, Model.new(0), be)
  be.deliver(0)                 // the tag is the message: count = 1
  be.deliver_text(0, "typed")   // exits with E3010: the raw loop refuses a payload
}

main()
```

## The tree

### The primitives

Containers take an `Array[ui.Node]`; leaves take their props. Every
constructor's last parameter is a `ui.Style`.

| Node | Constructor | What it is |
|---|---|---|
| `Column` | `ui.column(children, style)` | stacks children top to bottom |
| `Row` | `ui.row(children, style)` | lays children out left to right |
| `Overlay` | `ui.overlay(children, style)` | stacks children in one frame, in draw order; the last is on top |
| `Split` | `ui.split(first, second, ratio, axis, event, style)` | two children on one axis, divided at `ratio` (0..1); a pointer drag on the divider resizes, delivered to `event` |
| `Scroll` | `ui.scroll(children, style)` | a viewport; content clipped to the frame |
| | `ui.scrolled(children, dx, dy, style)` | a viewport whose content sits at the model's offset |
| | `ui.scrolled_event(children, dx, dy, event, style)` | one that also takes a wheel, delivered to `event` |
| `Text` | `ui.text(body, style)` | a run of text |
| | `ui.paragraph(body, style)` | a run that wraps between words |
| | `ui.marked_text(body, start, len, style)` | a run with a byte span a backend may paint behind it (a selection) |
| `Button` | `ui.button(label, event, style)` | carries an event tag, never a closure |
| `TextInput` | `ui.text_input(value, event, style)` | an editable field; `event` is where typing and its keys arrive, `-1` for display-only |
| | `ui.focused_input(value, event, caret, style)` | one the application wants holding the keyboard; `caret` is a byte offset, `-1` leaves the widget's alone |
| `Image` | `ui.image(src, style)` | the `src` is the host's own spelling (a path, a URL) |
| `Spacer` | `ui.spacer(style)` | an empty box — a gap, a rule when filled, a grower that pushes siblings apart |
| `Canvas` | `ui.canvas(ops, event, style)` | a drawing, see [The pointer and the canvas](#the-pointer-the-canvas-and-scroll-viewports) |

The `-1` convention is the core's "no event" mark: a `TextInput` with tag
`-1` is display-only, a `Canvas` with `-1` takes no pointer, a `Split` with
`-1` has a fixed divider. Emo spells the number `0 - 1`.

### Children are an argument, never a block

A child list is an explicit `Array[ui.Node]`. A trailing block is for
callbacks and iteration, and where it produces a value it returns it; no
construct collects a block's statements into children. A list that is not
known until it is walked is built with the language's `ArrayBuilder`:

```emo
def inbox(users Array[User]) ui.Node {
  const rows = ArrayBuilder.new()
  for var i = 0; i < users.length(); i = i + 1 {
    rows.push(card(users[i]))
  }
  return ui.column([
    ui.text("Inbox", ui.style()),
    ui.column(rows.to_array(), ui.style().with_padding(12.0))
  ], ui.style())
}
```

### Components are plain defs

A component is a def that returns a `ui.Node` — capitalized types are never
invoked and `.new` never appears in a tree:

```emo
def card(user User) ui.Node {
  return ui.row([
    ui.image(user.avatar(), ui.style().with_width(32.0).with_height(32.0)),
    ui.column([
      ui.text(user.name(), ui.style()),
      ui.text(user.title(), ui.style().with_role(ui.Role.muted))
    ], ui.style().with_gap(2.0))
  ], ui.style().with_gap(12.0).with_align(ui.Align.center))
}
```

### Keys: identity across renders

A tree is rebuilt on every event, and a backend that keeps its widgets
(AppKit, GTK, the framebuffer's windows) has to know which old node each new
node continues. Identity is **position and kind**: a child without a key
continues the unkeyed child that held its position among its unkeyed
siblings, when the two are of the same struct. `ui.keyed(key, node)`
overrides position, so a row that moves, arrives or leaves keeps the widget
it had — a list keeps its scroll position, a field keeps its focus:

```emo
rows.push(ui.keyed("item-${i}", ui.row([ ... ], ui.style())))
```

Two children of one node under one key raise, and `keyed` on a struct the
core does not know raises — a key that would not exist is not handed back
silently. The rules are pinned as text in the framework's golden; see
[Reconciliation](#reconciliation-how-a-kept-ui-keeps-its-widgets).

## Layout: the style vocabulary

`ui.style()` answers a style with every slot unset, and each `with_*` copy
sets one slot and keeps the rest. Styles are immutable, so helpers share
freely:

```emo
def title() ui.Style {
  return ui.style().with_size(18.0).with_weight(ui.Weight.bold)
}
```

### The portable layout facts

- `with_padding(p)` — space on all four edges; `with_insets(ui.insets(top,
  right, bottom, left))` says the four edges individually and **replaces**
  the uniform padding where set — the two never mix.
- `with_gap(g)` — space between a container's children.
- `with_align(a)` — where a child sits on the container's cross axis:
  `Align.start`, `Align.center`, `Align.end`, `Align.stretch`.
- `with_grow(true)` — the child takes the container's leftover space along
  the main axis. `grow` is the leftover **share**, not a promise of equal
  final size.
- `with_width(w)`, `with_height(h)` — a fixed length. Without one, a width
  follows its content and a leaf's height is its own. Unset is explicit: the
  slot is a `(R, Float64)`, `(R.error, 0.0)` is "the platform decides", and
  the debug form prints it `auto`.
- `with_min_width(w)` / `with_max_width(w)` and the height pair floor and
  cap whatever the box measures. A crossing pair raises at the copy, naming
  both numbers.
- `with_aspect(r)` derives the axis the style leaves unfixed; `r <= 0`
  raises.
- `with_clip(true)` is a container's overflow rule: children paint only
  inside the frame, where the painter can cut them.
- `with_text_align(a)` — how a run sits inside its own box
  (`TextAlign.start/center/end`); the container's `align` still places the
  box itself.

Lengths are the **backend's logical unit**: points on macOS, CSS pixels on
the web, pixels on the framebuffer. A number is portable; a pixel-exact
reading of it is not.

The TUI counted cells and the terminal taught the box model; that backend
has since been retired, and the EmoOS framebuffer carries the walk today.

## Paint: the look, text, and themes

### The look

What a box is painted with rides one `Look` value inside the style:

- `with_color(packed)` — the ink (text and strokes); `with_fill(packed)` —
  the ground behind the box.
- A colour is one packed RGBA word, `0xAARRGGBB`: `0xFF3366CC` is opaque
  `(0x33, 0x66, 0xCC)`. Build one from parts with `ui.scene.rgb(r, g, b)` /
  `ui.scene.rgba(r, g, b, a)`.
- `with_font(family)` — a family name the toolkit resolves; there are no
  font files in the core.
- `with_size(px)`, `with_weight(ui.Weight.regular|bold)`,
  `with_italic(on)`.
- `with_border(px)` and `with_border_color(packed)`; `with_radius(r)` rounds
  the frame; `with_opacity(a)` fades it; `with_visible(false)` skips it.
- `with_gradient(ui.linear(from, to, ui.GradientAxis.horizontal|vertical))` —
  a two-stop ramp that **replaces** the flat fill where set.
- `with_shadow(ui.shadow(color, radius, dx, dy))` — a blur behind the frame;
  the offset may point either way, a negative radius raises.
- `with_float(x, y)` — the one placement an overlay's shared frame cannot
  express: a point inside the parent, for tooltips and badges.

Every backend paints what its platform honors — the web backend maps all of
the fields to CSS, the native backends carry them through their toolkit's
verbs, and the framebuffer paints the gradient, the shadow and the clip. A
leaf whose style sets nothing writes the bytes it always wrote.

`ui.text_width(body, size)` measures a run as `0.6 × size` per code point —
an estimate stated as one, so a `size`d label measurably widens its box; a
backend's real font metrics are its own to tighten.

### Wrapping

`ui.text` lays its body out on one line (`Wrap.no_wrap`). `ui.paragraph` is
the one constructor that wraps between words (`Wrap.words`); `with_wrap(
ui.Wrap.ellipsis)` clips a run with an ellipsis.

### Themes

A theme is a palette said once: five roles, each a `Look`.

```emo
const theme = ui.theme_light()   // or ui.theme_dark()
```

Mark a style with `with_role(ui.Role.ink|fill|muted|accent|danger)` and
resolve the tree at build time:

```emo
def view(reg ui.Registry, m Model) ui.Node {
  const tree = ui.column([
    ui.text("Themed", ui.style().with_role(ui.Role.ink).with_size(18.0)),
    ui.button("toggle theme", flip,
      ui.style().with_role(ui.Role.accent).with_radius(6.0))
  ], ui.style().with_role(ui.Role.fill).with_padding(16.0))
  return ui.with_theme(theme_of(m.dark()), tree)
}
```

The role's colour and ground replace the style's; the node's own type,
border, radius and the rest stay, and the role clears as it resolves, so the
walk is idempotent. There is no cascade, no selector and no ambient theme —
the tree the reader sees is the tree a backend paints. Build a palette with
`ui.theme_ink(packed)` / `ui.theme_fill(packed)` and the `Theme.with_*`
copies.

## Text input, keys, and focus

An editable field's tag comes from `on_input`, and everything the toolkit
does not consume arrives on that tag: typing as the text, a key as the key.
The factory tells one from the other by the key being zero:

```emo
const draft = reg.on_input("draft", -> (t String, k Int64) {
  if k == ui.key_enter() {
    return Submit.new()
  }
  if k == ui.key_escape() {
    return Cancel.new()
  }
  return Typed.new(text: t)
})
```

The key vocabulary is the core's contract — the same numbers on every
backend. A printable key is its own byte and the Ctrl chords are their ASCII
codes (`Ctrl+Q` is `ui.key_quit()`); everything without a byte sits above
255: `ui.key_enter()`, `key_backspace()`, `key_tab()`, `key_shift_tab()`,
`key_escape()`, `key_delete()`, the arrows `key_left()` … `key_down()`,
`key_home()`, `key_end()`, `key_page_up()`, `key_page_down()`, `key_insert()`,
`key_f1()` … `key_f12()`, and the `key_shift_*()` movement keys a selection
extends with.

What the toolkit consumes, the application never sees: editing keys stay
native, and a backend that owns the widget keeps the person's keystrokes
across renders — the next render's value is written back only where it
differs from the model's, so a programmatic write can never read as typing.
Enter on a focused field is forwarded everywhere; Escape on GTK.

Focus is application state. The model names the focused field,
`ui.focused_input` marks it, and the order is the application's own list:

```emo
if msg.is(Tab) {
  return Model.new(focused: ui.next_focus(["name", "email"], m.focused()))
}
```

`ui.prev_focus` walks it backwards (the key `key_shift_tab` is what the
backend hands over for Shift-Tab). `ui.next_focus` and `prev_focus` wrap,
and a stale name starts at the first (or last) entry — nothing strands the
keyboard. `ui.text_width` grows a field's box with its type, and
`focused_input`'s `caret` places the caret at a byte offset when the
application has an opinion.

## The pointer, the canvas, and scroll viewports

A `Canvas` node carries a drawing instead of children: an
`Array[ui.scene.Op]` painted at the node's frame. The scene is **data**, not
a paint callback — a value can be diffed, cached and pinned byte for byte,
which is what a closure cannot cross the FFI to do:

```emo
const ops = [
  ui.scene.rect(0.0, 0.0, 200.0, 80.0, ui.scene.rgb(246, 247, 249)),
  ui.scene.line(0.0, 40.0, 200.0, 40.0, 1.0, ui.scene.rgb(200, 200, 200)),
  ui.scene.rounded_rect(4.0, 4.0, 30.0, 20.0, ui.scene.rgb(51, 102, 204), 4.0),
  ui.scene.dashed_line(0.0, 60.0, 200.0, 60.0, 1.0, ui.scene.rgb(120, 123, 134),
    ui.scene.Dash.dotted),
  ui.scene.text(100.0, 40.0, "mid", 12.0, ui.scene.Anchor.middle,
    ui.scene.Weight.regular, ui.scene.rgb(20, 30, 40)),
  ui.scene.picture(8.0, 8.0, 32.0, 32.0, "logo.svg")
]
return ui.canvas(ops, chart, ui.style().with_height(80.0))
```

Coordinates are canvas-local — the node's top-left is the origin, and the
unit is the backend's. The vocabulary is deliberately small: filled
`rect`/`rounded_rect`, stroked `line`/`dashed_line` (`Dash.solid`, `.dotted`,
`.dashed`), `text` at a pen, and `picture` scaled to fit. A scene with a
picture in it renders everywhere; a painter that cannot draw one draws
nothing.

A canvas's `event` is a **pointer** tag, from `reg.on_pointer`. The
factory's closure takes one `ui.PointerEvent` — the kind, the point local to
the canvas, the drag or wheel deltas, the modifier bits:

```emo
const chart = reg.on_pointer("chart", -> (e ui.PointerEvent) {
  return Drag.new(event: e)
})
```

Kinds: `ui.pointer_move()`, `pointer_down()`, `pointer_up()`,
`pointer_wheel()`, `pointer_enter()`, `pointer_leave()`. Modifiers OR
together: `mod_shift()`, `mod_ctrl()`, `mod_alt()`, `mod_meta()` — test them
with `e.mods() & ui.mod_shift() != 0`.

Scroll viewports round the picture out. `ui.scrolled(children, dx, dy,
style)` places the content at the model's offset and clips it;
`ui.scrolled_event` additionally names the pointer tag a wheel over the
viewport lands on. Move the offset with `ui.scroll_by(offset, dx, dy)` and
pin it with `ui.scroll_clamp(offset, max_x, max_y)` — both take and answer
the `(R, (Float64, Float64))` the node carries, so the arithmetic never
invents a value.

## Effects: timers, frames, streams, and resize

A pure loop cannot start anything. A subscription is a value — a kind, a tag
and a period — and `run_subs` hands the model's current set to a clock after
every render. The set is **replaced whole**, so a subscription the model
stops naming stops:

```emo
def subs(reg ui.Registry, m Model) Array[ui.Sub] {
  const out = ArrayBuilder.new()
  out.push(ui.every(reg.on(Tick.new()), 500))   // the tag every 500 ms
  if m.loading {
    out.push(ui.after(reg.on(Timeout.new()), 3000))
  }
  return out.to_array()
}
```

The builders: `ui.every(tag, ms)` — a recurring timer; `ui.after(tag, ms)` —
a one-shot; `ui.on_frame(tag)` — every frame the backend draws;
`ui.on_resize(tag)` — the window changed size or scale; `ui.on_channel(tag)`
— a live feed the host sources itself; `ui.on_stream(tag, url)` — a
WebSocket the host reads, opened when the model names it and closed when the
model drops it.

The tag is delivered through the same sink a click uses, so `update` does
not change. The clock is the backend's: the macOS and GTK backends expose
`clock()` (an `NSTimer`, a `g_timeout` source), the web backend
`ui_web.effects(backend)`, and tests use `ui.ManualEffects`, whose `fire(
tag)` and `tags()` step a corpus without wall time.

The window's facts are a value too: `ui.Window` (width, height, scale),
answered by the backend through the `Screen` interface. The application
holds the concrete backend, so an `on_resize` message reads the new frame
straight from it:

```emo
const w = backend.window()   // Debug answers its ManualScreen: 800 × 600
```

`ui.debug.Debug` answers a fixed `ManualScreen` and `resize(w, h, scale)`
re-sets it by hand, so a corpus reflows without a toolkit.

## The widget vocabulary

The controls a screen is made of are composable functions in `ui.widgets` —
each a pure `(state) -> Node` built from the primitives, so no backend
learned a new node and every control runs on every backend at once:

| Widget | Call | Notes |
|---|---|---|
| checkbox | `ui.widgets.checkbox(checked, tag, label, style)` | the same tag checks and unchecks; the model flips the flag |
| tab | `ui.widgets.tab(label, tag, selected, style)` | the selected tab draws filled |
| tabs | `ui.widgets.tabs(labels, selected, style)` | a row of tabs; **the tags are the indices 0..n-1**, so register the tab messages first, in tab order |
| slider | `ui.widgets.slider(value, tag, style)` | `value` 0..100; the tag is a pointer tag (`on_pointer`) |
| separator | `ui.widgets.separator(style)` / `vseparator(style)` | a one-pixel rule |
| dropdown | `ui.widgets.dropdown(label, open, items, tag, style)` | `open` is the model's flag; each item carries its own tag |
| menu | `ui.widgets.menu(items, style)` | a framed column of nodes |
| tooltip | `ui.widgets.tooltip(target, text, style)` | a filled label raised over the target in an overlay |
| table | `ui.widgets.table(header, rows, style)` | a bold ruled header and grow cells; virtualize by handing it the rows in view |
| dialog | `ui.widgets.dialog(title, body, buttons, style)` | a scrim and a panel in an overlay; the open flag is the model's |

The widgets take plain integer tags, so they work in both loops — register
real messages with `reg.on` and pass those tags, or hand-run a numbering in
the raw loop. A control that needs a value reads it from the model, as
everything else does; the vocabulary adds no sink and no payload.

## Reconciliation: how a kept UI keeps its widgets

`ui.diff(old, next)` is the matching every retained backend runs: it lays
the tree the backend last saw against the next one and answers a `Patch`
per slot. The rules:

- **Identity is position and kind.** A child continues the unkeyed child at
  its position among its unkeyed siblings, when the two are of the same
  struct; a slot whose struct changed is replaced, and everything below a
  replaced slot is new.
- **A key overrides position.** `ui.keyed` children claim their old node by
  key wherever it moved; unkeyed siblings are unaffected by a keyed
  sibling's arrival or departure.
- **Two children under one key raise.** `ui.diff` names the key rather than
  guessing.
- A backend removes the children a kept container no longer names in the
  reverse old-index order (`ui.gone(p)` names them), so each index still
  names the child it did.

You usually meet the diff only through its refusals and through `keyed`.
But it is a public surface, and `ui.debug.diff_text(patch)` renders one as
text — the same form the framework's golden pins:

```emo
const patch = ui.diff(old_tree, new_tree)
println(ui.debug.diff_text(patch))
```

## Backends: from headless to the browser

One application, one entry module per surface. The portable code lives in an
application package of its own (`view`, `update`, `subs`, the model); each
entry is a handful of lines that names the backend.

### The headless `debug` backend

A module of `emo/ui`, no dependency to add. `ui.debug.Debug.new()` builds
it; `deliver(tag)` / `deliver_text(tag, text)` / `deliver_key(tag, key)` /
`point(tag, kind, x, y, dx, dy, mods)` step events by hand; `log()` answers
every tree rendered so far; `render(node)` and `diff_text(patch)` are the
text forms; `resize(w, h, scale)` sets the headless window. Runs on the
interpreter and on every hosted target, byte-identically.

### macOS (`emo/ui_macos`)

```emo
import "emo/ui"
import "emo/ui_macos"

def main() {
  ui.run(view, update, initial(),
    ui_macos.backend("Hello", 320.0, 480.0, ""))
}
```

```console
$ emo build main.emo --target c -o app && ./app
```

The backend constructor takes the window title, the frame, and an autotest
script — pass `""` for a real application; the script is the gate's comma
separated tag list that drives the window with no one at the keyboard.
`ui_macos.clock()` is the effects clock. The package declares the `c`
target and the `AppKit`/`QuartzCore` frameworks; it builds on Darwin.

### GTK 4 (`emo/ui_gtk`)

The same shape — `ui_gtk.backend(title, width, height, script)`,
`ui_gtk.clock()` — with `pkg_config = ["gtk4"]` as the whole packaging
story. It builds natively where GTK 4 answers, and the repository's gate
otherwise compiles the same generated C in the `emo-ui-gtk-build` container
(GTK 4 plus Xvfb), which is how a macOS host checks it.

### The web (`emo/ui_web`)

The wasm path is the browser path. The backend paints the tree onto the
wasm host's `canvas` doors — a full repaint per frame, no retained widgets —
and events re-enter through the module's `deliver`/`pointer` exports:

```emo
import "emo/ui"
import "emo/ui_web"

def main() {
  const backend = ui_web.backend(360.0, 480.0)
  ui.run_subs(view, update, subs, initial(), backend, ui_web.effects(backend))
}
```

```console
$ emo build main.emo --target wasm -o app.wasm
$ cp app.wasm <repo>/devtools/browser-host/
$ cd <repo>/devtools/browser-host && python3 -m http.server 8090
$ open "http://127.0.0.1:8090/index.html?wasm=app.wasm"
```

The browser host needs WasmGC (Chrome/Edge, Firefox 119+, Safari 18.2+).
Under Node, `node projects/emo-ui/wasm-runner.mjs app.wasm` runs the same
artifact on the compiler's own host. `backend.set_ground(color)` paints the
page's ground, and the backend's step doors (`deliver`, `deliver_text`,
`deliver_key`, `point`) drive it headlessly exactly as debug's do.

### The framebuffer (`emo/ui_fb`)

The pixel surface, in `projects/emo-desktop` — the backend the EmoOS
desktop runs. A pixel is one `0x00RRGGBB` word; a `Surface` is an interface
the host implements (the hosted one is `emo/ui_fb_canvas.canvas(w, h)`, a
`Bytes` you can digest), an `Input` feeds the events (`ui_fb.script(tags)`
is the scripted one), and a `raster.Strike` is the typeface
(`ui_fb.raster.strike(ui_fb.raster.inter(), 16)` — Inter, interface;
`mono()` is the monospace face):

```emo
import "emo/ui"
import "emo/ui_fb"
import "emo/ui_fb_canvas"

def main() {
  const surface = ui_fb_canvas.canvas(240, 120)
  ui.run(view, update, initial(),
    ui_fb.backend(surface, ui_fb.script([0, 0, 1]), strike()))
}
```

Runs on the interpreter, builds for `c`, `wasm` and `riscv64`; on the metal
the boot image implements `Surface` over the granted framebuffer and the
same loop drives the desktop's windows. `ui_fb_frame.digest(surface)` pins
a frame as one integer — the framebuffer's golden is digests, not bytes.

### The one-app-many-entries shape

`projects/emo-ui/apps/calculator` is the worked pattern: the application
package (`emo/ui_calculator`) carries `view`, `update` and the model; the
`debug/`, `fb/`, `gtk/` and `macos/` entries are each a package of their own
whose `main.emo` is the backend constructor call and nothing else. The
entry's only other job is platform sizing — the calculator's macOS entry
wraps `view_at(reg, m, mount.unit())` so the pad measures in the window's
unit. When you add a surface, you add an entry, never a branch.

> Three surfaces EmoUI once carried are gone: the TUI and SSR backends were
> removed (2026-12-10) and the `browser` target with its DOM backend was
> removed (2026-12-26) in favour of the wasm path above. Pages written
> before those dates — parts of `docs/emo-ui.md` included — still describe
> them; this guide and `projects/emo-ui/docs/` carry the current set.

## Testing an interface

The framework's own discipline, ready for your application:

1. **The debug golden.** Run the application headlessly, step a script
   through `deliver*`, print `backend.log()`, and pin the bytes as
   `expected.txt`. The loop's own corpus prints each state transition from
   `update`, so the trace covers behavior and rendering in one file. Compare
   across targets by building for `c` and `wasm` and running both — the
   bytes must match.
2. **The refusals.** Each contract the core enforces raises; pin the exit
   status and the message the way `projects/emo-ui/golden/*.emo` does.
3. **Manual clocks and screens.** `ui.ManualEffects.fire(tag)` steps a
   timer's tag without wall time and `tags()` pins the active set;
   `Debug.resize(w, h, scale)` reflows a screen without a toolkit. No test
   sleeps.
4. **The convergence corpus.** One application module, one entry per
   backend, one `expected.txt` — the shape `emo/ui_corpus` and
   `emo/ui_calculator` institutionalize. When you add a backend or a
   platform, the corpus is what tells you the application did not change.

## Worked examples

Three complete programs, simple to involved. Each runs headless with the
project scaffold from [Setting up](#setting-up-a-project); the listings are
whole files.

### A todo list — fields, lists, keys

Typing into a field, Enter submits, a row's button removes it. The field's
factory turns Enter into the submit message; the rows are keyed so a removal
keeps the other rows' widgets:

```emo
import "emo/ui"

struct Add {
  def init() {
  }
}

struct Typed {
  def init(text String) {
    self.text = text
  }

  def text() String {
    return self.text
  }
}

struct Removed {
  def init(index Int64) {
    self.index = index
  }

  def index() Int64 {
    return self.index
  }
}

struct Model {
  def init(draft String, items Array[String]) {
    self.draft = draft
    self.items = items
  }

  def draft() String {
    return self.draft
  }

  def items() Array[String] {
    return self.items
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Add) {
    if m.draft() == "" {
      return m
    }
    return Model.new(draft: "", items: m.items().append(m.draft()))
  }
  if msg.is(Typed) {
    return Model.new(draft: msg.text(), items: m.items())
  }
  if msg.is(Removed) {
    const left = ArrayBuilder.new()
    for var i = 0; i < m.items().length(); i = i + 1 {
      if i != msg.index() {
        left.push(m.items()[i])
      }
    }
    return Model.new(draft: m.draft(), items: left.to_array())
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  const add = reg.on(Add.new())
  const draft = reg.on_input("draft", -> (t String, k Int64) {
    if k == ui.key_enter() {
      return Add.new()
    }
    return Typed.new(text: t)
  })
  const rows = ArrayBuilder.new()
  for var i = 0; i < m.items().length(); i = i + 1 {
    rows.push(ui.keyed("item-${i}", ui.row([
      ui.text(m.items()[i], ui.style().with_grow(true)),
      ui.button("done", reg.on(Removed.new(index: i)), ui.style())
    ], ui.style().with_gap(8.0))))
  }
  return ui.column([
    ui.text("Todo", ui.style().with_size(20.0).with_weight(ui.Weight.bold)),
    ui.row([
      ui.text_input(m.draft(), draft, ui.style().with_grow(true)),
      ui.button("add", add, ui.style())
    ], ui.style().with_gap(8.0)),
    ui.column(rows.to_array(), ui.style().with_gap(4.0))
  ], ui.style().with_padding(24.0).with_gap(12.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(draft: "", items: ["write the guide"]),
    backend)
  backend.deliver_text(1, "second item")   // tag 1 is the draft field
  backend.deliver_key(1, ui.key_enter())   // Enter submits
  backend.deliver(2)                       // the first row's "done"
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

Two lessons live in the tags. Tag 0 is `add` (registered first), tag 1 the
field — which is why the script delivers text to `1`, and delivering text to
`0` is exactly the refusal the core raises ("carries a payload, and no
field registered it"). And each row's `Removed.new(index: i)` is its own
message, so each row's button carries its own tag — `Removed` instances are
compared structurally, and the registry keeps one tag per index.

### A settings screen — themes, layout containers, focus order

Insets, a split, an overlay, a scrolled viewport, and focus moved with
Tab:

```emo
import "emo/ui"

struct Model {
  def init(focused String) {
    self.focused = focused
  }

  def focused() String {
    return self.focused
  }
}

struct Tab {
  def init() {
  }
}

struct Typed {
  def init(text String) {
    self.text = text
  }

  def text() String {
    return self.text
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Tab) {
    return Model.new(focused: ui.next_focus(["name", "email"], m.focused()))
  }
  return m
}

def view(reg ui.Registry, m Model) ui.Node {
  const tab = reg.on(Tab.new())
  const name_field = reg.on_input("name", -> (t String, k Int64) {
    return Typed.new(text: t)
  })
  const email_field = reg.on_input("email", -> (t String, k Int64) {
    return Typed.new(text: t)
  })
  var name_input = ui.text_input("Ada", name_field, ui.style().with_grow(true))
  var email_input = ui.text_input("", email_field, ui.style().with_grow(true))
  if m.focused() == "name" {
    name_input = ui.focused_input("Ada", name_field, 0 - 1,
      ui.style().with_grow(true))
  }
  if m.focused() == "email" {
    email_input = ui.focused_input("", email_field, 0 - 1,
      ui.style().with_grow(true))
  }
  return ui.with_theme(ui.theme_light(), ui.column([
    ui.text("Settings", ui.style().with_role(ui.Role.ink).with_size(18.0)
      .with_weight(ui.Weight.bold)),
    ui.row([
      ui.text("Name", ui.style().with_width(64.0)),
      name_input
    ], ui.style().with_gap(8.0).with_align(ui.Align.center)),
    ui.row([
      ui.text("Email", ui.style().with_width(64.0)),
      email_input
    ], ui.style().with_gap(8.0).with_align(ui.Align.center)),
    ui.split(
      ui.text("general", ui.style()),
      ui.text("advanced", ui.style()),
      0.5, ui.SplitAxis.horizontal, 0 - 1, ui.style()),
    ui.overlay([
      ui.text("underneath", ui.style()),
      ui.text("on top", ui.style().with_fill(0xFFFFFFC0))
    ], ui.style()),
    ui.scrolled([
      ui.text("row one", ui.style()),
      ui.text("row two", ui.style())
    ], 0.0, 12.0, ui.style().with_height(40.0)),
    ui.button("next field (Tab)", tab, ui.style())
  ], ui.style().with_padding(16.0).with_gap(10.0).with_role(ui.Role.fill)
    .with_insets(ui.insets(16.0, 20.0, 16.0, 20.0))))
}

def main() {
  const backend = ui.debug.Debug.new()
  ui.run(view, update, Model.new(focused: "name"), backend)
  backend.deliver(0)          // the Tab button: focus moves to "email"
  println(backend.log()[1])
}

main()
```

The debug form shows what each decision did: the column prints
`insets=16.0,20.0,16.0,20.0` (the insets replaced the padding), the email
row's input prints `#2 focus` after the click (tags: tab 0, name 1, email
2), and the overlay's second child paints after the first — `on top` with
its translucent fill sits over `underneath`.

### A live chart — canvas, pointer, timer

The whole interactive surface in one screen: a bar driven by a 500 ms
subscription, a crosshair that follows the pointer, and the value read out
under the canvas. `ManualEffects` stands in for the clock so the script runs
anywhere:

```emo
import "emo/ui"

struct Tick {
  def init() {
  }
}

struct Drag {
  def init(event ui.PointerEvent) {
    self.event = event
  }

  def event() ui.PointerEvent {
    return self.event
  }
}

struct Model {
  def init(level Float64, crosshair Float64) {
    self.level = level
    self.crosshair = crosshair
  }

  def level() Float64 {
    return self.level
  }

  def crosshair() Float64 {
    return self.crosshair
  }
}

def update(msg Any, m Model) Any {
  if msg.is(Tick) {
    return Model.new(level: m.level() + 1.0, crosshair: m.crosshair())
  }
  if msg.is(Drag) {
    return Model.new(level: m.level(), crosshair: msg.event().x())
  }
  return m
}

def subs(reg ui.Registry, m Model) Array[ui.Sub] {
  return [ui.every(reg.on(Tick.new()), 500)]
}

def view(reg ui.Registry, m Model) ui.Node {
  const tick = reg.on(Tick.new())          // tag 0 — the subscription's too
  const chart = reg.on_pointer("chart", -> (e ui.PointerEvent) {
    return Drag.new(event: e)              // tag 1
  })
  const ops = ArrayBuilder.new()
  ops.push(ui.scene.rect(0.0, 0.0, 200.0, 80.0, ui.scene.rgb(246, 247, 249)))
  ops.push(ui.scene.line(0.0, 40.0, 200.0, 40.0, 1.0,
    ui.scene.rgb(200, 200, 200)))
  ops.push(ui.scene.rect(m.level(), 30.0, 8.0, 20.0,
    ui.scene.rgb(51, 102, 204)))
  ops.push(ui.scene.line(m.crosshair(), 0.0, m.crosshair(), 80.0, 1.0,
    ui.scene.rgb(204, 51, 51)))
  ops.push(ui.scene.text(m.crosshair() + 4.0, 12.0, "${m.crosshair()}", 10.0,
    ui.scene.Anchor.start, ui.scene.Weight.regular,
    ui.scene.rgb(204, 51, 51)))
  return ui.column([
    ui.canvas(ops.to_array(), chart, ui.style().with_height(80.0)),
    ui.text("level = ${m.level()}", ui.style())
  ], ui.style().with_padding(16.0).with_gap(8.0))
}

def main() {
  const backend = ui.debug.Debug.new()
  const clock = ui.ManualEffects.new()
  ui.run_subs(view, update, subs, Model.new(level: 0.0, crosshair: 100.0),
    backend, clock)
  backend.point(1, ui.pointer_move(), 64.0, 20.0, 0.0, 0.0, 0)
  clock.fire(0)
  clock.fire(0)
  const trees = backend.log()
  for var i = 0; i < trees.length(); i = i + 1 {
    println(trees[i])
  }
}

main()
```

Each frame's canvas prints its five ops; after the pointer step the crosshair
`Line` stands at `64.0`, and each `clock.fire(0)` advances the bar and the
readout (`level = 1.0`, then `2.0`). On the web this same application runs
against `ui_web.effects(backend)` and the browser's real timer; on macOS and
GTK, `ui_macos.clock()` / `ui_gtk.clock()`.

## Expected failures versus raises

The core refuses at the seam rather than dropping an event or guessing. The
message names the tag and the mistake; every one is pinned by a probe in
`projects/emo-ui/golden/`.

| You wrote | You get |
|---|---|
| text delivered on a click tag | E3010 — "carries a payload, and no field registered it" |
| a key delivered on a click tag | E3010 — a delivery carries one payload |
| text and a key in one delivery | E3010 — "carries text and a key" |
| an empty delivery on a field's tag | E3010 — "carries nothing" |
| a pointer through a click tag's dispatch | E3010 — a canvas's pointer tag is not a delivery |
| a click on a canvas's pointer tag | E3010 — a delivery is not a pointer |
| a payload through `run_raw` | E3010 — the raw loop's messages are the tags themselves |
| a canvas driven from `run_raw` | E3010 — the pointer carries coordinates; take the tagged loop |
| two children under one key | E3010 — `ui.diff` names the duplicated key |
| `ui.keyed` on a struct the core does not know | E3010 — a key that would not exist is refused |
| `with_min_width` above `max_width` (or the height pair crossed) | E3010 — the message names both numbers |
| a negative insets edge | E3010 — at the `ui.insets` factory |
| a negative shadow radius | E3010 — the offset may point either way, the blur may not |
| `with_aspect(0.0)` or below | E3010 — the ratio must be above zero |
| `reg.on_input("")` / `reg.on_pointer("")` | E3010 — the empty name names no field or canvas |
| `emo run` of an FFI-carrying package (`ui_macos`, `ui_gtk`) | E3009 — build with `emo build --target c` instead |

One printing fact to design around: interpolate only `String`, `Int64`,
`Bool` and `Float64` in text a golden will pin — an enum member or a tuple
does not print the same bytes on every target, so the debug form
destructures enums into names and never interpolates one.

## Current limitations

Stated plainly, from the framework's own missing-features assessment
([`docs/emo-ui-missing.md`](../emo-ui-missing.md)):

- An exception in a handler ends the application; there is no catch in the
  loop, and the two-event-loop question (Emo's scheduler beside a toolkit
  loop) is still open.
- No virtualized or recycling list — a long list builds every row and the
  registry's dedup walks its table per render; hand the table widget only
  the rows in view.
- No radio group, no progress indicator, no multi-line text editing.
- No selection, clipboard or input method in the core; `marked_text` is the
  one paint-only exception (the framebuffer's selection highlight).
- Fonts are toolkit-resolved family names, and text measurement is the
  0.6 × size estimate; a backend's real metrics are its own.
- The native walks do not apply the overflow clip (a leaf paints whole),
  and the framebuffer's single face ignores italic.
- No Windows, no mobile, no accessibility surface (roles, labels, focus
  announcement), no right-to-left layout, no app-packaging story.
- `on_channel` has a transport only on the web (`on_stream`, a WebSocket).

## Examples and related pages

Applications to read next, in rough order of involvement:

- `projects/emo-ui/apps/calculator/` — twenty keys, one app, four entries;
  the enum-messages style, and the gate that pins one `expected.txt` across
  the headless, framebuffer, AppKit and GTK 4 backends.
- `projects/emo-ui/apps/chart/` — pan by drag, zoom by wheel, a crosshair
  from the pointer, a live candle on the clock: the whole EmoUI surface in
  one portable module.
- `projects/emo-ui/web/showcase/main.emo` — the smallest complete app: the
  web backend's rounded corners, dashes and pictures.
- `projects/emo-ui/web/stream/` — a subscription over a WebSocket, opened
  and closed by the model.
- `projects/emo-ui/corpus/` — the convergence corpus application every
  backend runs unchanged.
- `projects/emo-desktop/fb/apps/` — the desktop's counter, file browser,
  editor and terminal on the pixel surface.

References and design records:

- `projects/emo-ui/docs/` — the package references: `ui.md` (the core),
  `debug.md`, `ui_macos.md`, `ui_gtk.md`, `ui_web.md`, `ui_corpus.md`,
  `ui_calculator.md`.
- `docs/emo-ui/intro.md` — the shorter getting-started page.
- `docs/emo-ui.md` — the design assessment and the evidence behind it
  (parts predate the TUI/SSR/browser removals).
- `docs/emo-ui-composition.md` — why children are an array and not a block
  form.
- `docs/emo-ui-missing.md` — the gaps this guide's limitations section
  summarizes.
