# EmoUI — what is still missing

Written 2026-11-24. This is an assessment, not decided design. It records
what the tree has and what it lacks, as of `feat/emo-ui` at `4d0088fa` (on
`develop` `b053a766`), measured against one question: **what would it take
to build complex, robust, cross-platform GUI software on EmoUI?** It
decides nothing and proposes no syntax. The architecture and the evidence
behind it are [`emo-ui.md`](emo-ui.md), what each package really implements
is its reference under `projects/emo-ui/docs/`, and the code is the
authority for every claim below — each names where it was read.

## The short answer

EmoUI has proved one thing: a single declarative tree renders on a
terminal, a server-rendered page, an AppKit window, a GTK 4 window, and
the EmoOS framebuffer, and compares byte for byte wherever
bytes can be compared. It has not yet been asked to do much more. Against
the question above, six groups of capability are missing, and most of the
first four trace back to one line in the core — the backend hands the
application one integer per event:

```emo
interface Events {
  def deliver(tag Int64) Void
}
```

A text edit, a key press, a pointer position and a new window size are all
events, and none of them is an integer. The rest of the input model follows
from that.

## What "complex and robust" is taken to mean

The bar the gaps are measured against, stated so that it can be argued
with:

- **Complex** — many screens built from components the application defines;
  data-driven lists; forms that take typed text; real typography and a
  visual identity; sessions that run for hours.
- **Robust** — one bad event does not end the process; the same input means
  the same thing on every platform; a long session holds its memory; a
  mistake is refused where it is made, not silently rendered.

## What the tree has

The portable core (`projects/emo-ui/ui.emo`): eight node classes —
`Column`, `Row`, `Scroll`, `Text`, `Button`, `TextInput`, `Image`,
`Spacer` — a `Style` of six layout properties (`padding`, `gap`, `align`,
`grow`, `width`, `height`), the Elm loop (`run`, and `run_raw` for messages
that are already integers), the `Registry` that turns a message into a
tag, the retained diff (`ui.diff`, landed 2026-11-24), and the backend seam
(`mount`/`patch`/`run`). What the backends make of it:

| Backend | How it renders | What it can really build | What input it really takes |
|---|---|---|---|
| `ui_tui` | a cell grid written as ANSI | the grid | a scripted list of tags (`Script`); the `term` package is not wired in |
| `ui_ssr` | HTML and an interned stylesheet | the page | none — a request steps one event by hand |
| `debug` | a text log | the log | none — stepped by hand |
| `ui_macos` | AppKit through `shim.m` | a window, labels, buttons | button clicks |
| `ui_gtk` | GTK 4 through `shim.c` | a window, labels, buttons | button clicks |
| `ui_fb` (`projects/emo-desktop/fb`) | pixels and Strike fonts | the painted surface | a stream of tags: the seat's keys, and a pointer click resolved to a `Button`'s rectangle |
| `ui_fb` on Wayland (`projects/emo-desktop/wayland`) | the framebuffer on a compositor's surface | the painted surface, several toplevel windows | the seat's keys and pointer, decoded outside the core |

Every row renders the same convergence corpus
(`projects/emo-ui/corpus/`), which is what the gates pin. What the rows do
not share is the subject of the rest of this note.

## 1. The input model

**Text input.** *The payload half landed 2026-11-28 (`feat/emo-ui`); the
keyboard-and-focus half below is still open.* `TextInput` now carries an
event, and `deliver(tag, text)` carries what was typed: the web and
native backends own editable widgets and deliver each field's text
through the tag `Registry.on_text` registered for it, a kept field's
text survives the renders in between, and the SSR field posts its value
under `emo-<tag>`. The registry's one-tag-per-value limit went with it
(the name-keyed factory replaced the per-value tag). What the field
still does not have is a key event of its own — no focus, no caret the
application sees, no Tab traversal — which is the paragraph below.

Before that landing: `TextInput` showed the model's value and carried
no event, so it was read-only on every backend: `ui_ssr` emitted
`readonly`, and the native backends made it a label. No application could
take a line of typed text through the
core, on any platform.

