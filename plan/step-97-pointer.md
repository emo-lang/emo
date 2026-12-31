# Step 97 — The pointer

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 96 (the canvas carries an event tag and a frame) · **Related:**
`docs/emo-ui.md` (Layers 5 and 6), `docs/emo-ui-missing.md` (§1),
`projects/emo-ui/` · **Status:** landed (2026-11-28) — T97.1–T97.9. The pure corpus and the
browser golden run; AppKit and GTK compile with the four-argument sink
and their window legs run on their hosts.

## Why this step exists

A click is not a pointer. A chart pans while the button is down, zooms
on the wheel, and reads a crosshair from where the pointer is — and the
event seam today carries `deliver(tag, text, key)`, an integer per
event with no coordinates anywhere in it. Step 96 gave a canvas a tag
and a frame; this step gives the backend something to say through them.

The seam is the same constraint as before: the C→Emo callback contract
names a **single-method interface**, and its tier is
`Float64`/`String`/`Bool`/`Int64`. A pointer event is six values of
those kinds, and a pointer tag names a node of a different class than
a click's — so it is a second sink, not a longer delivery.

## Goal

A pointer event reaches the application as a typed message with
coordinates local to the canvas that received it; an application can
pan, zoom and hover on every backend that owns a pointer device.

## Decisions settled here

- **A second single-method sink, `Pointer`.** `deliver` stays exactly
  as it was; `point(tag, code, x, y, dx, dy)` is its sibling.
  `dx`/`dy` are the deltas a drag and a wheel carry, zero for every
  other kind — a wheel's zoom is the first thing that needs them. The
  kind and the modifier bits ride one `code` integer because the metal's
  dynamic method call caps at eight arguments including the receiver;
  the application sees a `PointerEvent`, never the packing.
- **The seam grows by a parameter, not by a payload.** `Backend.mount`
  becomes `mount(root, events, pointer)`. A backend that cannot deliver
  either (the server-rendered one) still receives it; a backend that
  owns no pointer ignores it. The compiler already expands each
  interface parameter to its own `(trampoline, userdata)` pair, so the
  C shims grow four arguments, not a new contract.
- **Kinds and modifiers are the core's vocabulary**, spelled as
  functions like the keys: `pointer_move`, `pointer_down`,
  `pointer_up`, `pointer_wheel`, `pointer_enter`, `pointer_leave`; and
  `mod_shift`, `mod_ctrl`, `mod_alt`, `mod_meta` as bits. A backend
  translates its toolkit's event and never invents a number.
- **The canvas's `event` is the pointer target.** A canvas with `-1`
  receives nothing. Coordinates are local to the canvas — the painter
  already works in that space — and a backend delivers the point only
  when it lands inside the canvas's frame.
- **`Registry.on_pointer(name, make)` mirrors `on_input`.** The factory
  builds the application's message from
  `(kind, x, y, dx, dy, mods)`, one stable tag per canvas however often
  the pointer moves. A pointer tag is refused by `deliver` and a click
  tag by `point`; the two sinks never share a slot silently.
- **The toolkit owns the routing; the core owns the meaning.** AppKit,
  GTK and the DOM have the canvas widget under the pointer and give
  local coordinates directly. The framebuffer scans the canvas frames
  its box model produced. The debug backend and the terminal step one
  by hand or from a script. No backend re-implements the application's
  data-to-pixel mapping.
- **Focus is not this step.** It is the next input round (step 98): a
  focus model needs an identity payload and Tab traversal, and mixing
  it into the pointer would repeat the mistake Layer 5 already refused.

## The surface

