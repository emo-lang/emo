# The `ui` Package

The portable EmoUI core: one node tree type, the typed style and its
layout vocabulary, the Elm loop with its event tags, and the backend
interface every platform package implements. It is pure Emo — no
platform, no FFI — and declares every hosted target: `c`,
`typescript`, `wasm` and `beam`.

Children are an explicit `Array[Node]`. A trailing block is for
callbacks and iteration, never for collecting children; a child list
that is not known until it is walked is built with `ArrayBuilder` and
handed over as `to_array()`.

## Using the package

```emo
import "emo/ui"
```

The package is `emo/ui` version `0.1.0`; a manifest pins it in `deps`.

The proof that the whole surface carries a real application is
[`apps/chart`](../apps/chart/main.emo) (step 103): a candlestick chart
that pans by drag, zooms by wheel, reads a crosshair from the pointer and
advances a live candle on the clock — a model, a pure `update`, a pure
`view` and a pure `subs`, its debug form and SVG byte-identical on the
interpreter and all four compiled targets. It is the reference an
application is written against.

## Nodes

```emo
interface Node {
  def style() Style
  def children() Array[Node]
}

def column(children Array[Node], style Style) Node
def row(children Array[Node], style Style) Node
def scroll(children Array[Node], style Style) Node
def text(body String, style Style) Node
def marked_text(body String, start Int64, len Int64, style Style) Node
def button(label String, event Int64, style Style) Node
def text_input(value String, event Int64, style Style) Node
def focused_input(value String, event Int64, caret Int64,
                  style Style) Node
def image(src String, style Style) Node
def spacer(style Style) Node
def canvas(ops Array[scene.Op], event Int64, style Style) Node
def overlay(children Array[Node], style Style) Node
def split(first Node, second Node, ratio Float64, axis SplitAxis,
          event Int64, style Style) Node
def scrolled(children Array[Node], dx Float64, dy Float64,
             style Style) Node
def keyed(key String, n Node) Node
```

The concrete structs are `Column`, `Row`, `Scroll`, `Text`, `Button`,
`TextInput`, `Image` and `Spacer`; each constructor function returns the
interface type, so a tree is one `Node` value whatever it is built from.
The structs are not invoked in a tree — every component is a lowercase
function, and `.new` never appears. `marked_text` is a `Text` whose
byte span `[start, start + len)` a backend may paint behind the body —
the framebuffer's selection highlight, the one property a backend is
allowed to ignore (a selection is the painter's concern and no layout
depends on it; every other backend paints the body plain). A leaf that
carries an event carries an `Int64` tag rather than a closure — closures
cannot cross the FFI, so the backend delivers the tag and the loop maps
it back to a typed message. `button`'s tag is a click's; `text_input`'s
is the tag its typed text delivers under, registered with `on_text`
below, and `-1` is a display-only field — the mark's convention. A
backend that owns the widget keeps a person's keystrokes across renders:
a kept field's text is written back only where it differs from the
model's value, so the model answers the delivery and nothing else
moves. The field's keys ride the same tag: a backend forwards the keys
its toolkit does not consume — Enter on every backend that owns a field,
Escape on GTK — and the delivery carries the key as its own
number, `("", ui.key_enter())`. The registration for a field is
`on_input`, whose factory takes the text and the key; the messages of a
key-taking loop are structs like every other message.

A backend narrows a node with `is()` — each backend knows the core
structs plus its own platform's structs, and that union is its dispatch
table.

### Overlay, split and the viewport's offset

Three nodes extend the two-axis layout (step 101):

- **`overlay(children, style)`** stacks its children in one frame, in
  draw order — the last on top. It is a container, not a property on a
  sibling, so every position stays the application's; a tooltip, a scrim
  and a dialog are its children.
- **`split(first, second, ratio, axis, event, style)`** puts two children
  on one axis, divided at `ratio` (0..1): `first` gets the ratio's share,
  `second` the rest. `axis` is `SplitAxis.horizontal` (a vertical divider,
  left/right) or `SplitAxis.vertical` (top/bottom). The `event` tag is the
  divider's, so a drag resizes it — the application reads the pointer and
  sets a new `ratio`; no new event kind, the tag is a value.
- **`scrolled(children, dx, dy, style)`** is a `Scroll` whose content sits
  at `(dx, dy)` and is clipped to the viewport's frame; `scroll` is the
  plain form (`offset` unset). The offset is the model's, as focus is.