**Keyboard and focus.** *Landed: the keys 2026-11-28 and the focus model
the same day (step 98).* An event is `deliver(tag, text, key)`, a field
registers one `on_input` tag for both its text and its keys, and a
backend forwards what its toolkit does not consume — Enter everywhere a
field owns a key, Escape on GTK. Focus is application state
now: the model names the focused field, `focused_input` marks it, the
order is the application's own list (`next_focus`/`prev_focus`), and Tab
and Shift-Tab are keys (`key_tab`, `key_shift_tab`) the backend consumes
and the application moves by. A field's `caret` is steering a backend
applies only when it changed; reading the toolkit's focus or the native
caret back is not modeled — a click message is how the application
learns the former, and the latter waits for an editor. Through the rest
of the seam a backend delivers a button's click, a field's text and
keys, a canvas's point and a field's focus; real keys and pointer
positions still reach the framebuffer and Wayland seats through the raw
loop.

**Pointer and scrolling.** *The pointer half landed 2026-11-28 (step 97):
`Pointer.point(tag, kind, x, y, dx, dy, mods)`, local to a canvas's
frame, with hover, drag and wheel. The scrolling half landed 2026-11-29
(step 104): a `Scroll` carries a pointer event tag (`scrolled_event`),
`scroll_by`/`scroll_clamp` move and clamp the model's offset, the Web
backends stop scrolling themselves and paint the offset, and every
backend hit-tests the wheel against the viewport's frame. What remains
here is the context menu.*

**Window events.** *Landed 2026-11-29 (step 104).* The window is a
readable `ui.Window` (width, height, scale) a backend answers through the
structural `Screen`, and a resize is an `on_resize` subscription delivered
into the same `Events` sink, so `update` re-reads the facts and reflows;
the native backends report the live size. What remains: a scale
change no toolkit announces is read at the next delivery.

## 2. The widget vocabulary

Eight nodes were the whole portable vocabulary. *The containers landed in
step 101:* an `overlay` stacks its children in one frame, a `split` divides
an axis at a ratio with a draggable divider, and a `Scroll` carries an
offset so it is a real viewport, clipped to its frame on every backend.
*The control vocabulary landed in step 102*, as composable functions over
those primitives (`widgets` in the core package): a `checkbox`, `tabs`, a
`slider`, a `separator`, a `dropdown` with a `menu`, a `tooltip`, a `table`
and a `dialog`. None is a new node, so each composes on every backend.
*An explicit position landed 2026-11-29 (step 106):* `with_float(x, y)`
takes a child out of its container's flow to that point on every backend.
What still waits is a radio group, a progress
indicator, and a genuinely virtualized (row-recycling) table, which the
application builds from `table` over a viewport. There is still no
multi-line text.

On the native backends the vocabulary is thinner still. `ui_macos.emo`'s
`make` builds a button for a `Button` and a label for everything else, so a
`Text`, a `TextInput`, an `Image` and a `Spacer` are all labels — an
`Image` shows its `src` string.

A component has no state of its own. The loop has one model, and whatever a
widget would keep to itself — a caret, a scroll position, an open or closed
menu — goes into that model or into a `Box` the application manages by
hand ([`emo-ui.md`](emo-ui.md), Layer 5). For a screen with forty controls
that is forty pieces of bookkeeping the application writes.

## 3. Style and typography

*Colour, type and border landed — step 100, 2026-11-29.* `Style` carries a
`Look` value: an ink and a fill (packed RGBA words in `(R, Int64)`), a font
family, an optional size, a `regular`/`bold` weight, and a border width and
colour, each set by a `with_*` copy. Every backend paints what its platform
honors — AppKit and GTK their toolkit's own — and `ui.text_width`
measures a run at a size, so a
box follows its type. The style corpus (`projects/emo-ui/style_corpus/`) is
byte-identical on the interpreter and all four compiled targets.

