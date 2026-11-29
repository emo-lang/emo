# Step 100 — Style: colour, type, borders and text measurement

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 99 (effects; the loop, the clock and the corpus) · **Related:**
`docs/emo-ui.md` (Layer 4), `docs/emo-ui-missing.md` (§3),
`projects/emo-ui/` · **Status:** landed (2026-11-29) — T100.1–T100.6. Every target paints the look: the Web backends emit CSS, the terminal SGR, AppKit and GTK their toolkit's own, and the style corpus is byte-identical on the interpreter and all five compiled targets.

## Why this step exists

`Style` is layout and nothing else. There is no colour, font, size,
weight, border, corner, visibility or opacity, so there is no theme and
no dark mode: a palette exists only in the metal desktop's skin layer,
which the portable core never sees. Text is one line, one size, the
platform's own face — and the native box models estimate its width at
eight points per character, so a size the application cannot set would
not move a box even if it could.

A candlestick chart with a crosshair and a live feed needs a line's
colour and a label's size; a dashboard needs a panel's border. This step
gives `Style` that vocabulary — as **values**, copied by `with_*`, in
the shape Layer 4 already fixed — and makes text measurement honest.

## Goal

A `Style` carries a text colour, a background fill, a font family and
size, a weight and a border; every backend renders what its platform
can honor and ignores the rest; and `ui.text_width` measures a run of
text at a size, so a box the application sizes follows its type.

## Decisions settled here

- **Values on `Style`, no cascade.** Colour, type and border are fields
  built by `with_*` copies, exactly as `padding` and `gap` are. There is
  no theme object and no merge: a cascading theme, if wanted later, is a
  value passed down, never a hidden merge over these fields.
- **A colour is a packed RGBA word.** `scene.Color` already carries one
  (`to_int`), and every painter already reads it, so `Style` takes an
  `Int64` rather than a new class: `(R.ok, packed)` is a colour and
  `(R.error, 0)` is "the platform's own" — the same `R` idiom `width`
  uses, so "unset" is explicit and not the magic `0`.
- **Two colour slots.** `color` is the text's ink and `fill` is the
  box's background; a chart paints its ink, a panel paints its fill.
  `border` is a width (`(R, Float64)`, unset is no border) and its own
  colour.
- **Type is four values.** `font` is a family name (`""` is the
  platform's default), `size` is a `(R, Float64)` (unset is the
  platform's default size), and `weight` is an enum `regular`/`bold` —
  the two the four toolkits all own.
- **Measurement is an estimate, shared.** `ui.text_width(body, size)`
  answers a width at `0.6 × size` per byte, the portable estimate the
  native box models already approximate at eight-per-character. It is
  stated as an estimate, not a metric: the platform's real font metrics
  are the backend's to improve, and a backend that measures exactly is a
  later tightening, not a new core surface. What this step fixes is the
  defect that a size could not move a box — now it does.
- **A backend renders what it can and ignores the rest.** The Web
  backends emit CSS (the browser's own engine lays it out); AppKit and
  GTK set the native attributes; the terminal maps ink to ANSI SGR and
  weight to bold; the framebuffer paints through its raster strike; the
  debug form prints every new field so a test can read a style whole.
- **The goldens that print a style grow a suffix only when a field is
  set.** `debug.brief` appends the colour, fill, type and border
  fragments only when they differ from the defaults, so an unstyled tree
  — every existing golden — prints the same bytes.

## The surface

```emo
enum Weight { regular, bold }

class Style {
  // the layout fields stay; the new ones:
  def color() (R, Int64)          // text ink
  def fill() (R, Int64)           // background
  def font() String               // "" is the platform's default
  def size() (R, Float64)         // unset is the platform's default
  def weight() Weight
  def border() (R, Float64)       // unset is no border
  def border_color() (R, Int64)

  def with_color(packed Int64) Style
  def with_fill(packed Int64) Style
  def with_font(family String) Style
  def with_size(px Float64) Style
  def with_weight(w Weight) Style
  def with_border(px Float64) Style
  def with_border_color(packed Int64) Style
}

def text_width(body String, size Float64) Float64
```

## Acceptance

- An unstyled tree prints and renders byte-identically to step 99 (the
  `brief` suffix is empty when nothing is set).
- A styled tree's text legs are byte-identical on the interpreter and all
  five compiled targets; the browser and SSR both emit the same colour,
  font, weight and border declarations; the terminal emits SGR when ink
  is set; AppKit and GTK compile and set the attributes.
- `ui.text_width` grows with `size`, and a `size`d text measures wider
  than an unset one, so a box follows its type.
- `dune build` and `@fmt` clean; every existing golden byte-unchanged.

## Tasks

- [x] **T100.1** — The vocabulary: `Weight`, the seven `Style` fields and
  their `with_*` copies, `ui.text_width`, the debug suffix, and the core
  assertions.
- [x] **T100.2** — The Web backends: `css.emo` and `ui_ssr` emit ink,
  fill, font, size, weight and border, and the two agree.
- [x] **T100.3** — The terminal: the ink as ANSI SGR, the weight as bold,
  the fill as the cell's background.
- [x] **T100.4** — AppKit and GTK: text colour, font size and weight,
  background fill and border on the native widget.
- [x] **T100.5** — The style corpus: one styled tree pinned on every
  target, wired into the umbrella gate.
- [x] **T100.6** — Docs and trackers: `docs/ui.md` and its zh mirror,
  `docs/emo-ui-missing.md` §3, the plan and task trackers, and
  `CHECK.md`'s settle record.

## Risks

- **A colour is not a font.** The five platforms name colours and fonts
  differently, and no parity is promised: the Web and SSR share CSS by
  construction, the native backends map to their toolkit's own, and the
  terminal has sixteen ANSI slots, not 24-bit. The corpus pins each
  backend's bytes, not a cross-backend colour.
- **Measurement stays an estimate.** `0.6 × size` is not the platform's
  metric; a text pinned to a pixel width still needs the backend's own
  measure. The named follow-up is a `Meter` the backend supplies.
- **The suffix could break a golden.** `brief` appends only what is set,
  so an existing tree is unchanged; the style corpus is the one golden
  that carries the suffix, and it is new.
