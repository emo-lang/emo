# The `plot` Guide

The complete guide and reference for the `plot` package. This guide covers array charts on a Canvas, immutable Figure and Axes values, Table-driven statistical charts and faceting, low-level marks, themes, and SVG, terminal, and PNG output. This page is what `emo man plot-guide` serves (`emo man plot-guide --cn` serves its Chinese mirror); `emo man plot` carries the package reference and points back here.

## Scope and guarantees

`plot` is pure Emo over the shared runtimes, declares the targets `c` and `wasm` in its manifest, and answers byte-for-byte identically on every target it runs on — the interpreter, a native `c` binary, and Wasm under its host all render the same `Figure` value to the same bytes.

Four layers compose behind one dependency and one `import`:

- **The `Canvas` session layer** — `plot.canvas()` and `plot.session()` give pyplot's incremental workflow without pyplot's global state: an explicit, locally owned object accumulates marks into its current panel and returns typed style handles.
- **The declarative value layer** — `Figure` and `Axes` structs hold marks and refine immutably through `with_*` methods; rendering is a pure call on a `Figure`.
- **The dataset layer** — a validating columnar `Table`, typed `Channels` (or a `Map[String, String]`), fourteen statistical chart kinds, and faceting. `plot.stat` is the typed-channel home; the root `plot.*` functions keep the map form.
- **The mark layer** — `plot.mark` coordinate marks and per-family style structs, each a value implementing the structural `Mark` interface.

What `plot` deliberately does not have today: a hidden current figure or current axes shared across a program, format strings like `'ro'`, interactive GUI windows or a blocking `show()`, mouse or keyboard events, 3D charts, animation, PDF output, and TeX or LaTeX math layout. Opacity is carried on style structs but is not rendered by the renderers yet, so style handles omit it. Every output format is static and explicit: SVG text, terminal braille text, or PNG bytes.

## Using the package

Pin `"plot"` in the manifest's `deps` block, then `import "plot"`:

```emo
// package.emo
package {
  name = "demo/charts"
  version = "0.1.0"
  targets = ["c", "wasm"]

  deps {
    "plot" = "0.1.0"
  }
}
```

```emo
import "plot"
```

`import "plot"` binds the package short name `plot`. It exposes three public modules:

- `plot` — the root module (`plot.emo`): `Canvas`, handles, `Figure`, `Axes`, `Table`, `TableBuilder`, `Channels`, themes, constants, the render functions, and the original map-channel dataset functions.
- `plot.mark` — marks and styles (`mark.emo`), reachable as `plot.mark.<name>` after `import "plot"`. Inside the `plot` package itself it is named `mark.<name>`.
- `plot.stat` — the dataset chart functions and `*_axes` forms taking typed `Channels` (`stat.emo`), reachable as `plot.stat.<name>`.

`plot` itself depends only on `bytes` and performs no file I/O, so `svg`/`to_svg`, `terminal`/`to_terminal`, and `png`/`to_png` are pure value calls. To write files, add `"file" = "0.1.0"` to `deps` and `import "file"` in the caller:

```emo
import "plot"
import "file"

const c = plot.canvas()
c.line_y([1.0, 4.0, 9.0, 16.0]).color(plot.red).marker(plot.circle)
c.title("Squares").x_label("index")

case file.write("squares.svg", c.to_svg()) {
  (R.ok, _)      then { println("wrote squares.svg") }
  (R.error, why) then { println("write failed: ${why}") }
}
// PNG is binary Bytes; convert to String byte-for-byte for file.write:
// file.write("squares.png", c.to_png().to_string())
```

`file.write(path, contents String)` returns `(R.ok, bytes_written)` or `(R.error, reason)`. `Bytes.to_string()` converts the byte buffer to a `String` without changing its bytes, so binary PNG output survives `file.write` intact.

## Four ways to draw the same chart

All four programs below build a line chart with labels and render it:

```emo
// 1. Canvas: shortest everyday path, accumulates series and returns handles.
import "plot"

const years = [2020.0, 2021.0, 2022.0, 2023.0]
const plan = [42.0, 51.0, 47.0, 62.0]
const actual = [40.0, 53.0, 45.0, 66.0]

const c = plot.canvas()
c.line(years, plan).color(plot.blue).label("plan")
c.line(years, actual).color(plot.red).dash(plot.dashed).marker(plot.circle).label("actual")
c.title("Revenue").x_label("Year").y_label("USD m")

println(c.to_terminal())
println(c.to_svg().length())
```

```emo
// 2. session: linear pyplot-like block flow with lexical scope and no globals.
import "plot"

const fig = plot.session() -> (cv plot.Canvas) {
  cv.line([2020.0, 2021.0, 2022.0], [1.0, 4.0, 9.0]).color(plot.blue)
  cv.title("Squared").x_label("n").y_label("n squared")
  return cv
}
println(fig.to_svg())
```

```emo
// 3. Declarative value graph: immutable structs refined with with_*.
import "plot"

const ax = plot.axes()
  .with_x_label("Year")
  .with_y_label("Revenue")
  .with_marks([plot.mark.line([2020.0, 2021.0, 2022.0], [1.0, 4.0, 9.0])])
const fig = plot.figure().with_title("Squared").with_axes([ax])
println(fig.to_svg())
```

```emo
// 4. Dataset chart from a Table through typed Channels.
import "plot"

const meals = plot.table_builder()
  .num("bill", [16.99, 10.34, 21.01])
  .num("tip", [1.01, 1.66, 3.50])
  .cat("day", ["Sun", "Sat", "Sun"])
  .build()

const fig = plot.stat.scatter(
  meals,
  plot.channels().x("bill").y("tip").color("day"))
println(fig.to_svg())
```

## The `Canvas` session layer

`Canvas` borrows the mechanisms that make pyplot quick — one-call series entry, automatic color cycling, overlay by accumulation, a current axes target, and returned objects for line properties — and leaves out what fights Emo:

- No module-global current figure or current axes. State lives on one `Canvas` instance, so two processes or two local canvases in one program never overwrite each other's work. There is no `gca`, `gcf`, `figure(1)` switching by global number, and no global registry that needs `close()` to release memory.
- No MATLAB format strings (`'ro'`). In Emo single quotes denote a `Char`, so `'ro'` is not a string literal; stringly parsed style codes are replaced by typed `Dash`/`Marker` enums and RGB colors.
- No `subplot(211)` magic integer. Layout is `subplots(rows, cols)` and `select(row, col)` with explicit row and column counts.
- No mixed x coordinate systems on one panel. Categorical marks (`bar`, `box`, `strip`, `point`, `violin`, `heatmap`) sit on band positions `0..n`, continuous marks (`line`, `scatter`, `area`, `hist`, `band`) on raw values; overlaying the two would stretch one scale over both and garble each, so a mixed panel raises at the drawing call — split them across panels with `subplots` + `select`. Text and annotation marks are overlays and join either family.
- No `setp` string property names. A handle's methods are typed, so setting a property a mark does not have is a compile error.

Why styling rides handles instead of keyword parameters: Emo has no default parameters (E4009) and no function overloading by parameter count or type (E4039), and named arguments must appear in declaration order. Series methods therefore take only data arguments and return a handle whose methods chain in any order. Different arities get separate explicit names (`line` vs `line_y`, `hist` vs `hist_bins`).

### Creating and exporting a `Canvas`

```emo
def canvas() Canvas                                  // plot.canvas()
// Canvas.new() builds the same defaults.

def session(fn Block[(Canvas), Canvas]) Figure
```

`plot.canvas()` builds a `Canvas` with the default light `theme()`, its size (`640 × 480` pixels), a `1 × 1` grid with one empty panel selected at index `0`, `Share.all` domain sharing, and `shared_legend` off.

`plot.session(fn)` creates a fresh `Canvas`, calls `fn(canvas)`, and returns the immutable `Figure` obtained by calling `figure()` on the `Canvas` the block returns. The arrow block's parameter is explicitly typed (for example `plot.Canvas` at the call site outside the package, `Canvas` inside it), and returning the canvas is explicit (`return cv`). Nothing is stored globally during the block.

Export methods never mutate the `Canvas` and never hand out live internal arrays:

- `c.figure() Figure` builds a fresh `Figure` holding a fresh copy of the panel array. `Figure` and `Axes` are immutable structs and their mark arrays are never mutated in place after storage, so later edits to `c` cannot alter a `Figure` already extracted.
- `c.to_svg() String` is `svg(c.figure())`.
- `c.to_terminal() String` is `terminal(c.figure())`.
- `c.to_png() Bytes` is `png(c.figure())`.

### Series methods on `Canvas`

Each series method draws into the currently selected panel and returns its handle (or `self` where noted):

```emo
def line(x Array[Float64], y Array[Float64]) LineHandle
def line_y(y Array[Float64]) LineHandle
def scatter(x Array[Float64], y Array[Float64]) ScatterHandle
def bar(labels Array[String], values Array[Float64]) BarHandle
def area(x Array[Float64], y Array[Float64]) AreaHandle
def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) BandHandle
def hist(values Array[Float64]) HistHandle
def hist_bins(values Array[Float64], bins Int64) HistHandle
def box(labels Array[String], values Array[Float64]) BoxHandle
def reg(x Array[Float64], y Array[Float64]) Canvas
def text(x Float64, y Float64, body String) TextHandle
def annotate(body String, x Float64, y Float64, tx Float64, ty Float64) AnnotationHandle
```

Per-method contract and defaults:

