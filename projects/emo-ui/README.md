# EmoUI

The component-based UI framework written in Emo: one declarative tree rendering
on a terminal, a server-rendered page, a macOS/AppKit window, a GTK 4 window,
the browser DOM, and a HarmonyOS (ArkTS) page. Emo's syntax is shaped to serve
it, and the principle is **no template language — the UI is plain Emo code**,
the same philosophy as configuration.

A component tree is nested calls over an explicit `Array[ui.Node]`:

```emo
def card(user User) ui.Node {
  return ui.row([
    ui.image(user.avatar(), ui.style().with_width(32.0)),
    ui.text(user.name(), ui.style())
  ], ui.style().with_gap(8.0))
}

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

Children are an argument, never a block: a trailing block is for callbacks and
iteration, and where it produces a value it returns it. A child list that is not
known until it is walked is built with the language's `ArrayBuilder` and handed
over as `to_array()` — which is the container question the two-screen
measurement settled (`docs/emo-ui.md`, decision 3; `spike/emo-ui-spelling`).
Whether the array form later earns a literal spelling of its own is still open
(`docs/emo-ui-composition.md`).

## Status

The portable **`ui` core** (T48.1), the **Elm loop** (T48.2), the headless
**`debug` backend with its golden** (T48.3), the **terminal `ui_tui` backend
with its scripted-input golden** (T48.4), the **server-rendered `ui_ssr`
backend** (T48.6), the **native `ui_macos` backend with its self-driving
corpus** (T48.8), the **GTK 4 `ui_gtk` backend** (T48.9), the **browser
`ui_browser` backend with its DOM corpus** (T48.10, T48.11) and the
**convergence corpus** of one shared application on every backend (T48.12)
have landed — and the **framebuffer `ui_fb` backend**, the sixth runtime
family, lives in [`projects/emo-desktop`](../emo-desktop) and runs the
same convergence corpus through the Elm loop on the pixel surface, on the
five hosted targets and on the metal (emo-desktop A7–A10). The
**`ui_harmony` backend** (2026-11-29) rides the framebuffer's pixel route
onto the eighth compilation target: the `harmony` target emits one
TypeScript bundle — the shared runtime core, the program, and the
`hm_*` present-and-touch host — that a HarmonyOS ArkTS page imports and
drives, its Canvas showing the frames the walk paints and its touches
coming back as tags through the framebuffer's own hit table
([`docs/ui_harmony.md`](docs/ui_harmony.md)); the calculator runs it
(`apps/calculator/harmony/`). So
has terminal input itself (T48.5), as the
standard-library **`term` package** in `stdlib/` — line reads, raw mode,
decoded key events, and the terminal's size, in the `sqlite3` shape and
reached by an ordinary `import`.
`ui.emo` is the node spine — a `Node` interface plus the `Column`, `Row`, `Text`,
`Button`, `TextInput`, `Image`, `Spacer`, `Scroll` and `Canvas` classes with their
positional lowercase constructors — the typed `Style` with its `style()` factory
and `with_*` copies, the layout vocabulary (`Align`, and padding, gap, grow,
width and height on the style), the `Backend` interface (`mount`/`patch`/`run`),
and the loop: `App`, plus the `Registry` an event is tagged in. It is pure Emo,
with no platform and no FFI, and it declares all five hosted targets.
`marked_text` is a `Text` whose byte span a backend may paint behind the body —
the framebuffer's selection highlight, the one property a backend is allowed to
ignore, because a selection is the painter's concern and no layout depends on
it.

A **canvas** (step 96) carries a drawing instead of children: the module
`scene` is three ops over a colour with alpha — a filled `rect`, a stroked
`line` and a `text` at a pen — and `scene.paint` walks them once into a
`Painter`, which every backend supplies. `ui_ssr` emits inline `<svg>`, the
terminal paints cells, the framebuffer paints its surface, AppKit draws Core
Graphics into a bitmap, GTK draws cairo into an image surface, and the DOM
paints Canvas 2D through the `cv_*` host calls. The scene is a value because
a closure cannot cross the FFI and because a value can be diffed and pinned;
the coordinate space is the node's own frame, and the data-to-pixel mapping
stays in the application. The scene's text and SVG are byte-identical on
every hosted target; the rasterized pixels are not, so each raster backend
pins its own digest. `chart_corpus/` is the proof — one candlestick scene
built by one function, rendered through the debug and SVG painters and pinned
on all five targets. The vocabulary is deliberately three ops: a circle, a
polygon, a transform and a dash each wait for a named trigger.

The **pointer** (step 97) is the seam's second single-method sink:
`Pointer.point(tag, code, x, y, dx, dy)` and `mount`'s third parameter,
with the kind and the four modifier bits packed into one `code` — the
core's own vocabulary, in one integer because the metal's dynamic call
caps at eight arguments including the receiver. A canvas's `event` is the target, and the point is local to
that canvas's frame — AppKit, GTK and the DOM take it from the widget
under the pointer, the framebuffer scans its canvas frames, and the debug
and terminal backends step one by hand or from a script. The application
registers `reg.on_pointer(name, make)` once per canvas; the factory takes
one `PointerEvent`, because six scalars would meet the `c` target's
four-argument dynamic-call limit. Hover, drag and wheel are what a chart
needs.

**Focus** (step 98) is the application's: the model names the focused
field, `ui.focused_input(value, event, caret, style)` marks it, and the
order is the application's own list (`ui.next_focus`/`prev_focus`).
`key_tab` and `key_shift_tab` are keys a backend consumes and hands over;
a backend mirrors the decision to its toolkit (`makeFirstResponder`,
`grab_focus`, `focus()`) and applies the caret only when it changed.
Reading the toolkit's focus or the native caret back, and a scroll
viewport, are still open.

**Effects** (step 99) let a pure loop start something: a subscription is
a value — a recurring `timer`, a one-shot `once`, an animation `frame` or
a live `channel`, each carrying a registry tag and a period — and
`ui.run_subs` adds a `subs(reg, model)` function and a clock beside `run`.
After every delivery the loop hands the current set to the clock, whose
`schedule` replaces it whole, so a subscription the model stops naming
stops. The tag is the application's own message, delivered through the
same sink a click uses, so `update` does not change. The browser uses
`setInterval`/`setTimeout` and `requestAnimationFrame`, AppKit an
`NSTimer`, GTK a `g_timeout` source, and `ManualClock` steps a test or a
corpus without wall time. The `channel` kind is modeled but has no
transport yet.

A **style** is painted as well as laid out (step 100): a `Look` value
carries an ink and a fill (packed RGBA words), a font family, an optional
size, a `regular`/`bold` weight, and a border, each a `with_*` copy. The
Web backends emit CSS, the terminal truecolor SGR, AppKit and GTK set the
native control's colour and font, and `ui.text_width` measures a run at a
size so a sized label widens its box. An unstyled leaf writes the bytes it
wrote before this step, so every earlier golden is unchanged.

**Layout containers** (step 101) extend the two axes: `ui.overlay`
stacks its children in one frame in draw order, `ui.split` divides one
axis at a ratio with a divider a pointer drag resizes, and `ui.scrolled`
gives a `Scroll` a model-owned offset so it is a real viewport, its
content clipped to the frame on every backend. The layout corpus is
byte-identical on the interpreter and all five compiled targets.

The **widget vocabulary** (step 102) is a `widgets` module of composable
functions over those primitives: `checkbox`, `tabs`, `slider`,
`separator`, `dropdown`, `menu`, `tooltip`, `table` and `dialog`. None is
a new node — a checkbox is a row of a box and a label, a dialog a scrim
and a panel in an overlay — so every control runs on every backend without
a backend change, its state is the model's, and the widget corpus is
byte-identical on the interpreter and all five compiled targets.

A tree is rebuilt on every event, and `ui.diff` (2026-11-24) is how a backend
that keeps its widgets knows which old node each new one continues: it lays the
old tree against the new one and answers a `Patch` for every slot of the new
tree. Identity is position and kind — a child continues the unkeyed child that
held its position among its unkeyed siblings, when the two are of the same class
— and `ui.keyed(key, node)` overrides position for a child that reorders,
arrives or leaves. A slot whose class changed is replaced, and two children
under one key raise. `debug.diff_text` renders a diff as text, so `golden/` pins
the matching on every target the way it pins the tree. The package reference is
[`docs/ui.md`](docs/ui.md).

An application is a model, a pure `update`, a pure `view`, and a backend:

```emo
def update(msg Msg, m Model) Model { ... }