What it does not close: *a theme and the paint facts landed 2026-11-29
(step 106):* `Theme` is a value `with_theme` merges once, and `radius`,
`opacity`, `visible` and `float` ride `Style`. *Wrapping landed
2026-11-29 (step 105):*
`Wrap` (`no_wrap`/`words`/`ellipsis`) rides `Style`, `ui.paragraph` is the
words form, and every backend performs it with its own layout. *The rich
style landed 2026-12-10 (step 108):* per-edge `Insets`, the four size
bounds, the aspect ratio, the overflow clip, the text alignment, and the
gradient, italic and shadow facts — the native box models measure the
layout facts and the macOS/GTK shims
carry the gradient, the italic face, the shadow and the text seat
through `ui_set_*` verbs, and the framebuffer walk
(`projects/emo-desktop/fb/ui_fb.emo`) measures the insets, the bounds,
the aspect and the text seat and paints the gradient, the shadow, the
text seat and the container's overflow clip. The native walks still
ignore an overflow clip (a leaf is painted whole), and the framebuffer's
single face lets italic alone. *Still open:* selection, no
clipboard, no input method in the core or any hosted backend;
the clipboard the metal desktop grew is its own (`projects/emo-desktop/docs/TASKS.md`,
M34). Fonts are the family name a toolkit resolves, not a font file the
core loads — the framebuffer's `raster.Strike` is still its own. Layout
has its stacking in the overlay's draw order and its absolute placement
in `float` (step 106); a z-order is decided against for now — a child
paints where it stands in the array, and one that must cross a later
subtree is an `overlay` and a `float` — and text measurement is still
the `0.6 × size` estimate, not a real metric: the native box models and
`ui.text_width` agree on the estimate, and the platform's exact metrics
are a `Meter` the backend would supply. One style number's unit is the
backend's logical length — `box.emo` measures points, `ui_fb` pixels —
and Q4 settled no unit-tagged type (2026-12-28); the terminal's cells
went with the TUI. The
assessment promises nothing here: "no layout parity guarantee" is on its
list of what v1 does not give ([`emo-ui.md`](emo-ui.md), Risks).

## 4. Application architecture

**Effects and asynchronous work.** *The clock landed — step 99, 2026-11-29.*
A subscription is a value — a `timer`, a `once`, a `frame` or a `channel`,
each carrying a registry tag and a period — and the loop hands the current
set to a backend's `Clock` after every delivery. The tag is the
application's own message, so a tick arrives through the same sink a click
does and `update` never changes. `run_subs`/`run_subs_raw` add the `subs`
function and the clock without touching `run`; `ManualClock` steps a test
or a corpus without wall time. AppKit uses an `NSTimer`, GTK a
`g_timeout` source. The cause the assessment named — the toolkit owns the
thread `ui_run()` blocks in — is what leaves the clock the backend's
rather than the scheduler's: a delivery that came from another thread
would need the sink marshaled across threads. What it does not close: the
channel has a kind and a delivery but no transport, Emo's own process
scheduler is still not
pumped by the toolkit's loop, and the clock is not a timer wheel — a
subscription set is replaced whole, which is right for a model's own set
and wasteful for thousands of independent timers.

**Recovering from a mistake.** "A raise cannot be caught — Emo has no catch
construct" ([`intro/syntax.md`](intro/syntax.md)), and an unhandled error
ends the process it happens in
([`intro/concurrency.md`](intro/concurrency.md)). The event loop runs in one
process, so an exception in one event handler ends the application. The
isolation the language offers is the process, and a UI built from many
processes is exactly what the two-event-loop question has not answered.

**Scale.** A tree is rebuilt on every event, and the registry finds a
message's tag by walking its table (`Registry.index_of`). As `ui.emo` says
of its own table, "a message that carries a value is a distinct message per
value, so a message built from a changing string (a text field's own
contents) allocates a tag per render". There is no virtualized list and no
lazy view. The retained diff
is the first step, not the last; the compiler's targeted refresh that the
README promises remains, in the assessment's words, the long-term form.

