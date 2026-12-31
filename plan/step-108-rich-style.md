# Step 108 — The rich style

**Milestone:** M48 — EmoUI: the rich style · **Prereq:** step 106 (theme
and placement) · **Related:** `docs/emo-ui.md` (§3, Layer 4),
`docs/emo-ui-missing.md` (§3), `projects/emo-ui/` · **Status:** landed
(2026-12-10) — T108.1–T108.8.

## Why this step exists

The look says colour, type, border, radius, opacity, visibility and
placement, but the furniture a real visual identity is drawn with is
still out of reach: no per-edge padding, no minimum or maximum size, no
overflow rule, no shadow, no gradient ground, no italic face, no text
alignment, no aspect ratio (`docs/emo-ui-missing.md` §3 names the size
and overflow gaps outright). SwiftUI reaches the same furniture with
value-typed modifiers — `EdgeInsets`, `frame(min:max:)`, `clipped()`,
`shadow`, `LinearGradient`, `italic`, `multilineTextAlignment`,
`aspectRatio` — and EmoUI already owns that mechanism: a typed value
built by a factory, copied with `with_*`, every unset field explicit.

## Goal

One extension of the vocabulary, no new node, no cascade and no
backend learning anything it does not want: `Style` grows the per-edge
insets, the size bounds, the aspect ratio, the overflow clip and the
text alignment; `Look` grows the gradient ground, the italic face and
the shadow.

## Decisions settled here

- **The mechanism is the one step 100 chose.** Every new field rides
  `(R, value)` "unset is explicit" or a plain default, is set by a
  `with_*` copy, and reaches a backend that paints what it honors and
  ignores the rest. Nothing is stringly, nothing is ambient.
- **Insets replace padding when set; they never mix.** `with_padding`
  keeps the uniform fact, `with_insets` says all four edges, and an
  honoring measure uses one or the other — never the sum, never the
  max. Two sources of one truth is a cascade in miniature.
- **The size bounds refuse to cross at the copy.** `with_min_width`
  above the style's `max_width` (and the height pair, symmetrically)
  raises and names both numbers: a contradiction is surfaced where it
  is written, the same rule `ui.diff` applies to a duplicated key. A
  fixed width outside its bounds is not a contradiction — measure
  clamps it (maximum first, minimum last), the CSS rule.
- **The aspect ratio derives the unfixed axis.** A set aspect says
  width:height; a fixed width derives the height, a fixed height
  derives the width, and neither fixed derives the height from the
  clamped width. The derived axis meets its own bounds. `r <= 0` has
  no answer a box can measure, so the copy refuses it.
- **The clip is a container's overflow rule, not a leaf cut.**
  `with_clip(true)` on a container paints its children only inside its
  frame where the painter can cut — the Web backend's `overflow:
  hidden`. A leaf is painted whole by the native walks, so a backend
  that paints leaves at absolute frames ignores the clip rather than
  dropping a half-visible child; the per-backend table says which is
  which. A `Scroll` keeps its viewport clip regardless.
- **A gradient ground replaces the flat fill.** `with_gradient` says a
  two-stop linear ramp along one axis; where it is set the flat `fill`
  is not painted — one ground, one source of truth. The Web backend
  emits `linear-gradient`; the native shims have no gradient verb yet
  and are recorded in `CHECK.md`.
- **Italic joins weight as a face fact.** A family, a size, a weight
  and now the italic face — the four facts a toolkit resolves into a
  font. The framebuffer's single face ignores it, as it ignores
  `radius`.
- **The shadow is colour, radius and offset, behind the frame.** One
  `Shadow` value on the look; a backend without a shadow verb leaves
  it alone.
- **The text alignment is how a run sits in its own box.** A
  `TextAlign` of `start`, `center` and `end` — not a reuse of `Align`,
  whose `stretch` has no meaning for a run. The container's `align`
  still places the child box; this says what happens inside it, which
  a wrapped paragraph cannot be talked into by ordinary code.
- **No z-order.** A child paints where it stands in the array; a look
  that must cross a later subtree is an `overlay` and a `float`. A z
  key would put paint-order permutations in the tree that ordinary
  order already says, and the cross-parent semantics is the whole
  complexity. It waits for a named trigger, like every construct.
- **Strictness lands with the new fields, not retrospectively.** The
  new copies refuse their nonsense domains (crossed bounds, a
  non-positive aspect, negative insets, a negative shadow radius);
  the existing fields keep the behavior they have had since step 100.
  The split is deliberate and recorded here.

## The surface

```emo
enum TextAlign { start, center, end }
enum GradientAxis { horizontal, vertical }

