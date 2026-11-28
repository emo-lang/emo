# Step 96 — The drawing surface: `scene` and `ui.canvas`

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:** step 48
(the portable core, the backends, the convergence corpus) · **Related:**
`docs/emo-ui.md` (Layers 0 and 6), `docs/emo-ui-missing.md` (§1–§3),
`docs/visualization.md` (the shared vector-canvas contract),
`projects/emo-ui/` · **Status:** landed (2026-11-28) — T96.1–T96.9. The pure painters, the
framebuffer and the browser canvas are run and pinned; the macOS and GTK
canvases are compile-verified, their window legs run on their own hosts,
and a canvas entry in each native corpus is the follow-up rung.

## Why this step exists

EmoUI has proved that one declarative widget tree renders everywhere, and it
has run out of road for the applications that motivated it. A candlestick
chart — the target this milestone is measured against — cannot be built from
`Column`, `Row`, `Text` and `Button`: a hundred candles are not a hundred
widgets, a crosshair is not a click, and a price axis is not a layout.

Two facts in the tree already point at the missing piece:

- The framebuffer backend paints through a display list
  (`projects/emo-desktop/fb/canvas/ui_fb_canvas.emo` walks `ui_fb.Surface`
  over rect, rounded rect, ring, shadow and glyph), and its `Array[Draw]`
  is the box model's output. That is a scene already; it is just not
  portable.
- `plot`'s internal renderer is one **interface** with five immediate
  drawing calls — `rect`, `circle`, `line`, `polygon`, `text` — answered
  by SVG, terminal-braille and PNG implementations
  (`stdlib/registry/plot/0.1.0/internal/svg.emo`). The vocabulary is
  proven on three output formats; what it lacks is a data shape that can
  cross the FFI and be diffed.

`docs/visualization.md` already names the design: *one shared
vector-canvas contract that both EmoUI's canvas widget and plot's
renderer would target.* This step lands EmoUI's half.

## Goal

A tree may carry a **drawing**: a `Canvas` node whose value is a list of
scene operations. Every backend paints that list through its own
primitives, so one scene value renders as a real chart on AppKit, GTK 4,
the DOM, the framebuffer, the terminal and server-rendered SVG.

The scene is plain data — a `scene.Op` interface with `rect`, `line` and
`text` classes — because a closure cannot cross the FFI, because a value
can be cached and compared, and because this is the same shape `plot` and
the framebuffer already ship.

## Decisions settled here

- **The scene is data, not callbacks.** `Array[scene.Op]` crosses the
  core, the diff and (as third-party pixels) the FFI. A paint callback
  would be a `Block`, which the native seam cannot carry (E4200).
- **The vocabulary is the candle chart's, and nothing more.** V1 has
  three ops: `Rect` (fill), `Line` (stroke, with width) and `Text`
  (body, size, anchor, weight, color). Candles are filled rects and wick
  lines; the grid and crosshair are lines; the axis, tooltip and legend
  are text. A candle chart needs nothing else, so nothing else lands —
  no circle, no path, no polygon, no gradient, no image, no rotation and
  no dash pattern. Each has a named trigger:
  - **circle / polyline / polygon** — `plot`'s adoption (a later step),
    which is what the shared contract exists for;
  - **rotation / transform** — rotated axis labels;
  - **dash** — a dashed grid, if a theme asks for one;
  - **alpha** — kept: `Color` carries an alpha channel, because a
    crosshair band and a tooltip scrim need compositing, and every
    backend already composites (AppKit and cairo by default, the DOM by
    CSS, the framebuffer through `ui_fb.over`).
- **Coordinates are canvas-local.** An op's numbers are in the backend's
  own unit — points on AppKit and GTK, CSS pixels in the DOM, cells in
  the terminal, pixels on the framebuffer — with the origin at the
  canvas node's top-left. The painter clips to the node's frame; an op
  outside it is not drawn. This is the same unit rule `Style` already
  carries, and it keeps the app free of per-backend arithmetic.
- **The painter is an interface, walked once.** `scene.Painter` has the
  three methods; `scene.paint(ops, painter)` walks the op list narrowing
  with `is()`. Every backend supplies a `Painter`: pure Emo for SVG,
  terminal and debug, foreign verbs for AppKit, GTK, the DOM and the
  framebuffer. This is `plot`'s `Renderer` shape, and it means the
  dispatch lives in one place rather than six.
- **`ui.canvas(ops, event, style)` is a leaf.** It carries an event tag
  (`-1` for none, the `TextInput` and `marked_text` convention) so the
  next step's pointer events have a target without a second signature
  change. The node joins the core's `keyed`, `same_kind` and `key_of`
  walks; a kept canvas repaints whole, because a display list has no
  widget identity below it.
- **A canvas paints; it does not measure.** Text is drawn at the pen the
  app gives it. The chart owns its own geometry, so text metrics are
  not needed for this step; the typography round (step 99) introduces a
  measurement door when layout needs one.
- **The rasterized bytes are not cross-backend comparable, and the
  scene is.** Antialiasing, hinting and gamma differ between
  Core Graphics, cairo, Canvas 2D and the framebuffer's own rasterizer.
  The convergence claim is therefore at the scene level: the same scene
  renders to the same SVG bytes and the same debug text on all five
  hosted targets, and each raster backend pins its own digest. This is
  recorded in the package reference rather than papered over.

## The scene surface

