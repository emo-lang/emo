# Step 105 — Text layout: wrapping, ellipsis and multi-line display

**Milestone:** M46 — EmoUI v3: the production surface · **Prereq:**
steps 100 and 104 (style's look, the window and viewport facts) ·
**Related:** `docs/emo-ui.md` (§3), `docs/emo-ui-missing.md` (§3),
`projects/emo-ui/` · **Status:** landed (2026-11-29) — T105.1–T105.6.

## Why this step exists

A `Text` is one unwrapped line. Every backend draws the string as it
comes: the terminal writes one cell per byte, the Web backends emit a
`span` with no `white-space`, AppKit and GTK set a label's whole run on
one line. A paragraph, a caption that must not overflow its card and a
table cell that has to end in an ellipsis are all the application's job
today, and there is no style value that says what to do.

The assessment names the gap (`docs/emo-ui-missing.md` §3): "text stays
one line: no wrapping", and layout has "no overflow rule". It also names
the measurement question — `ui.text_width` is the `0.6 × size` estimate
— and this step settles why it stays an estimate rather than pretending
a backend can answer a pure `view`.

## Goal

Wrapping and ellipsis are **layout the backend performs**, declared by a
`Style` value, so a paragraph renders on every backend without the
application measuring anything. Multi-line **display** works everywhere;
multi-line **editing**, selection and the clipboard are explicitly not
this step.

## Decisions settled here

- **Wrapping is a Style property, not a second node.** `Style` carries a
  `Wrap` value — `no_wrap`, `words`, `ellipsis` — set by a `with_wrap`
  copy, beside `width`, `gap` and the rest. It is layout, and layout is
  what `Style` already is; a `Paragraph` node would duplicate every
  container's child handling for no behavior the style cannot express.
- **Each backend wraps with its own machinery.** The Web backends map
  `words`/`ellipsis` onto `white-space`, `overflow-wrap` and
  `text-overflow`; the terminal greedily wraps at cells and clips to the
  frame; AppKit uses `NSTextField`'s line-break mode; GTK a label's wrap
  and ellipsize mode; the framebuffer measures with its `Strike` and
  breaks. The core computes no line breaks, because it has no fonts and
  no width mode of its own.
- **A `\\n` is the program's, the wrap is the layout's.** A newline in
  the body always breaks; a wrap point is invented only between words.
  `Wrap.ellipsis` breaks no words — it clips the last visible line and
  ends it with the platform's ellipsis, so a long token is truncated,
  not split.
- **`ui.text_width` stays an estimate and is named as one.** A pure
  `view` runs before any backend exists, so it cannot ask a backend for
  a metric; the `0.6 × size` estimate is what an application can use in
  its own arithmetic, and every backend measures its own layout for real.
  A backend-supplied `Meter` is not added here: it would need a
  measurement pass outside `view`, and no component in this milestone
  needs one. The reference states the estimate and the real metric's
  deferral in one place instead of implying precision.
- **Multi-line editing waits.** A text area needs a caret that survives
  across lines, selection, a clipboard and an input method — each an
  event the seam does not carry. This step makes text *display* right;
  the editing surface is the next milestone's, and this one must not
  half-open it.

## The surface

```emo
// `Style` grows one layout value.
class Wrap {
  // no_wrap | words | ellipsis
}

def with_wrap(w Wrap) ui.Style

// Sugar over the existing text node: a wrapping paragraph, no new node.
def ui.paragraph(body String, style ui.Style) ui.Node
```

## Acceptance

- A corpus screen of a fixed-width card renders the same paragraph and
  the same ellipsized caption; its debug form and SVG are byte-identical
  on the interpreter and all five compiled targets.
- The terminal golden pins the greedy wrap and the clipped ellipsis by
  cells; the Web and native backends pin their own rendering, because
  their fonts are not the corpus's.
- `no_wrap` keeps every existing golden byte-unchanged: the default does
  not move.
- `dune build` and `@fmt` clean.

## Tasks

- [x] **T105.1** — `Wrap` and `with_wrap` in the core; `text` stays one
  node; `ui.paragraph` as sugar; core assertions for the copies.
- [x] **T105.2** — The debug form and SVG painter render the wrap mode
  (a summary fragment for debug, a style attribute for SVG), so the
  corpus has a byte-stable leg.
- [x] **T105.3** — The Web backends map `Wrap` onto
  `white-space`/`overflow-wrap`/`text-overflow`; `css.emo` tests grow.
- [x] **T105.4** — The terminal wraps greedily and clips an ellipsis to
  the frame; a scripted golden pins both.
- [x] **T105.5** — AppKit and GTK set each label's line-break and
  ellipsize mode; the framebuffer wraps with its `Strike`; the hosted
  digests are pinned where they are comparable.
- [x] **T105.6** — The text corpus, the package references EN and zh,
  `docs/emo-ui-missing.md` §3 revised, the plan and task trackers, and
  `CHECK.md`'s record.

## Risks

- **`text_width` and wrapping can disagree.** An application that
  computes a box from the estimate and then asks the backend to wrap may
  break a line where its arithmetic did not expect it. The step keeps
  the estimate documented and the wrap the backend's; a component that
  must agree with the layout needs the `Meter` this step declines, and
  the reference says so.
- **Ellipsis is not one character.** The platform decides where the
  ellipsis sits and how much of the token survives; the corpus pins each
  backend's own bytes and the text legs compare only to themselves.
- **The terminal has one font.** Its wrap is cell arithmetic, which is
  the right unit there and the wrong one on the Web; the units stay the
  backend's contract, as step 100 left them.
- **No RTL and no script shaping.** Wrapping a bidirectionally mixed run
  is a later decision that a per-word split cannot make.