**Long sessions.** The `c` target reclaims what a render allocates (step
49). The metal does not: its `Bytes` are permanent bump cells (`CHECK.md`,
the crypto verification round), so a framebuffer application that
allocates per event grows for as long as it runs.

## 5. Platform coverage

EmoUI reaches macOS, Linux through GTK 4 and through Wayland, the terminal
and EmoOS. It does not reach Windows natively — the toolchain
itself supports WSL2 only
([`toolchain-distribution.md`](toolchain-distribution.md)) — nor any mobile
platform. There is no accessibility: no role, label or focus state reaches
a platform's accessibility tree, and the one mention of accessibility in
the tree is the GTK gate switching it off. Text
is bytes to the core; right-to-left layout and input methods appear nowhere.
And there is no packaging story: "No packaging/app-store story" is what
[`emo-ui-check.md`](emo-ui-check.md) lists as deliberately out.

## 6. What the language gives, and withholds

Facts about Emo rather than requests, listed because they set the price of
everything above.

- No generic functions and no default parameters ([`emo-ui.md`](emo-ui.md), Risks):
  each of the eight node classes repeats `style()`, `children()` and
  `key()`, and the key the diff matches on cost an edit in all eight.
- An enum is a closed set of named values and carries no data
  ([`intro/syntax.md`](intro/syntax.md)): a message with a payload is a
  class instance or an `(R, value)` tuple, which is why text input is a
  design question and not an afternoon.
- `Block` is the unknown tier: `view`, `update` and every callback are
  unchecked ([`emo-ui.md`](emo-ui.md), the remaining question of a checked
  function type).
- A module-level binding re-runs its initializer on every read, so state
  lives in objects (`ui.emo`, on the registry).

## What one platform has and the core does not

The metal desktop outruns the core. Under `projects/emo-desktop/fb/`:
`pointer.emo`, `raster.emo` with two faces, the motion vocabulary
(`desktop/emo_motion.emo`), an icon family, a skin palette (M30–M31),
window chrome and notifications. Each is proven on one backend and portable
to none. They are the evidence that the capability can be built in Emo, and
the measure of how far the portable core is behind what the project already
runs.

## What is on the record, and what is not

Already named in the project's records: the two event loops and a checked
function type ([`emo-ui.md`](emo-ui.md), remaining questions), the
compiler's targeted refresh, a canvas, accessibility, animation and layout
parity ([`emo-ui.md`](emo-ui.md), Risks; `docs/visualization.md`), and
packaging.

Not on any list before this note: text input and events that carry a
payload; keyboard events and focus; pointer and scroll events; resize;
color and typography in `Style`; widget-local state; recovering from a
failed event; Windows.

## What the first application confirmed (2026-11-24)

The calculator, the first application under `apps/` — its README is
[`apps/calculator/README.md`](../projects/emo-ui/apps/calculator/README.md)
— is the smallest application a person uses, and it needs only the one
event every backend delivers.
Writing it confirmed two items above and found four that were on no
list.

Confirmed: a window takes clicks and nothing else, the terminal entry
replays a script because the backend has no key source (§1); and a
`Style` says layout and nothing else, so the display has no size, color
or alignment (§3).

New, with what the calculator did instead:

1. **A `Style` number has no unit.** One gap is a cell on a terminal, a
   point in a window and a pixel on the web; the application takes its
   gaps as an argument, and each entry passes its platform's number.
2. **A node cannot ask for an equal share.** `grow` divides what is left
   after each child's own width, so keys come out one width only where a
   label is measured in characters. In a browser an operator's key came
   out 40 px against a digit's 46.
3. **A label is bytes.** The terminal measures a button's label and the
   framebuffer paints it a byte at a time, so no key can read `×`, `÷`,
   `±` or `⌫`.
4. **A leaf has no height of its own.** A key is one line tall wherever a
   cell grid or a glyph's line box is the unit, and a `height` in a
   `Style` would be the same number of cells and pixels.

Its README carries each with its evidence. None is decided here.