```emo
// scene.emo — a sibling module of the core package
class Color {
  def init(r Int64, g Int64, b Int64, a Int64)
}

def rgb(r Int64, g Int64, b Int64) Color
def rgba(r Int64, g Int64, b Int64, a Int64) Color
def color_to_rgba(c Color) (Int64, Int64, Int64, Int64)

enum Anchor { start, middle, end }
enum Weight { regular, bold }

interface Op { }

class Rect { def init(x Float64, y Float64, w Float64, h Float64, fill Color) }
class Line { def init(x1 Float64, y1 Float64, x2 Float64, y2 Float64,
                        width Float64, stroke Color) }
class Text { def init(x Float64, y Float64, body String, size Float64,
                      anchor Anchor, weight Weight, fill Color) }

interface Painter {
  def rect(x Float64, y Float64, w Float64, h Float64, fill Color) Void
  def line(x1 Float64, y1 Float64, x2 Float64, y2 Float64,
           width Float64, stroke Color) Void
  def text(x Float64, y Float64, body String, size Float64,
           anchor Anchor, weight Weight, fill Color) Void
}

def paint(ops Array[Op], p Painter) Void
```

`ui.canvas(ops Array[scene.Op], event Int64, style Style) Node` — the
core's ninth class. The cursor geometry, the viewport transform and the
data-to-pixel mapping stay in the application; the canvas receives
pixels.

## Acceptance

- `scene.paint` walks all three ops; a hand-written scene renders to the
  same debug text and the same SVG bytes on the interpreter, `ocaml`,
  `c`, `typescript`, `wasm` and `beam`.
- The candle-chart scene (`projects/emo-ui/chart_corpus/`) renders on
  every backend: debug text, SSR SVG, a terminal grid, a framebuffer
  digest, an AppKit window, a GTK 4 window and a browser page. The
  raster legs pin their own digests; the text legs are byte-identical.
- An empty canvas and an off-frame op are both safe: nothing is drawn,
  nothing raises.
- The core still type-checks and its existing goldens are byte-unchanged;
  `projects/emo-ui/check.sh` is green.
- No new syntax, no new marshaling tier, no array crossing the FFI.

## Tasks

- [ ] **T96.1** — The scene module: `projects/emo-ui/scene.emo` —
      `Color`, the three ops, the `Painter` interface and `paint`; unit
      assertions in `test.emo` for the walk, the empty list, and colour
      conversion.
- [ ] **T96.2** — The canvas node: `ui.Canvas` and `ui.canvas` in
      `projects/emo-ui/ui.emo`, plus its entry in `keyed`, `same_kind`
      and `key_of`; `debug.render` grows a deterministic one-line scene
      summary, and `golden/` gains a canvas screen pinned on all five
      targets.
- [ ] **T96.3** — The SVG painter: `ui_ssr` answers a canvas node with
      an inline `<svg>` whose `<rect>`, `<line>` and `<text>` are the
      scene's ops, formatted through one target-stable float writer; a
      byte-identical golden on all five targets.
- [ ] **T96.4** — The terminal painter: `ui_tui`'s `screen` paints rects
      as block cells, lines through a Bresenham walk and text as cells;
      a scripted golden beside the existing one.
- [ ] **T96.5** — The framebuffer painter: `projects/emo-desktop/fb`
      implements `scene.Painter` over `ui_fb.Surface`, growing a line
      rasterizer (the surface has fill, rounded, ring and glyph, but no
      segment); the hosted canvas pins a digest and the metal legs stay
      as they are.
- [ ] **T96.6** — The AppKit painter: `macos/shim.m` gains
      `canvas_make`, `canvas_clear`, `canvas_rect`, `canvas_line` and
      `canvas_text` over Core Graphics, each an ordinary foreign verb
      (every parameter is scalar or `String`, both in the tier);
      `macos/box.emo`'s layout hands the canvas its frame;
      an offscreen bitmap pins a digest.
- [ ] **T96.7** — The GTK painter: the same five verbs in `gtk/shim.c`
      over cairo into a per-canvas image surface, blitted by the
      drawing area's draw function; the container gate pins a digest.
- [ ] **T96.8** — The DOM painter: `ts_browser.ts` gains the canvas
      host calls over a 2D context; `ui_browser` makes a `<canvas>`
      element per node, sizes it from the style's width and height (an
      explicit size is required in v1), and paints on patch; the stub
      page pins the draw calls.
- [ ] **T96.9** — The proof and the docs: `projects/emo-ui/chart_corpus/`
      (one candle-chart scene value, one entry per backend, the gates
      wired), `projects/emo-ui/docs/ui.md` and `docs/emo-ui-missing.md`
      updated (the canvas gap closed, the deferred vocabulary named),
      `plan/README.md` and `docs/TASKS.md` + zh mirror updated, and
      `CHECK.md`'s settle record written.

## Risks

- **Per-op FFI cost.** A 300-candle chart is roughly 1,200 ops per
  frame; each op is one boxed foreign call on AppKit and GTK. The
  painter is measured before it is optimized. If the frame budget does
  not hold, the fix is a packed `Bytes` scene behind the same
  `Painter` (the c target carries `Bytes` as a borrowed view), not a
  change to the scene type or the app.
- **Text metrics.** The chart computes its own label positions, so this
  step does not need them. Axes that size themselves to their labels
  wait for step 99's measurement door.
- **DOM canvas sizing.** Without a measurement door the browser backend
  needs an explicit width and height on a canvas node; a canvas without
  them renders at the element's default size and is named as a limit.
- **Colour and type still live outside `Style`.** A canvas carries its
  own colours, so the chart looks right before the style round; the
  widgets around it will not until step 99.

## What the next rung needs from this one

Step 97 (the pointer) routes `(kind, x, y, mods)` to the canvas node's
event tag and converts window coordinates to canvas-local ones. That
needs exactly two things from this step: the canvas carrying a tag, and
the canvas's frame being known to the backend's layout. Both land here.
