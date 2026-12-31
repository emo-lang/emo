# Step 103 — The proof application: a live candlestick chart

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
steps 96–102 (scene, pointer, focus, effects, style, layout, widgets) ·
**Related:** `docs/emo-ui.md` (all layers), `projects/emo-ui/` ·
**Status:** landed (2026-11-29) — T103.1–T103.4. The chart application pans, zooms, reads a crosshair and advances a live candle; its debug form and SVG are byte-identical on the interpreter and all five compiled targets, and its server-rendered, terminal and browser entries build and run through its gate.

## Why this step exists

Every earlier step proved one piece. The milestone is measured against one
application: a candlestick chart with pan, zoom, a crosshair and a live
feed, rendered by every backend. It exercises the whole surface at once —
a canvas that pans and zooms, a pointer that drags and reads a crosshair,
a clock that advances a live candle, a style that colours the chart, and
a layout that boxes the controls — and it is the acceptance the plan's own
milestone table names.

## Goal

`projects/emo-ui/apps/chart/` — a model, a pure `update`, a pure `view`,
and a portable scene — that pans, zooms and follows a cursor, advances a
live candle on a manual clock, and is pinned byte-identically on the
interpreter and all five compiled targets. It is the second application
under `apps/` after the calculator, and the one the milestone is measured
against.

## Decisions settled here

- **The application is portable and the chrome is thin.** The chart is one
  `Model`, one `update`, one `view` in `apps/chart/main.emo`, using the
  canvas, the pointer, `run_subs` and the widget vocabulary. Each backend
  gets a two-line entry, exactly the calculator's shape, so the one
  application is what every backend renders.
- **Pan and zoom are the model's numbers.** `update` moves a window — a
  `pan` offset and a `zoom` scale over the candle list — from the pointer's
  drag and the wheel, and `view` maps the window to pixels. The
  data-to-pixel mapping stays in the application (the canvas contract),
  and the scene receives pixels.
- **The crosshair is a pointer read, not a new event.** A pointer `move`
  sets a model field the `view` draws as a crosshair and a price label; an
  `enter`/`leave` clears it. No new sink, no new payload — the pointer the
  seam already has.
- **The live feed is a clock subscription.** A `timer` (step 99) advances
  one synthetic candle per tick when the feed is on; the `ManualClock`
  steps it in the corpus, so the golden is deterministic. The transport
  question the clock left open is not asked here — the "feed" is a
  generated candle, which is what proves the loop carries live data.
- **The golden is the debug form and the SVG.** The two pure painters are
  where a chart's structure can be compared byte for byte; the raster
  backends paint the same scene through their own primitives and are left
  to the milestone's own window runs. The corpus pins the tree and the SVG
  on every target.
- **It reads its own model back as text.** A `describe` function renders
  the window, the pan, the zoom and the cursor as one line, so a pointer
  drag's effect and a tick's effect are visible in a golden without pixels.

## The surface

```emo
// apps/chart/main.emo — portable.
class Candle { def init(open Float64, high Float64, low Float64,
                        close Float64) }
class Model  { def init(candles Array[Candle], pan Float64, zoom Float64,
                        cursor (R, (Float64, Float64)), live Bool, tick Int64) }

def update(msg Block, m Model) Model
def view(reg ui.Registry, m Model) ui.Node
def subs(reg ui.Registry, m Model) Array[ui.Sub]

// The entry a backend gets:
def main() {
  ui.run_subs(view, update, subs, initial(), backend, clock())
}
```

## Acceptance

- The chart renders on the interpreter and all five compiled targets; its
  debug form and SVG are byte-identical across them.
- A pointer drag pans, the wheel zooms, and both are visible in the
  `describe` line the corpus pins; a `move` sets the crosshair and a
  `leave` clears it.
- A manual clock's tick advances the live candle, and the corpus pins one.
- The application's own gate builds every backend entry and runs the
  corpus; `dune build` and `@fmt` clean; existing goldens byte-unchanged.

## Tasks

- [x] **T103.1** — The model and the scene: candles, the windowed mapping,
  pan/zoom/crosshair, `update`, `view`, `subs`, `describe`.
- [x] **T103.2** — The corpus: the chart's debug form and SVG pinned on the
  interpreter and all five targets, a manual-clock tick and a pointer drag
  stepped in, and the goldens wired into the gate.
- [x] **T103.3** — The backend entries: one `apps/chart` package with an
  entry per backend it can render, and the gate that builds them.
- [x] **T103.4** — Docs and trackers: `docs/ui.md` and its zh mirror, the
  plan and task trackers, the milestone close, and `CHECK.md`'s record.

## Risks

- **A golden of pixels.** The debug form and the SVG are the byte-stable
  legs; the raster backends' pixels are not pinned here (antialiasing is
  not portable), which the milestone's own window runs own.
- **A synthetic feed.** The "live feed" is a generated candle advanced by
  the clock, not a socket; the transport the clock left open stays open,
  and this step proves the loop carries live data, not that it carries a
  network.
- **The chrome is thin on the native backends.** AppKit and GTK build a
  button for a `Button` and a label for everything else, so the chart's
  canvas is the one node they paint richly; the chart's controls are
  drawn, and a native control vocabulary is the gap step 102 named.