**Settled 2026-12-28 (Q4; the package reference is
[`projects/emo-ui/docs/ui.md`](../projects/emo-ui/docs/ui.md)):** the
four questions are closed — a `Style` number is the backend's logical
length (no unit-tagged type; the view scales one unit the entry chooses);
`grow` keeps its leftover-share meaning and an equal final share is a
fixed `width`/`height` the view computes; labels are Unicode code points
(`ui.text_width` counts them, the framebuffer decodes UTF-8, and its
faces carry `±`, `×`, `÷` and `⌫` past ASCII, so the calculator's keys
read them); and a leaf's height is `with_height` (its label's line box
otherwise). The keyboard remains open.

## What follows

**Decided and landed, 2026-11-28 (`feat/emo-ui`).** The event carries
`deliver(tag, text, key)` — one method, the payloads as the method's own
marshaled parameters, because the C→Emo callback contract names a
single-method interface and `String` and `Int64` are in its marshaling
tier. A message that carries a value is the application's own class,
built by a factory the registry stores under a name (`on_input` — one
tag per field for its text and its keys), which retires the
one-tag-per-value limit in the same pass. A backend that owns an
editable widget keeps the keystrokes across renders by writing a kept
field back only where the model's value differs, and forwards the keys
its toolkit does not consume to the focused field's tag. Two facts of
the language decided the message shape: `is()` raises on an enum member,
so a loop that takes one payload takes every message as a class instance
(a field-less class still dedups — equality on instances is structural);
and the raw loop refuses a payload of either kind, because its message
is the tag itself. The shape is in [`emo-ui.md`](emo-ui.md), Layer 5.

What the decision carried is the text and the key. The pointer and the
focus model have landed (steps 97 and 98); what remains, in the order the
dependencies allow: effects and subscriptions, with the two-event-loop
question they have always had; a `Style` that can say a colour; scrolling
as a viewport and overlay layout; and only then a wider widget vocabulary
— widgets are cheap once input and style can serve them.

**The drawing surface landed 2026-11-28 (M45, step 96).** The canvas gap
§3 names is closed at the portable level: a `Canvas` node carries a
`scene.Op` list — a filled rect, a stroked line, a text at a pen — and
every backend paints it through its own primitives (SVG, terminal
cells, the framebuffer's surface, Core Graphics, cairo, Canvas 2D). The
vocabulary is deliberately three ops; a circle, a polygon, a transform
and a dash each wait for a named trigger, and `plot`'s adoption is the
trigger for the first two. The convergence claim is at the scene level:
the debug form and the SVG are byte-identical on all four hosted
targets, while each raster backend pins its own digest, because
antialiasing is not portable. The proof application is
`projects/emo-ui/chart_corpus/` — a candlestick scene through both pure
painters, pinned on every target. What this does not close, in the
order it is scheduled: pointer events and focus (step 97); effects and
live data (98); colour and typography in `Style` (99), which is why a
canvas still carries its own colours; overlay layout and viewports
(100); and the widget vocabulary (101). Two limits are named rather than
hidden — the browser backend needs an explicit canvas size until step
99's measurement door, and the terminal paints one scene unit per cell
with no colour.

**The pointer landed 2026-11-28 (M45, step 97).** The seam has a second
single-method sink, `Pointer.point(tag, kind, x, y, dx, dy, mods)`, and
`mount` receives it beside `Events`; the canvas node's `event` is the
target and the point is local to that canvas's frame. The kinds are
move, down, up, wheel, enter and leave; the four modifier bits are the
core's vocabulary. The application registers a factory with
`on_pointer(name, make)`, one stable tag per canvas, and the factory
takes **one** `PointerEvent` — a six-scalar factory would meet the `c`
target's four-argument dynamic-call limit, and a target limit is not a
language surface. A pointer tag and a click tag refuse each other's
sink. AppKit and GTK install tracking on each canvas widget and compile
with the four-argument sink; the DOM host's `dom_connect_point` delivers
the element's own point, the wheel's deltas and the modifier bits; the
framebuffer's walk fills a canvas hit table beside its buttons'; the
debug and terminal backends step one by hand or from a script. The
proof corpus (`projects/emo-ui/pointer_corpus/`) pins the same
transitions on all four hosted targets, and the browser pointer golden
pins the six events through the stub page. What it did not close then:
focus (landed in step 98), scrolling as a viewport, context menus, and
the native window runs, which happen on their hosts.

**Focus landed 2026-11-28 (M45, step 98).** Focus is application state,
not a toolkit fact: the model names the focused field, `focused_input`
marks it, the order is the application's own list (`next_focus`/
`prev_focus` wrap), and Tab and Shift-Tab are keys the backend consumes
and the application moves by. A field's `caret` is steering a backend
applies when it changed; AppKit, GTK and the DOM mirror the decision
(`makeFirstResponder`, `grab_focus`, `focus()`), SSR renders
`autofocus`, and the terminal and framebuffer have no first responder and
say so. What it does not close: reading the toolkit's focus or the native
caret back (a click message carries the former; the latter waits for an
editor), a focusable control that is not a field, and accessibility's
focus order.