def view(reg ui.Registry, m Model) ui.Node {
  return ui.button("+", reg.on(Msg.inc), ui.style())
}

def main() {
  ui.run(view, update, Model.new(0), backend)
}
```

The tag table is the loop's own object, not the module-level `ui.on(msg)` table
`docs/emo-ui.md`'s Layer 5 sketches: a module-level `const` re-runs its
initializer on every read on the compiled targets, and a module-level `var` is
`ocaml`-only, so a table kept there would hand every read a fresh, empty one
(`CHECK.md`, module-level bindings). The table belongs to one running loop, and
`view` is handed it. The tags are taken in statements before the tree is built
rather than inside the arguments the tree is made of: `on` is a side effect, so
a statement of its own keeps the registration order visible at the call site.
Operand order is no longer a cross-target variable — the language states left
to right and every target obeys it; the defect that made the two differ, and
its fix, are in `CHECK.md` and `probe/eval_order`.

**An event carries its text and its keys (2026-11-28).** The sink is
`deliver(tag, text, key)` — one method, the payloads as the method's own
marshaled parameters, because the C→Emo callback contract names a
single-method interface and `String` and `Int64` are in its marshaling
tiers. A click is `("", 0)`; a field's typed text rides as the text and
a key the toolkit does not consume rides as the key, both on the tag
`reg.on_input(name, make)` registers: the application hands the registry
a *factory* that builds the message from the delivery, under a name of
its choosing, and the name — not the value — is what the tag dedups on,
so a field keeps one tag however often its contents change. The
messages of a loop that takes typed text are classes rather than an
enum (`is()` raises on an enum member), a field-less class still dedups
because equality on instances is structural, and the raw loop refuses a
payload because its message is the tag itself. A backend that owns the
widget keeps the keystrokes: a kept field's text is written back only
where the model's value differs, on every backend that owns one —
AppKit's `NSTextField`, GTK's `GtkEntry`, the DOM's `input`, an SSR
form's `emo-<tag>` POST, the terminal's scripted step — and forwards
what its toolkit does not consume (Enter everywhere; Escape on GTK and
the DOM) to the focused field's tag. Focus stays toolkit-internal: a
core focus model is the next input-model round.

`ui.run_raw` is the same loop without the table: the backend's tag is the
message, handed to `update` as it arrives. It exists for applications whose
messages are already integers — a text editor's keys, one per byte and one per
editing op — where a hundred-entry table deduplicated per render would cost more
than the frame paints on the metal. The view still receives a `Registry`, so
both shapes share one application signature.

The loop compiles and runs on all five hosted targets. A bare def name is the
only expression that yields the `Block` value `ui.run` takes, and `c` had no
def-as-value (`Global`); T48.8 gave it one — every def gets a dynamic thunk,
and a def named as a value becomes an empty-capture closure over it — so the
`c`-hosted backends compile the same loop as the rest. `wasm` had refused the
shape until T48.6, when its closures grew any arity: `Call_value`, `Closure`
and a `Global`'s lifted function allocate a function/struct type pair per
arity (`closure_type`), so a `Block` value is first-class however many
parameters it takes. `probe/` keeps both shapes as a minimal pair —
`def_shape/` is the landed spelling and now builds on all five targets,
`handler_shape/` is the same loop with the application's two functions behind a
`Handler` interface, and it prints what `emo run` prints on `c` and `ocaml`
(`CHECK.md`, the Elm loop's shape). The decision went to growing the target:
def-as-value was a backend gap rather than new syntax, and it kept the landed
`ui.run` spelling. On `beam` the loop built but did not run until T48.4: a bare
def became a remote fun to a non-exported function, which `erlc` accepted and
the loader left uncallable; that is fixed, and the TUI golden is what proves
it.

`debug.emo` is the headless backend (T48.3): `render(node)` turns a tree into
stable text — one node per line, two spaces per level, the node's own props then
a style summary in a fixed field order — and the `Debug` class implements
`Backend` over that text, logging every tree the loop hands it instead of
printing it, so the caller decides when text reaches stdout. Its `run()` drives
nothing, because headless means there is no input source: an event is stepped by
hand through `deliver`, on the sink `mount` was given.

`golden/` is what the text form is for: the harness the core and every later
backend are measured against. It is a package in the consumer's position —
`deps { "emo/ui" = "0.1.0" }` and an `import`, reached through a registry the
gate stages from the sources under test — and it holds one screen that carries
every primitive, both `w=`/`h=` branches, all four `Align` values, an empty
string prop and nested containers. `expected.txt` is the interpreter's own
output; `./check.sh` builds and runs that screen on every target and requires
those bytes exactly, so a backend that renders a tree differently fails here
rather than in a screenshot.

The text form is narrower than it looks, and the targets are why: it
interpolates only `String`, `Int64`, `Bool` and `Float64`, because interpolating
an enum or a tuple does not produce the same bytes on every target — `typescript`
qualifies the name and `beam` has no conversion for the kind at all — so the
style summary destructures (`align_name`, `extent`) and spells the names it
prints itself. That divergence is recorded, with a minimal pair, in `CHECK.md`
(`probe/enum_print`). The golden also takes its event tags in statements before
it builds a tree, never inside the argument list the tree is made of: `on` is a
side effect, and the statements keep the registration order visible at the call
site. Operand order itself is no longer a cross-target variable — the language
states left to right, and every target obeys it — and `probe/eval_order` pins
the rule.

`./check.sh` is the gate: the package type-checks, the loop's forty-one
assertions run, every target's build — and every refusal — is pinned there, and
the golden's bytes — the screen, then the diffs — are compared on all five
hosted targets (the `wasm` artifact under the host boundary in
`wasm-runner.mjs`, which is the compiler's own `wasm_host.mjs` reached through
the import object it exports). The diff's two refusals, a duplicate key and a
key on a node the core does not know, are pinned by their exit status and
message on the interpreter and on `c`. It ends by running `tui/check.sh`,
`ssr/check.sh`, `macos/check.sh`, `gtk/check.sh`, `browser/check.sh`,
`corpus/check.sh` and `apps/calculator/check.sh`, so the project keeps one
entry point.

`tui/` is the terminal backend (T48.4), a package of its own — `emo/ui_tui`,
pinned against `emo/ui` — because it carries a platform the core does not. The
terminal has no native layout engine, so the box model lives here: the core's
`Style` measured in character cells, a column stacking, a row lining up, and
`padding`/`gap`/`align`/`grow`/`width`/`height` placing each child.
`screen(root, w, h)` returns the grid as `Array[String]`, so the arithmetic is
testable without bytes; the frame carries a per-cell SGR grid beside the
characters, and a first paint clears and writes the whole grid while a
repaint **diffs** the frame before it — cursor-addressed runs of the changed
cells only, so a timer-driven screen moves without the flicker a
clear-and-rewrite flickers with. The escape byte reaches stdout through
`printf("%c", [27])`, because a string literal's escapes are the minimal set
and 0x1b is not one of them.

The backend is the interactive runtime now: `Options` (the alternate screen,
the cursor, SGR mouse tracking) is what `backend_opts` takes, and the
routing turns a real terminal's input into the loop's deliveries — an
unresolved step (the tag below zero, what a real input carries) is
hit-tested against the table `place` recorded while it laid out, a button
activating when its release comes back inside it, a field's click
delivering on its tag, a canvas and a split band dragging through their
pointer tags, a wheel turning the scroll under the cell; an unresolved key
rides the focused field's tag, and the focused field's caret is the one
cell a terminal can paint, reverse over the field's look. The clock
(`TuiClock`, what `Terminal` carries beside the backend) drives the
subscriptions from the poll loop: timers due when their deadlines pass, a
frame once a wake, a resize step — size between events, the poll's
quarter-second quantum — delivering the tag the model's `on_resize`
named.

`Input`/`Script` are the scripted event source, unchanged in shape and
now with a `poll`/`now_ms` interface the clock's waits ride: `run()`
polls with the clock's next turn, routes each step, and leaves the
terminal the way `mount` entered it. The `term` package (T48.5, grown
`read_event`/`poll_event`/`now_ms` and SGR mouse decoding this round)
supplies the real source through `emo/ui_tui_term` — a c-target package
beside this one, its `TermInput` decoding the events into the backend's
steps; adopting it replaces the source, not the seam. The package
declares `ocaml`, `c` and `typescript`; `wasm` has no `printf`, and
`beam` waits out the OTP 29.1 compiler bug that loops on the consumer
module (`CHECK.md`). `tui/golden/` is a consumer of both packages,
holding one screen driven by a script that clicks Add, Add, Sub, its
`expected.txt` the interpreter's output, identical on `ocaml`, `c` and
`typescript`; `golden/mouse/` is the interactive round's — the click, the
typing, the wheel, the resize and the tick arriving as unresolved steps,
the bytes a real terminal produces. `tui/check.sh` is the package's
gate. The usage demo lives at `examples/tui_menu/` — a terminal menu
driven by a scripted input — and the same gate checks it.

`translator/` is the `.emoui` experiment (2026-10-18): a stdin-to-stdout
filter that lowers a tree literal — containers with blocks,
`list(src) -> (x T) { ... }`, `if` — into the settled spelling of nested
calls with explicit `Array[Node]` children, making the README's
illustrative form writable with no compiler change. Its `demo/` rewrites
the spelling spike's two screens in the literal form and asserts, through
the debug backend, that the generated trees equal the hand-written A
spelling beside them on four models; `demo/check.sh` is the gate,
regenerating the committed output and diffing it against the translator.
The grammar and the lowering rules live in `translator/README.md`; where
this sits in the C-versus-D question is recorded in
[`docs/emo-ui-composition.md`](../../docs/emo-ui-composition.md).

`ssr/` is the server-rendered backend (T48.6), a package of its own —
`emo/ui_ssr`, pinned against `emo/ui`. It turns the portable tree into HTML
plus the stylesheet its styles intern into: `page(title, root)` for a whole
document, `fragment(root)` for a region a browser swaps in, and
`stylesheet(root)` for the CSS alone, all walking the tree pre-order so the
classes a page's markup carries are the ones its stylesheet defines. A node's
class comes from interning on its base declarations and its `Style` — equal
styles share one rule, while a `row` and a `column` stay distinct — and every
prop reaching markup is escaped byte by byte, so a multi-byte character rides
through unchanged. The interaction model is the two things a browser can do
without a client runtime: a `form` posts its fields and the event tag of the
button that submitted it, and a `link` navigates. Three nodes live here rather
than in the core — `form`, `link` and `field` — because only a server round
trip has anywhere to put them. `Ssr` implements `ui.Backend` with `mount`
printing the document, `patch` the fragment, and `run()` returning, because a
server has no input source; `deliver(tag)` is the request that steps one
event. `test.emo` pins escaping, the rule shape, interning and one assertion
per node kind in twelve assertions, and `golden/` — a consumer of both
packages — is byte-identical on all five hosted targets. `ssr/check.sh` is the
package's gate; the usage demo is `examples/ssr_page/`.

`macos/` is the native backend (T48.8), a package of its own — `emo/ui_macos`,
pinned against `emo/ui`, declaring the `c` target and the `AppKit` framework.
The window has no layout engine the core can reach either, so the box model
lives here as `box.emo`: the core's `Style` measured in points, and
`layout(root, w, h)` returning the `Array[Draw]` whose positions `place`
applies — arithmetic the interpreter runs without a session — and
`layout_of(diff, w, h)` returning the same frames beside the slots their leaves
fill. `shim.m` is the AppKit side of the ten verbs `ui_macos.emo` declares as
foreign defs: `window_make`, `label_make` and `button_make`, `set_text`,
`place`, `remove`, `connect`, `root`, `run` and `autotest_arm`. The loop's sink
crosses the FFI as `ui.Events`, a single-method interface, which the C ABI
hands over as a trampoline and a userdata pair; a click carries its tag back
through that pair. `place` flips y, because AppKit's origin is the bottom left.
A frame keeps what the diff keeps — a continued leaf keeps its widget and is
given the new text and frame where it stands — and `set_text`, `place` and
`remove` are all a kept frame needs. `autotest_arm`
takes a comma-separated tag script and, only under `EMO_GUI_AUTOTEST`, an
`NSTimer` clicks each tag in turn and terminates, so the gate needs no one at
the keyboard and no screenshot. `corpus/` is the macOS entry into the
convergence corpus — the shared application on one screen, the script
`0,0,1,2`, and `expected.txt` holding the loop's bytes. `macos/check.sh` is the
package's gate and runs only on Darwin; it also reads, from the file the shim
writes under `EMO_GUI_COUNT`, that the window made the first frame's eight
widgets and no more across the corpus's four events. The shim is the project's
only Objective-C outside `spike/`. Reclamation
on the `c` target landed with step 49 (`CHECK.md`).

`gtk/` is the GTK 4 backend (T48.9), a package of its own — `emo/ui_gtk`,
pinned against `emo/ui`, declaring the `c` target and the `gtk4` pkg-config
module. It is the same shape as the macOS package: `box.emo` carries the point
model, `ui_gtk.emo` the same ten foreign verbs and the `Gtk` class, and
`shim.c` the C side. GTK is already C, so the shim is thinner — the signal
handler and the self-driving script are what Emo cannot name — and `place`
applies x and y unchanged, because GtkFixed's origin is already the top left.
A kept frame keeps its widgets as on macOS: `place` moves a widget already on
the canvas, and a button's handler is connected once and reads its tag as the
click lands. The loop's sink
crosses the FFI as the same `ui.Events` pair. `corpus/` is the GTK 4 entry
into the convergence corpus — the same shared application, `0,0,1,2` script
and `expected.txt` as macOS. `gtk/check.sh` is
the package's gate: it builds and runs natively where `pkg-config gtk4`
answers, and otherwise compiles and runs the same generated C in the
`emo-ui-gtk-build` container (GTK 4 plus Xvfb), which is how a macOS host
checks it; with neither it says so and passes.

`browser/` is the DOM backend (T48.11), a package of its own —
`emo/ui_browser`, pinned against `emo/ui`, declaring the `browser` target and
reached through the runtime path T48.10 added. The browser has a layout engine,
so the package carries no box model: `css.emo` maps a `Style` to the
declarations the page's own layout consumes, and it is pure Emo, so the
interpreter runs `test.emo`'s twenty-seven assertions. `ui_browser.emo` is the
`Dom` class over sixteen `dom_*` calls: `mount` sets the title, the
page-root declarations and the sink; `build` makes one element per node — a
`text` is a span, a `button` carries its tag as the `name`/`value` pair
`ui_ssr`'s markup uses, an `input` is a read-only view, an `image` is an `img`
— and `patch` keeps what `ui.diff` keeps: a continued node's element stays in
the page and takes the new node's props and styles where it stands, a new or
replaced one gets a fresh element, and only a root that is not continued is
rebuilt whole. `dom_child`, `dom_remove` and `dom_insert_before` are the three
calls that work needed, and a node's handle is handed out once, so the backend
tells one element from two by comparing them. `run()` returns,
because the page owns the loop. `corpus/` is the browser entry into the
convergence corpus — the same shared application, `0,0,1,2` script and
`expected.txt` — and `page.mjs` is the stub page the gate runs it in: a
`document`/`window` just large enough for the host, then the script's tags
clicked in order. `retained/` is the backend's own golden: the backend driven
by hand, a frame at a time, and the page read back through `dom_child`, each
element marked `=` when the frame before had it and `+` when the frame made it.
`browser/check.sh` is the package's gate; it needs Node >=
22.13 for `emo build --target browser`'s bundling step, and says so and passes
where that is missing.

`corpus/` is the convergence corpus itself (T48.12), the package
`emo/ui_corpus`. It is the one application every backend runs: a counter as
its state, an input showing it and a submit button as its form, a scrolled
list, and the three tags `view` registers. `update` prints each transition, so
`expected.txt` is the loop's bytes rather than a rendering, and the same file
is pinned on every entry. Only the backend package and the entry module name
the platform — `corpus/debug`, `corpus/ssr` and `corpus/tui` under this
package's `check.sh`, and `macos/corpus`, `gtk/corpus` and `browser/corpus`
under their backends' gates. The debug and SSR entries are byte-identical on
all five hosted targets (`ocaml`, `c`, `typescript`, `wasm` and `beam`); the
terminal entry on the three it declares (`beam` waits out the OTP 29.1
compiler bug, `CHECK.md`), with its `wasm` and `beam` refusals pinned by
name. The shared entry also found a `wasm` codegen defect: a def named as a
value is a `ref.func`, and only the hidden closures were in the declarative
element segment, so the validator rejected the corpus until every defined
function was declared (`CHECK.md`).

`apps/` is where the applications live. Each is a project of its own — an
independent application, written once and run on every backend — and from
here they are how EmoUI's design moves: what an application cannot say is
the next question for the core. The first is
[`apps/calculator`](apps/calculator/README.md) (2026-11-24): a
four-function calculator of nineteen keys, one application package and
one entry a platform, whose gate pins the same display after every key on
the headless, server-rendered, terminal, framebuffer, AppKit, GTK 4 and
browser backends. It needs only the one event every backend delivers, a
click; what it needed and EmoUI has no word for — a length with a unit, a
node's equal share, a color, a keyboard — its README records as questions
for the core.

The second is the milestone's proof, [`apps/chart`](apps/chart/main.emo)
(2026-11-29): a candlestick chart that pans by drag, zooms by wheel, reads
a crosshair from the pointer and advances a live candle on the clock —
the whole EmoUI surface in one screen. Its model, `update`, `view` and
`subs` are portable, each backend gets a two-line entry, and the corpus
(`chart_app_corpus/`) pins the debug form and the SVG on the interpreter
and all five compiled targets; its own gate builds the server-rendered,
terminal and browser entries and pins their bytes to the interpreter's.

The terminal backend is the interactive runtime now (2026-12-09): the
real keyboard and mouse drive it through `emo/ui_tui_term` — a click
goes through a hit table to the button under the cell, keys ride the
focused field's tag, the wheel turns a scroll, a repaint diffs the
frame before it instead of clearing, and the terminal's resize and the
model's subscriptions (timers, frames) have a real transport in
`emo/ui_tui`. The interactive golden is `tui/golden/mouse/`, and the
beam legs wait out an OTP 29.1 compiler bug (`CHECK.md`). The package
references are in [`docs/`](docs/README.md), one page per package. The
design and its evidence:

- [`docs/`](docs/README.md) — the package references, one page per package.
- [`docs/emo-ui.md`](../../docs/emo-ui.md) — the assessment and the evidence behind the design.
- [`docs/emo-ui-composition.md`](../../docs/emo-ui-composition.md) — how a tree gets written: why children are an array rather than a block form.
- [`plan/step-48-emo-ui.md`](../../plan/step-48-emo-ui.md) — the execution plan, T48.1–T48.13.
- [`spike/emo-ui-spelling/`](../../spike/emo-ui-spelling/) — the two-screen measurement that settled the spelling, and the prototype this core came from.
- [`spike/emo-ui-probe/`](../../spike/emo-ui-probe/), [`spike/components/`](../../spike/components/), [`spike/macos-gui/`](../../spike/macos-gui/), [`spike/gtk/`](../../spike/gtk/) — the language-feature and native-toolkit evidence.

## Where this directory sits

EmoUI is a **project of its own**, not a standard-library package: the standard
library embeds inside the compiler binary as generated data, and a UI framework
carrying per-platform native shims does not belong there. It lives in the
compiler's repository as `projects/emo-ui/`, named after the repository it can
be split out into, so that `git subtree split -P projects/emo-ui` later yields
the standalone repository with its history (`CHECK.md`, the in-tree project
layout).

The directory is rooted by its own `package.emo` — the portable core's, whose
`ui.emo` is the module `import "emo/ui"` binds — and the repository root
carries no manifest, so this package's modules are checked as its own program
and no compiler build sweeps them in. The `debug` backend is a *module* of that
package rather than one of the packages below, because it carries no platform
and no native code: `debug.emo` sits beside `ui.emo`, which also lets the core's
own test exercise it. Each later backend is a package of its own: a subdirectory
with its own `package.emo`, which the module walk leaves out of this package
entirely, exactly as `spike/emo-ui-spelling/mismatch/` does. `golden/` is the
first of those — a consumer rather than a backend, but a package of its own for
the same reason, and the one whose `deps` entry exercises the registry flow the
platform packages will use.

The scope is `emo`, the same one every package in this repository carries: a
`deps` key is a string literal, so a package name is data rather than something
the lexer has to accept (T11.9).
