# Step 101 — Overlay layout, scroll viewports and split panes

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 100 (the look; colour, type and borders) · **Related:**
`docs/emo-ui.md` (Layers 0, 3), `docs/emo-ui-missing.md` (§2),
`projects/emo-ui/` · **Status:** landed (2026-11-29) — T101.1–T101.6. An overlay, a split and a scrolled viewport are portable nodes every backend lays out and the debug form prints; the layout corpus is byte-identical on the interpreter and all five compiled targets.

## Why this step exists

A column and a row lay their children out in order; that is the whole of
the portable layout. Nothing stacks, nothing floats over anything, and
`Scroll` is a vertical box rather than a viewport: it "measures and places
exactly like a column", as the gap note says, because there is no offset
to scroll by. A chart with a crosshair tooltip, a dialog over a form, a
two-pane editor and a long list that scrolls all need something the tree
cannot say.

## Goal

Three additions to the portable tree, each a value the backend paints:

- **`overlay`** — children stacked in draw order, all in the same frame;
  the last is on top. A tooltip, a scrim, a dialog.
- **`Scroll`'s offset** — a viewport scrolled by `(dx, dy)`; the child
  content is placed at the offset and clipped to the viewport.
- **`split`** — two children side by side (or stacked), divided at a
  ratio, with the divider a value the application can drag by the
  pointer it already has.

## Decisions settled here

- **An overlay is a container, not a property.** `overlay(children,
  style)` is a node like `column`: its children share its frame, drawn in
  order. A style field ("float above the previous sibling") would have to
  reach back into the parent's layout and its position, which a value
  cannot see; a container keeps every position the application's.
- **The scroll offset is a value on `Scroll`.** `Scroll` gains a
  `(R, (Float64, Float64))` offset — unset is the origin — so the scroll
  position lives in the application's model, exactly where focus does.
  A backend clips the child content to the viewport's frame and shifts it
  by the offset. The core stores it; the clip is the backend's.
- **A split is two children and a ratio.** `split(first, second, ratio,
  vertical, style)` puts `first` at `ratio` of the axis and `second` at
  the rest, with an optional divider width. `vertical` says whether the
  divider is a vertical line (a left/right split) or horizontal. The
  drag is the pointer's: the application reads the divider's own tag as a
  drag and sets a new `ratio` — no new event kind, the tag is a value.
- **The three are the core's portable set, and each backend maps them.**
  The terminal stacks an overlay in cell draw order and clips a scrolled
  viewport to its rows; the native backends lay them with their box
  model and clip through the toolkit; the Web backends use absolute
  positioning and `overflow` — CSS the browser's engine already lays out.
  A backend that cannot clip draws the content clipped to the frame it
  paints, which is what the scene painter already does.
- **The diff continues all three by class.** `same_kind`, `keyed` and
  `key_of` learn the new classes, so a kept overlay, split or scrolled
  viewport keeps its widget; a scroll that only changes the offset
  repaints without rebuilding.

## The surface

```emo
enum SplitAxis { horizontal, vertical }

def overlay(children Array[Node], style Style) Node
def split(first Node, second Node, ratio Float64, axis SplitAxis,
          style Style) Node
def scrolled(children Array[Node], dx Float64, dy Float64,
             style Style) Node   // a Scroll with an offset

// Scroll's accessors
def offset() (R, (Float64, Float64))
```

## Acceptance

- An overlay's children share a frame and paint in order; a split's two
  children divide the axis at `ratio`; a scrolled viewport places its
  content at the offset.
- The debug form prints all three and the offset, only when set, so a
  pre-step-101 tree is byte-unchanged.
- A layout corpus and a style corpus variant pin the new nodes on the
  interpreter and all five compiled targets; the Web backends emit the
  CSS both agree on; the terminal clips.
- `dune build` and `@fmt` clean; every existing golden byte-unchanged.

## Tasks

- [x] **T101.1** — The vocabulary: `Overlay`, `Split`, `SplitAxis`,
  `Scroll.offset`, the constructors and `scrolled`, the diff's
  `same_kind`/`keyed`/`key_of`, the debug head, and core assertions.
- [x] **T101.2** — The terminal: an overlay in draw order, a split's two
  cells, and a scrolled viewport clipped to its rows.
- [x] **T101.3** — The Web backends: `css.emo` and `ui_ssr` emit absolute
  positioning, `overflow`, and the split's percentages.
- [x] **T101.4** — AppKit and GTK: the box model's place/measure for the
  three, and the toolkit's clipping.
- [x] **T101.5** — The layout corpus: the three nodes pinned on every
  target, wired into the umbrella gate.
- [x] **T101.6** — Docs and trackers: `docs/ui.md` and its zh mirror,
  `docs/emo-ui-missing.md` §2, the plan and task trackers, and
  `CHECK.md`'s settle record.

## Risks

- **Clipping is the backend's.** The core places content at an offset; a
  backend must clip it to the viewport, or a scrolled list paints over
  its siblings. Each backend's clip is pinned in its own golden.
- **A split's drag is the application's.** The divider is a pointer
  target with a tag; a split that is not dragged still lays out, and the
  drag arithmetic (the pointer's x over the split's own width) is the
  application's, exactly as a chart's pan is.
- **Overlay z-order and focus.** An overlay draws on top but does not
  move the toolkit's focus; a dialog that must trap the keyboard needs
  the focus model it already has (step 98), not a new seam.