**Effects landed 2026-11-29 (M45, step 99).** A subscription is a value —
`timer`, `once`, `frame`, `channel` — carrying a registry tag and a
period, and a backend's `Clock.schedule(subs, events)` replaces the active
set after every delivery, so a subscription the model drops stops. The tag
is the application's own message, delivered through the same sink as a
click; `run_subs`/`run_subs_raw` add the `subs` function and the clock
without changing `run`, and `ManualClock` steps a corpus without wall
time. The effects corpus (`projects/emo-ui/effects_corpus/`) is
byte-identical on the interpreter and all four compiled targets; the
browser golden pins `setInterval`, `setTimeout` and `requestAnimationFrame`
through the stub page; and the macOS and GTK gates run a one-shot through
their real toolkits' loops. What it does not close: a transport for the
`channel` kind, Emo's process
scheduler living on the toolkit's thread, and a timer wheel — the set is
replaced whole, which fits a model's own subscriptions and not thousands
of independent ones.

**The layout containers landed 2026-11-29 (M45, step 101).** Three nodes
extend the two-axis layout: an `overlay` stacks its children in one frame
in draw order, a `split` divides one axis at a ratio with a divider tag a
drag can resize, and a `Scroll` carries an `(R, (Float64, Float64))` offset
so it is a real viewport — the content sits at the offset and is clipped
to the frame on every backend that paints. The offset is the model's, as
focus is, so a scroll position is a value the application owns. The layout
corpus (`projects/emo-ui/layout_corpus/`) is byte-identical on the
interpreter and all four compiled targets; the terminal's `layout/` golden
pins the placement and the viewport's clip. What it does not close: an
element placed at explicit coordinates (the overlay shares its parent's
frame, it does not float a child anywhere), a separator, and the control
vocabulary — a toggle, a checkbox, a drop-down, a table, a menu, a
dialog — which is step 102.

**The widget vocabulary landed 2026-11-29 (M45, step 102).** The controls a
complex screen is made of are composable functions in the `widgets` module
of the core package — `checkbox`, `tabs`/`tab`, `slider`, `separator`,
`dropdown`, `menu`, `tooltip`, `table` and `dialog` — each a pure
`(state) -> Node` built from the primitives the tree already has. None is a
new node class: a checkbox is a row of a box and a label, a drop-down an
overlay, a dialog a scrim and a panel in an overlay. So every control runs
on every backend on day one, and no backend learned a new node. The state
is the model's, as focus and a scroll offset are; the events are the
registry tags `view` already takes, so the vocabulary adds no sink and no
payload. The widget corpus (`projects/emo-ui/widgets_corpus/`) renders
every control through the debug backend, byte-identical on the interpreter
and all four compiled targets, and prints no `Unknown`. What it does not
close: a native control's platform fidelity (a checkbox here is two
primitives, not an `NSButton`'s box), a genuinely recycling virtualized
table, a radio group and a progress indicator, keyboard operation for a
drop-down's menu (the focus model is the application's to drive), and an
element placed at explicit coordinates.