- **`line(x, y)`** strokes a polyline in row order and stamps markers only when you set one (`line_style` default `marker` is `Marker.none`). `x` and `y` must have equal length or the call raises immediately; an empty pair is accepted. The line takes the panel's next palette slot as color, width `1.5`, solid dash, and no label.
- **`line_y(y)`** synthesizes `x = [0.0, 1.0, ..., (n - 1).to_float64()]` and delegates to `line(xs, y)`. There is no single `line` overload for both shapes because Emo has no overloading.
- **`scatter(x, y)`** stamps `Marker.circle` at each point with default size `6.0`, no connecting line, equal `x`/`y` length checked, and takes the next palette slot color. `colors` and `sizes` on the returned `ScatterHandle` add per-point overrides.
- **`bar(labels, values)`** draws one bar per value at its exact height on the zero baseline — never averaged. `labels.length()` must equal `values.length()` (else raise). Bars occupy band centers `0.5, 1.5, ...` on the categorical x face and carry `labels` as tick labels; default band fraction width is `0.8`. Color comes from the next palette slot. Note: `plot.bar(t, ch)` on a `Table` is a different function — the statistical bar chart aggregates means.
- **`area(x, y)`** fills the polygon between the polyline and the zero baseline (`0.0`), including negative dips below zero; equal `x`/`y` lengths checked. Default fill is the next palette slot and default edge width is `0.0` (no outline unless `edge_width` is set).
- **`band(xs, lo, hi)`** fills between a lower and an upper curve over one shared `xs` array using `band` factory validation (three equal lengths, at least two points, strictly ascending `xs`). Uses `band_style()` defaults (`(226, 233, 240)`, `opacity` `1.0`, no label) and does not advance the palette cycle.
- **`hist(values)`** bins into `ceil(sqrt(n))` equal-width bins over the observed `[min, max]` span, at least one bin, and delegates to `hist_bins`. **`hist_bins(values, bins)`** calls `mark.hist` (raises when `bins < 1`), uses `hist_style` white outlines (`edge_width` `1.0`) and takes the next palette slot fill color. A maximum value counts into the last bin.
- **`box(labels, values)`** computes Tukey statistics from raw values grouped by category label (levels distinct and byte-sorted): lower whisker, `q1`, median, `q3`, upper whisker at the most extreme points inside `1.5 · IQR` of the quartiles, plus fliers beyond them. `labels` and `values` must share nonzero length. Produces one `BoxPlot` mark with `box_style()` defaults; does not advance the palette cycle.
- **`reg(x, y)`** checks equal lengths and at least two points, fits least squares through `internal.stats.ols`, and appends three marks to the current panel in draw order: the 95% confidence band for the mean response (50 grid points from `xlo` to `xhi`, labeled `"95% band"`), the scatter points (default scatter style), and the fit line from `[xlo, y(xlo)]` to `[xhi, y(xhi)]` (labeled `"fit"`). Returns the `Canvas` for chaining. An `x` column whose values do not spread raises through the fit.
- **`text(x, y, body)`** places a `TextMark` at data coordinate `(x, y)` with size `12.0` and color `c.th.foreground` (the figure theme's foreground ink), refinable with `.color` and `.size`. It does not affect the legend.
- **`annotate(body, x, y, tx, ty)`** places text `body` at data coordinate `(tx, ty)` and draws an arrow pointing to data coordinate `(x, y)` — the tip of the arrow — using pure vector arrowhead geometry (no trig library, no font metrics). Default size `12.0`, color `theme.foreground`. Note the parameter order: text body first, then arrow tip `(x, y)`, then text position `(tx, ty)`; the underlying `plot.mark.annotate(x, y, tx, ty, body)` factory puts the tip coordinates first.

### Decoration and axis methods on `Canvas`

Every method here mutates the `Canvas` and returns `self`. Unless noted otherwise, it applies to the currently selected panel only:

```emo
def title(s String) Canvas          // current panel's title (drawn centered over the plot area)
def figure_title(s String) Canvas   // whole figure's title (drawn once above the grid)
def x_label(s String) Canvas
def y_label(s String) Canvas
def domain(xlo Float64, xhi Float64, ylo Float64, yhi Float64) Canvas
def x_domain(lo Float64, hi Float64) Canvas
def y_domain(lo Float64, hi Float64) Canvas
def auto_domain() Canvas
def x_scale(s Scale) Canvas         // Scale.linear or Scale.log
def y_scale(s Scale) Canvas
def grid(on Bool) Canvas            // current panel's gridlines switch
def legend(on Bool) Canvas          // current panel's legend switch
def size(w Float64, h Float64) Canvas
def set_theme(t Theme) Canvas
```

Details:

- Setting a fixed domain (`domain`, `x_domain`, `y_domain`) switches that axis to `Domain.fixed`; `lo >= hi` raises when the figure is rendered. `auto_domain()` resets both x and y domains of the current panel back to `Domain.auto`. Marks outside a fixed domain are clipped to the plot rectangle.
- `x_scale` / `y_scale` accept the typed `Scale` enum (`Scale.linear`, `Scale.log`), not strings. A log axis snaps its domain to enclosing powers of ten and raises on nonpositive data or domain bounds.
- `grid(on)` sets the panel's own `grid` flag; gridlines draw only when both that flag and `theme.grid.visible` are true. `legend(on)` toggles the panel's own legend; even with `legend` true, a legend box is drawn only if at least one mark has a non-empty label.
- `size(w, h)` sets the whole figure's pixel dimensions. The default figure is `640 × 480`; the terminal renderer turns every 4 pixels of width into a character column and every 8 pixels of height into a row, so `c.size(320.0, 240.0)` fits an 80-column terminal.
- `set_theme(t)` replaces the `Canvas` theme and recolors existing marks that carry a palette slot (`palette_idx >= 0`) to the new theme's palette. Marks with explicit colors (`palette_idx = -1`) keep their colors. Series drawn after `set_theme` also cycle through the new theme's palette.

### Panels, composition, and clearing on `Canvas`

```emo
def subplots(rows Int64, cols Int64) Canvas
def select(row Int64, col Int64) Canvas
def share_domains(s Share) Canvas             // Share.all (default) or Share.none
def shared_legend(on Bool) Canvas
def add_marks(ms Array[mark.Mark]) Canvas
def set_axes(ax Axes) Canvas
def clear_panel() Canvas
def clear() Canvas
```

- `subplots(rows, cols)` replaces the whole panel layout with `rows × cols` fresh empty `axes()` values filled row-major. `rows` and `cols` must each be at least `1` or it raises. Panel `0` becomes current, per-panel palette cycles reset to `0`, and all previous style handles are invalidated. The `share_mode` and `use_shared_legend` settings are kept.
- `select(row, col)` makes panel `row * cols + col` current for subsequent drawing and decoration calls. `row` and `col` are 0-based (like Emo arrays) and must lie inside the current grid, otherwise `select` raises.
- `share_domains(Share.all)` (the default) resolves each non-blank panel's domain and then draws every non-blank panel on the union of its family's domains, so panels compare on one scale; `Share.none` gives each panel its own resolved domain. The union never crosses coordinate families: a panel with a fixed domain keeps it verbatim, and categorical panels (band positions) union only with categorical panels, continuous ones with continuous ones.
- `shared_legend(true)` draws one deduplicated legend at the figure's right listing every labeled mark across all panels once by label (first appearance in panel order), taking its width out of the panel grid.
- `add_marks(ms)` appends already-built `mark.Mark` values (for example from `plot.mark.*`) to the current panel in array order, preserving their styles. Marks added this way have Canvas-assigned ids for bookkeeping; the method returns `self` (it does not return handles).
- `set_axes(ax)` replaces the current panel wholesale with a value `Axes` — the way to drop a `plot.stat.*_axes` panel into a subplot slot. Handles that pointed into the previous contents of that panel are invalidated and raise if used. Palette cycle state for the slot is unchanged.
- `clear_panel()` replaces the current panel with a fresh default `axes()` (which resets its labels, scales, domains, title, `grid` flag, and legend flag), resets its palette cycle to `0`, and invalidates handles into that panel. Other panels are untouched.
- `clear()` calls `subplots` with the current `grid_rows` and `grid_cols` (rebuilding every panel fresh and keeping `share_mode` and `use_shared_legend`), clears the figure title, and invalidates all handles.

To drop a dataset chart into one slot, build its `*_axes` form and hand it to `set_axes`:

```emo
c.select(0, 1)
c.set_axes(plot.stat.scatter_axes(meals, plot.channels().x("bill").y("tip").color("day")))
```

### Low-level `Canvas` plumbing methods

Style handles call a few bookkeeping methods on `Canvas` directly. They are public by Emo's structural visibility rule, but normal chart code does not call them: `cur_axes()` (the current `Axes`), `set_cur_axes(ax)` (replace the current panel array slot), `store_mark(m)` (append a mark and answer its new integer id), `get_mark(id)` and `put_mark(id, m)` (read or replace a mark by id, raising if the id is unknown or cleared), `next_cycle()` (read and advance the current panel's palette counter), and `drop_current_locations()` (drop handle locations for the current panel). Handle methods never hold an array index across `clear`/`set_axes`; they look the id up on every call.

## Style handles

Each handle is a small class holding `owner: Canvas` and `mark_id: Int64`. Every method below restyles that mark on the `Canvas` and returns `self`, so overrides chain without repeating the handle variable:

```emo
// LineHandle
def color(c (Int64, Int64, Int64)) LineHandle
def width(w Float64) LineHandle
def dash(d mark.Dash) LineHandle
def marker(mk mark.Marker) LineHandle
def marker_size(s Float64) LineHandle
def label(s String) LineHandle

// ScatterHandle
def color(c (Int64, Int64, Int64)) ScatterHandle
def size(s Float64) ScatterHandle
def marker(mk mark.Marker) ScatterHandle
def label(s String) ScatterHandle
def colors(cs Array[(Int64, Int64, Int64)]) ScatterHandle
def sizes(ss Array[Float64]) ScatterHandle

// BarHandle
def color(c (Int64, Int64, Int64)) BarHandle
def width(w Float64) BarHandle
def label(s String) BarHandle

// AreaHandle
def color(c (Int64, Int64, Int64)) AreaHandle
def edge_color(c (Int64, Int64, Int64)) AreaHandle
def edge_width(w Float64) AreaHandle
def label(s String) AreaHandle

// HistHandle
def color(c (Int64, Int64, Int64)) HistHandle
def edge_color(c (Int64, Int64, Int64)) HistHandle
def edge_width(w Float64) HistHandle
def label(s String) HistHandle

// BandHandle
def color(c (Int64, Int64, Int64)) BandHandle
def label(s String) BandHandle

// BoxHandle
def color(c (Int64, Int64, Int64)) BoxHandle
def edge_color(c (Int64, Int64, Int64)) BoxHandle
def edge_width(w Float64) BoxHandle
def width(w Float64) BoxHandle
def label(s String) BoxHandle

// TextHandle
def color(c (Int64, Int64, Int64)) TextHandle
def size(s Float64) TextHandle

// AnnotationHandle
def color(c (Int64, Int64, Int64)) AnnotationHandle
def size(s Float64) AnnotationHandle
```

Rules shared by all handles:

- Calling `.color(...)` on any palette-backed mark resets its style's `palette_idx` to `-1`, turning it into an explicit color that later `with_theme` or `set_theme` calls will not recolor. `.label("")` removes the mark from the legend (non-empty labels enter it); labels also appear in legend entry order matching the marks array.
- `ScatterHandle.colors(cs)` and `sizes(ss)` set the per-point arrays on `Scatter`: point `i` uses `cs[i]` if `i < cs.length()`, otherwise the handle's base color (`.color` or style color). A scatter with `marker` `Marker.none` draws nothing.
- Handle updates rebuild only the one mark inside its `Axes` and replace it in a fresh marks array, so previously extracted `Figure` snapshots stay untouched.
- A handle whose mark has been removed by `clear_panel`, `clear`, `subplots`, or `set_axes` on its panel raises on any method call (`plot: this mark is no longer on the canvas...`). A handle only calls methods for its own family, so one handle can never accidentally restyle a different kind of mark.

## Colors, enums, and constants

Colors are `(Int64, Int64, Int64)` sRGB triples with channels in `0` to `255`, plus a separate `opacity Float64` field on styles (not rendered yet). Functions and constants at the `plot` root:

```emo
def rgb(r Int64, g Int64, b Int64) (Int64, Int64, Int64)
def hex(s String) (Int64, Int64, Int64)
```

`rgb` validates `0 <= channel <= 255` and raises with a `plot:` message naming the channel on an out-of-range value; a raw triple literal is also accepted by style methods and checked when drawn. `hex` accepts `"#rrggbb"` or `"rrggbb"` with case-insensitive hex digits and raises on any other length or character.

Short constants (all module-level `const` values, not functions):

| Constant | Value |
|---|---|
| `plot.red` | `(192, 57, 43)` |
| `plot.blue` | `(47, 111, 179)` |
| `plot.green` | `(85, 168, 104)` |
| `plot.orange` | `(230, 145, 56)` |
| `plot.purple` | `(148, 103, 189)` |
| `plot.black` | `(34, 34, 34)` |
| `plot.white` | `(255, 255, 255)` |
| `plot.gray` | `(136, 136, 136)` |
| `plot.solid` / `dashed` / `dotted` / `dash_dot` | `mark.Dash.solid` / `.dashed` / `.dotted` / `.dash_dot` |
| `plot.circle` / `square` / `triangle` / `diamond` / `cross` / `plus` | the matching `mark.Marker` member |

Enums at the `plot` root and in `plot.mark`:

