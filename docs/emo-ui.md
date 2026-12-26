# EmoUI — an assessment and a design direction

Written 2026-10-14. This is a technical feasibility assessment and a
design direction, not decided design. Project-state claims reflect the
repository as of that date (`develop`). Decisions that get settled move
into `README.md`; this note records the evaluation, the evidence behind
it, and the open questions.

**Status (2026-10-18).** The design has landed, and its settled parts
are now stated as decided design: the `README.md` EmoUI section carries
the array-children spelling and the architecture, and
[`projects/emo-ui/`](../projects/emo-ui) carries the implementation and
the package references. This note is kept as the assessment and the
discussion that produced them — the evidence, the rejected
alternatives, and the questions that are still open. Where this note
and the README differ on a settled point, the README is authoritative.

The question: **one declarative EmoUI syntax, rendering to the Web, a
terminal (TUI), macOS (AppKit), and GTK 4 — where each platform may
have its own component library, but the way components are called and
composed is identical.**

The gate checklist that got the project this far is
[`emo-ui-check.md`](emo-ui-check.md); the evidence for the two native
toolkits lives in `spike/macos-gui`, `spike/gtk`, and `spike/components`.
This note adds two more bodies of evidence: `spike/emo-ui-probe`, four
programs that pin down what the language does and does not give the
declarative tree today; and `spike/arena-scope`, which measured what a
render costs on the `c` target and ruled out the cheap fix for it.

## The conclusion

**Feasible, in tiers — and the syntax is the easy half.** The
requirement reads like a syntax problem ("same syntax, four platforms"),
but there is nothing to add to the syntax: a component tree is already
nested calls with blocks, and that is ordinary Emo. The hard half is the
**semantic contract** underneath the shared surface — layout, events,
text, lifecycle — and the fact that the four platforms are four
different kinds of program (a retained toolkit loop, a browser event
loop, a blocking terminal read, a server-side string renderer).

Four findings shape everything below:

1. **The declarative tree is not type-checked today, and its prettiest
   spelling does not work.** A parameter declared `Block` is `Unknown`
   to the checker, so a trailing block's contents are dynamically
   checked (at best); and a block whose body is a sequence of child
   calls yields `void`, so the children are silently discarded. The
   README's illustrative tree (`page(...) { navbar() { ... } }`) is not
   an executable program. Children are either an explicit
   `Array[Node]` or the block must `return` them. (The README has since
   been revised to the array spelling; T48.13.)
2. **The four platforms are not equally ready.** macOS/AppKit and GTK 4
   are proven through `foreign def` shims; a terminal renderer is cheap
   pure Emo; the Web is the least ready — the TypeScript target is
   Node-only (`node:net`, `node:fs` imported at the top of the emitted
   runtime) and the wasm target's entire host interface is three
   imports (`println`, `abort`, `float_str`).
3. **Packaging an EmoUI backend is expressible now (T48.7).** A package
   may carry `.m` beside `.c`/`.h` (compiled under ARC), name bare
   pkg-config modules in `pkg_config`, and link bare macOS frameworks
   in `frameworks`. An AppKit backend is Objective-C
   (`.m`, `-fobjc-arc`, `-framework AppKit`); a GTK backend names
   `pkg_config = ["gtk4"]`. Neither needs an app-level build script, and
   the manifest stays data.
4. **A render's memory is not reclaimed on the `c` target, and the cheap
   fix does not exist.** A tree is built from exactly the kinds the
   arena never frees — children arrays, style maps, strings — and a UI
   rebuilds it per event. `spike/arena-scope` measured ~1 MB and ~820
   objects per render at 400 nodes, both unbounded: ~60 MB/s and
   ~49,000 objects/s at 60 fps. A region reclaims the bytes and none of
   the objects, and strands those refcounts permanently. **Step 49
   landed the fix (2026-10-17): every dynamic value reclaims, and a
   render-shaped loop holds the working set flat** (`CHECK.md`) — the
   demo-scale caveat is retired.
5. **`Array` has no O(1) append**, and `List` does not convert back to
   an indexable `Array`, so the decided children spelling — an
   `Array[Node]` grown by `.append` and rebuilt per render — is O(k²)
   in both bytes and retains. T48.1 should settle the children
   representation, or the language should gain a cheap array builder.
   **The second half of this is now answered**: the language has
   `ArrayBuilder` (T49.3), which grows an `Array[T]` by `push` in
   amortized O(1) and hands it out with `to_array()`. Building the child
   list no longer costs a copy per child, so `children_of`-style
   accumulation can be written without the nested-`.append` workaround.
   T48.1's representation question — whether children are an array at
   all — is **settled** by the portable core (2026-10-15): children
   stay an explicit `Array[Node]`, and a child list that is not known
   until it is walked is built with `ArrayBuilder`.

The recommendation: **EmoUI is a project of its own — third-party
rather than standard-library — built as a portable `ui` core plus one
package per platform, sequenced TUI and server-rendered HTML first
(pure Emo, no new toolchain), native toolkits next, in-browser DOM
last.** No new syntax. The one language ask worth weighing is a checked
block/function type, and it is a convenience, not a gate. (Where it is
hosted changed on 2026-10-15 — `projects/emo-ui/` in this repository
rather than a repository of its own; see *Packaging* below.)

## What the requirement actually demands

Stated as a contract, "same syntax, per-platform components" decomposes
into five claims. Each is evaluated on its own below.

- **C1 — Composition is one syntax.** A component tree is built the same
  way on every platform.
- **C2 — The tree is one value type.** A component returns the same kind
  of value everywhere, so components compose with components.
- **C3 — Component libraries may differ per platform.** A platform may
  ship widgets the others do not have.
- **C4 — Components are portable according to what they are built from.**
  A component written against portable primitives works everywhere; one
  built from platform extras does not.
- **C5 — The platform difference is confined to the backend.** The
  language layer and the application code know no platform details.

C1 is free (it is plain Emo). C2 needs the recursive node type, which
now works. C3–C5 are where the design work is.

## What is already settled and proven

This note does not re-open what earlier work closed.

- **Reachability.** A native window with working callbacks is reachable:
  AppKit through a vocabulary shim (`spike/macos-gui`), GTK 4 largely
  through direct `foreign def` calls (`spike/gtk`).
- **The component model.** `spike/components` runs one React/Elm-style
  application — defs as components, the update/view loop in Emo, styles
  as maps with a child-overrides-parent cascade, layout computed in Emo
  — byte-identically through AppKit and GTK 4 behind a nine-verb `ui_*`
  shim contract.
- **Cross-module types.** Settled 2026-10-14 as module-qualified paths:
  `ui.VNode`, `sync.WaitGroup`; two modules may declare the same short
  name as two distinct types. This is what lets the library and the
  application be separate modules and packages.
- **Recursive nodes.** Both shapes the tree needs now check:
  `class Node { def init(kind String, children Array[Node]) }` and an
  interface naming itself in a signature (`def kids() Array[VNode]`).
  The spike's E4005 workaround (interface + separate concrete
  containers) is no longer forced — probe 2 in `spike/emo-ui-probe`.
- **The C→Emo callback contract.** Settled 2026-10-11: a single-method
  structural interface is the callback type; the `c` target emits a
  trampoline plus an opaque userdata handle, and the pair lands in
  `.emo-build/emo_defs.h`.
- **The README's commitments** (as written then; the README has since
  been revised to the settled design). No template language (the UI is
  plain Emo); components are lowercase defs, `.new` never appears in a
  tree; props checked by the gradual checker; reactivity primitives are
  explicit; UI events are process messages; backends consume the tree
  and its updates; the language layer knows no platform.

## The four platforms