class Insets {
  def top() Float64
  def right() Float64
  def bottom() Float64
  def left() Float64
}

class Shadow {
  def color() Int64
  def radius() Float64
  def dx() Float64
  def dy() Float64
}

class Gradient {
  def from() Int64
  def to() Int64
  def axis() GradientAxis
}

def ui.insets(top Float64, right Float64, bottom Float64, left Float64) Insets
def ui.shadow(color Int64, radius Float64, dx Float64, dy Float64) Shadow
def ui.linear(from Int64, to Int64, axis GradientAxis) Gradient

// Style — layout
def with_insets(i Insets) Style          // the four edges; wins over padding
def with_min_width(w Float64) Style
def with_max_width(w Float64) Style
def with_min_height(h Float64) Style
def with_max_height(h Float64) Style
def with_aspect(r Float64) Style         // width:height the box keeps
def with_clip(on Bool) Style             // children cut to the frame
def with_text_align(a TextAlign) Style   // how a run sits in its box

// Look — paint (Look grew its own with_* copies; Style's delegates)
def with_gradient(g Gradient) Style
def with_italic(on Bool) Style
def with_shadow(s Shadow) Style
```

## Acceptance

- `style_checks` covers every new copy, its default and the refusals'
  absence on valid input; the gate's assertion count moves with it.
- The four refusals — crossed bounds, a non-positive aspect, negative
  insets, a negative shadow radius — are golden files pinned on the
  interpreter and the `c` target, exit status and message.
- The rich-style corpus sets every new field once and reads through
  the debug form byte-identically on the interpreter and all five
  compiled targets.
- `css.declarations` maps each new field, and the browser package's
  test pins each mapping; an unstyled rule is byte-unchanged.
- The native box models measure insets, the bounds and the aspect,
  and every existing pinned frame is unchanged where no new field is
  set.
- `dune build` and `@fmt` clean; every existing golden byte-unchanged.

## Tasks

- [x] **T108.1** — `Insets`, `Shadow`, `Gradient`, `TextAlign`,
  `GradientAxis` and their factories; the refusal checks in the
  `with_*` copies.
- [x] **T108.2** — `Look` grows `gradient`, `italic`, `shadow` and its
  own `with_*` copies; `Style`'s look copies become delegations; the
  theme resolution and factories updated.
- [x] **T108.3** — `Style` grows `insets`, the four bounds, `aspect`,
  `clip` and `text_align`, with accessors and copies.
- [x] **T108.4** — `debug.brief` names each new field where set.
- [x] **T108.5** — `css.emo` maps the new fields; the browser test
  pins each mapping.
- [x] **T108.6** — The native box models measure insets, bounds and
  aspect; existing frames unchanged.
- [x] **T108.7** — The rich-style corpus and the four refusal goldens,
  wired into the umbrella gate.
- [x] **T108.8** — The package reference EN and zh, `docs/emo-ui.md`,
  `docs/emo-ui-missing.md` §3, the plan and milestone trackers, and
  `CHECK.md`'s record.

## Risks

- **A richer style widens the per-backend split.** The Web backend
  honors every new field; the native ones measure three of them and
  paint none; the framebuffer and Harmony paint none. That split is
  the established contract, and the corpus pins the tree, not the
  pixels — but an application that leans on gradients for its
  identity looks flat on the native shims until they grow the verbs.
  `CHECK.md` records the deferral.
- **The bounds interact with `grow`.** A grower's share is added after
  the measure; the placed frame is fitted to the child's bounds after
  the share, so a maximum caps a grower too — at the cost of a
  leftover the container does not redistribute. The rule is stated in
  the reference; redistribution waits for a named need.
- **Constructor-time refusals raise in `view`.** A raise ends the
  process, and `view` runs per event; the same is true of every
  refusal the tree already makes (`diff`, `keyed`, the event
  registry), and a style that contradicts itself is the same class of
  mistake. The alternative — a silent clamp — is the fallback this
  project does not do.