- `plot.Scale` — `linear`, `log` (`plot.Scale.log`).
- `plot.Domain` — `auto`, `fixed`.
- `plot.Share` — `all`, `none` (domain sharing across figure panels).
- `plot.Anchor` — `start`, `middle`, `end` (used by `TextStyle`).
- `plot.Weight` — `regular`, `bold` (used by `TextStyle`).
- `plot.Presence` — `present`, `absent` (missing-number markers for `Table`).
- `plot.mark.Dash` — `solid`, `dashed`, `dotted`, `dash_dot`; `dash_array(d)` maps these to SVG stroke dash patterns `""`, `"7 4"`, `"1.5 3.5"`, and `"7 3 1.5 3"`.
- `plot.mark.Marker` — `none`, `circle`, `square`, `triangle`, `diamond`, `cross`, `plus`. `Marker.none` stamps nothing.
- `plot.mark.AnchorText` — `start`, `middle`, `end` (`TextMark`'s horizontal text anchor).

## The declarative value layer (`Figure` and `Axes`)

A `Figure` is an immutable struct holding an array of `Axes`; an `Axes` is an immutable struct holding an array of marks (`Array[mark.Mark]`, the structural interface). Every `with_*` method answers a new struct and leaves the receiver unchanged. `Canvas` is built on top of these same values, and `plot.stat` / root dataset functions answer `Figure` or `Axes` values of this layer.

Constructors and render entry points at the `plot` root:

```emo
def figure() Figure
def axes() Axes
def svg(fig Figure) String
def terminal(fig Figure) String
def png(fig Figure) Bytes
```

- `figure()` answers the default figure: `theme()` dimensions (`640 × 480`), empty figure title, default light theme, one default `axes()` inside a `(1, 1)` grid, `share = Share.all`, `shared_legend = false`.
- `axes()` answers a default axes: `x_label = ""`, `y_label = ""`, `Scale.linear` on both axes, `Domain.auto` on both axes, `legend = true`, `title = ""`, `marks = []`, `grid = true`.

`Figure` fields and methods:

- Fields: `width Float64`, `height Float64`, `title String`, `theme Theme`, `axes Array[Axes]`, `grid (Int64, Int64)` (rows, columns), `share Share`, `shared_legend Bool`.
- Methods (all return a new `Figure` except `to_*`):

```emo
def with_title(t String) Figure
def with_size(w Float64, h Float64) Figure
def with_theme(t Theme) Figure          // swaps theme and recolors palette-slot marks
def with_grid(rows Int64, cols Int64) Figure
def with_axes(a Array[Axes]) Figure
def with_added_axis(ax Axes) Figure     // appends one Axes; grows grid rows if full
def with_share(s Share) Figure
def with_shared_legend(on Bool) Figure
def to_svg() String
def to_terminal() String
def to_png() Bytes
```

`with_added_axis(ax)` appends to `self.axes` and, only when the new axis count exceeds `grid_rows × grid_cols`, grows `grid_rows` to `ceil(count / cols)` while keeping `cols` unchanged. `Figure.new(...)` is also public (`init` takes `width`, `height`, `title`, `theme`, `axes`, `grid`, `share`, `shared_legend` in that order), though `figure()` plus `with_*` is the idiomatic starting point.

`Axes` fields and methods:

- Fields: `x_label String`, `y_label String`, `x_scale Scale`, `y_scale Scale`, `x_domain (Domain, Float64, Float64)`, `y_domain (Domain, Float64, Float64)` (tag `Domain.auto` or `Domain.fixed` plus low and high), `legend Bool`, `title String`, `marks Array[mark.Mark]`, `grid Bool`.
- Methods (all return a new `Axes`):

```emo
def with_x_label(s String) Axes
def with_y_label(s String) Axes
def with_x_scale(s Scale) Axes
def with_y_scale(s Scale) Axes
def with_x_domain(a Float64, b Float64) Axes
def with_y_domain(a Float64, b Float64) Axes
def with_auto_domain() Axes         // both x and y back to Domain.auto
def with_marks(m Array[mark.Mark]) Axes  // replace the whole mark array
def with_mark(m mark.Mark) Axes          // append one mark at the end
def with_legend(on Bool) Axes
def with_grid(on Bool) Axes
def with_title(s String) Axes
```

Draw order is `marks` array order. Lower marks draw first and later marks paint over them; there is no separate z-order field. Gridlines always draw behind all marks, and the legend draws last on top.

### Domain inference and scales

Domains resolve per panel at render time:

- Linear x with `Domain.auto` spans the raw `[min, max]` of every mark's `x_min`/`x_max`. Linear y with `Domain.auto` spans from the minimum `y_min` up to `scale.nice_ceil(max_y_max)` (a nice-number ceiling); when there are no marks, domains default around `(0.0, 1.0)`.
- Under `Scale.log`, auto domains snap down and up to enclosing powers of ten, ticks are log ticks at decade positions (`1`, plus `2` and `5` steps when spanning two decades or fewer), and any nonpositive data minimum or fixed domain bound raises with a `plot:` message.
- `Domain.fixed` (set by `with_x_domain`/`with_y_domain`) carries the caller's two ends verbatim, checks `lo < hi` at render time (raising otherwise), and ticks within those fixed ends.
- Ticks on a linear axis use `scale.ticks(lo, hi, 5)`. Numeric tick labels go through `tick_text(x)`: a value equal to its floor prints without `.0` (for example `"2"`), and other values use float `to_string()`.

A fixed domain carries the caller's ends verbatim and clips what falls outside — data past the rectangle no longer spills across neighboring panels or labels:

```emo
const fixed_ax = plot.axes().with_x_label("Year").with_y_label("Revenue").with_y_domain(40.0, 80.0).with_marks([
  plot.mark.line([2020.0, 2021.0, 2022.0, 2023.0], [42.0, 51.0, 47.0, 62.0])
])
```

### Pixel-space clipping

Marks never draw their data geometry outside the panel's plot rectangle. Clipping happens in pixel space after the data-to-pixel mapping (`DrawContext.px` and `py`), implemented in `internal/clip.emo` and called by every built-in mark:

- Polyline segments (`Line`, `Point`) use Liang-Barsky segment clipping; a segment with both endpoints inside is emitted with its exact original coordinates.
- Marker stamps (`Scatter`, `Line`, `Strip`, `Point`, box fliers) draw only when the marker center lies inside the rectangle.
- Bars and histogram cells (`Bar`, `Hist`, `BoxPlot` boxes, `Heatmap` cells) clip rectangle extents to the plot box; a rectangle already inside is emitted unchanged.
- Filled polygons (`Area`, `Band`, `Violin`) use Sutherland-Hodgman half-plane clipping and draw only when three or more vertices survive.

The inside fast paths leave geometry already inside the plot box untouched, which keeps auto-domain figures byte-for-byte identical to the unclipped golden output. Spines, ticks, tick labels, axis labels, titles, and legends are chrome and draw outside the data rectangle by design. `Annotation` text and its arrow are placed directly in pixel space from their mapped data coordinates so a text label outside a tight fixed domain is still reachable.

### Categorical faces and axis labeling

A mark communicates categorical positions through `bands()` (band count) and `x_labels()` / `y_labels()`. When an axis is not log-scaled and the first mark carrying non-empty `x_labels()` has `bands() > 0`, the x axis places ticks at band centers `0.5, 1.5, ...` and prints those labels instead of numbers. The same rule on y uses the first mark with non-empty `y_labels()` (the `Heatmap` mark's row names). If multiple marks supply categorical labels on an axis, the first one in mark order owns that axis's tick labels.

### Gridlines, titles, and legends

- Gridlines draw at the resolved x and y tick positions when both `ax.grid` and `theme.grid.visible` are true, styled by `theme.grid.color`, `width`, and `dash` (`mark.dash_array` converts the dash enum to a stroke pattern).
- The figure `title` draws once above the grid at `(64.0, 30.0)` in `theme.title` style (`size`, `anchor`, `weight`, `color`). Each panel's `Axes.title` draws centered over its plot area in `theme.label` style.
- Axis labels use `theme.axis.label_size`; the x label centers below the tick labels and the y label sits above the left spine in horizontal text.
- Per-panel legend: drawn when `ax.legend` is true and at least one mark has a non-empty `legend_label()`. It sits in the panel's top-right corner inset by `theme.spacing`, filled with `theme.background`, rows `20.0` pixels tall, each with the family's `legend_sample` swatch and the label text. Only marks with non-empty labels appear, in marks array order.
- Shared figure legend: drawn when `fig.shared_legend` is true and at least one labeled mark exists, at the right of the figure beside the first row. Entries are deduplicated by label across panels in first-appearance order. Since the package has no font metrics, legend widths estimate per-character advance (`26 + 7 × characters` plus padding), which can be approximate for wide glyphs.

### Themes, palettes, and colormaps

A `Theme` is a value on `Figure.theme` (`Theme` struct fields, all public):

- `background` and `foreground` (`(Int64, Int64, Int64)` inks).
- `grid` (`GridStyle`), `axis` (`AxisStyle`), `title` and `label` (`TextStyle`).
- `palette` (`Palette`) and `cmap` (`Colormap`).
- `spacing Float64` (panel gap, legend inset, and shared-legend gutter base) and `width Float64`, `height Float64` (used by `figure()`).

Constructors and `with_*` methods:

```emo
def theme() Theme
def dark_theme() Theme

// Theme methods (each returns a new Theme):
// with_background, with_foreground, with_grid, with_axis, with_title,
// with_label, with_palette, with_cmap, with_spacing, with_size(w, h)

def grid_style() GridStyle
// GridStyle fields: color, width, dash, visible
// GridStyle methods: with_color, with_width, with_dash, with_visible

// AxisStyle fields: color, width, tick_len, label_size
// AxisStyle methods: with_color, with_width, with_tick_len, with_label_size

// TextStyle fields: color, size, anchor (Anchor), weight (Weight)
// TextStyle methods: with_color, with_size, with_anchor, with_weight

def palette() Palette
// Palette methods: color(i Int64), with_colors(cs Array[(Int64, Int64, Int64)])

def viridis() Colormap
def sequential() Colormap
def diverging() Colormap
// Colormap methods: at(t Float64), with_stops(ss)
```

- `Palette.color(i)` wraps modulo the palette length (`i % length`). An empty color list raises in `Palette.new` / `with_colors`. The default `palette()` is `[(47, 111, 179), (192, 57, 43), (85, 168, 104), (230, 145, 56), (148, 103, 189)]`.
- `Colormap` stores stops `(position, color)` with positions in `0.0..1.0` and strictly ascending order; `init`/`with_stops` raises on an empty list, out-of-range position, or non-ascending pair. `at(t)` clamps `t` to `0.0..1.0` and linearly interpolates RGB channels between bracketing stops (rounding to integer channels). The three built-in colormaps approximate viridis, blue-sequential, and red-blue diverging ramps with five stops each.
- `dark_theme()` keeps the same palette and viridis colormap but sets dark background `(24, 26, 32)`, light foreground inks, and dark-appropriate grid, spine, title, and label styles. `figure()` uses `theme()`; `theme.width`/`height` default to `640.0`/`480.0`, refined via `Theme.with_size` (which sets figure defaults only when used on a `figure()`'s initial theme or explicitly via `Figure.with_size`).

Palette slot recoloring rules (how `with_theme` interacts with marks):

- Five style structs carry a `palette_idx Int64` field beside `color`: `BarStyle`, `LineStyle`, `ScatterStyle`, `AreaStyle`, and `HistStyle`. Their factories (`bar_style()`, `line_style()`, etc.) set `palette_idx: -1` (literal `color` is drawn) and `with_color` keeps `-1`.
- `style.with_palette_slot(i, c)` sets `palette_idx: i` and stores `c` as the current fallback color. `Figure.with_theme(t)` and `Canvas.set_theme(t)` walk all marks on the figure (or canvas) and, for marks of those five families with `palette_idx >= 0`, set `color` to `t.palette.color(palette_idx)`. Legend swatches use the same `style.color`, so legend colors update together with marks.
- Dataset charts assign `palette_idx` to label-channel group colors; `Canvas` assigns it to auto-cycled series. Explicit `with_color` or handle `.color` sets `palette_idx` back to `-1`, protecting user-specified colors.
- Colors derived from a colormap rather than a palette — numeric `color` channel per-point colors in `Scatter.colors` and pre-colored `Heatmap.colors` — are computed at mark construction time and are not re-resolved on `with_theme`.

### Panel grid and sharing rules

`Figure.grid` (`(rows, cols)`) lays out panels in row-major order separated by `theme.spacing`, inside `fig.width × fig.height` minus the shared legend width. Tail cells beyond `axes.length()` stay empty background. If `axes.length() > rows * cols` or `rows < 1` or `cols < 1`, rendering raises. `Figure.with_axes` replaces the axes list without growing the grid; use `with_added_axis` when incremental growth is wanted.

An `Axes` with `marks.length() == 0` is a blank cell: `render` skips drawing its grid, frame, ticks, and labels entirely and excludes it from shared domain unions. `Share.all` unions the resolved domains of the non-blank panels per axis within one coordinate family — fixed domains stay pinned to their panels, categorical panels union with categorical ones, continuous with continuous — and draws each panel on its family's union; `Share.none` keeps each panel's own domain. Matrix dataset charts set `Share.none` on their generated figure.

A hand-built grid assembles its own axes and hands them to the figure:

```emo
const quarters = ["Q1", "Q2", "Q3", "Q4"]
const units_ax = plot.axes().with_x_label("Quarter").with_y_label("Units").with_marks([plot.mark.bar(quarters, [20.0, 28.0, 26.0, 34.0])])
const revenue_ax = plot.axes().with_x_label("Quarter").with_y_label("Revenue").with_marks([plot.mark.bar(quarters, [180.0, 220.0, 190.0, 260.0])])
const costs_ax = plot.axes().with_x_label("Quarter").with_y_label("Costs").with_marks([plot.mark.bar(quarters, [120.0, 160.0, 140.0, 190.0])])

plot.svg(plot.figure().with_title("Quarterly review").with_grid(2, 2).with_axes([units_ax, revenue_ax, costs_ax]))
```

Every dataset chart also has a single-panel `*_axes` form that answers the `Axes` alone — same table, same channels, one axes instead of a figure — ready for a grid slot:

```emo
const ax = plot.scatter_axes(meals, { "x": "bill", "y": "tip", "color": "day" }).with_title("Weekend bills")
plot.svg(plot.figure().with_axes([ax]))
```

## Tables and missing numbers

A `Table` is the package's minimal columnar table — deliberately not a data-frame. Numeric and categorical columns live separately and share one row count `rows Int64`:

- Numeric columns: `Map[String, Array[Float64]]` in `t.numbers`, each paired with a parallel `Array[Presence]` in `t.presence` (`Presence.present` or `Presence.absent`).
- Label columns: `Map[String, Array[String]]` in `t.labels`.
- Reads: `t.number(name) Array[Float64]`, `t.presence(name) Array[Presence]`, `t.label(name) Array[String]`. Reading a name under the wrong kind, or a name the table does not carry, raises with a message naming the column.

Missing numbers are presence tags rather than `NaN` (the BEAM/Erlang lineage of the language cannot carry NaN floats; keeping presence explicit makes missingness a typed value). Statistics and dataset charts skip rows where any required numeric input has `Presence.absent`. `plot.observed(numbers, presence)` filters a numeric array to its `present` entries (and raises if the two array lengths disagree).

Building a `Table` with validation:

```emo
def table(numbers Map[String, Array[Float64]], labels Map[String, Array[String]]) Table
def table_missing(
  numbers Map[String, Array[Float64]],
  presence Map[String, Array[Presence]],
  labels Map[String, Array[String]]) Table
def table_builder() TableBuilder
```

`table` builds all-present presence arrays for every numeric column. `table_missing` checks: no column name appears in both `numbers` and `labels`, every numeric column has a presence entry, no presence entry lacks a numeric column, and every numbers/presence pair and label array has the same length (first column length is the row count). Any violation raises — a hand-built table literal is programmer intent, so a shape mismatch is a contract bug, not a recoverable parse error.

`TableBuilder` (created with `plot.table_builder()` or `TableBuilder.new()`) collects columns method by method and returns `self`:

```emo
def num(name String, values Array[Float64]) TableBuilder
def num_missing(name String, values Array[Float64], present Array[Presence]) TableBuilder
def cat(name String, labels Array[String]) TableBuilder
def build() Table
```

`build()` copies explicit presence arrays, synthesizes all-present arrays for numeric columns without one, and delegates to `table_missing` for all validation and raises. Calling `.cat` and `.num` with the same name is caught at `build()` because the name lands in both maps.

A `table` call reads like the data it builds — `meals` here carries three numeric columns and two label columns over four rows:

```emo
const meals = plot.table(
  { "bill": [16.99, 10.34, 21.01, 23.68], "tip": [1.01, 1.66, 3.50, 3.31], "party": [2.0, 3.0, 2.0, 4.0] },
  { "day": ["Sun", "Sat", "Sun", "Sat"], "time": ["Dinner", "Dinner", "Lunch", "Dinner"] }
)
```

Reads go through the column's kind — `rows` is the row count:

```emo
meals.rows                    // 4
meals.number("bill")          // the numeric column's values
meals.presence("bill")        // the parallel presence array
meals.label("day")            // the categorical column's values
```

Column helpers on `Table` that also serve callers directly:

- `plot.channel_colors(t, name, theme) Array[(Int64, Int64, Int64)]` — resolves one column's per-row colors using `theme`. A numeric column normalizes its observed `present` values over their span (or `0.0` when `hi == lo` or an entry is `absent`) and reads `theme.cmap`; a label column maps each level's sorted position through `theme.palette.color`. Unknown column raises, and a numeric column with no present values raises.

## Channels and `plot.stat`

Eight channel words exist: `x`, `y`, `color`, `size`, `marker`, `dash`, `facet_row`, `facet_col`. Channel values are column names only — a constant value belongs in a style, not a channel.

Two ways to pass channels:

1. `Channels` via `plot.channels()` (`Channels.new()`), chainable with `.to_map()` for converting to a map:

```emo
def channels() Channels
// Channels methods (all return self):
// x(name), y(name), color(name), size(name), marker(name), dash(name),
// facet_row(name), facet_col(name), to_map() Map[String, String]
```

A misspelled method such as `.colour("day")` fails to compile. `to_map()` answers a fresh `Map` copy. The `plot.stat` module functions take `(t Table, ch Channels)`:

```emo
// In plot.stat (external signatures; `plot.` qualifier names the root module):
def scatter(t Table, ch Channels) Figure
def line(t Table, ch Channels) Figure
def reg(t Table, ch Channels) Figure
def hist(t Table, ch Channels) Figure
def kde(t Table, ch Channels) Figure
def ecdf(t Table, ch Channels) Figure
def box(t Table, ch Channels) Figure
def violin(t Table, ch Channels) Figure
def bar(t Table, ch Channels) Figure
def count(t Table, ch Channels) Figure
def strip(t Table, ch Channels) Figure
def point(t Table, ch Channels) Figure
def heatmap(t Table, ch Channels) Figure
def clustermap(t Table, ch Channels) Figure
```

Each has an `Axes`-returning twin with `_axes` appended to its name and the same parameters (`plot.stat.scatter_axes(t, ch) plot.Axes`, `plot.stat.line_axes`, and so on through `clustermap_axes`). In source signature form each is `def <name>(t plot.Table, ch plot.Channels) plot.Figure` and `def <name>_axes(t plot.Table, ch plot.Channels) plot.Axes`.

2. `Map[String, String]` via the original root functions, unchanged for compatibility: `plot.scatter(t Table, ch Map[String, String]) Figure` for each of the same 14 names (`plot.line`, `plot.reg`, `plot.hist`, `plot.kde`, `plot.ecdf`, `plot.box`, `plot.violin`, `plot.bar`, `plot.count`, `plot.strip`, `plot.point`, `plot.heatmap`, `plot.clustermap`) and root `*_axes` forms (`plot.scatter_axes`, `plot.line_axes`, ..., `plot.clustermap_axes`). Two extra root helpers expose the dispatch directly: `plot.panel_axes(kind String, t Table, ch Map[String, String]) Axes` (builds one un-faceted panel for a chart kind name) and `plot.faceted(t Table, ch Map[String, String], kind String) Figure` (runs the faceting assembler for `kind`).

The two forms answer the same figure — `to_map()` does the converting:

```emo
const ch = plot.channels().x("bill").y("tip").color("day").size("party")
const f1 = plot.stat.scatter(meals, ch)
const f2 = plot.scatter(meals, ch.to_map())   // identical Figure
```

Channel validation differs only in where typos are caught: `Channels` catches invalid channel *names* at compile time, while a `Map` checks keys at runtime through `internal.channels.check` (unknown word or channel not read by that family raises). Both check column kinds, required channels, and row shapes at build time. A `Channels` value not listing a required channel still raises at chart build time because the channel is absent.

What channels each dataset chart reads (`r` = required, `o` = optional, `-` = not read and raises if supplied on a Map):

| Chart | `x` | `y` | `color` | `size` | `marker` / `dash` | `facet_row` / `facet_col` |
|---|---|---|---|---|---|---|
| `scatter` | r (number) | r (number) | o (number or label) | o (number) | `marker` o (label), `dash` - | o (label) |
| `line` | r (number) | r (number) | o (label) | - | `marker` o, `dash` o (labels) | o (label) |
| `reg` | r (number) | r (number) | - | - | - | o (label) |
| `hist`, `kde`, `ecdf` | r (number) | - | o (label) | - | - | o (label) |
| `box`, `violin` | r (label) | r (number) | - | - | - | o (label) |
| `bar` | r (label) | r (number) | - | - | - | o (label) |
| `count` | r (label) | - | - | - | - | o (label) |
| `strip` | r (label) | r (number) | o (label) | - | - | o (label) |
| `point` | r (label) | r (number) | - | - | - | o (label) |
| `heatmap`, `clustermap` | - | - | - | - | - | o (label) |

Column kind mismatches (for example a number column in `color` for `line`, or a number column in `x` for `box`) raise through `Table`'s kind checks.

Grouping levels and aesthetic order are deterministic everywhere:

- Label levels are deduplicated and sorted by UTF-8 byte order (lexicographic byte comparison). Facet levels are also byte-sorted.
- In `scatter`, `line`, `strip`, `hist`, `kde`, and `ecdf`, grouping by `color` (label column), `marker`, and `dash` forms a cross-product of levels in ascending flattened key order. One mark is emitted per populated group; an ungrouped chart emits one mark.
- A group's legend label joins the levels of active grouping channels with `", "`, skipping duplicate text (`label_with`), and sets that label on the mark's style so the legend lists it. `box`, `violin`, `bar`, `count`, and `point` do not read color grouping for legend entries (single mark without a label unless built directly in `plot.mark`).
- Helper constants and level cyclers: `plot.marker_at(i)` cycles `circle, square, triangle, diamond, cross, plus` by `i % 6`; `plot.dash_at(i)` cycles `solid, dashed, dotted, dash_dot` by `i % 4`.

## Dataset chart families

The rules below apply identically to `plot.stat.<kind>` and root `plot.<kind>`. Every `Table` chart returns a complete `Figure` (or one `Axes` via `*_axes`). Group colors resolve against the default `theme()` palette/colormap when the marks are built and carry palette slots so `with_theme` recolors label-group colors afterward.

### Relational charts: `scatter`, `line`, `reg`

- Rows where either `x` or `y` is `absent` drop out before grouping; if no drawable rows remain, the chart raises.
- `scatter`: a label `color` column splits rows into one series per level colored from `theme.palette` by sorted level position; a numeric `color` column keeps one mark (per grouping if combined with `marker`) and colors each point through `channel_colors` (theme colormap over the full column's observed span). `size` normalizes observed values over `[min, max]` and scales each point's size between `0.5 × base` and `1.5 × base` (with `0.5 + fraction` factor; `base` is `scatter_style().size`, `6.0`; a constant size column sits at factor `0.5`). `marker` picks one of six marker shapes per level. The x and y axis labels default to the column names. `scatter` does not set a legend by default unless group labels exist — labeled group marks produce a legend because `Axes.legend` defaults to true.
- `line`: one polyline per grouping level, drawn in the table's own row order (rows are never sorted by x). Color, marker stamp, and dash pattern each come from the level's sorted position when `color`, `marker`, and `dash` are mapped label columns. Labels default to the column names.
- `reg`: ungrouped single-panel fit (faceting still splits it into panels). Fits OLS over kept `x`/`y` pairs, draws the 95% confidence band (50 grid points across `[xlo, xhi]`, drawn first as a `Band` mark labeled `"95% band"`), then the points (unlabeled `Scatter`), then the fit line (`Line` labeled `"fit"`). Needs at least two drawable rows.

`scatter` over `meals` — one series per `day`, each point sized by `party`:

```emo
plot.svg(plot.scatter(meals, { "x": "bill", "y": "tip", "color": "day", "size": "party" }))
```

`line` draws one series per `region`, in the table's own row order:

```emo
const regions = plot.table(
  { "quarter": [1.0, 2.0, 3.0, 4.0, 1.0, 2.0, 3.0, 4.0], "revenue": [12.0, 18.0, 15.0, 24.0, 9.0, 11.0, 16.0, 14.0] },
  { "region": ["west", "west", "west", "west", "east", "east", "east", "east"] }
)
plot.svg(plot.line(regions, { "x": "quarter", "y": "revenue", "color": "region", "dash": "region" }))
```

`reg` fits `score` against `hours` and draws the band under the points:

```emo
const study = plot.table(
  { "hours": [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], "score": [52.0, 55.0, 61.0, 64.0, 66.0, 71.0, 74.0, 77.0] },
  {}
)
plot.svg(plot.reg(study, { "x": "hours", "y": "score" }))
```

### Distribution charts: `hist`, `kde`, `ecdf`, `box`, `violin`

- `hist`: requires numeric `x`, optional label `color` (a numeric `color` raises). All groups share the overall observed `[min, max]` grid and bin count `max(1, ceil(sqrt(total_kept_rows)))` so levels compare on one histogram scale; each group is a `Hist` mark colored from the palette by group level and labeled with the level. Y label defaults to `"count"`.
- `kde`: requires numeric `x`, optional label `color`. Per group, computes Silverman's bandwidth rule, builds a 100-point density grid from `lo - 3h` to `hi + 3h`, and draws a `Line` styled from the group palette slot. A group whose values are constant has zero spread and raises. Y label defaults to `"density"`.
- `ecdf`: requires numeric `x`, optional label `color`. Per group, sorts values and draws a staircase polyline through each value's cumulative proportion (`proportion` on y).
- `box`: requires label `x` (a numeric `x` raises) and numeric `y`; does not read `color`. Levels come from the label values on rows with present `y` (byte-sorted); a level with no kept rows never appears. Computes Tukey statistics per level and emits one `BoxPlot` mark. Y label is the `y` column name.
- `violin`: requires label `x` and numeric `y`; does not read `color`. Per level, computes Silverman KDE over `lo - 3h` to `hi + 3h` at 100 points and normalizes every density by the maximum density across the whole row so violin widths compare. A level whose `y` values have zero standard deviation or zero IQR raises. Emits one `Violin` mark.

One table, five charts — the exam scores split by class:

```emo
const exam = plot.table(
  { "score": [62.0, 70.0, 75.0, 81.0, 88.0, 58.0, 66.0, 73.0, 55.0, 68.0, 77.0, 83.0] },
  { "class": ["A", "A", "A", "A", "A", "A", "B", "B", "B", "B", "B", "B"] }
)
plot.svg(plot.hist(exam, { "x": "score", "color": "class" }))
plot.svg(plot.kde(exam, { "x": "score", "color": "class" }))
plot.svg(plot.ecdf(exam, { "x": "score", "color": "class" }))
plot.svg(plot.box(exam, { "x": "class", "y": "score" }))
plot.svg(plot.violin(exam, { "x": "class", "y": "score" }))
```

### Categorical charts: `bar`, `count`, `strip`, `point`

All four require label `x` — a numeric `x` column raises (unlike `Canvas.bar`, which takes any `Array[String]` labels directly).

- `bar`: requires numeric `y` and aggregates each level's observed `y` values to their **mean**, producing `mark.bar(levels, means)` (one bar per sorted level). Y label is the `y` column name.
- `count`: needs no `y`; counts rows per sorted level of `x` and draws `mark.bar(levels, counts)` with y label `"count"`. A zero-row label column raises.
- `strip`: requires numeric `y`, optional label `color`. Draws raw observations at their band centers unjittered and in original row order (overlapping points are kept as data), split into one `Strip` mark per `color` level colored and labeled by level. Y label is the `y` column name.
- `point`: requires numeric `y`, computes per-level means like `bar`, and draws a `Point` mark connecting those means in sorted band order with a `circle` marker (`point_style`). Y label is the `y` column name.

The revenue table behind all four:

```emo
const regions = plot.table(
  { "revenue": [12.0, 9.0, 18.0, 11.0, 15.0, 16.0, 24.0, 14.0] },
  { "region": ["west", "east", "west", "east", "west", "east", "west", "east"],
    "kind": ["store", "store", "online", "online", "store", "online", "online", "store"] }
)
plot.svg(plot.bar(regions, { "x": "region", "y": "revenue" }))
plot.svg(plot.count(regions, { "x": "region" }))
plot.svg(plot.strip(regions, { "x": "region", "y": "revenue", "color": "kind" }))
plot.svg(plot.point(regions, { "x": "region", "y": "revenue" }))
```

### Matrix charts: `heatmap` and `clustermap`

`heatmap` and `clustermap` read the whole `Table` as a matrix rather than `x`/`y` channels — pass `plot.channels()` (or `{}` for root map forms):

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18], "beta": [0.41, 1.00, 0.55], "gamma": [0.18, 0.55, 1.00] },
  { "row": ["alpha", "beta", "gamma"] }
)
plot.svg(plot.stat.heatmap(corr, plot.channels()))
plot.svg(plot.heatmap(corr, {}))   // identical map-form call
```

- Columns of the matrix are the table's numeric columns in `Map.keys()` order; a table with no numeric columns raises. Rows are the table's rows; zero rows raises.
- Row names come from the table's label columns excluding facet columns: **exactly one** remaining label column names the rows; with zero or more than one, row names default to `"1"`, `"2"`, ... . Column names are the numeric column names.
- Each cell's value is normalized over the whole matrix's observed span (`[min, max]`, or low end when constant) and colored through `theme.cmap` (viridis by default) into a pre-colored `Heatmap` mark. Both axes show category labels (column names on x, row names on y), not numbers, with domains fixed to `0..nc` and `0..nr`.
- `clustermap` reorders rows and columns independently by average-linkage clustering over Euclidean distances (`internal.stats.cluster_order`), so similar rows and columns sit next to each other. The dendrogram trees are not drawn — the reordered grid is the output.
- Generated matrix figures set `with_share(Share.none)` (each cell grid keeps its own extent rather than sharing a union domain) and turn off faceted sub-panel legends like other charts when faceted.

### Faceting

Every `Table` chart family reads `facet_row` and `facet_col` label channels:

```emo
plot.stat.scatter(meals, plot.channels().x("bill").y("tip").color("day").facet_col("time"))
plot.stat.hist(exam, plot.channels().x("score").facet_row("class"))
```

Behavior of `faceted`:

- Facet columns must be label columns; a numeric facet column raises.
- Row levels of `facet_row` form grid rows (`1` when `facet_row` unused) and levels of `facet_col` form grid columns (`1` when unused). Grid layout is `rows × cols` in sorted level order. One facet alone gives a `1 × N` or `N × 1` strip.
- Each cell filters the table to the rows matching its level pair (`rows_of`). An empty combination produces an `Axes` with zero marks (its `title` field is set and `legend` is false); `render` skips zero-mark panels entirely, so the cell draws as an empty background area and stays out of domain unions. Non-empty cells build the chart's single-panel `Axes` over the subtable and set `with_legend(false)`.
- Panel titles label the levels as `"<facet_row_name> = <level>"`, `"<facet_col_name> = <level>"`, or both joined by `", "` (`time = Lunch`, `day = Sun, time = Lunch`) on every cell that has marks to draw.
- Axis labels sit only on the outer edge of non-blank cells: the x label on the bottom row (`ri == nr - 1`), the y label on the first column (`ci == 0`), and empty on interior edges.
- The figure keeps `Share.all` (domain union across non-blank cells) except matrix charts, which force `Share.none`. It turns on `shared_legend(true)`, so one legend at the figure's right lists every group label once across all panels (first appearance in panel order).
- Group levels for `color`/`marker`/`dash` are computed inside each panel over that subtable's drawable rows and sorted by byte order. When every level is present in every panel, a level maps to the same palette slot everywhere; if a level is absent from one panel, the remaining levels in that panel take consecutive sorted positions in that panel's palette mapping. When global level-to-color identity matters even with missing combinations, assign explicit per-series colors through `plot.mark` marks or `Canvas` handles.

## The mark layer (`plot.mark`)

Marks are values in `plot.mark` that implement `Mark` and draw themselves into an `Axes`. They take explicit coordinate arrays (no `Table`, no `Channels`), carry a default style from their family factory, and refine through `with_style` or per-field `with_*` methods — all returning new values, never mutating. Draw order is the order marks appear in `Axes.marks`.

```emo
// Mark factory and style factory entry points:
def bar(labels Array[String], values Array[Float64]) Bar
def bar_style() BarStyle

def line(x Array[Float64], y Array[Float64]) Line
def line_style() LineStyle

def scatter(x Array[Float64], y Array[Float64]) Scatter
def scatter_style() ScatterStyle

def area(x Array[Float64], y Array[Float64]) Area
def area_style() AreaStyle

def hist(values Array[Float64], bins Int64) Hist
def hist_style() HistStyle
def bin_index(v Float64, lo Float64, span Float64, bins Int64) Int64

def band(xs Array[Float64], lo Array[Float64], hi Array[Float64]) Band
def band_style() BandStyle

def box(labels Array[String], lows Array[Float64], q1s Array[Float64], medians Array[Float64], q3s Array[Float64], his Array[Float64], flier_xs Array[Float64], fliers Array[Float64]) BoxPlot
def box_style() BoxStyle

def violin(labels Array[String], points Int64, xs Array[Float64], density Array[Float64]) Violin
def violin_style() ViolinStyle

def strip(labels Array[String], xs Array[Float64], ys Array[Float64]) Strip
def point(labels Array[String], xs Array[Float64], ys Array[Float64]) Point
def point_style() LineStyle

def text(x Float64, y Float64, body String) TextMark
def annotate(x Float64, y Float64, tx Float64, ty Float64, body String) Annotation
```

`Heatmap` has no factory function of its own — construct `plot.mark.Heatmap.new(col_names: ..., row_names: ..., values: ..., colors: ...)` or use `plot.stat.heatmap` / `heatmap_axes`, which also set the matching domains.

Mark pass-through methods (`with_style(s)` also exists on every mark except `Heatmap`, `TextMark`, and `Annotation`):

| Mark struct | Per-field `with_*` copy methods (plus `with_style`) |
|---|---|
| `Bar` | `with_color`, `with_width`, `with_label` |
| `Line` | `with_color`, `with_width`, `with_dash`, `with_marker`, `with_marker_size`, `with_label` |
| `Scatter` | `with_color`, `with_size`, `with_marker`, `with_label`, `with_colors`, `with_sizes` |
| `Area` | `with_color`, `with_edge_color`, `with_edge_width`, `with_label` |
| `Hist` | `with_color`, `with_edge_color`, `with_edge_width`, `with_label` |
| `Band` | `with_color`, `with_label` |
| `BoxPlot` | `with_color`, `with_edge_color`, `with_edge_width`, `with_width`, `with_label` |
| `Violin` | `with_color`, `with_width`, `with_label` |
| `Strip` | `with_color`, `with_size`, `with_marker`, `with_label` |
| `Point` | `with_color`, `with_width`, `with_dash`, `with_marker`, `with_label` |
| `TextMark` | `with_color`, `with_size` (no `with_style`; construct via `TextMark.new` for `anchor`) |
| `Annotation` | `with_color`, `with_size` (no `with_style`) |
| `Heatmap` | none (fixed pre-colored cells) |

Style factories and their style methods (all `with_*` on styles return a new style struct):

| Style factory | Fields (with defaults) | `with_*` methods |
|---|---|---|
| `bar_style()` | `color (47,111,179)`, `width 0.8`, `opacity 1.0`, `label ""`, `palette_idx -1` | `with_color`, `with_palette_slot`, `with_width`, `with_label` |
| `line_style()` | `color (192,57,43)`, `width 1.5`, `dash Dash.solid`, `marker Marker.none`, `marker_size 6.0`, `opacity 1.0`, `label ""`, `palette_idx -1` | `with_color`, `with_palette_slot`, `with_width`, `with_dash`, `with_marker`, `with_marker_size`, `with_opacity`, `with_label` |
| `scatter_style()` | `color (85,168,104)`, `size 6.0`, `marker Marker.circle`, `opacity 1.0`, `label ""`, `palette_idx -1` | `with_color`, `with_palette_slot`, `with_size`, `with_marker`, `with_opacity`, `with_label` |
| `area_style()` | `color (148,103,189)`, `edge_color (74,51,95)`, `edge_width 0.0`, `opacity 1.0`, `label ""`, `palette_idx -1` | `with_color`, `with_palette_slot`, `with_edge_color`, `with_edge_width`, `with_opacity`, `with_label` |
| `hist_style()` | `color (230,145,56)`, `edge_color (255,255,255)`, `edge_width 1.0`, `opacity 1.0`, `label ""`, `palette_idx -1` | `with_color`, `with_palette_slot`, `with_edge_color`, `with_edge_width`, `with_opacity`, `with_label` |
| `band_style()` | `color (226,233,240)`, `opacity 1.0`, `label ""` | `with_color`, `with_opacity`, `with_label` |
| `box_style()` | `color (47,111,179)`, `edge_color (34,34,34)`, `edge_width 1.0`, `width 0.5`, `opacity 1.0`, `label ""` | `with_color`, `with_edge_color`, `with_edge_width`, `with_width`, `with_opacity`, `with_label` |
| `violin_style()` | `color (85,168,104)`, `width 0.9`, `opacity 1.0`, `label ""` | `with_color`, `with_width`, `with_label` |

`point_style()` returns a `LineStyle` with `color (47, 111, 179)`, `width 1.5`, `dash Dash.solid`, `marker Marker.circle`, `marker_size 6.0`, `opacity 1.0`, `label ""`, `palette_idx -1`.

What each mark draws and validates:

- **`Bar`** (`Bar.new(labels, values, style)`): bars on the categorical face. Bar centers map through `ctx.px(i + 0.5)` and each bar's pixel width is `style.width * (ctx.plot_w / values.length())`, so pairing `Bar` with the auto x domain (`0..n`) is the intended use. `bands()` is `values.length()`, `x_labels()` is `labels`, and `y_min` includes `0.0`. The low-level `mark.bar` factory itself does not check `labels.length() == values.length()` (use `Canvas.bar` for that check at call time).
- **`Line`**: stroked segments between consecutive `(x[i], y[i])` plus marker stamps at points; segments are Liang-Barsky clipped, off-plot markers skipped. Factory raises if `x` and `y` lengths differ.
- **`Scatter`**: stamps markers only, no connecting lines. `style.marker` defaults to `circle`; `colors` and `sizes` override `style.color` and `style.size` per index (points beyond an override array's length use the style field). `x_min`/`x_max`/`y_min`/`y_max` compute extrema over `x` and `y` (empty array yields `0.0`). Factory raises on unequal `x`/`y` lengths.
- **`Area`**: closed polygon from polyline down to baseline `y = 0.0` (negative values dip below the baseline), filled with `style.color`; when `style.edge_width > 0.0`, strokes the polyline with `edge_color` and `edge_width`. Polygon clipped with Sutherland-Hodgman. Factory raises on unequal `x`/`y` lengths.
- **`Hist`**: carries pre-counted `counts`, origin `lo`, and bin `width` (`Hist.new(counts: ..., lo: ..., width: ..., style: ...)` or `mark.hist(values, bins)` which counts raw values). `mark.hist` raises on `bins < 1`; `bin_index` maps a value to `floor((v - lo)/span * bins)` clamped to `0 .. bins-1` (zero span maps to the last bin). Bars tile from baseline `0.0`; `edge_width > 0.0` outlines each bar with `edge_color`.
- **`Band`**: filled polygon formed by upper curve forward and lower curve backward. Factory checks `lo.length() == xs.length() == hi.length()`, `xs.length() >= 2`, and strictly ascending `xs` (`xs[i] > xs[i-1]`); otherwise raises.
- **`BoxPlot`**: per label at band center: lower and upper whiskers, filled quartile box from `q1` to `q3`, median line, and circle fliers at `flier_xs`/`fliers`. Factory checks the five statistics arrays share `labels.length()` and the two flier arrays share a length. `x_min`/`x_max` span the band count and y range includes lows, highs, and fliers.
- **`Violin`**: mirrored density polygon per label; `xs` and `density` are flat row-major arrays with `points` entries per label, `density` values in `0.0..1.0` (fractions of band half-width). Factory checks `xs.length() == labels.length() * points` and same for `density`.
- **`Strip`**: raw points at band coordinates `xs` over categorical `labels` with a `ScatterStyle` (`ScatterStyle` pass-throughs via its own `with_style`). Factory checks `xs.length() == ys.length()`.
- **`Point`**: one mean/value per label at band centers, connected by lines with markers using a `LineStyle`. Factory checks `xs.length() == ys.length() == labels.length()`.
- **`Heatmap`**: `init(col_names, row_names, values, colors)` requires at least one row and one column and exactly `cols * rows` entries in `values` and `colors` (row-major order). Draws pre-colored cell rectangles (the mark itself computes no colormap). Supplies `col_names` as `x_labels` and `row_names` as `y_labels`, so it labels both axes categorically; its `legend_label()` is `""` and it has no style field. On a hand-built `Axes`, pair it with `.with_x_domain(0.0, col_count).with_y_domain(0.0, row_count)` (which `heatmap_axes` and `clustermap_axes` do for you).
- **`TextMark`**: draws `body` at `(ctx.px(x), ctx.py(y))` with `size`, `color`, and horizontal `anchor` (`plot.mark.AnchorText.start` / `middle` / `end`), regular weight. Its span methods return its `(x, y)` coordinate, so an inside-domain text never expands auto limits. `text(x, y, body)` starts at size `12.0`, color `(34, 34, 34)`, anchor `AnchorText.start`.
- **`Annotation`**: draws text `body` anchored middle at `(ctx.px(tx), ctx.py(ty) - 0.4 * size)`, then strokes a line from just below the text toward arrow tip `(ctx.px(x), ctx.py(y))` and fills a triangular arrowhead of length `7.0` and half-wing width `3.5` pixels (all pure vector geometry). Its `x_min`/`x_max`/`y_min`/`y_max` span methods report the tip coordinate `(x, y)`.

The `Mark` interface has ten methods (structural satisfaction — no `implements` keyword):

```emo
def draw(ctx internal.ctx.DrawContext) Void
def x_min() Float64
def x_max() Float64
def y_min() Float64
def y_max() Float64
def bands() Int64
def x_labels() Array[String]
def y_labels() Array[String]
def legend_label() String
def legend_sample(r internal.svg.Renderer, x Float64, y Float64) Void
```

`draw` and `legend_sample` take types from `internal/`, which is subtree-private to `plot` — external packages build figures by composing the built-in marks (and `Axes`/`Figure` values) rather than implementing `Mark` against private renderer types. All built-in marks satisfy `Mark` and can be mixed freely in one `Array[mark.Mark]` or `with_marks([...])` literal. For custom per-point colors or sizes on existing shapes, `Scatter.colors`/`sizes` and explicit per-series marks cover most needs without a new mark struct.

## Mark usage recipes

The reference above says what each mark draws and validates. This section shows how to combine them into finished charts. Every snippet builds one `Axes` and is complete under `import "plot"`: render the `Figure` it constructs with `plot.svg(...)`, `plot.terminal(...)`, or `plot.png(...)`. The same recipes work through `Canvas`, whose series shortcuts (`c.line`, `c.scatter`, `c.bar`, `c.area`, `c.band`, `c.hist`, `c.box`, `c.text`, `c.annotate`, ...) return handles that restyle the just-drawn mark, and whose `c.add_marks([...])` drops prebuilt `plot.mark` values into the current panel with their styles intact.

### Coordinate families first

Every mark sits in one of two x coordinate systems, and a panel holds exactly one:

- **Categorical** — `Bar`, `BoxPlot`, `Violin`, `Strip`, `Point`, `Heatmap`. Each category owns a band; points sit at band centers `0.5, 1.5, ..., n - 0.5` over an x domain of `0..n`, and the mark's `labels` array becomes the x axis's tick labels.
- **Continuous** — `Line`, `Scatter`, `Area`, `Hist`, `Band`. Coordinates are raw values and the axis ticks numbers.

Overlay freely within a family — `box` + `strip`, `bar` + `point`, `band` + `line` are the classic pairs. Mixing the two families in one panel would stretch one scale over both and garble each, so it raises: on a `Canvas` at the drawing call, on a hand-built `Axes` when the figure renders. `TextMark` and `Annotation` are overlays that join either family.

### `Bar`: bars on the categorical face

`plot.mark.bar(labels, values)` draws one bar per value at its exact height on the zero baseline — it never aggregates (`plot.bar(t, ch)`, the dataset chart, means-by-level is a different entry point). `Canvas.bar(labels, values)` is the checked everyday form. `width` is the fraction of a band each bar occupies (`0.8` default; smaller leaves gaps); negative values draw downward, and `y_min` includes `0.0`, so mixed-sign bars just work:

```emo
const ax = plot.axes().with_x_label("Month").with_y_label("Sales")
  .with_marks([plot.mark.bar(["Jan", "Feb", "Mar", "Apr"], [12.0, 18.0, 15.0, 24.0])
    .with_color(plot.blue).with_width(0.6)])
plot.svg(plot.figure().with_title("Sales").with_axes([ax]))
```

Grouped bars come from interleaving one bar per category-and-series — a `Bar` has no second-series offset:

```emo
plot.mark.bar(["Q1 plan", "Q1 actual", "Q2 plan", "Q2 actual", "Q3 plan", "Q3 actual"],
              [20.0, 23.0, 28.0, 26.0, 34.0, 37.0])
```

A bar-in-bar comparison (whole actuals, plan overlaid inside) comes from two `Bar` marks on the same labels: the wide mark first, the narrow one over it — later marks paint over earlier ones:

```emo
const ax = plot.axes().with_y_label("Units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [23.0, 26.0, 37.0, 31.0]).with_width(0.8),
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 34.0, 28.0])
    .with_color(plot.black).with_width(0.4)
])
```

### `Line`: overlaid series and growth curves

`plot.mark.line(x, y)` strokes a polyline in row order and stamps markers only when you set one (`line_style` defaults `marker` to `Marker.none`). Overlay one `Line` per series and let `label` drive the legend; add `dash` (readable in grayscale print) or distinct markers when series also need telling apart point-by-point:

```emo
const years = [2020.0, 2021.0, 2022.0, 2023.0, 2024.0]
const ax = plot.axes().with_x_label("Year").with_y_label("USD m").with_marks([
  plot.mark.line(years, [42.0, 51.0, 47.0, 62.0, 71.0])
    .with_color(plot.blue).with_label("plan"),
  plot.mark.line(years, [40.0, 53.0, 45.0, 66.0, 75.0]).with_style(
    plot.mark.line_style().with_color(plot.red).with_dash(plot.mark.Dash.dashed)
      .with_marker(plot.mark.Marker.circle).with_marker_size(5.0).with_label("actual"))
])
plot.svg(plot.figure().with_title("Revenue").with_axes([ax]))
```

On a `Canvas` the same chart is `c.line(x, y)` or the `y`-only `c.line_y(y)` (which synthesizes `x = 0..n-1`), styled through the returned handle — `.color(plot.blue).dash(plot.dashed).marker(plot.circle).label("actual")` — with automatic palette cycling when `.color` is omitted.

Series spanning decades read better on a log axis (which raises on nonpositive values or bounds):

```emo
const ax = plot.axes().with_y_scale(plot.Scale.log).with_y_label("views").with_marks([
  plot.mark.line([1.0, 2.0, 3.0, 4.0, 5.0], [10.0, 120.0, 900.0, 8500.0, 91000.0])
    .with_marker(plot.mark.Marker.circle)
])
```

### `Scatter`: groups, bubbles, and per-point overrides

`plot.mark.scatter(x, y)` stamps markers only, no connecting lines. Group by overlaying one `Scatter` per group, with a marker shape per group when color alone is not enough:

```emo
const ax = plot.axes().with_marks([
  plot.mark.scatter([1.0, 2.0, 3.0], [1.0, 2.0, 3.0])
    .with_color(plot.blue).with_marker(plot.mark.Marker.circle).with_label("control"),
  plot.mark.scatter([1.0, 2.0, 3.0], [1.4, 1.8, 3.6])
    .with_color(plot.red).with_marker(plot.mark.Marker.triangle).with_label("treated")
])
```

Per-point overrides make the bubble chart: `with_colors` recolors each point (normalize your column over its observed span and read a colormap — `Colormap.at(t)` clamps `t` into `0..1`), `with_sizes` scales each marker; points past an override array's end fall back to the style's color or size:

```emo
const effort = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
const value = [2.0, 3.5, 3.0, 5.0, 4.5, 6.5]
const weight = [10.0, 40.0, 25.0, 70.0, 55.0, 90.0]
var fills = []
var radii = []
for var i = 0; i < 6; i = i + 1 {
  fills = fills.append(plot.viridis().at(weight[i] / 100.0))
  radii = radii.append(4.0 + 12.0 * (weight[i] / 100.0))
}
const ax = plot.axes().with_x_label("effort").with_y_label("value").with_marks([
  plot.mark.scatter(effort, value).with_colors(fills).with_sizes(radii)
])
```

A `Scatter` whose marker is `Marker.none` draws nothing. `plot.stat.scatter(t, ch)` reads the grouping, colormap, and size channels from a `Table` for you.

### `Area`: fills, edges, and hand-stacked layers

`plot.mark.area(x, y)` fills the polygon between the polyline and the zero baseline (negative dips draw below it). The fill has no top stroke until you set `edge_width`; stroke it in the same hue for a crisp rim:

```emo
const hours = [0.0, 3.0, 6.0, 9.0, 12.0, 15.0, 18.0, 21.0]
const load = [120.0, 80.0, 60.0, 210.0, 480.0, 350.0, 190.0, 90.0]
const ax = plot.axes().with_x_label("hour").with_y_label("requests").with_marks([
  plot.mark.area(hours, load)
    .with_color(plot.blue).with_edge_color(plot.blue).with_edge_width(1.5)
])
```

Areas overlay as layers, later over earlier — draw the back series first. There is no stack primitive: build the upper series as cumulative sums and put the total behind the base:

```emo
var total = []
for var i = 0; i < load.length(); i = i + 1 {
  total = total.append(load[i] + 20.0 + i.to_float64())
}
const ax = plot.axes().with_marks([
  plot.mark.area(hours, total).with_color(plot.blue).with_label("total"),
  plot.mark.area(hours, load).with_color(plot.green).with_label("base")
])
```

Opacity is stored on styles but not rendered yet, so overlapping fills occlude rather than blend — order them deliberately.

### `Hist`: binning choices and shared-domain comparisons

`plot.mark.hist(values, bins)` counts raw values into equal-width bins over the observed `[min, max]` span (the maximum counts into the last bin). `Canvas.hist(values)` picks `ceil(sqrt(n))` bins; `Canvas.hist_bins(values, bins)` and `mark.hist` take the count explicitly:

```emo
const scores = [62.0, 70.0, 75.0, 81.0, 88.0, 94.0, 58.0, 66.0, 73.0, 79.0, 85.0, 91.0]
const ax = plot.axes().with_x_label("score").with_y_label("students").with_marks([
  plot.mark.hist(scores, 5)
])
```

`hist_style` draws white outlines (`edge_width 1.0`) so adjacent bins read separately; `with_edge_color` / `with_edge_width` retune them. When your code has already counted, carry the counts directly — `lo` is the first bin's left edge and `width` the shared bin width:

```emo
plot.mark.Hist.new(counts: [2.0, 5.0, 8.0, 4.0, 1.0], lo: 55.0, width: 9.0,
  style: plot.mark.hist_style())