| Platform | Route | Status | The gap |
|---|---|---|---|
| macOS (AppKit) | `c` target + Objective-C shim via `foreign def` | **landed** (T48.8), package `emo/ui_macos` | reclamation landed (step 49) |
| GTK 4 | `c` target + C shim via `foreign def` | **landed** (T48.9), package `emo/ui_gtk` | reclamation landed (step 49) |
| TUI | pure Emo, ANSI escape output; `term` for input | **landed** (T48.4, T48.5) | wiring `term` into `ui_tui`'s input source |
| Web | HTML/CSS (SSR) → DOM (browser TS) → wasm + DOM | **SSR landed** (T48.6); the browser path and its DOM backend landed (T48.10, T48.11) | none open: the `typescript` target's share-on-send closed 2026-10-17 |

### macOS and GTK 4

Both are `foreign def` over a C ABI, and both worked in the spikes. What
differs is the shim size, not the architecture: a C toolkit needs no
vocabulary translation (GTK's shim is roughly a third of AppKit's,
because GTK names are already C-shaped). The nine-verb `ui_*` contract
(`window_make`, `label_make`, `button_make`, `place`, `clear`,
`connect`, `root`, `run`, `autotest_arm`) is the portable seam the
spike proved, and the per-platform delta is a ~100-line painter.

The real blocker was packaging, and it was a manifest gap, not a
toolchain gap:

- Before T48.7, `docs/intro/package-management.md` (and
  `docs/c-backend.md`'s "Package-carried native code") allowed `.c`/`.h`
  files in a package and a `link` field of **bare library names** only.
- AppKit needs an Objective-C translation unit compiled with
  `-fobjc-arc -framework AppKit` (or `-framework Cocoa`); a bare `-l`
  name cannot say that, and a `.m` file was not collected.
- GTK 4 needs the `pkg-config gtk4` cflags and libs; a bare `-lgtk-4`
  is not enough (glib, gobject, gio, pango, gdk, and include paths).

Before the manifest gained a per-package native mechanism, the native
backends could not be ordinary consumable packages. The spikes sidestep
this with app-level build scripts that pass
`--cclib="$PWD/shim.o"` and `--cclib="-framework AppKit"`. That works,
but it makes every EmoUI-for-macOS app carry a build script instead of a
`require`.

**Settled 2026-10-14 and landed 2026-10-18 (T48.7): manifest fields are
that mechanism and the build-script path is not** (`CHECK.md`). A
native backend stays an ordinary package a program reaches with a
`require`, so what AppKit and GTK 4 need is declared in the manifest
rather than restated in each consumer's script: `pkg_config` names bare
pkg-config modules (their `--cflags` compile the package's sources,
their `--libs` join the link), `frameworks` names bare macOS frameworks
(`-framework NAME`), and `.m` joins `.c`/`.h` in the collected set,
compiled under ARC. No raw flag field exists, so the manifest stays
data.

### TUI

The cheapest of the four, and the best first target. Rendering is
`printf` with ANSI escapes — pure Emo, on any target that can write to
stdout, needing no FFI and no new package machinery. The cell grid is a
layout in its own right (columns/rows/width/height in character cells),
and it is exactly the kind of format-agnostic surface `plot`'s terminal
renderer already plans (`docs/visualization.md`, Layer 5). A terminal
backend is also the best test that the core really is decoupled from
the toolkit: if the node model and the update loop run on a cell grid,
they are genuinely backend-neutral.

**Landed 2026-10-16 (T48.4)** as `projects/emo-ui/tui/` (package
`emo/ui_tui`). The box model measures the core's `Style` in cells — a
column stacks, a row lines up, `padding`/`gap`/`align`/`grow`/`width`/
`height` place each child — and `screen(root, w, h)` hands back the
grid as data so the arithmetic is testable without bytes while
`paint(root, w, h)` writes the frame as ANSI. Because a string literal's
escapes are the minimal set and 0x1b is not one of them, the escape
byte is emitted through `printf("%c", [27])`. `Tui` implements
`Backend` over that, and `Input`/`Script` are the scripted event source
the golden runs on, so the bytes are fixed and no terminal is touched:
`run()` pulls tags and hands them to the loop's sink until the input
says there are no more. The package declares the four hosted targets
that can write stdout; `wasm` has no `printf`, so it is not one. `c` compiled the backend but
refused the golden's loop shape (`Global`) — the decision T48.2 left
open — until T48.8 gave that target def-as-value; the corpus now runs
on `c` too. Two `beam`
lowering defects the golden forced (a `Block`-valued bare def emitted as
an uncallable remote fun, and a loop-body `case` that did not thread an
outer `var` rebinding) are fixed with the backend and recorded in
`CHECK.md`. `examples/tui_menu/` is the usage demo: a terminal menu
with a scripted input, checked by the same gate on every target it
declares.

Input is no longer the gap: **T48.5 landed 2026-10-18** as the
standard-library `term` package in the `sqlite3` shape (ask 7 below) —
package-carried C reached through `foreign def`, `c`-target only,
reached by an ordinary `require`. It gives line reads, raw mode with an
exit-path restore, decoded key events (arrows, Home/End, Insert/Delete,
Page Up/Page Down, F1–F12, Shift-Tab, Alt, UTF-8 characters), and the
terminal's size; Ctrl-C is a key event while raw mode is on. It
replaces the `ui_tui` input source rather than the seam: a `Script` and
a `term`-backed reader are both `Input`. What remains is that wiring —
`ui_tui` still runs on the scripted source — plus resize events
(`SIGWINCH`), which the package leaves to the UI layer.

### Web

The honest answer is that "the Web" is three different products, and
only one of them is close.

- **T0 — server-rendered HTML/CSS.** A pure-Emo renderer that turns the
  node tree into HTML and a stylesheet, byte-identically on all five
  hosted targets. No DOM, no JavaScript, no browser runtime — the same
  architectural move `plot` made when it chose SVG: the viewer owns
  rendering, the library owns the scene. Interactivity is forms, links,
  and server round-trips (the htmx shape), or a later SSE/WebSocket
  channel. This is cheap, testable, and gives "Web" immediately for
  content and form UIs. It is the right T0.
- **T1 — the DOM backend.** An Emo program compiled to a browser
  bundle, running against `document`/`Element`. This is where real
  interactivity lives. **The runtime path landed 2026-10-18 (T48.10)**:
  the TypeScript runtime split into a host-free `ts_core.ts`, a Node
  host (`ts_node.ts`), and a page host (`ts_browser.ts`); the compiler
  concatenates core+node into the `typescript` target's prelude and
  core+browser into the `browser` target's, and `emo build --target
  browser` emits one `.js` bundle with its types stripped by Node's own
  `module.stripTypeScriptTypes` (Node >= 22.13). The bundle imports no
  host module and never touches `process`; the page host supplies
  line-buffered console output, one page pid, and the thirteen-call
  `dom_*` family, whose Int64 handles index a host-side node table. The
  emitter keeps the two hosts honest by name: the browser target
  refuses processes (`do`, `<-`, `receive`) and every non-`dom_`
  runtime implementation, and the `typescript` target refuses `dom_*`.
  **The `ui-browser` package over those calls landed 2026-10-18
  (T48.11)**: `emo/ui_browser` maps a `Style` to the declarations the
  browser's own layout engine consumes (`css.emo`), builds one element
  per node over the `dom_*` calls, and rebuilds the tree on every
  `patch` as the other backends do. A `button` carries its tag as the
  `name`/`value` pair the SSR markup uses, so a page harness can find
  the element an event belongs to; the convergence corpus runs in a
  stub page.
- **T2 — wasm + DOM.** The `wasm` target's module imports exactly
  `println`, `abort`, and `float_str`; a DOM backend on wasm means new
  host imports and a JS glue layer. Later, and only if T1 proves
  insufficient.

**T0 landed 2026-10-18** as the `emo/ui_ssr` package
(`projects/emo-ui/ssr/`): `page`, `fragment` and `stylesheet` walk the
portable tree pre-order, intern each node's base declarations and
`Style` into `e0`, `e1`, …, and escape every prop byte by byte, so the
bytes are the interpreter's on all five hosted targets (`golden/`,
`examples/ssr_page/`). The interaction model is concrete: a `form`
posts its fields and the event tag of the button that submitted it, and
a `link` navigates; `Ssr` implements `ui.Backend` with `mount` printing
the document, `patch` the fragment, and `run` returning because a
server has no input source. The `wasm` target's closures grew any arity
for this task, and `c` grew def-as-value in T48.8, so the portable loop
lowers on all five targets (`CHECK.md`).

There is a further semantic point specific to the Web and to native
toolkits: **the platform owns the event loop.** A browser page or an
AppKit app cannot hand Emo a blocking `ui_run()` and then let Emo's own
cooperative scheduler own the thread. The `c` target's toolkit loops do
block in `ui_run`, and events re-enter through callbacks; the browser
does not. This matters for the state design below.

## The architecture

Six layers, each depending only on the ones below. Everything above the
backend is pure Emo and platform-free.

### Layer 0 — the node model

A node is immutable data: a kind, its typed props, a `Style`, an event
identity, and children. The tree type is the recursive node:

```emo
// ui.emo — the portable core
interface Node {
  def style() Style
  def children() Array[Node]
}

class Column {
  def init(style Style, children Array[Node]) {
    self.style = style
    self.children = children
  }
  def style() Style { return self.style }
  def children() Array[Node] { return self.children }
}

class Text {
  def init(body String, style Style) { self.body = body; self.style = style }
  def style() Style { return self.style }
  def body() String { return self.body }
}

class Button {
  def init(label String, event Int64, style Style) {
    self.label = label; self.event = event; self.style = style
  }
  def style() Style { return self.style }
}
```

The interface is the tree spine (so `Array[Node]` holds anything) and it
names itself, which the checker accepts (probe 2, and the recursive-interface
finding above). Concrete classes carry typed props, checked at construction.
A backend narrows with `is()` — `ui.Text`, `ui.Button`, and the platform's
own classes. Because a backend is paired with a platform library, it knows
the union of the core classes and its platform's classes; that is the
dispatch table.

Two alternatives were weighed and are rejected for the core:

- **One universal node class with a `kind` string and an untyped prop
  map.** This is what the spike used, and it is the fastest to build,
  but it is exactly the stringly, unchecked surface Emo's strictness
  rejects; the style-key validation problem is already flagged in
  `emo-ui-check.md`.
- **One node class per platform, with no portable core.** Then no
  component is portable and C4 fails outright.

The recommended shape keeps the spike's proven spine (interface +
concrete classes) and uses the cross-module types that now exist to put
the spine in a library module.

### Layer 1 — composition

The tree is nested calls. For iteration, a component takes a block and
calls it per element; the block **returns** the node for that element,
and the component collects the returns:

```emo
def each_from(xs Array[String], i Int64, into Array[Node],
              f Block) Array[Node] {
  if i == xs.length() { return into }
  const head = f(xs[i])
  return each_from(xs, i + 1, into.append(head), f)
}

def each_users(xs Array[String], f Block) Array[Node] {
  return each_from(xs, 0, [], f)
}

const rows = each_users(users) -> (u String) { return card(u) }
```

The accumulator is load-bearing. **`Array.append` appends one element,
not an array** (`src/emo_eval/emo_eval.ml:2055`), so the tempting
`[head].append(each_from(xs, i + 1, f))` builds `[n0, [n1, [n2, []]]]`
— nested — and still type-checks at `Array[Node]`, because the element
arrives through a `Block` and `Block` is `Unknown`. Nothing reports it,
and the wrong length looks like a plausible one. `spike/emo-ui-spelling`
measures the idiom, shows it on a real screen, and shows that the
hand-written `List` → `Array` conversion has the same quadratic shape.

This works (probe 3), but it exposes the finding at the top of this
note. **Emo has no implicit child collection, and a `Block` parameter
is `Unknown`.** Probe 1 shows both halves:

- A block that returns an array delivers the children
  (`card() -> { return [text("a"), text("b")] }` — the component receives
  the array).
- A block that is a sequence of child calls delivers `void`
  (`card() -> { text("a"); text("b") }` — the component receives nothing;
  the child values are discarded expression statements).

So the README's illustrative tree cannot work as written. There are only
four ways to make a block-bodied tree real, and three are wrong:

1. **Children are an explicit `Array[Node]` argument.** Checked, ordered,
   and needs nothing new. This is what `docs/visualization.md` chose for
   plot (decision 14, "array-only declarative tree, no trailing-block
   spelling"). It is the recommendation here too.
2. **The block `return`s the children** (`{ return [a, b] }`). Works and
   composes with trailing-block syntax, but adds a `return` to every
   leaf and changes the spelling between one child and many.
3. **A builder the block appends into** (`card(user) -> { children.push(a) }`).
   Works, but puts mutation and an ambient collector into the tree —
   implicit state, against the design philosophy. This is still rejected:
   the objection is to a collector the block reaches without being told
   about it, and the language's own `ArrayBuilder` does not supply one —
   a builder is a value passed in and named at the call site, so this
   option would only become acceptable by being written as option 1 with
   a builder in place of the array.
4. **An implicit "last expression is the value" rule for blocks.** This
   is a template language mechanism and contradicts the explicit-`return`
   rule (`docs/intro/syntax.md`). Reject.

The design therefore says: **the child list is an explicit
`Array[Node]`; trailing blocks are for callbacks and iteration, and
where a block produces a value it returns it.** The README's EmoUI
example has been revised to this spelling (T48.13). This is the one
place where the requirement's "declarative syntax" is really an API
convention rather than syntax, and the convention must be spelled out.

The related language gap: `Block` being `Unknown` means a block argument
is not checked. A **checked function type** would let a component declare
the shape its callback must have (`def each(xs Array[T], f (T) Node)`)
and let a tree block be verified against it. Emo has `Block` as the only
spelling today, and `Block` is deliberately `Unknown`. Adding a checked
block/function type is a language change of real size (syntax,
unification, every backend's closure representation); it is worth
weighing because it is the difference between a checked and an unchecked
component API, but it is not a gate for a first package.

The full argument behind this section — the three ways a discarded block
value could be given a destination, the prior-art survey, the three
shapes a template language can take, and the one question it leaves open
(a tree literal form in Emo's own grammar, versus an external translator
to `.emo`) — is in [`emo-ui-composition.md`](emo-ui-composition.md).

### Layer 2 — component libraries

The requirement explicitly wants per-platform component libraries. The
design gives that a precise boundary:

- **`ui` — the portable core.** The node spine, the portable primitives
  (column, row, text, button, text input, image, spacer, scroll), the
  style vocabulary, the app loop, and the backend interface. Pure Emo,
  every hosted target.
- **`ui-<platform>` — one package per platform.** A backend plus the
  platform's component library. Each declares its `targets` and carries
  its native code where it has any.
- **Convergent names.** Equivalent components share a name across
  platform libraries (`text`, `button`, `row`, `column`, …), so two
  platform apps read the same and a component written against the core
  compiles on all of them. A platform library may add names the others
  lack — that is C3.

The portability rule (C4) falls out: a component built only from core
primitives is portable; a component built from `ui-macos.table` is not.
The framework should make that boundary visible rather than paper over
it — the platform package's name at the call site is the signal.

### Layer 3 — layout

The spike computed layout in Emo, so both toolkits placed identical
pixels. That was the right choice for a two-backend demo and the wrong
choice for a real framework, because computing layout in Emo throws away
everything the platform's layout engine gives you: the browser's reflow,
Dynamic Type and accessibility, GTK's size negotiation, and — on every
platform — text measurement, which Emo cannot do without a font engine
(`docs/visualization.md`, gap 5).

The design is therefore a **portable layout vocabulary mapped to each
platform's native layout**, not a portable layout engine:

- Containers: `row`, `column`.
- Layout properties: `padding`, `gap`, `align` (start/center/end/stretch),
  `grow`, an optional fixed `width`/`height`.
- Everything is a value on the node's `Style`.

The mapping is direct: CSS flexbox on the Web, `GtkBox`/`GtkGrid` on
GTK, `NSStackView`/Auto Layout on AppKit, and an Emo box model on the
TUI grid (where the cell is the unit). The set is deliberately small:
the intersection that all four can honor, so a portable component looks
right everywhere. A platform library may add its own layout props (CSS
`grid`, a GTK size group) as platform style, not core style.

The TUI is the exception that proves the rule: it has no native layout
engine, so the core ships a small Emo box model for the terminal (and
for anything else that wants explicit positions, e.g. a future canvas).
That engine is the spike's, kept for the backends that need it — not
imposed on the ones that do not.

**Overlay, split and the viewport landed in step 101.** The two axes gain
three nodes: `overlay` stacks its children in one frame in draw order,
`split` divides one axis at a ratio with a divider a pointer drag resizes,
and `scrolled` gives a `Scroll` a model-owned offset so it is a real
viewport, its content placed at the offset and clipped to the frame. They
are values, the diff continues them by class, and what still waits is an
element placed at explicit coordinates (the overlay shares its parent's
frame).

**The widget vocabulary landed in step 102.** The controls a screen is made
of are composable functions in the core's `widgets` module — `checkbox`,
`tabs`, `slider`, `separator`, `dropdown`, `menu`, `tooltip`, `table` and
`dialog` — each a pure `(state) -> Node` built from the elements above, so
no backend learned a new node and every control runs on every backend at
once. The state is the model's and the events are the registry tags `view`
already takes, so no sink or payload is added. What it does not close: a
native control's platform fidelity, a recycling virtualized table, a radio
group and a progress indicator, keyboard operation for a drop-down's menu,
and an element at explicit coordinates.

### Layer 4 — style

Style is a typed value with a factory and `with_*` copy methods, exactly
the shape `docs/visualization.md` settled for plot (decisions 2 and 20),
because Emo has no default parameters (verified: `hello("a")` for
`def hello(name String, count Int64)` is E4009; probe 4). The core
`Style` carries the portable layout vocabulary; platform-specific style
is a platform class:

```emo
class Style {
  def init(padding Float64, gap Float64, align Align, grow Bool,
           width (R, Float64), height (R, Float64)) { ... }
  def with_padding(p Float64) Style { ... }
  def with_gap(g Float64) Style { ... }
  def with_align(a Align) Style { ... }
  // …
}

def style() Style { return Style.new(padding: 0.0, gap: 0.0, align: Align.start, ...) }

text("Hello", style().with_padding(12.0))
```

`(R, Float64)` carries "unset or a value" — the README's own idiom for
an optional scalar (the `R` enum in a tuple) — so "auto" is explicit
rather than a magic sentinel. The spike's `Map[String, Float64]` cascade
is gone: it was stringly, and it accepted any key silently. If a
cascading theme is wanted later, it is a `Theme` value passed down, not
a hidden merge.

**The look landed in step 100.** Colour, fill, type and border are a
`Look` value on the style, reached by `with_color`, `with_fill`,
`with_font`, `with_size`, `with_weight`, `with_border` and
`with_border_color`. A colour is the packed RGBA word `scene.Color`
already answers, in `(R, Int64)` so "unset" stays explicit; type is a
family, an optional size and a `regular`/`bold` weight; the border is a
width and a colour. Every backend paints what its platform honors — the
Web backends emit CSS, the terminal truecolor SGR, AppKit and GTK their
toolkit's own — and a leaf whose style sets nothing writes the bytes it
wrote before this step. `ui.text_width` measures a run at `0.6 × size`
per byte, an estimate stated as one, so a `size`d label widens its box;
the platform's exact metrics are a `Meter` the backend would supply, the
named follow-up. What the look deliberately does not add: a cascade (a
`Theme` is a value the application threads) or font files (the family is
one the toolkit resolves); the paint facts that did land — `radius`,
`opacity`, `visible`, `float` — are step 106, and the theme is step 106's
merged value.

**The rich style landed in step 108.** `Style` grows the per-edge
`Insets` (which replace the uniform padding where set — the two never
mix), the four size bounds (`min`/`max` width and height, the pair
refusing to cross at the copy), the aspect ratio (which derives the axis
the style leaves unfixed and refuses `r <= 0`), the container's overflow
clip, and the run's seat (`TextAlign`, its own enum because a run cannot
stretch). `Look` grows the gradient ground (a two-stop linear ramp along
one axis, which replaces the flat fill where set), the italic face, and
the shadow (colour, blur, offset, the negative radius refused). The
mechanism is step 100's: a factory, `with_*` copies, "unset is explicit",
and every backend paints what it honors — the Web backend maps all of
the new fields, the native box models measure the layout facts, and no
node is new. No z-order: a child paints where it stands in the array,
and one that must cross a later subtree is an `overlay` and a `float`.

### Layer 5 — state and the app loop

The README commits to Elm (a UI process, a model, `update`, `view`) with
explicit reactivity primitives. The design takes that literally:

```emo
enum Msg { increment, decrement }

class Model {
  def init(count Int64) { self.count = count }
}

def update(msg Msg, model Model) Model {
  case msg {
    Msg.increment then { return Model.new(count: model.count + 1) }
    Msg.decrement then { return Model.new(count: model.count - 1) }
  }
}

def view(reg ui.Registry, model Model) Node {
  return column(
    text("clicked ${model.count} time(s)"),
    button("+", reg.on(Msg.increment)),
    button("-", reg.on(Msg.decrement))
  )
}
```

The event identity is the FFI seam. A node carries an `Int64` tag, never
a closure (closures cannot cross the FFI, E4200). Building the tree
registers the typed message in an Emo-side table and stamps the node
with its index, so `update` stays typed (`Msg`) while the backend only
ever sees an integer:

```emo
reg.on(msg Msg) Int64              // registers msg, returns its tag
reg.dispatch(tag Int64) Msg        // the driver's lookup
reg.on_text(name String, make Block) Int64  // a field's factory, one stable tag
reg.message_for(tag Int64, text String) Block // the message a delivery becomes
```

The table is an object the loop owns and hands to `view`, not a
module-level binding: a module-level `const` re-runs its initializer on
every read on the compiled targets, and a module-level `var` is
`ocaml`-only, so a table declared there would be a fresh, empty one per
read (`CHECK.md`, module-level bindings). Owning it in the loop is also
the truer shape — the table belongs to one running loop, so two loops in
one process keep two tables. **Landed as `ui.Registry` (T48.2).** The
tags are taken in statements before the tree is built, never inside the
argument list the tree is made of: `on` is a side effect, and operands
are evaluated in the target's order — `ocaml`'s is the reverse of every
other target's — so a tag handed out from an argument position is a
different tag per target (`CHECK.md`, operand evaluation order).

This preserves the README's promise that events are messages, keeps the
typed update, and respects the callback tier. Local mutable state that
is not part of the model uses the language's own primitives — `Box` for
one cell, `List`/`Map` for collections — read during `view`; the
README's "reactivity primitives live in the standard library" is
satisfied by these, and the "compiler optimizes to targeted refreshes"
promise is a later pass over exactly those reads, not a hidden graph.

**The payload decision (landed 2026-11-28, `feat/emo-ui`).** An event is
`deliver(tag, text, key)`: one method, and the payloads ride as the
method's own marshaled parameters — a single-method interface is the
only shape the C→Emo callback contract names (`CHECK.md`), and `String`
and `Int64` are in its marshaling tier. A click is `("", 0)`; a field's
typed text rides as the text; a key lands on the focused field's tag as
the key — an `Int64` of the core's vocabulary, which a String can never
carry honestly, so the payload row grew a column when the keys landed
(the key decision, same day). The message that carries the value is the
application's own class, built by a *factory* the registry stores under
a name: `on_input("draft", -> (t String, k Int64) { … })` hands out one
stable tag for everything the field delivers — typing arrives
`(text, 0)`, a key the backend did not consume arrives
`("", the key)`, and the factory tells one from the other by the key
being zero. A message built from the field's contents would be a
distinct tag per render, the table's old limit, and the name-keyed dedup
(mirroring `keyed`'s, not comparing `Block`s, which have no equality
worth trusting) is what retires it. Two facts of the language shaped the
rest, both found by probe: `is()` raises on an enum member, so a loop
that takes one field's typed text takes *every* message as a class
instance — a click's message is a field-less class, which still
dedups to one tag because equality on instances is structural; and the
raw loop's delivery refuses a payload of either kind outright, because
its message is the tag itself and a payload has no integer to be. The
backend that owns an editable widget keeps the person's keystrokes
across renders: a kept field's text is written back only where it
differs from the model's value, so the model answers the delivery and
nothing else moves. What the toolkit consumes, the application never
sees: editing keys stay native, and the backend forwards only what it
does not consume — Enter on every backend that owns a field, Escape on
GTK and the DOM. **Focus stays toolkit-internal, decided:** routing keys
needs the focused widget and the toolkit already knows it; a core focus
model needs a Bool or an identity payload — another seam growth — so
focus events and application steering are the next input-model round.
The corpus carries the whole shape: its messages are four classes, its
field is `on_input("draft", …)` reading the key, and one typed step and
one pressed Enter run byte-identical on every backend that can press
them.

A second loop shape skips the table: `run_raw` hands the backend's tag
to `update` as the message itself. The table earns its place when
messages are a small, stable set of values to look up; an application
whose messages are already integers — a text editor's keys, one per
byte and one per editing op — has nothing to turn, and a hundred-entry
table deduplicated linearly on every render is the metal's arena gone.
The view still receives a `Registry`, so both shapes keep one
application signature. **Landed as `ui.run_raw` (emo-desktop A33.1).**

The facts that bound this layer are honest caveats, not design choices:

- **Two event loops.** On AppKit/GTK, `ui_run()` blocks in the toolkit's
  loop and events re-enter through the callback contract. Emo's own
  cooperative scheduler (processes, mailboxes) does not own that thread.
  A UI process with a mailbox and a toolkit loop need an integration
  story (the toolkit loop pumping the scheduler, or events delivered as
  messages into a process). The synchronous Elm loop the spike used
  sidesteps it and is the right v1: processes and supervision arrive
  after the loop is proven. **A clock landed in step 99** and closes the
  effect half without closing this one: `run_subs` hands the model's
  subscriptions to a backend's `Clock`, the toolkit's own timer source
  delivers their tags through the same sink a click uses, and
  `ManualClock` steps a corpus without wall time. The clock is the
  backend's, not the scheduler's, for exactly the reason above — a
  delivery from another thread would need the sink marshaled across
  threads.
- **Backend consistency.** The `c` target's `raise` ended the process
  rather than the offending process, and `send` shared rather than
  snapshotted — both closed 2026-10-15 (`CHECK.md`, step 50). A GUI was
  the consumer that made both visible; a UI that raises while holding
  the toolkit must not take the window down silently, and now it does
  not. The `typescript` target shared on `send` the same way — the gap
  on the Web path — and closed 2026-10-17, when `send` began to
  deep-copy its message (`CHECK.md`, cross-target invariants).
- **The loop's shape on the hosted targets.** *Closed.* The loop is
  landed (`projects/emo-ui/`, T48.2) and runs on the interpreter; the
  shape above — the application's `update` and `view` passed in as
  `Block` values — compiles on every hosted target. `wasm` refused the
  two-argument dynamic call `update` needs until T48.6, when its
  closures grew any arity (`closure_type`); `c` refused the bare def
  name itself (`Global`) until T48.8, when a def used as a value became
  a capture-less closure over a per-def dynamic thunk. A `Block` value
  is first-class however many parameters it takes, and every corpus and
  golden runs on all five targets (`CHECK.md`, the Elm loop's shape).
  The same loop with those two functions behind a `Handler` interface —
  ordinary interface dispatch, no `Block`-valued function, the
  application still narrowing its model with `is()` as a backend
  narrows a node — remains as the alternative the decision did not take
  (`projects/emo-ui/probe/`). The choice between the two was settled in
  favour of growing the target: def-as-value was a backend gap, not new
  syntax, and it keeps the landed `ui.run` spelling.
- **Long-running memory.** *Retired.* The `c` target did not reclaim
  the value families a render allocated, and a UI re-renders per event,
  so this was the caveat that bounded the platform rather than the
  design: `spike/arena-scope` measured ~1 MB and ~820 objects per
  render at 400 nodes, both unbounded. A region did not fix it — it
  reclaims the bytes and none of the objects, and strands those
  refcounts. Step 49 landed (2026-10-17): a render drops everything it
  builds and the working set stays flat, so the native backends'
  demo-scale note is retired (`CHECK.md`).

### Layer 6 — the backend seam

The backend is an Emo-level contract, not a C ABI. The nine-verb `ui_*`
contract was the spike's macOS+GTK implementation; the general seam has
to also admit a pure-Emo terminal writer and a browser DOM:

```emo
interface Backend {
  def mount(root Node, events Events) Void
  def patch(old Node, new Node) Void
  def run() Void
}
```

`mount` hands the backend the first tree and the sink it delivers events
into — a single-method `Events` interface, `deliver(tag, text, key)`,
which is the whole of what a backend knows about the application: a
tag, and the payloads when the event is a field's (a click is `("", 0)`,
typing rides as the text, a key as the key). A single-method interface
is the callback type the C→Emo contract already names (`CHECK.md`), so a
native shim reaches the sink through the same trampoline as any other
callback, and the payloads cross as the method's own marshaled
parameters. Landed as `ui.Backend`/`ui.Events` (T48.2); the text
parameter is the payload decision of 2026-11-28 and the key parameter
the key decision of the same day (Layer 5).

Each platform implements it:

- **macOS (landed, T48.8):** an Emo class whose methods call `foreign
  def` shims, and an AppKit shim on the other side of the C ABI. The ten
  verbs are `window_make`, `label_make`, `button_make`, `set_text`,
  `place`, `remove`, `connect`, `root`, `run` and `autotest_arm`; the Emo
  side measures the tree in points (`box.emo`), walks it, and maps nodes
  to native handles.
  `projects/emo-ui/macos/` is the package, and `corpus/` its entry into
  the convergence corpus (T48.12) — the shared application on one
  screen, driven by a comma-separated step script the shim runs under
  `EMO_GUI_AUTOTEST` before terminating, so its bytes are checked
  without a keyboard or a screenshot: a bare tag is a click,
  `tag=text` types into the field carrying the tag. An editable field
  is an `NSTextField` whose delegate delivers what was typed with the
  field's tag; a programmatic write fires no `controlTextDidChange`, so
  the write can never read as typing, and `set_text` writes a kept
  field back only where the model's value differs.
- **GTK 4 (landed, T48.9):** the same ten-verb `ui_*` contract and the
  same point box model as the macOS backend, on the other side of the C
  ABI. `projects/emo-ui/gtk/` is the package and `corpus/` its entry
  into the convergence corpus — the same shared application, script and
  pinned bytes as macOS.
  GTK is already C, so the shim is thinner: the signal handler and the
  self-driving script are what Emo cannot name, and `place` applies the
  frame unchanged because GtkFixed's origin is the top left. The
  manifest's `pkg_config = ["gtk4"]` is the whole packaging story; the
  gate builds natively where GTK 4 answers and otherwise compiles the
  same generated C in a container (GTK 4 plus Xvfb), so the backend is
  checkable from a macOS host.
- **TUI (landed, T48.4):** a pure-Emo class that lays the tree out on a
  cell grid and writes ANSI; `run()` pulls a scripted input's steps and
  hands them to the loop's sink — a step is a tag and the text it
  carries, so a scripted field takes typed text the way a native one
  does. `projects/emo-ui/tui/` is the package,
  `tui/golden/` the scripted-input golden, and `corpus/` its entry into
  the convergence corpus: `screen` returns the grid as data, `paint`
  writes the bytes, and the same screen is byte-identical on the
  interpreter, `ocaml`, `typescript` and `beam`.
- **Debug (landed, T48.3):** the headless one, and the seam's reference
  implementation. It renders every tree the loop hands it into a log
  instead of printing — so a caller decides when text reaches stdout and
  a golden is never disturbed by a backend that happens to be attached —
  and `run()` drives nothing, because headless means no input source: an
  event is stepped by hand through `deliver` for a click and
  `deliver_text` for a field's typed text, on the sink `mount` was
  given. `projects/emo-ui/golden/` is what it is for: one screen through
  the core as a consumer reaches it, out as text, byte-identical on the
  interpreter and all five hosted targets (the loop's `wasm` half closed
  in T48.6 and its `c` half in T48.8). The form's
  narrowness is forced by
  the targets rather than chosen: it interpolates only `String`, `Int64`,
  `Bool` and `Float64`, because an enum or a tuple does not print the
  same bytes on every target (`CHECK.md`, the enum display form), and its
  golden takes the event tags in statements before building the tree,
  because operand evaluation order is the target's (`CHECK.md`).
- **SSR (landed, T48.6):** `projects/emo-ui/ssr/` renders the tree to
  HTML and an interned stylesheet, byte-identical on all five targets.
  `mount` prints a whole document and `patch` prints the fragment a
  browser swaps in; `run()` returns, because a server has no input
  source, and `deliver` is the request that steps one event —
  `deliver_text` for a field's posted value, which rides the body under
  the name `emo-<tag>`. A field with an event renders editable (no
  `readonly`); one without stays display-only. Forms
  and links are the interaction model, and the three nodes only a
  server round trip can honor (`form`, `link`, `field`) live in this
  package rather than in the core. `corpus/` is its entry into the
  convergence corpus.
- **DOM (landed, T48.11):** `projects/emo-ui/browser/` is the package
  `emo/ui_browser`, an Emo class over the runtime's `dom_*` calls, which
  landed with the browser path (T48.10). The browser's own layout
  engine does the layout, so the package carries a style mapping
  (`css.emo`) rather than a point box model; `run()` hands control to
  the browser and returns. An editable field's `input` events deliver
  the element's own value with its tag (the tag rides the `name`
  `emo-<tag>`, the markup contract `ui_ssr` emits), and a kept field's
  value is written back only where it differs — the browser fires no
  `input` event for a programmatic write, so the write can never read
  as typing. `corpus/` is the convergence consumer, and `page.mjs` is
  the stub page its gate steps the script in.

All of them now run the same application. `projects/emo-ui/corpus/` is
the package `emo/ui_corpus` (T48.12): a counter as its state, a field
that takes typed text and a submit button as its form, a scrolled list,
and the tags `view` registers — one module, with no platform name in
it. Its messages are classes rather than an enum, because a loop that
takes one field's typed text takes every message as a class instance
(Layer 5); the typed step runs on every entry, so the same line —
`submit 1 draft hi` — is pinned byte for byte wherever bytes can be
compared. Each backend's
`corpus/` is the thin entry: `require` the shared package, build that
backend, hand `ui_corpus.view` and `ui_corpus.update` to `ui.run`. The
debug, SSR and TUI entries are checked by `corpus/check.sh` on every
hosted target their manifests declare; the macOS, GTK 4 and browser
entries are checked by their packages' gates, under the same
self-driving script and against the same pinned bytes.

`patch` was the growth edge. The spike did a full rebuild per event
(`clear` plus re-place), which is fine for a terminal and a static HTML
render but wrong for a retained toolkit (it loses focus, selection, and
scroll position) and wasteful for the DOM. **Reconciliation landed
2026-11-24.** `ui.diff` matches the tree a backend last saw against the
next one, once for every backend: identity is position and kind — a child
continues the unkeyed child at its position among its unkeyed siblings —
and `ui.keyed` overrides position for a child that moves, arrives or
leaves. AppKit, GTK and the DOM keep what it keeps, a continued node's
widget or element staying where it is; the terminal and the framebuffer
still repaint whole, which is right for a surface with nothing to keep.
The rule is the package reference's to state
(`projects/emo-ui/docs/ui.md`), and the compiler's "statically decidable
targeted refresh" remains the long-term form of it.

## Evaluating the requirement

**C1 — one composition syntax: holds, and costs nothing.** The tree is
nested calls with explicit parentheses, named arguments for props, and
an attached block for callbacks and iteration. That is existing Emo
(`docs/intro/syntax.md`); the README's "calls with explicit parentheses,
single-form blocks, named arguments" is the whole syntax. No construct
is earned here, and none should be added.

**C2 — one tree value type: holds, and is now unblocked.** Cross-module
types plus the workable recursive node give one `ui.Node` that every
component returns and every backend consumes. This is the piece the
2026-10-10 and 2026-10-14 decisions existed to unlock; the probe
confirms the self-referential class now checks.

**C3 — per-platform component libraries: holds by design.** The core is
the portable set; each platform package adds native widgets. Nothing
forces the sets to match, which is what the requirement asks for.

**C4 — portability by construction: holds with a visible boundary.** A
component built from core primitives is portable; one built from a
platform's extras is not, and the platform name at the call site says
so. This is the honest reading of "the same syntax": the syntax is the
same, the available nouns are not, and pretending otherwise would be the
implicit magic the design rejects.

**C5 — the platform difference is confined to the backend: holds only if
layout and events are backends too.** The spike confined *painting* to
the backend while computing layout in the shared layer. The design here
moves layout into the backends (via the portable vocabulary) and events
into a tag contract, so the shared layer is genuinely platform-free.
This is a change from the spike, and the reason is that the spike's
shared layout could not scale to the Web or honor native metrics.

**What the requirement understates.** "Same syntax, different component
libraries" is necessary but not sufficient. Two programs that share a
syntax can still diverge completely in *behavior*: a Web form posts, a
macOS button fires a callback, a TUI reads a key. The design's job is
the **semantic contract** the four backends implement — the portable
layout vocabulary, the component-name convergence, the event-tag
protocol, the update loop. The syntax is the least of it.

**Where it can fail.** The failure mode is not "the syntax does not
work"; it is a platform package that quietly implements a core component
with different semantics (a `row` that wraps on the Web and does not on
AppKit), or a component library that grows a platform-specific verb that
users then build on, fragmenting the portable set. The defenses are the
convergent-name rule, a conformance corpus (the same app on every
backend), and keeping platform extras visibly namespaced.

## A worked shape

The architecture's practical result is one shared application module and
a thin per-platform entry module, which is exactly the spike's split
generalized:

```emo
// app.emo — portable: components, update, view. No platform name.
def view(reg ui.Registry, model Model) ui.Node { ... }

// main_macos.emo
require "ui_macos"
ui.run(app.view, app.update, Model.new(0), ui_macos.backend())

// main_web.emo
require "ui_web"
ui.run(app.view, app.update, Model.new(0), ui_web.backend())

// main_tui.emo
require "ui_tui"
ui.run(app.view, app.update, Model.new(0), ui_tui.backend())
```

A bare def is a value — locally and module-qualified (probe 5) — so
`app.view` and `app.update` can be passed directly. They land in `Block`
parameters, which are `Unknown`, so the entry's wiring is the same
unchecked-callback boundary as Layer 1. `view` takes the loop's
`Registry` first because the table is the loop's (Layer 5). This is the
shape `ui.run` landed with (T48.2); it compiles on every hosted target
since `wasm` closed it in T48.6 and `c` in T48.8, which Layer 5 records.

`app.emo` is the same file for all three; only the entry module differs,
and it is a handful of lines. A platform-specific app that wants
`ui_macos.table` writes it in its entry or in a macOS-only component
module; the portable components never mention it. This is the direct
answer to the requirement: **same composition, per-platform libraries,
the delta isolated to a small entry module and a package dependency.**

## Packaging: standard library or third-party

Both were on the table. The recommendation is **third-party, its own
repository** (`github.com/emo-lang/emo-ui`, the link already in the
README), with the portable core as an ordinary Emo package.

**Revised 2026-10-15:** its own *repository* became its own *project
directory* — `projects/emo-ui/` in this repository, named after the
repository it can still be split out into (`CHECK.md`). The
standard-library half of the question is untouched: the portable core
stays an ordinary package, not a stdlib one. What the in-tree move
does cost is the decoupling the separate repository would have bought —
UI releases now ride the compiler's repository and CI — accepted for
now in exchange for not maintaining a second repository in step.

Reasons for third-party:

- **The standard library ships inside the compiler as embedded data**
  (step 24, `CHECK.md`); a UI framework with per-platform native shims
  would bloat that binary and couple UI releases to compiler releases.
- **The native backends need manifest features the stdlib convention
  does not use** (frameworks, `pkg-config`), and a third-party package
  can grow those without changing the compiler's bundled registry.
- **The stdlib is the portable, byte-identical tier.** `plot` earns its
  place there because it is pure Emo on all five targets. EmoUI's
  backend packages are target-specific and native; only the core is
  stdlib-shaped.
- The README already positions EmoUI as a separate project, which is
  itself a decided statement.

The counter-argument — that a stdlib `ui` core would be discovered by
every user and get the UI-driven compiler work the language already paid
for — is real, and the resolution is a **possible later split**: the
portable core (`ui`) and the pure-Emo backends (TUI, SSR) could move
into the stdlib once they are stable, leaving the native/DOM backends
third-party. That is a decision to revisit after v1, not now.

## Language and compiler asks

Made explicit so they are decided deliberately rather than discovered
mid-implementation:

1. **A checked block/function type (optional).** `Block` is `Unknown`, so
   the component API's callbacks and tree blocks are unchecked. A typed
   block would let `each(xs, f: (T) Node)` be verified. Convenience, not
   a gate; the array-child form keeps the tree checked without it.
2. **No implicit child collection — by design.** Do not add a construct
   that collects a block's expression statements. That is a template
   language, and the array argument already expresses the tree
   explicitly.
3. **Package native-input extension (landed, T48.7).** `.c`/`.h` plus
   bare `-l` could not express AppKit (`.m`, frameworks) or GTK
   (`pkg-config`); the manifest now carries `pkg_config` and
   `frameworks` for exactly those, and `.m` joins the collected set —
   **settled 2026-10-14 to this route, not the app-level build-script
   route** (`CHECK.md`).
4. **Memory reclamation on the `c` target — settled 2026-10-14 to
   refcounting the value families; landed 2026-10-17 (step 49).** The
   region route was tested and ruled out (`spike/arena-scope`,
   `CHECK.md`); the demo-scale note the native backends shipped with is
   retired — a render-shaped loop holds the working set flat, pinned by
   the T49.4 gate.
5. **`raise` and `send` on the `c` target — settled 2026-10-15 to the
   promise already made** (`CHECK.md`, step 50). A UI must not die
   wholesale on one bad event, and event payloads crossing processes must
   not be silently shared — both are what `docs/intro/concurrency.md`
   and `docs/intro/syntax.md` already say. The `c` target was the one
   implementation that diverged; a child's `raise` now ends only that
   child and `send` snapshots. The `typescript` target shared on `send`
   the same way — the Web path's gap — and closed 2026-10-17
   (`CHECK.md`, cross-target invariants).
6. **A browser path for the Web (T1) — settled 2026-10-15 to the split
   route:** a browser-safe subset of the TypeScript runtime, a `dom_*`
   family, and a bundling step, rather than new wasm host imports
   (`CHECK.md`). **Landed 2026-10-18 (T48.10):** the split is a
   host-free core plus Node and page hosts, the `dom_*` family is
   thirteen calls over Int64 handles, and the bundling step is a build
   target — `emo build --target browser`. Not needed for SSR (T0).
   **2026-12-26:** the `browser` target and its `ui_browser` backend
   were removed; browser interaction is to go through Wasm.
7. **Terminal input.** Raw mode and key events for the TUI (a small
   termios binding, or a terminal runtime implementation). **Settled
   2026-10-15: a standard-library package, shipped the `sqlite3` way**
   (`CHECK.md`) — package-carried `.c`/`.h` sources reached through
   `foreign def`, gated by the manifest's `targets`, embedded with the
   rest of the stdlib. Raw mode is a capability any TUI program needs,
   so it belongs beside `os` and `file` rather than inside the UI
   framework that happens to be its first consumer. **Landed
   2026-10-18** as the `term` package (`docs/stdlib/term.md`).
8. **No new syntax.** The tree is already expressible; if it is not, the
   gap is a type or a library function, not a construct.

## Risks

- **Semantic drift across backends.** The syntax converging does not
  make a `row` mean the same thing everywhere. Mitigation: a small,
  declarative layout vocabulary, a convergent-name rule, and a
  conformance corpus (one app, every backend) — **landed as the
  `debug` backend and `projects/emo-ui/golden/` (T48.3)**, which hold
  one screen to identical bytes on every target that can run it, and
  which found the first divergences before a second backend existed:
  operand evaluation order and the enum display form are not the same
  bytes on two of the targets today (`CHECK.md`). The **terminal
  backend and its scripted golden (T48.4)** extend it — one screen
  through a real box model, byte-identical on four of the five hosted
  targets — and forced the two `beam` lowering defects it fixed
  (`CHECK.md`). The **server-rendered backend (T48.6)** extends it once
  more: a whole tree's HTML and stylesheet are byte-identical on all
  five targets, and closing that required the `wasm` closures' arity.
  The **convergence corpus (T48.12)** is the mitigation in its final
  form: one portable application (`projects/emo-ui/corpus/`, the package
  `emo/ui_corpus`) with a counter, a form, a list and events, consumed
  unchanged by the debug, SSR, TUI, macOS, GTK 4 and browser entries.
  It found a `wasm` codegen defect the golden never reached — a
  `ref.func` to a program def was absent from the declarative element
  segment — and is now pinned entry by entry.
- **Text.** Portable automatic layout needs text metrics; the design
  avoids needing them by delegating layout to the platform (and the TUI
  counts cells). A future canvas or a pixel-identical mode reintroduces
  the font-metrics problem `docs/visualization.md` declined.
- **Native packaging.** The manifest fields landed (T48.7), so
  macOS/GTK apps need no build scripts; the requirement's "just
  download and use" no longer has that friction. The remaining risk is
  the machinery's portability (pkg-config must be present), not the
  design.
- **Two event loops** (Emo scheduler vs. toolkit/browser), as above.
- **Scope.** A UI framework is unbounded. The tier table is the defense:
  portable core + TUI + SSR first, native toolkits next, DOM last; no
  layout parity guarantee, no animation, no accessibility story in v1
  beyond what the native widgets give.
- **No generic functions and no default parameters.** Node arrays are `Array[Node]`
  (fine — the interface is the element type), but style factories carry
  `N` copy methods, exactly as `plot` accepted. Bounded boilerplate.
- **Long-running memory on the `c` target.** Retired: step 49 landed
  (2026-10-17) and the per-event tree reclaims in full —
  `spike/arena-scope` measured what it used to leak. The quadratic
  `Array` build was the same finding's second edge; `ArrayBuilder`
  answers it (T49.3), and the portable core takes it up — a child list
  is grown with `push` rather than rebuilt per child (T48.1).

## Prior art, and what to borrow

Mechanisms may be borrowed; no single language's look may be copied.

- **Elm** — the model/update/view architecture, effects as messages.
  Take the loop; do not take a new `Msg`-heavy vocabulary beyond Emo's
  own enum and tuple idiom.
- **React / Solid** — the component-as-function, the tree value, and
  reconciliation. Take reconciliation as a backend concern; Solid's
  fine-grained signals are close to the README's explicit reactivity,
  but its implicit tracking graph is the "hidden dependency graph" the
  README rejects.
- **SwiftUI / Compose** — declarative trees and the modifier idea.
  Take the tree; reject the modifier chain (the spike deliberately used
  an unordered style value, and `docs/visualization.md` uses `with_*`
  copies — same reason).
- **GTK / AppKit** — the native widgets and layout engines EmoUI maps
  onto. They are the platform, not a model to copy.
- **Textual / Ratatui** — the terminal backend: a cell grid, a widget
  tree, key events. Borrow the grid, not the widget vocabulary.
- **htmx / server-rendered HTML** — the T0 Web: the server owns state,
  the page is a render. Borrow the model; Emo's own renderer already
  exists in `plot`'s SVG shape.
- **Iced / egui / Druid** — the retained-vs-immediate split in Rust's
  lineage. Worth reading for the reconciliation decision; not a
  stylistic source (and Rust specifically is the design's negative
  reference).

## Recommendation

The defensible direction, stated as a product:

**A third-party EmoUI project — a portable `ui` core (node model,
portable layout vocabulary, typed style, Elm loop, event tags, backend
interface) plus one package per platform. Sequence: (1) the core and the
TUI backend (pure Emo, no toolchain, it proves backend-neutrality);
(2) the SSR HTML/CSS backend (pure Emo, byte-identical goldens); (3)
macOS and GTK 4 backends over the proven `foreign def` shims, with the
packaging question settled first and the `c` target's memory question
answered — value-family reclamation landed as its own milestone
(step 49); (4) the browser DOM backend on the
TypeScript target, which needs a browser-safe runtime, a `dom_*`
capability layer, and a bundling step. Children are an explicit
`Array[Node]`; trailing blocks are for `each`/callbacks and return their
value. No new syntax.**

The requirement is achievable, but it should be judged on the semantic
contract, not the syntax — the syntax already works, and the four
backends are four different programs.

## Decisions recorded (2026-10-14)

1. **EmoUI is a project of its own**, not a standard-library package; a
   stdlib move for the portable core and the pure-Emo backends is a
   possible later split, not v1. **Revised 2026-10-15:** it is hosted in
   this repository under `projects/emo-ui/`, not in a separate
   repository created up front (`CHECK.md`, the in-tree project
   layout). The not-a-standard-library-package half stands unchanged —
   the stdlib embed walks `stdlib/registry` alone, so an in-tree
   `projects/emo-ui` never enters the compiler binary.
2. **The tree type is a multi-module `ui.Node`** (interface spine +
   concrete classes with typed props), not a single stringly-tagged
   class and not one class per platform with no core.
3. **Children are an explicit `Array[Node]`.** Trailing blocks are for
   callbacks and iteration and must `return` their value; no implicit
   child collection, and the README's illustrative tree has been
   revised to this spelling (T48.13).
4. **Layout is a portable vocabulary mapped to the platform's native
   layout**, not a shared Emo layout engine. The TUI keeps a small Emo
   box model because it has no native engine.
5. **Style is a typed value with a factory and `with_*` copies**, no
   stringly map and no default parameters.
6. **State is Elm** (model, `update`, `view`) over explicit language
   primitives (`Box`/`List`/`Map`); events are typed messages registered
   Emo-side and exposed to the backend as `Int64` tags.
7. **The backend is an Emo interface** (`mount`/`patch`/`run`); the
   nine-verb `ui_*` contract is the native implementation detail.
8. **Platform libraries share convergent names** for equivalent
   components; platform-specific components carry the platform package's
   name at the call site.
9. **Sequencing: TUI and SSR first, native toolkits next, DOM last.**
10. **No new syntax.** The one language ask worth weighing is a checked
    block/function type; it is not a gate.
11. **The probe findings are evidence** (`spike/emo-ui-probe`): a `Block`
    parameter is `Unknown`; a Void block yields `void`; recursive node
    classes and self-naming interfaces now check; iteration blocks that
    return work; a bare def (local or module-qualified) is a value that
    satisfies a `Block`; default parameters are refused (E4009).
12. **The `c` target's long-running memory is not a region problem.**
    Settled 2026-10-14 by the arena-scope spike: a region reclaims 100%
    of the arena's bytes and 0% of the identity leak, and strands those
    refcounts permanently; the fix is refcounting the value families.
    T48.8/T48.9 therefore proceeded at demo scale with the limit
    documented, and reclamation was its own milestone — **not** a
    prerequisite for the native backends (`CHECK.md`,
    `spike/arena-scope/`). **Landed 2026-10-17** (T49.1–T49.4): every
    dynamic cell reclaims, the render loop holds a flat working set,
    and the demo-scale note is retired; the T49.4 gate pins it.

Decisions 1–11 are tracked as **M15 — EmoUI (step 48)** in
[`TASKS.md`](TASKS.md), with the full step spec in
[`plan/step-48-emo-ui.md`](../plan/step-48-emo-ui.md); decision 12 is
tracked as **M16 — Value-family reclamation (step 49)**, spec in
[`plan/step-49-value-reclamation.md`](../plan/step-49-value-reclamation.md).
The decided design these decisions produce is stated in
[`README.md`](../README.md) and in the package references under
[`projects/emo-ui/docs/`](../projects/emo-ui/docs/); this note keeps the
reasoning behind them.

## Remaining open questions

**Status (2026-11-24).** 2 and 3 are open — 3 only as the
typed-callback question, its `c` half having closed in T48.8. 1 has
landed. 4 has landed in full. 5 is settled, with the reopen trigger the
composition record names.

1. **Reconciliation — landed 2026-11-24.** The retained backends keep
   what `ui.diff` keeps instead of rebuilding: identity is position and
   kind, `ui.keyed` overrides position, and the matching is pinned as
   text on every target (Layer 6; `projects/emo-ui/docs/ui.md`). What
   the question's second half named — the compiler's targeted refresh —
   did not land with it, and stays the long-term form.
2. **The two-event-loop integration** — how a UI process and a toolkit
   loop coexist, and whether events become real process messages in v1
   or later.
3. **The checked block/function type** — whether the component API
   earns it after a first package shows the friction. The loop once
   showed the friction's other face: its `Block`-valued `view`/`update`
   was what `c` alone could not compile (`wasm` closed in T48.6), so
   the alternative to a checked function type — putting the
   application's two functions behind an interface — was also the
   alternative to giving `c` def-as-value. T48.8 (2026-10-18) closed
   that face by growing the target (`CHECK.md`, the Elm loop's shape);
   the interface shape stays in `projects/emo-ui/probe/` as the
   alternative not taken.
4. **The Web T1 boundary** — route settled 2026-10-15: a browser-safe
   subset of the TypeScript runtime plus a `dom_*` family, not a
   browser-specific runtime variant (`CHECK.md`); landed 2026-10-18
   (T48.10–T48.11), with the bundling step as `emo build --target
   browser` and `emo/ui_browser` over the `dom_*` calls. Its last open
   half, the `typescript` target's share-on-send, closed 2026-10-17
   (`CHECK.md`, cross-target invariants); nothing on this one remains
   open. **2026-12-26:** the `browser` target and its `ui_browser`
   backend were removed; browser interaction is to go through Wasm.
5. **The tree spelling** — whether the array child form gets a literal
   spelling at all, and if so whether it belongs in Emo's own grammar or
   in an external translator that emits `.emo`. **Settled 2026-11-06
   (Q1): neither earns its place** — the array form is the spelling,
   the `.emoui` translator stays a prototype, and the question reopens
   only on the trigger the composition record names. The mechanisms
   that are *closed* (emission, self-rebinding, an ambient collector,
   and a template engine with its own evaluation) are recorded in
   [`emo-ui-composition.md`](emo-ui-composition.md), which holds that
   decision and the trigger.