```emo
interface Pointer {
  // code = (mods << 8) | kind; one integer because the metal's dynamic
  // call caps at eight arguments including the receiver.
  def point(tag Int64, code Int64, x Float64, y Float64, dx Float64,
            dy Float64) Void
}
def pointer_code(kind Int64, mods Int64) Int64
def pointer_kind(code Int64) Int64
def pointer_mods(code Int64) Int64

// kinds
def pointer_move() Int64      // 1
def pointer_down() Int64      // 2
def pointer_up() Int64        // 3
def pointer_wheel() Int64     // 4
def pointer_enter() Int64     // 5
def pointer_leave() Int64     // 6

// modifier bits
def mod_shift() Int64         // 1
def mod_ctrl() Int64          // 2
def mod_alt() Int64           // 4
def mod_meta() Int64          // 8

interface Backend {
  def mount(root Node, events Events, pointer Pointer) Void
  def patch(old Node, new Node) Void
  def run() Void
}

// The one value a pointer factory receives: six scalars would meet the
// `c` target's four-argument dynamic call, and a target limit is not a
// language surface.
class PointerEvent {
  def init(kind Int64, x Float64, y Float64, dx Float64, dy Float64,
           mods Int64)
  def kind() Int64
  def x() Float64
  def y() Float64
  def dx() Float64
  def dy() Float64
  def mods() Int64
}
```

`Registry.on_pointer(name String, make Block) Int64` — `make` takes one
`PointerEvent` — and `Registry.message_for_pointer(tag, kind, x, y, dx,
dy, mods) Block`.

## Acceptance

- A pointer delivery becomes the application's message with its
  coordinates; one canvas keeps one tag across renders; a click tag and
  a pointer tag refuse each other's sink.
- The debug backend steps a pointer by hand; the terminal steps one
  from a script; the same transition bytes are pinned.
- The browser host delivers `move`/`down`/`up`/`wheel` with the
  canvas-local point and the modifier bits; a stub-page golden pins the
  messages.
- AppKit and GTK install tracking on each canvas and compile with the
  four-argument sink; their window gates run on their hosts.
- The framebuffer backend satisfies the seam and delivers a
  hand-stepped pointer at the canvas frame.
- The existing goldens are byte-unchanged; `dune build` and `@fmt`
  clean.

## Tasks

- [ ] **T97.1** — The vocabulary and the sink: `ui.Pointer`, the six
      kinds, the four modifier bits, and `Backend.mount`'s third
      parameter, with `App`/`RawApp` implementing `point`.
- [ ] **T97.2** — The registry: `on_pointer` and
      `message_for_pointer`, the pointer slot array, and the two
      cross-sink refusals.
- [ ] **T97.3** — The debug backend: a stored pointer sink and
      `point(...)` for hand-stepping; core-test assertions for the
      factory, tag stability and the refusals.
- [ ] **T97.4** — The terminal: `Step` grows the pointer fields (kind
      0 = an event), `Poi` builds a pointer step, and `run` routes to
      the right sink; a scripted test.
- [ ] **T97.5** — The framebuffer: `Fb` carries the pointer sink and
      `ui_fb.canvas_at` finds the canvas frame and its tag; a
      hand-stepped test.
- [ ] **T97.6** — AppKit: `ui_canvas_tag`, a tracking area and the
      mouse/wheel events on `EmoCanvas`, and `ui_run`'s second sink.
- [ ] **T97.7** — GTK: the same tag verb and motion/click/scroll
      controllers on the drawing area; `ui_run`'s second sink.
- [ ] **T97.8** — The DOM: `dom_point_sink` and
      `dom_connect_point` in the browser host, the backend's canvas
      listener and local coordinates, and a stub-page golden.
- [ ] **T97.9** — The docs and trackers: `docs/ui.md`,
      `docs/emo-ui-missing.md`, `plan/README.md`, `docs/TASKS.md` + zh,
      and `CHECK.md`'s settle record.

## Risks

- **Coordinate systems.** AppKit is bottom-left, GTK and the DOM are
  top-left, and the canvas bitmap is drawn flipped. Each shim converts
  once, at the event, and the core never sees a window coordinate.
- **The wheel's units.** A toolkit's delta is its own (lines, pixels,
  or a smooth scroll). The kind and the deltas cross unchanged; an
  application that wants a step picks its own threshold, and a backend
  that can normalize says so in its reference.
- **A pointer over a kept canvas.** The canvas is a leaf the diff
  keeps by position and kind; its tag is what the frame gives it each
  time, so a kept canvas re-registers its tag on every paint. A changed
  tag is a wiring change, not a new widget.