```

Two histograms overlay poorly — filled bars paint over each other — so compare distributions across panels on one shared x domain instead; under the default `Share.all` both panels resolve onto one union domain and bin widths compare:

```emo
const class_a = plot.axes().with_title("class A").with_x_label("score").with_y_label("students")
  .with_marks([plot.mark.hist([62.0, 70.0, 75.0, 81.0, 88.0, 94.0], 5)])
const class_b = plot.axes().with_title("class B").with_x_label("score").with_y_label("students")
  .with_marks([plot.mark.hist([55.0, 68.0, 77.0, 83.0, 90.0, 97.0], 5)])
plot.svg(plot.figure().with_grid(2, 1).with_axes([class_a, class_b]))
```

To compare groups inside one panel, hand the table to `plot.hist(t, ch)` — it colors one `Hist` mark per level over a shared bin grid.

### `Band`: confidence envelopes and range ribbons

`plot.mark.band(xs, lo, hi)` fills one polygon — the `hi` curve read forward, the `lo` curve back — over a strictly ascending `xs` of at least two points. Draw it first; everything else paints over it. The regression trio (band, fit line, points) is the canonical shape:

```emo
var grid = []
var lo_band = []
var hi_band = []
for var i = 0; i < 10; i = i + 1 {
  const gx = 1.0 + i.to_float64()
  grid = grid.append(gx)
  lo_band = lo_band.append(48.0 + 4.0 * gx - 3.0)
  hi_band = hi_band.append(48.0 + 4.0 * gx + 3.0)
}
const ax = plot.axes().with_x_label("hours").with_y_label("score").with_marks([
  plot.mark.band(grid, lo_band, hi_band).with_color((226, 233, 240)).with_label("95% band"),
  plot.mark.line([1.0, 10.0], [52.0, 88.0]).with_color(plot.red).with_label("fit"),
  plot.mark.scatter([1.0, 2.0, 3.0, 4.0, 5.0], [52.0, 55.0, 61.0, 64.0, 66.0]).with_size(5.0)
])
```

The same mark carries any uncertainty range — daily min/max with the mean stroked over it. `band_style()`'s quiet gray `(226, 233, 240)` recolors with `with_color`; the factory raises on mismatched array lengths, fewer than two points, or non-ascending `xs`:

```emo
const days = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0]
const ax = plot.axes().with_x_label("day").with_y_label("deg C").with_marks([
  plot.mark.band(days, [12.0, 11.0, 14.0, 13.0, 15.0, 16.0, 14.0],
                     [21.0, 23.0, 22.0, 25.0, 24.0, 26.0, 25.0]).with_label("min-max"),
  plot.mark.line(days, [16.5, 17.0, 18.0, 19.0, 19.5, 21.0, 19.5])
    .with_color(plot.red).with_label("mean")
])
```

`plot.reg(t, ch)` (or `Canvas.reg(x, y)`) builds the regression trio from raw observations; reach for `mark.band` when you compute the envelope yourself.

### `Box`: summaries from raw rows or carried statistics

From raw observations, `Canvas.box(labels, values)` computes the Tukey five-number summary per level — `labels` is one label per row, parallel to `values` — and appends one `BoxPlot`: whiskers reach the most extreme points within `1.5 · IQR` of the quartiles, points beyond land as circle fliers:

```emo
const c = plot.canvas()
c.box(["A", "A", "A", "A", "A", "B", "B", "B", "B", "B"],
      [62.0, 70.0, 75.0, 81.0, 88.0, 55.0, 68.0, 77.0, 83.0, 90.0])
