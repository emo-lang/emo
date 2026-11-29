# Step 104 — Window facts and viewport scrolling

**Milestone:** M46 — EmoUI v3: the production surface · **Prereq:**
steps 99–103 (effects, style, layout, widgets, the proof application) ·
**Related:** `docs/emo-ui.md` (Layer 6), `docs/emo-ui-missing.md` (§1),
`projects/emo-ui/` · **Status:** landed (2026-11-29) — T104.1–T104.7.

## Why this step exists

Two facts a real application needs are still constructor arguments or
the backend's private business. A window's size is passed to
`backend(title, width, height, script)` and never changes; a Web
`Scroll` scrolls itself through CSS `overflow: auto` and tells no one,
so the model's offset and the page's offset are two numbers. The
assessment names both (`docs/emo-ui-missing.md` §1): "there is no resize
event and no scale factor", and a scroll "without telling the
application, because a scroll offset is an event the seam cannot carry".

A long-running GUI reflows on resize and owns its viewport's position.
Today neither is expressible, and a HiDPI screen is the same gap seen
from the other side: a logical length and a device pixel have no stated
ratio above the shims.

## Goal

The window is a **readable value** and a **subscription**, not a
constructor argument; a viewport's offset has **one owner**, the model;
and a backend states the **scale** between a logical length and its own
pixels. A corpus reflows and scrolls without wall time, pinned on the
interpreter and all five compiled targets.

## Decisions settled here

- **Window facts are one value, `ui.Window`.** Width, height and scale
  are read together, because a reflow reads all three. The backend
  implements `Screen` — a structural interface with one `window()`
  query — and the application holds the concrete backend it constructs,
  so `update` reads the current facts when a resize message arrives.
  `mount` gains no parameter: its three arguments are delivery sinks,
  and a query object handed through it would have no reader.
- **Resize is a subscription, not a fourth sink.** The seam that carries
  `timer`, `once`, `frame` and `channel` is renamed **`Effects`** from
  `Clock` — its name now that it carries more than time — and
  `ui.on_resize(tag)` joins the vocabulary. A toolkit's resize delivers
  the tag into the same `Events` sink a click uses; `update` re-reads
  `screen.window()` and reflows. No backend learns a second callback
  interface, and `run_subs` does not change.
- **A viewport's offset has one owner: the model.** `Scroll` grows an
  event tag beside its offset. A wheel over the viewport — or its
  toolkit's own scrolling — is delivered through the existing `Pointer`
  sink with the wheel kind and its deltas, local to the viewport's
  frame. The Web backends stop scrolling themselves (`overflow: hidden`)
  so there is no second offset to reconcile, and the visible position is
  the model's.
- **Scale is read, never stored.** `Style` lengths stay logical.
  `Window.scale()` is the ratio a backend multiplies by at paint, which
  is the general form of the browser's `devicePixelRatio` fix already on
  this branch. No backend puts a device length back into `Style`.
- **A platform without the gesture says so.** The terminal and the
  framebuffer have no resize or scroll gesture of their own; they answer
  `Window` from their frame and deliver a resize or scroll only when a
  caller steps one through a `ManualScreen`, mirroring `ManualClock`. A
  corpus pins reflow and scroll without wall time.

## The surface

```emo
// The backend's window facts; the concrete backend implements it, so the
// entry that constructs the backend also holds the screen.
interface Screen {
  def window() Window
}

class Window {
  def width() Float64
  def height() Float64
  def scale() Float64
}

// The effects vocabulary grows a resize alongside timer/once/frame/channel.
def ui.on_resize(tag Int64) ui.Sub

// `Scroll` gains an event tag beside its offset: a wheel over the
// viewport arrives as a pointer event on this tag, local to its frame.
def ui.scrolled(offset (R, (Float64, Float64)), event Int64,
                children Array[ui.Node], style ui.Style) ui.Node

// The manual screen a test or a corpus steps.
class ManualScreen {
  def init(w Float64, h Float64, scale Float64)
  def resize(w Float64, h Float64, events ui.Events) Void
  def scroll(dx Float64, dy Float64, pointer ui.Pointer) Void
}
```

## Acceptance

- A corpus screen reflows when a stepped resize changes the window's
  size, and its debug form is byte-identical on the interpreter and all
  five compiled targets.
- A stepped wheel moves a viewport's model offset; the Web backends paint
  the same position from the model, not from CSS scrolling.
- `ui.window()` answers the backend's facts on every backend, and the
  browser's answer agrees with `dom_viewport` and the compositor's scale.
- `dune build` and `@fmt` clean; every existing golden whose behavior
  deliberately changes (the Web viewport's own scrolling) is updated in
  one pass and named here.

## Tasks

- [x] **T104.1** — `ui.Window`, the `Screen` interface and the debug
  backend's own window; a `ManualScreen`; core assertions for the value,
  the manual resize and the debug backend's facts.
- [x] **T104.2** — The `Clock` → `Effects` rename with `on_resize` as a
  kind; `ManualClock` → `ManualEffects`; `run_subs`/`run_subs_raw`
  unchanged in surface, every backend updated mechanically.
- [x] **T104.3** — The Web backends listen for resize and scale and
  deliver the app's tag; `dom_viewport` and `devicePixelRatio` feed
  `Window`; the stub page steps both.
- [x] **T104.4** — `Scroll`'s event tag and the wheel-to-tag delivery,
  with a `scroll_by`/clamp helper; core assertions.
- [x] **T104.5** — The Web viewport stops scrolling itself and paints the
  model's offset; the browser golden and `page.mjs` follow.
- [x] **T104.6** — AppKit and GTK deliver their resize and their
  wheel/scrollbar movement on the same tag; the framebuffer and Wayland
  seats deliver a scroll from their own devices.
- [x] **T104.7** — A window/viewport corpus, the package references EN
  and zh, `docs/emo-ui-missing.md` §1 revised, the plan and task
  trackers, and `CHECK.md`'s record.

## Risks

- **A rename across every backend.** `Clock` → `Effects` touches all
  seven and every corpus. It is mechanical, but it is churn; the
  alternative — a `resize` kind under a seam named `Clock` — is a name
  that lies, which the project's style rules out.
- **Turning off the page's own scrolling.** The Web viewport loses
  native scrollbars and momentum unless this step also paints a
  scrollbar. A painted scrollbar is scope this step does not carry; a
  viewport without one is usable by wheel and by the application's own
  scrollbar widget, and the missing chrome is named here rather than
  hidden.
- **A resize mid-frame.** A toolkit may resize while a delivery is being
  handled; the backend must deliver after the frame settles, not inside
  its own layout pass. The native backends need an explicit deferral
  point, as the browser already gets from its event loop.
- **Scale is a reading, not a guarantee.** A display moved between a
  HiDPI and a 1× monitor changes the ratio without a resize on some
  toolkits; a backend that cannot observe it answers the ratio it saw at
  the last delivery.