A backend keeps all three through the diff by struct (`same_kind`,
`keyed`, `key_of`), so a scrolled viewport that only changed its offset
repaints without rebuilding its content. The debug form prints `Overlay`,
`Split <axis> ratio=… #<event>` and `Scroll offset=x,y` — the offset only
when set, so a pre-step-101 tree reads as before. What the three
deliberately do not add: an overlay does not trap focus (the toolkit's
focus is the model's, step 98), and a split's drag arithmetic is the
application's, as a chart's pan is.

## The scene and the canvas

A widget tree cannot draw a chart: a hundred candles are not a hundred
widgets. The ninth node carries a **drawing** instead — a value, painted
by every backend through its own primitives (step 96).

```emo
// the module `scene` of this package, reached as `ui.scene` outside it
struct Color { def init(r Int64, g Int64, b Int64, a Int64) }
def rgb(r Int64, g Int64, b Int64) Color
def rgba(r Int64, g Int64, b Int64, a Int64) Color

enum Anchor { start, middle, end }
enum Weight { regular, bold }
enum Dash { solid, dotted, dashed }

interface Op { }

def rect(x Float64, y Float64, w Float64, h Float64, fill Color) Op
def rounded_rect(x Float64, y Float64, w Float64, h Float64, fill Color,
                 radius Float64) Op
def line(x1 Float64, y1 Float64, x2 Float64, y2 Float64, width Float64,
         stroke Color) Op
def dashed_line(x1 Float64, y1 Float64, x2 Float64, y2 Float64,
                width Float64, stroke Color, dash Dash) Op
def text(x Float64, y Float64, body String, size Float64, anchor Anchor,
         weight Weight, fill Color) Op
def picture(x Float64, y Float64, w Float64, h Float64, src String) Op

interface Painter {
  def rect(x Float64, y Float64, w Float64, h Float64, fill Color,
           radius Float64) Void
  def line(x1 Float64, y1 Float64, x2 Float64, y2 Float64, width Float64,
           stroke Color, dash Dash) Void
  def text(x Float64, y Float64, body String, size Float64, anchor Anchor,
           weight Weight, fill Color) Void
  def picture(x Float64, y Float64, w Float64, h Float64, src String) Void
}

def paint(ops Array[Op], p Painter) Void
```

The scene is **data**, not a paint callback: a closure cannot cross the
FFI, and a value can be cached, compared and pinned. Four ops are the
whole vocabulary — a candle is a filled rect and a wick line, a grid and
a crosshair are lines, an axis and a tooltip are text, a logo is a
picture. A circle, a polygon and a transform each wait for a named
trigger; `plot`'s adoption is the trigger for the first two.

Two properties grew on the first two ops (step 109, the web
backend's): a rect's **corner radius** (0.0 the sharp corner) and a
line's **dash** (`solid` the line every scene drew before). The plain
constructors spell the defaults, `rounded_rect` and `dashed_line` the
others, and a painter may **ignore** a property no layout depends on —
`marked_text`'s own rule: the web backend draws both through the canvas
doors, the native shims draw the sharp, solid shape until they grow
them. The text form prints a property only where it is not the default,
so every golden from before the property reads as it did. A **picture**
is the host's own business by its `src` — a URL in a browser, resolved
against the module's — scaled into its frame; a painter that cannot
draw one paints nothing, and the host repaints when the picture lands.

Coordinates are **canvas-local**, in the backend's own unit — points on
AppKit and GTK, pixels on the framebuffer — with
the origin at the node's top-left. The painter clips to the node's frame.
A text's pen is its **baseline**, which is what Core Graphics and cairo
mean by a text origin. The data-to-pixel mapping stays in the application.

`scene.paint` walks the list once and calls the backend's `Painter`:

| Backend | The painter |
|---|---|
| `debug` | `scene.TextPainter`, the reference form a golden pins |
| `ui_fb` | `Surface.fill` / `blend`, a Bresenham line, `Surface.ink` |
| `ui_macos` | Core Graphics into a bitmap, the view's image |
| `ui_gtk` | cairo into an image surface, the drawing area's draw func |
| `ui_web` | the `canvas` package's doors, Canvas 2D in the browser |

The **scene is cross-backend comparable; the pixels are not.** Antialias-
ing, hinting and gamma differ between Core Graphics, cairo, Canvas 2D and
the framebuffer's rasterizer, so the convergence claim is at the scene
level: the debug form is byte-identical on every hosted target, and each
raster backend pins its own digest.

## The pointer

A click is not a pointer: a chart pans while the button is down, zooms
on the wheel, and reads a crosshair from where the pointer is. The seam
therefore has a **second single-method sink** (step 97), and `mount`
receives both (step 97):

```emo
interface Pointer {
  def point(tag Int64, code Int64, x Float64, y Float64, dx Float64,
            dy Float64) Void
}

def pointer_move() Int64   // 1
def pointer_down() Int64   // 2
def pointer_up() Int64     // 3
def pointer_wheel() Int64  // 4
def pointer_enter() Int64  // 5
def pointer_leave() Int64  // 6

def mod_shift() Int64      // 1
def mod_ctrl() Int64       // 2
def mod_alt() Int64        // 4
def mod_meta() Int64       // 8

// `code` is the kind in the low byte and the modifiers above it:
// `pointer_code(kind, mods)`, `pointer_kind(code)`, `pointer_mods(code)`.
// One integer because the metal's dynamic call caps at eight arguments
// including the receiver; the application never sees the packing.
```

The tag is a **canvas's** `event` (`-1` receives nothing); `x`/`y` are
local to that canvas's frame, and `dx`/`dy` are the deltas a drag or a
wheel carries (zero otherwise). A backend that owns a device translates
its toolkit's event once and never invents a number: AppKit and GTK
have the canvas under the pointer and give local coordinates
directly; the framebuffer scans the canvas frames its walk produced; the
debug backend steps one by hand.

The application registers a factory, as a field does:

```emo
reg.on_pointer(name String, make Block) Int64   // make: (e PointerEvent) Msg
struct PointerEvent { def kind() Int64; def x() Float64; def y() Float64
                     def dx() Float64; def dy() Float64; def mods() Int64 }
```

One stable tag per canvas however often the pointer moves; the factory
takes **one** value because the `c` target's dynamic call carries at
most four arguments, and six scalars would leak that limit into the
language's surface. A pointer tag and a click tag refuse each other's
sink — `deliver` on a canvas raises, and `point` on a click tag raises.
Focus is its own round below.

## Focus

The toolkit used to own the keyboard: a field held the typing because
AppKit, GTK or the page said so, and the application could not ask which
control had it. Focus is **application state** now (step 98) — the model
names the focused field, and a backend mirrors the decision.

```emo
def focused_input(value String, event Int64, caret Int64,
                  style Style) Node

// TextInput's accessors
def focused() Bool
def caret() Int64          // a byte offset, or -1 to leave it alone

def key_shift_tab() Int64  // 1017; key_tab() is 9

def next_focus(names Array[String], current String) String
def prev_focus(names Array[String], current String) String
```

`text_input` is the simple field (`focused = false`, `caret = -1`);
`focused_input` marks the one the application wants focused. The focus
order is the application's own list — `update` receives no tree, and the
application already knows its fields; `next_focus`/`prev_focus` wrap and
start at the near end when the current name is stale.

Tab and Shift-Tab are keys. A backend forwards both on the focused
field's tag and **consumes its toolkit's traversal**, so the focus moves
once, by the application's rule.

| Backend | Focus and caret |
|---|---|
| `ui_macos` | `makeFirstResponder`, `setSelectedRange`; the field delegate's `doCommandBySelector:` for Tab/Shift-Tab |
| `ui_gtk` | `gtk_widget_grab_focus`, `gtk_editable_select_region`; the key controller's Tab/ISO_Left_Tab |
| `ui_fb` | no first responder: the model is accepted |

A backend applies focus and a caret **only when they changed** from the
tree it last painted, so a kept field's typing is never reset and a
click that moves the focus is not fought on the next frame. Reading the
native caret and selection back is not modeled in v1 — `caret` steers,
it does not report; an editor that needs the read-back decides the
payload.

## Effects and subscriptions

`update` and `view` are pure, so nothing inside them can start anything: a
tick, an animation frame, a message from a socket. That input is a
**subscription** (step 99) — a value the model names, which a backend's
clock turns into deliveries through the same sink a click uses. A timer is
a message, and a frame is a message.

```emo
enum SubKind { timer, once, frame, channel }

struct Sub {
  def init(kind SubKind, tag Int64, ms Int64)
  def kind() SubKind
  def tag() Int64
  def ms() Int64
}

def every(tag Int64, ms Int64) Sub      // a recurring timer
def after(tag Int64, ms Int64) Sub      // a one-shot
def on_frame(tag Int64) Sub             // the backend's animation frame
def on_channel(tag Int64) Sub           // the backend's live source
def on_stream(tag Int64, url String) Sub   // a WebSocket's text messages
def on_resize(tag Int64) Sub            // the backend's window changed

interface Effects {
  def schedule(subs Array[Sub], events Events) Void
}

def run_subs(view Block, update Block, subs Block, model Any,
             backend Backend, effects Effects) Void
def run_subs_raw(view Block, update Block, subs Block, model Any,
                 backend Backend, effects Effects) Void
```

A `tag` is a registry tag, taken with `reg.on` exactly as a click's is, so
a tick is the application's own message: `update` cannot tell a timer's
delivery from a click's, and nothing about `update` changes. `subs` takes
the registry and then the model, as `view` does:

```emo
def subs(reg ui.Registry, m Model) Array[ui.Sub] {
  const out = ArrayBuilder.new()
  out.push(ui.every(reg.on(Tick.new()), 1000))
  if m.playing() {
    out.push(ui.on_frame(reg.on(Advance.new())))
  }
  return out.to_array()
}

def main() {
  ui.run_subs(view, update, subs, Model.new(0), backend, clock)
}
```

The loop calls `subs` on the initial model and after **every** delivery,
and hands the whole set to the clock. `schedule` replaces the active set
rather than diffing it, so a subscription the model stops naming stops
because the next set does not contain it. `run` and `run_raw` keep their
signatures and schedule nothing; `run_subs` and `run_subs_raw` add the
`subs` function and the clock, so an application without effects pays
nothing.

The seam is the backend's. `ManualEffects` records the set and delivers a
tag on demand (`fire`), so a test or a corpus steps an effect without wall
time; `NullEffects` is what a plain `run` carries. A real backend's seam
is its toolkit's loop and its window:

| Backend | Effects |
|---|---|
| `ui_macos` | `NSTimer` on the main run loop in the common modes |
| `ui_gtk` | `g_timeout_add` sources on the GLib main loop |
| `ui_fb`, `ui.debug` | none: the manual clock is the test source; a target with no clock passes one |

Every effect delivers through the loop's `Events` sink, so a tick arrives
as a click does. The channel kind is in the model and the seam can
deliver it; wiring a live transport into each backend — a WebSocket in the
page — is later work the contract does not need to change for.

## Window and viewport

```emo
struct Window {
  def width() Float64
  def height() Float64
  def scale() Float64
}

interface Screen {
  def window() Window
}

struct Scroll {
  def offset() (R, (Float64, Float64))
  def event() Int64
}

def scrolled_event(children Array[Node], dx Float64, dy Float64,
                   event Int64, style Style) Node
def scroll_by(offset (R, (Float64, Float64)), dx Float64,
              dy Float64) (R, (Float64, Float64))
def scroll_clamp(offset (R, (Float64, Float64)), max_x Float64,
                 max_y Float64) (R, (Float64, Float64))
```

A backend implements `Screen`, and the application holds the concrete
backend it constructs, so `update` can read the live window on a resize
message. A resize is a subscription like a timer (`on_resize`), and the
tag arrives through the same `Events` sink, so `update` is unchanged.
`scale` is the ratio between a logical length and the display's own
pixels; `Style` lengths stay logical and a backend multiplies at paint.

A viewport's offset is the model's, as focus is. `scrolled_event` gives
the viewport a pointer tag; a wheel over its frame arrives as a pointer
event on that tag, local to the viewport, and `scroll_by`/`scroll_clamp`
move and clamp the offset the application stores.

## Styles

```emo
enum Align { start, center, end, stretch }

def style() Style
```

```emo
struct Style {
  def init(padding Float64, gap Float64, align Align, grow Bool,
           width (R, Float64), height (R, Float64),
           insets (R, Insets), min_width (R, Float64),
           max_width (R, Float64), min_height (R, Float64),
           max_height (R, Float64), aspect (R, Float64), clip Bool,
           text_align TextAlign)
  def padding() Float64
  def gap() Float64
  def align() Align
  def grow() Bool
  def width() (R, Float64)
  def height() (R, Float64)
  def insets() (R, Insets)
  def min_width() (R, Float64)
  def max_width() (R, Float64)
  def min_height() (R, Float64)
  def max_height() (R, Float64)
  def aspect() (R, Float64)
  def clip() Bool
  def text_align() TextAlign

  def with_padding(p Float64) Style
  def with_gap(g Float64) Style
  def with_align(a Align) Style
  def with_grow(g Bool) Style
  def with_width(w Float64) Style
  def with_height(h Float64) Style
  def with_insets(i Insets) Style
  def with_min_width(w Float64) Style
  def with_max_width(w Float64) Style
  def with_min_height(h Float64) Style
  def with_max_height(h Float64) Style
  def with_aspect(r Float64) Style
  def with_clip(on Bool) Style
  def with_text_align(a TextAlign) Style
}
```

`style()` is the empty style; every `with_*` method returns a copy with
one property changed. There are no default parameters (E4009), so the
unstyled call is spelled with the factory: `ui.text("a", ui.style())`.

`(R, Float64)` carries "unset or a value": `(R.ok, 12.0)` is a width or
height, and `(R.error, 0.0)` — the initial state — means the platform
decides. The slot is never read on the error branch. The properties are
the portable layout vocabulary, the intersection every backend can map
onto its own native layout; the two native backends keep a box model
that measures this style in points.

### The rich layout (step 108)

```emo
enum TextAlign { start, center, end }

struct Insets {
  def top() Float64
  def right() Float64
  def bottom() Float64
  def left() Float64
}

def insets(top Float64, right Float64, bottom Float64, left Float64) Insets

def with_insets(i Insets) Style
def with_min_width(w Float64) Style
def with_max_width(w Float64) Style
def with_min_height(h Float64) Style
def with_max_height(h Float64) Style
def with_aspect(r Float64) Style
def with_clip(on Bool) Style
def with_text_align(a TextAlign) Style
```

- **The insets are the padding where set.** `with_padding` keeps the
  uniform fact; `with_insets` says all four edges, and where they are
  set the uniform field is not read. The two never mix — one ground,
  one source of truth.
- **The bounds floor and cap whatever the box measures.** A maximum
  applies before a minimum, so the minimum wins a crossing pair —
  which the style refuses to carry: `with_min_width` above the
  style's own `max_width` (and the height pair, symmetrically) raises
  and names both numbers, the rule `ui.diff` applies to a duplicated
  key. A fixed width outside its bounds is not a contradiction;
  measure clamps it. A grower's share stops at its maximum too, and
  the next child follows the capped frame.
- **The aspect derives the unfixed axis.** A set ratio says
  width:height; a fixed width derives the height, a fixed height the
  width, and neither fixed derives the height from the clamped width.
  The derived axis meets its own bounds. `with_aspect(r)` for
  `r <= 0` has no answer a box can measure, so it raises.
- **The clip is the container's overflow rule.** `with_clip(true)`
  paints a container's children only inside its frame where the
  painter can cut; a leaf is painted whole, so the backends that
  paint leaves at absolute frames let it alone rather than drop a
  half-visible child. A `Scroll` clips its viewport regardless.
- **The text alignment is how a run sits in its own box.** Its own
  enum, because a run cannot stretch: the container's `align` places
  the child box, `text_align` says what happens inside it — the one
  fact a wrapped paragraph cannot be talked into by ordinary code.

The new copies refuse their nonsense domains and no others: the
crossed bounds, the non-positive aspect and the negative insets. The
fields step 100 through 106 added keep the behavior they have always
had — the split is deliberate.

### The look

A style is also *painted*, not only laid out (step 100). The look is a
`Look` value on the style — colour, fill, type and border — reached with
its own `with_*` copies:

```emo
enum Weight { regular, bold }

def with_color(packed Int64) Style       // the text's ink
def with_fill(packed Int64) Style        // the box's background
def with_gradient(g Gradient) Style      // the ground, as a ramp
def with_font(family String) Style       // "" is the platform's own
def with_size(px Float64) Style
def with_weight(w Weight) Style
def with_italic(on Bool) Style
def with_border(px Float64) Style
def with_border_color(packed Int64) Style
def with_shadow(s Shadow) Style

def text_width(body String, size Float64) Float64

// the accessors
def color() (R, Int64)
def fill() (R, Int64)
def gradient() (R, Gradient)
def font() String
def size() (R, Float64)
def weight() Weight
def italic() Bool
def border() (R, Float64)
def border_color() (R, Int64)
def shadow() (R, Shadow)
```

A colour is the packed RGBA word `scene.Color.to_int` answers — alpha in
the top byte, then red, green, blue — in `(R, Int64)`, so `(R.error, 0)`
is the platform's own, the same "unset is explicit" idiom the widths
use. Each `with_*` returns a copy with one field set; an unset field
leaves the widget to the toolkit.

### The rich look (step 108)

```emo
enum GradientAxis { horizontal, vertical }

struct Gradient {
  def from() Int64
  def to() Int64
  def axis() GradientAxis
}

def linear(from Int64, to Int64, axis GradientAxis) Gradient

struct Shadow {
  def color() Int64
  def radius() Float64
  def dx() Float64
  def dy() Float64
}

def shadow(color Int64, radius Float64, dx Float64, dy Float64) Shadow
```

- **The gradient is the ground when it is set.** `with_gradient` says a
  two-stop linear ramp along one axis — the colours vary top to bottom
  or left to right, the two directions every painter can map; there is
  no angle, whose reading is each platform's own. Where the ramp is
  set the flat `fill` is not painted: one ground, one source of truth.
- **The italic face joins the weight.** A family, a size, a weight and
  now the italic flag — the four facts a toolkit resolves into a font.
  A toolkit with one face for the family lets it alone.
- **The shadow is colour, blur and offset.** One `Shadow` value behind
  the frame; the offset may point either way, the radius may not be
  negative, and both the factory and the style's copy refuse the
  negative one with the same sentence.

Every backend paints what its platform honors and ignores the rest —
now per field, the split stated:

| Field | `ui_macos` / `ui_gtk` | `ui_fb` | `ui.debug` |
|---|---|---|---|
| `color`, `fill`, `font`, `size`, `weight`, `border` | the toolkit's own | fill and ink; the role palette otherwise | the fragment |
| `gradient` | a layer / CSS `linear-gradient` (shim verb) | row or column strips | the fragment |
| `italic` | the toolkit's italic face (shim verb) | ignored — the single face | the fragment |
| `shadow` | the layer / CSS `box-shadow` (shim verb) | the surface's shadow | the fragment |
| `radius`, `opacity`, `visible`, `float` | AppKit/GTK and the walk | visible and float; the rest ignored | the fragment |
| `insets` | the box model measures them | the box model measures them | the fragment |
| `min_*`, `max_*`, `aspect` | the box model caps, floors and derives | the box model caps, floors and derives | the fragment |
| `clip` | ignored — a leaf is painted whole | the container's children clip to its frame | the fragment |
| `text_align` | the toolkit's own (shim verb) | the pen's seat in its box | the fragment |

The native shims carry the gradient, the italic face, the shadow and the
text seat through `ui_set_gradient`, `ui_set_italic`, `ui_set_shadow` and
`ui_set_text_align`; the framebuffer (`ui_fb`'s walk) measures the
insets, the bounds, the aspect and the text seat in its pixel box
model, and paints the gradient, the shadow, the text seat and the
container's overflow clip through a clipping surface. An overflowing
container on the native walks still leaves a leaf whole, and the
framebuffer's single face lets italic alone. The corpus pins the tree on
every target, and the framebuffer's canvas test pins its pixels.

`text_width` is a portable *estimate* — `0.6 × size` per code point — so a
`size`d label measurably widens the box it sits in. The platform's real
font metrics are the backend's to tighten; the core's job is that a size
moves a width at all.

## Text

```emo
enum Wrap { no_wrap, words, ellipsis }

def paragraph(body String, style Style) Node
def with_wrap(w Wrap) Style
```

`Wrap` is a layout value on `Style`: `no_wrap` keeps one line (the
default, so every pre-step-105 tree is byte-identical), `words` wraps
between spaces, and `ellipsis` clips one line and marks it. `paragraph`
is the one text node with `Wrap.words`; there is no second node. Each
backend performs the mode with its own layout: the framebuffer splits
the body into lines by its own measure, and AppKit and GTK set the
label's line-break and ellipsize mode. `ui.text_width` stays
the portable estimate (`0.6 × size` per code point); a backend measures its own
layout. Multi-line editing, selection, the clipboard and input methods are
not part of this mode.

## Lengths, shares and labels (Q4, settled 2026-12-28)

The first application's four questions are settled here, in the core's
package reference:

- **A length's unit is the backend's logical length.** `Style` numbers
  are logical lengths; `Window.scale` is the ratio between a logical
  length and the display's own pixels, and a backend multiplies by it at
  paint (step 104). No unit-tagged number is added: the view scales one
  unit the entry chooses — `ui_calculator.view_at`'s `unit` — and the
  entry is the one module that names the platform.
- **`grow` is the leftover share, not an equal final size.** A node that
  wants an equal final share gets a fixed `width`/`height` the view
  computes (step 108's fixed key frames), or `align: stretch` across a
  container's cross axis; the core adds no share property.
- **A label is code points.** `ui.text_width` counts Unicode code points
  (0.6 × size each) — the sibling of `String.chars()`, not bytes. The
  framebuffer decodes UTF-8 in every label walk — measuring, wrapping,
  clipping and painting — and its faces carry the four symbols past the
  printable ASCII run: `±`, `×`, `÷` and `⌫`. The other backends set the
  toolkit's own Unicode text.
- **A leaf's height is its own.** `with_height` says it; a leaf without
  one takes the label's line box (the type `with_size` and `with_font`
  set), not a separate Style number.

## Theme and paint

```emo
struct Theme {
  def ink() Look
  def fill() Look
  def muted() Look
  def accent() Look
  def danger() Look
  def with_ink(l Look) Theme
  // ... one copy per role
}

def theme_light() Theme
def theme_dark() Theme
def with_theme(t Theme, root Node) Node

def with_radius(r Float64) Style
def with_opacity(a Float64) Style
def with_visible(on Bool) Style
def with_float(x Float64, y Float64) Style
```

A `Theme` is five roles, each a `Look`. `with_theme` walks the tree once
at build time: a look carrying a `Role` (`with_role`) is replaced by the
theme's look for it and the role clears, so a backend paints the concrete
tree and learns nothing. There is no cascade, no selector and no ambient
theme — the tree the reader sees is the tree a backend paints.

`with_radius`, `with_opacity` and `with_visible` are paint facts, and
`with_float(x, y)` takes a child out of its container's flow to that
point. Each backend maps them to what it honors: the pixel and native
layouts shift a floated subtree (their hit tables with it).

## Keys and the diff

```emo
def keyed(key String, n Node) Node
def key_of(n Node) String
def same_kind(a Node, b Node) Bool

def diff(old Node, next Node) Patch
def fresh(next Node) Patch
def gone(p Patch) Array[Int64]
```

```emo
struct Patch {
  def node() Node
  def old() (R, Node)
  def kept() Bool
  def was() Int64
  def path() String
  def from() String
  def kids() Array[Patch]
}
```

A tree is rebuilt on every event, and a backend that keeps its widgets —
AppKit and GTK — has to know which old node each new one continues.
`diff` answers that once, for every backend: a `Patch` for each slot of
the new tree, beside the node that fills it. It is pure, and
[`debug`](debug.md) renders it as text, so the matching is pinned byte
for byte on every target the way the tree itself is.

**Identity is position and kind.** A child without a key continues the
unkeyed child that held its position among its unkeyed siblings — the
n-th unkeyed child of the old list — when the two are of the same struct.
A key overrides position: a keyed child continues the old child with the
same key wherever it moved, and a keyed sibling arriving or leaving
leaves the unkeyed positions alone. A slot whose struct changed is
*replaced*, not continued, whatever its key. Two children of one node
under one key is a mistake rather than a choice, and `diff` raises
instead of picking the first.

```emo
// Position: the first slot keeps its widget and takes the new text; the
// last child is new.
[a, b] -> [x, a, b]

// Keys: both keep theirs.
[keyed("a", …), keyed("b", …)] -> [keyed("b", …), keyed("a", …)]
```

A `Patch` reads as:

- `kept` — the widget a backend holds for `old` goes on as this node's.
- `old` — `(R.ok, node)` for a slot that keeps or replaces a node of the
  old tree; `(R.error, _)` for a new one.
- `was` — the old child's index among the old children; `-1` for a new
  child.
- `path` and `from` — the slot's address in the new tree and in the old
  one: the root is `""`, and a child appends its index (`/0/2`).
- `kids` — the new children, in order.

A slot that is not kept is *whole*: every node below it is new. `gone`
lists the old children of a kept container that no new child keeps or
replaces, ascending — a backend removes them from the last index up, so
each index still names the child it did.

`fresh` is a tree as its own diff, every slot new: what a first render is
laid out against. `keyed` is the node it is given, prop for prop, carrying
the key; `key_of` reads it back, `""` when there is none. Both know the
core's structs and no others — `keyed` raises on any other struct, since a
platform's own node has no key to set — and `same_kind` is false for a
node the core does not know, so no diff ever continues one: a backend
rebuilds it every frame.

## The loop

```emo
interface Events {
  def deliver(tag Int64, text String, key Int64) Void
}

struct Registry {
  def init()
  def index_of(msg Any, i Int64) Int64
  def on(msg Any) Int64
  def on_input(name String, make Block) Int64
  def message_for(tag Int64, text String, key Int64) Any
  def dispatch(tag Int64) Any
}

struct App {
  def init(view Block, update Block, model Any, backend Backend)
  def deliver(tag Int64, text String, key Int64) Void
  def root() Node
}

def run(view Block, update Block, model Any, backend Backend) Void
```

An application is a model, a pure `update`, a pure `view`, and a
backend. `view` takes the loop's `Registry` and then the model, and
`update` takes the message and then the model:

```emo
def update(msg Msg, m Model) Model { ... }

def view(reg ui.Registry, m Model) ui.Node {
  const inc = reg.on(Msg.inc)
  return ui.button("+", inc, ui.style())
}

def main() {
  ui.run(view, update, Model.new(0), backend)
}
```

`view` and `update` arrive as `Block` callbacks and the initial model as
`Any`, because the core cannot name an application's types; typing
resumes at the application's own signatures.

A tag is the index of the message it stands for, and `on` returns the
tag a message already has — the same message value always maps to the
same tag, so a backend does not see a new widget for the same button on
every render. Equality on struct instances is structural, so a field-less
message struct (a click's) dedups to one tag like an enum's member does.

A message that carries a value cannot be `on`'d — it is a distinct
message per value, so a message built from a changing string would
allocate a tag per render. `on_input` is the shape for it: the
application registers a *factory*, a block that builds the message from
the field's delivery, under a name of its choosing, and every later call
with that name returns the same tag. Delivery calls the factory with the
text and the key — typing as `(text, 0)`, a key on the focused field as
`("", the key)` — so `update` receives a message of the application's
own struct:

```emo
struct Typed {
  def init(text String) { self.text = text }
}

def view(reg ui.Registry, m Model) ui.Node {
  const draft = reg.on_input("draft", -> (t String, k Int64) {
    if k == ui.key_enter() {
      return Submitted.new()
    }
    return Typed.new(text: t)
  })
  return ui.text_input(m.draft(), draft, ui.style())
}
```

The messages of a loop that takes typed text are structs rather than an
enum: `is()` raises on an enum member, so `update` (taking its messages
as `Any`) tells them apart with `is()` chains over struct instances.
The registry cannot compare two blocks for equality, so a name already
registered answers its tag and the factory stored first is the one every
delivery goes through — the view passes the same factory each render,
and the name is the contract. An empty name is refused. `message_for`
raises when a payload rides a tag no field registered — a click tag
carries no text and no key — and when a delivery carries text and a key
together, or nothing at all: a delivery is one or the other, refused
where it is made. `dispatch` raises on a tag that was never registered:
an unregistered tag is a backend bug, not data.

The registry is an object the loop owns and hands to `view`, not a
module-level table: a module-level `const` re-runs its initializer on
every read on the compiled targets, so a table kept there would be
fresh and empty on every read. Two loops in one process keep two
registries.

Take tags in statements of their own before building the tree, as the
corpus and the goldens do: `on` is a side effect, so a statement of its
own keeps the registration order visible at the call site. Operand order
is no longer a cross-target variable — the language states left to
right and every target obeys it (`CHECK.md`, `probe/eval_order`).

### The raw loop

```emo
struct RawApp {
  def init(view Block, update Block, model Any, backend Backend)
  def deliver(tag Int64, text String, key Int64) Void
  def root() Node
}

def run_raw(view Block, update Block, model Any, backend Backend) Void
```

`run_raw` is the loop without the tag table: the backend's tag is the
message, handed to `update` as it arrives. It exists for applications
whose messages are already integers — a text editor's keys, one per
byte and one per editing op — where a table of a hundred entries
deduplicated linearly on every render would cost more than the frame
paints on the metal. `view` still receives a `Registry`, so both loop
shapes keep one application signature; an application that adds a
button under `run_raw` registers it as `run`'s does. The delivery's
payload parameters are refused when either is set — the raw loop's
message is the tag itself, and a payload has no integer to be; a field's
typed text and its keys belong to the tagged loop. The key
vocabulary the raw loop's backends and applications share — the
printable bytes, the control chords, and the arrows' numbers above 255
— is the core's: `key_backspace`, `key_tab`, `key_enter`, `key_quit`,
`key_delete`, `key_left`, `key_right`, `key_up`, `key_down`, `key_home`
and `key_end`, and the selection's extension keys `key_shift_left`,
`key_shift_right`, `key_shift_up`, `key_shift_down`, `key_shift_home`
and `key_shift_end` — a seat that tracks Shift answers these in place
of the movement's own number, so an application tells an extending move
from a collapsing one without seeing the modifier. The extended
keyboard's keys are the core's too: `key_shift_tab`, then
`key_page_up`, `key_page_down`, `key_insert` and `key_f1` through
`key_f12` — numbers above 255, in one run, so a backend that decodes
them hands over numbers no byte and no printable key can be.

`run` builds the `App`, hands the first tree and the loop's `Events`
sink to `backend.mount`, and then calls `backend.run()`.

## The widget vocabulary

The controls a complex screen is made of are **composable functions** in
the `widgets` module, not new node structs (step 102). Each is a pure
`(state) -> Node` the application calls in `view`; the primitives already
carry layout, style and the diff, so a control that composes them runs on
every backend on day one and the backend never learns a new node.

```emo
def checkbox(checked Bool, tag Int64, label String, style ui.Style) Node
def tabs(labels Array[String], selected Int64, style ui.Style) Node
def slider(value Float64, tag Int64, style ui.Style) Node
def separator(style ui.Style) Node
def vseparator(style ui.Style) Node

def dropdown(label String, open Bool, items Array[Node], tag Int64,
             style ui.Style) Node
def menu(items Array[Node], style ui.Style) Node
def tooltip(target Node, text String, style ui.Style) Node

def table(header Array[String], rows Array[Array[String]],
          style ui.Style) Node
def dialog(title String, body Node, buttons Array[Node],
           style ui.Style) Node
```

Reached as `ui.widgets.*` once the package is required. Each control is a
tree of primitives:

| Control | Built from |
|---|---|
| `checkbox` | a `row` of a `button` (`"[x]"`/`"[ ]"`) and a `text` |
| `tab`, `tabs` | a `button` (filled when selected); a `row` of them |
| `slider` | a `row` of a `spacer` track and a `canvas` thumb on a pointer tag |
| `dropdown` | the button, and its `menu` in an `overlay` when open |
| `menu`, `dialog` | a framed `column`; a `dialog` a scrim and a panel in an `overlay` |
| `tooltip` | an `overlay` of the target and a filled tip |
| `table` | a bold header, a `separator`, then rows of `grow` cells |
| `separator` | a one-pixel filled `spacer` |

The state is the **model's** — a checked flag, an open menu, the selected
tab, a slider's value, a table's first visible row, whether a dialog is in
the tree — exactly as focus and a scroll offset are. A control holds
nothing; the events are the registry tags `view` already takes, so the
vocabulary adds **no sink and no payload**. A virtualized table is the
application's: it passes `table` only the rows in view and scrolls them in
a viewport (step 101).

What this deliberately does not add: native controls (a checkbox here is
two primitives, not an `NSButton`'s checkbox state — the trade is that it
composes on every backend at once), component-local state (the model owns
it, Layer 5), and keyboard operation for a drop-down's menu (the focus
model, step 98, is the application's to drive).

## The backend seam

```emo
interface Backend {
  def mount(root Node, events Events, pointer Pointer) Void
  def patch(old Node, new Node) Void
  def run() Void
}
```

`mount` receives the first tree and the two sinks — `Events` for a
click, a field's text and a key, `Pointer` for a canvas's point; the
same `App` object implements both; `patch` receives the tree
the backend last saw and the next one, so a backend may diff or ignore
the old tree: AppKit and GTK call `diff` in `patch` and keep what it
keeps, and a backend that repaints whole — the framebuffer and the debug
log — ignores it. `run` is the backend's own loop: the native backends
enter the toolkit loop, and the debug backend returns immediately
because the caller owns the loop.