c.title("Scores by class").y_label("score")
```

When the statistics are already computed, `mark.box` carries them directly — the five arrays parallel to `labels`, fliers as band positions plus values (`width` styles the box's band fraction, `0.5` default):

```emo
plot.mark.box(["A", "B"],
  [62.0, 55.0],    // whisker low
  [66.5, 65.25],   // q1
  [72.5, 80.0],    // median
  [80.25, 85.75],  // q3
  [88.0, 90.0],    // whisker high
  [],              // flier band positions
  [])              // flier values
```

The signature pairing is box + strip — the box carries the summary, the strip keeps the raw rows visible. Both are categorical, so they overlay on one panel (empty flier arrays are fine):

```emo
const ax = plot.axes().with_y_label("score").with_marks([
  plot.mark.box(["A", "B"], [62.0, 55.0], [66.5, 65.25], [72.5, 80.0],
    [80.25, 85.75], [88.0, 90.0], [], []),
  plot.mark.strip(["A", "B"],
    [0.5, 0.5, 0.5, 0.5, 0.5, 1.5, 1.5, 1.5, 1.5, 1.5],
    [62.0, 70.0, 75.0, 81.0, 88.0, 55.0, 68.0, 77.0, 83.0, 90.0])
    .with_color(plot.gray).with_size(3.0)
])
```

### `Violin`: densities from the dataset layer or your own grid

The dataset entry computes everything from raw rows — Silverman bandwidth, a 100-point density grid per level, widths normalized across the row so violins compare:

```emo
const exam = plot.table(
  { "score": [62.0, 70.0, 75.0, 81.0, 88.0, 94.0, 58.0, 66.0, 73.0, 79.0,
              55.0, 68.0, 77.0, 83.0, 90.0, 61.0, 72.0, 85.0, 64.0, 91.0] },
  { "class": ["A", "A", "A", "A", "A", "A", "A", "A", "A", "A",
              "B", "B", "B", "B", "B", "B", "B", "B", "B", "B"] }
)
plot.svg(plot.stat.violin(exam, plot.channels().x("class").y("score")))
```

`mark.violin` is the precomputed form, and its array shape is the one thing to get right: `xs` and `density` are flat row-major grids with `points` entries per label in a shared y order; each density entry is that point's width as a fraction of the band half-width, so keep entries in `0.0..1.0` (normalize per row by the widest density) or violins will spill into their neighbors. The `internal.stats` KDE is subtree-private, so a hand-built violin pairs with a hand-computed grid — kernel, smoothed histogram, anything:

```emo
var grid = []
var dens = []
for var g = 0; g < 20; g = g + 1 {
  const v = 50.0 + g.to_float64() * 2.5
  grid = grid.append(v)
  dens = dens.append(1.0 - (v - 70.0) * (v - 70.0) / 900.0)
}
for var g = 0; g < 20; g = g + 1 {
  const v = 50.0 + g.to_float64() * 2.5
  grid = grid.append(v)
  dens = dens.append(1.0 - (v - 80.0) * (v - 80.0) / 900.0)
}
const ax = plot.axes().with_y_label("score").with_marks([
  plot.mark.violin(["A", "B"], 20, grid, dens),
  plot.mark.strip(["A", "B"], [0.5, 0.5, 0.5, 1.5, 1.5],
    [66.0, 70.0, 74.0, 78.0, 84.0]).with_color(plot.black).with_size(3.0)
])
```

Strip-over-violin is this mark's classic pairing. To add raw points to a dataset violin instead of hand-rolling one, build the chart's `Axes` and append a `Strip`: `plot.stat.violin_axes(t, ch).with_mark(plot.mark.strip(...))`.

### `Strip` and `Point`: raw rows and per-category summaries

Both are categorical scatter shapes — points at band centers over `labels` — differing in emphasis. `Strip` stamps raw observations (a `ScatterStyle`: circles at size 6) unjittered and in row order; overlapping points are kept as data. `Point` draws one value per label (a `LineStyle`: line, circle markers) connected in band order — group means, targets, one summary per category. Strip-under-point is the "raw rows plus the summary" pairing:

```emo
const ax = plot.axes().with_y_label("revenue").with_marks([
  plot.mark.strip(["west", "east"],
    [0.5, 0.5, 0.5, 0.5, 1.5, 1.5, 1.5, 1.5],
    [12.0, 18.0, 15.0, 24.0, 9.0, 11.0, 16.0, 14.0]).with_color(plot.gray).with_size(4.0),
  plot.mark.point(["west", "east"], [0.5, 1.5], [17.25, 12.5])
    .with_color(plot.red).with_label("mean")
])
```

`Point` also rides on top of bars — both categorical — as a target line over actuals. The `xs` arrays are band positions (`i + 0.5` per label); connecting values across categories is `Point`'s job, since `Line` needs a continuous x:

```emo
const ax = plot.axes().with_y_label("units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 26.0, 34.0]).with_width(0.5),
  plot.mark.point(["Q1", "Q2", "Q3", "Q4"], [0.5, 1.5, 2.5, 3.5],
    [21.0, 29.0, 27.0, 35.0]).with_color(plot.black).with_label("target")
])
```

`plot.stat.strip` / `plot.stat.point` build both from a `Table` (per-level means included).

### `Heatmap`: matrices, custom ramps, cell annotations

From a `Table`, `plot.stat.heatmap(t, ch)` reads the whole matrix — numeric columns become cell columns, rows become cell rows, exactly one remaining label column names the rows — normalizes every cell over the observed span, colors through the theme colormap (`viridis` by default), and fixes the `0..nc` / `0..nr` domains:

```emo
const corr = plot.table(
  { "alpha": [1.00, 0.41, 0.18], "beta": [0.41, 1.00, 0.55], "gamma": [0.18, 0.55, 1.00] },
  { "row": ["alpha", "beta", "gamma"] }
)
plot.svg(plot.stat.heatmap(corr, plot.channels()))
```

Hand-building is the way in when the colors are yours — a diverging ramp, thresholds. Compute one color per cell and pass `values` and `colors` row-major over `cols × rows`; pair the mark with fixed domains `0..col_count` / `0..row_count` (the dataset entries do this for you, a bare `axes()` does not). Row `r` spans data y `r..r+1` bottom-up, so the first row name prints at the bottom:

```emo
const vals = [1.00, 0.41, 0.18, 0.41, 1.00, 0.55, 0.18, 0.55, 1.00]
var cells = []
for var i = 0; i < 9; i = i + 1 {
  cells = cells.append(plot.diverging().at((vals[i] + 1.0) / 2.0))
}
const ax = plot.axes().with_x_domain(0.0, 3.0).with_y_domain(0.0, 3.0).with_marks([
  plot.mark.Heatmap.new(
    col_names: ["alpha", "beta", "gamma"],
    row_names: ["alpha", "beta", "gamma"],
    values: vals,
    colors: cells)
])
```

Layer `TextMark`s at the cell centers to annotate values into the grid. Type the marks array as `Array[plot.mark.Mark]` — an untyped literal infers the first element's type:

```emo
var marks Array[plot.mark.Mark] = [plot.mark.Heatmap.new(
  col_names: ["alpha", "beta", "gamma"],
  row_names: ["alpha", "beta", "gamma"],
  values: vals,
  colors: cells)]
for var r = 0; r < 3; r = r + 1 {
  for var cc = 0; cc < 3; cc = cc + 1 {
    marks = marks.append(plot.mark.TextMark.new(
      x: cc.to_float64() + 0.5, y: r.to_float64() + 0.5,
      body: "${vals[r * 3 + cc]}", size: 11.0, color: (34, 34, 34),
      anchor: plot.mark.AnchorText.middle))
  }
}
const ax = plot.axes().with_x_domain(0.0, 3.0).with_y_domain(0.0, 3.0).with_marks(marks)
```

### `TextMark`: free text with an anchor

`plot.mark.text(x, y, body)` places text at a data coordinate with size `12.0`, color `(34, 34, 34)`, and anchor `start` (the text begins at the coordinate, reading rightward). `TextMark.new` sets the rest — `AnchorText.middle` centers on the coordinate (cell annotation), `AnchorText.end` right-aligns it (label a point from its left). Text never enters the legend and never expands the auto domain (its span is its single point); after construction only `with_color` / `with_size` refine it, so changing the anchor means building a new value:

```emo
const ax = plot.axes().with_x_label("x").with_y_label("y").with_marks([
  plot.mark.scatter([1.0, 2.0, 3.0], [1.0, 4.0, 9.0]),
  plot.mark.TextMark.new(x: 3.0, y: 9.0, body: "peak", size: 12.0,
    color: (34, 34, 34), anchor: plot.mark.AnchorText.start),
  plot.mark.text(1.0, 1.0, "start")
])
```

### `Annotation`: text with a pointing arrow

`Canvas.annotate(body, x, y, tx, ty)` draws text plus an arrow: the arrowhead points at the tip `(x, y)`, the text sits anchored middle a little above the text position `(tx, ty)`, and the line runs between. Mind the argument order — the two entry points both put the tip first, and the factory spelling is `plot.mark.annotate(x, y, tx, ty, body)`:

```emo
const c = plot.canvas()
c.line_y([1.0, 4.0, 9.0, 16.0]).label("squares")
c.annotate("quadratic growth", 3.0, 16.0, 1.5, 13.0).color(plot.red)
c.title("Squares")
```

```emo
const ax = plot.axes().with_y_label("units").with_marks([
  plot.mark.bar(["Q1", "Q2", "Q3", "Q4"], [20.0, 28.0, 26.0, 34.0]),
  plot.mark.annotate(3.5, 34.0, 1.5, 38.0, "best quarter")  // tip (3.5, 34), text at (1.5, 38)
])
```

The arrowhead is pure vector geometry (7 px head, 3.5 px half-wing) — no trig library, no font metrics — and annotations map their endpoints to pixel space directly, so a text end outside a tight fixed domain still renders. `with_color` / `with_size` (or the Canvas handle's `.color` / `.size`) restyle both text and arrow.

### Overlay order, legends, and themes

- **Draw order is array order.** Marks draw back-to-front in `Axes.marks` (or in drawing order on a `Canvas`); gridlines sit behind everything and the legend on top. Filled marks (areas, bands, violins, heatmaps, bars) occlude, so layer them deliberately.
- **Legends collect labeled marks.** Any mark's non-empty label (`with_label` on the mark, `.label(...)` on a handle) enters the panel legend in marks order. `Heatmap`, `TextMark`, and `Annotation` never do.
- **Palette slots versus explicit colors.** `with_color` / `.color` pin an explicit color that survives `with_theme`. The five palette-slot styles (`BarStyle`, `LineStyle`, `ScatterStyle`, `AreaStyle`, `HistStyle`) carry `with_palette_slot(i, color)`; marks styled through a slot recolor when the figure's theme changes — how dataset charts and `Canvas` cycling stay theme-aware. Theme-bound overlays use slots; brand-fixed accents pin explicit colors.
- **The family rule holds on every path.** A `Canvas` raises as you draw a mixing pair; a hand-built mixed `Axes` raises at render. To set a categorical view beside a continuous one, give each family its own panel — `subplots(1, 2)` plus `select`, or a two-`Axes` figure.

## Output formats

One figure value walks one `render(r, fig)` pass through the internal `Renderer` interface (`rect`, `circle`, `line`, `polygon`, `text`, `finish`) — the three output functions only construct different renderers. `Figure` methods `to_svg`, `to_terminal`, and `to_png` are thin wrappers over the same three functions.

### SVG: `svg(fig)` or `fig.to_svg()` (`Canvas.to_svg()`)

Returns a complete standalone SVG document as a `String` with `width`, `height`, and `viewBox` set to the figure's pixel size:

- Background rectangle filled with `theme.background`, gridlines and mark primitives as `<rect>`, `<circle>`, `<line>`, `<polygon>`, and `<text>` elements with explicit sRGB `rgb(r,g,b)` colors, stroke widths, dash arrays, font sizes, and font weights.
- Text is delegated to the viewing program's fonts (`font-family="sans-serif"`); the package embeds no font engine. Labels are ordinary `<text>` nodes editable in an SVG tool.
- Pure string construction; byte-identical across the interpreter, `c`, and `wasm` (including WASI and Node runs).

### Terminal text: `terminal(fig)` or `fig.to_terminal()` (`Canvas.to_terminal()`)

Returns rows of Unicode braille cells and characters, newline-terminated, for `println` into a terminal, CI log, or REPL:

- Four pixels of figure width make one character column and eight pixels of height make one row (each cell holds a `2 × 4` braille dot grid). Default `640 × 480` prints as `160` columns by `60` rows; use `with_size(320.0, 240.0)` on a `Figure` or `size(320.0, 240.0)` on a `Canvas` for an 80-column terminal.
- Every drawn color maps to one of `0..8` ink levels by luminance contrast against `theme.background` (more contrast = more lit braille dots). Filled marks halftone at their level; paper-colored fills leave background; lines stroke at that ink level; dashed lines alternate three dots on and two off.
- Labels are placed into the character grid at their anchors over the dots. Text size and weight do not change terminal glyph size, and strokes draw one dot wide regardless of pixel width.

### PNG bytes: `png(fig)` or `fig.to_png()` (`Canvas.to_png()`)

Returns a complete 8-bit truecolor PNG file as `Bytes`:

- Pure-Emo byte-level encoding: its own DEFLATE stream (compressed blocks), CRC-32, and Adler-32, framed into PNG signature and chunks. No host image library or C dependency is linked.
- Rasterizes at `2 × 2` supersamples per pixel and averages the four samples into each output pixel. Shapes use scanline fills, strokes use wide Bresenham lines with dash patterns, and text uses a bundled Hershey Simplex stroke font covering the 95 printable ASCII characters (any non-printable code point renders as a space), scaled so cap height is `0.7 × size` and laid out by each text anchor.
- `Bytes` rather than `String` because PNG is binary; on a target with `file` available write with `file.write("chart.png", fig.to_png().to_string())`. Output is byte-identical across targets.

## Expected failures versus raises

Following Emo's stdlib convention: `plot` functions and methods raise on contract violations (programmer bugs) with `Exception` messages prefixed `plot: ` (an uncaught raise ends the process with exit code `1`). Rendering pure values has no recoverable I/O failure mode; only file writes via `file.write` return `(R.ok, n)` / `(R.error, reason)` tuples.

What raises:

- **Table construction and reads** — column name in both numeric and label maps, unequal column lengths, missing presence column for a numeric column, stray presence column, presence length mismatch, `number`/`label` kind mismatch, unknown column name.
- **Channels and chart mappings** — unknown channel key or unsupported channel in a `Map` mapping, missing required `x` or `y`, label channel handed a number column (grouping `color` on `line`, `size`, `marker`, `dash`, `facet_row`, `facet_col`, categorical `x` on `box`/`violin`/`bar`/`count`/`strip`/`point`), missing `x` on `hist`/`kde`/`ecdf`/`count`.
- **Dataset data shapes** — zero drawable rows after dropping `absent` values, numeric `color` or `size` column with zero observed values, `reg` with fewer than `2` kept rows or unspread `x`, `kde`/`violin` level with zero spread, matrix chart with no numeric columns or no rows, `Canvas.box` with mismatched or zero label/value counts, `Canvas.bar` with mismatched label/value lengths.
- **Mark and array lengths** — unequal `x`/`y` on `Canvas.line`/`scatter`/`area` and `plot.mark.line`/`scatter`/`area`, `mark.hist` with `bins < 1`, `band` length mismatch or fewer than two or non-ascending `xs`, `box` statistics array mismatch, `violin` flat array size mismatch, `strip`/`point` length mismatch, `Heatmap.new` empty dimensions or cell array size mismatch, `observed` presence length mismatch.
- **`Canvas` structure and handle lifecycle** — `subplots` with rows or cols below `1`, `select(row, col)` outside current grid, calling any method on a stale handle whose mark was cleared or replaced.
- **Geometry, domains, grid, and scales** — fixed domain with `lo >= hi`, log axis or log domain over nonpositive values, `Figure` grid with rows or cols below `1` or more `Axes` than grid cells, and mapping a nonpositive point on a log axis (through `DrawContext.px` or `py`).
- **Colors, palettes, colormaps, and builders** — `rgb` channel outside `0..255`, raw triple channel outside `0..255` when a renderer validates it, `hex` wrong length or non-hex character, empty `Palette` color list, `Colormap` empty stops or stop position outside `0..1` or non-ascending, `Table` column lookup with wrong kind.

Some validators run at different times: `Table`, channel, and mark-factory checks run at construction call time; `Domain.fixed` bounds, grid capacity, log-domain positivity of the final domain, and `Axes` layout run when `render` walks the figure (`svg`/`to_svg`, `terminal`/`to_terminal`, or `png`/`to_png`).

## Other public root helpers and internals

Most top-level `def`s in `plot.emo` are public by module structure. Beyond the documented surface above, the following helpers are usable directly (and are what the higher layers call):

- `plot.observed(numbers, presence)` — drops `Presence.absent` slots from a numeric column.
- `plot.channel_colors(t, name, theme)` — per-row colors for one column (documented under Tables above).
- `plot.marker_at(i)` and `plot.dash_at(i)` — deterministic marker/dash cyclers.
- `plot.panel_axes(kind, t, ch)` and `plot.faceted(t, ch, kind)` — build an un-faceted `Axes` or a faceted `Figure` from a root `Map` channel mapping (`kind` is one of `"scatter"`, `"line"`, `"reg"`, `"hist"`, `"kde"`, `"ecdf"`, `"box"`, `"violin"`, `"bar"`, `"count"`, `"strip"`, `"point"`, `"heatmap"`, and anything else falls through to `clustermap` — pass an exact supported kind name).
- `plot.tick_text(x)` — integer-valued floats without `.0`, other floats via `to_string`.
- `plot.resolved_x(ax)` / `plot.resolved_y(ax)` — the `(lo, hi)` domains the renderer would use for one `Axes` (useful for inspecting limits before rendering; performs the same checks as `render`).

`Canvas` plumbing methods (`cur_axes`, `set_cur_axes`, `store_mark`, `get_mark`, `put_mark`, `next_cycle`, `drop_current_locations`) and `redress_marks_palette` / `redress_axes_theme` exist to support style handles and theme recoloring; their behavior is described in the sections above.

## Current limitations

These are deliberate tier boundaries or renderer gaps today, stated plainly so API behavior never surprises:

- **Static outputs only.** No window, GUI event loop, zoom/pan, hover picking, or animation. Terminal output is braille text; SVG and PNG are files/blobs you write or display yourself.
- **Opacity is stored, not drawn.** `opacity` fields and `with_opacity` style methods exist for forward compatibility, but renderers ignore them. `Canvas` handles do not expose `opacity` at all.
- **Text and layout limits.** SVG text relies on viewer fonts and font width estimation for legends; PNG text uses printable ASCII Hershey glyphs (non-ASCII code points become spaces; non-ASCII text still works as Unicode `<text>` in SVG and characters in terminal grids). Tick labels are numeric strings, with no custom tick formatter or rotated label layout; non-default tick positions are not configurable on `Axes` yet. There is no TeX/math typesetting (`annotate` and `text` draw plain strings).
- **Scales and axes.** Built-in `Scale` members are `linear` and `log` (no symlog or logit). Domain limits are fixed via `with_x_domain`/`with_y_domain` or inferred via `Domain.auto`. Markers are skipped by center when outside the plot rectangle (their outer radius at the boundary is not circle-clipped).
- **Grouping color indices on faceted subtables.** As noted under Faceting, palette indices for label groups resolve over each panel's present subtable levels. Also `Canvas.line`/`scatter` draw numeric `Array[Float64]` x arrays — categorical labels on x are directly supported by `Canvas.bar`, `Canvas.box`, `Strip`, `Point`, and the dataset charts (`plot.stat.bar`, `count`, `box`, `violin`, `strip`, `point`); to connect numeric y values over category labels with a line, build band positions `i + 0.5` or use `plot.stat.point`.
- **Mark factory validations vary.** Low-level precomputed factories (`mark.box`, `mark.violin`, `mark.Heatmap.new`) expect arrays you already computed; prefer `Canvas.box` or `plot.stat.*` on raw observations unless you need custom precomputed geometry.

## Examples and related pages

In the repository:

- `examples/plot_canvas` — the `Canvas`, handle, `subplots`/`select`, `annotate`, `session`, `line_y`, `TableBuilder`, `Channels`, `plot.stat`, and `with_theme` palette-slot surface, checked byte-for-byte on interpreter, `c`, and Wasm goldens.
- `examples/plot_demo` — the original declarative and `Table` dataset chart catalog (every mark and dataset chart family, faceting, log and fixed domains, dark theme, terminal output).
- `examples/png_demo` — PNG `Bytes` length, header bytes, and terminal rendering golden on hosted targets.

The design note behind the package lives at [`docs/visualization.md`](../visualization.md). Related manual entries: run `emo man plot` for the compact package reference page, `emo man stdlib` for the package index and conventions, and `emo man modules-and-visibility` for how package submodules and `internal/` privacy work.
