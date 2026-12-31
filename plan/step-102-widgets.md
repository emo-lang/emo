# Step 102 — The widget vocabulary

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 101 (overlay, split and the viewport) · **Related:**
`docs/emo-ui.md` (Layer 2), `docs/emo-ui-missing.md` (§2),
`projects/emo-ui/` · **Status:** landed (2026-11-29) — T102.1–T102.5. Every control in the `widgets` module is a tree of primitives, the widget corpus is byte-identical on the interpreter and all five compiled targets, and no backend learned a new node.

## Why this step exists

Two axes, an overlay, a viewport and a colour still are not a workspace.
A complex application is made of a toggle, a checkbox, a slider, a
drop-down, tabs, a table, a menu, a dialog and a tooltip, and the core
has none of them: every screen re-invents a checked box out of a button
and two texts. The assessment's question — what does complex GUI software
need that the tree does not have? — reaches its control half here.

## Goal

The vocabulary an application is made of, as **composable functions over
the primitives the tree already has** — not as new node classes, and not
as a new FFI surface. Each control is a pure `(state) -> Node` that the
application calls in `view`; its state is the model's, as focus and the
scroll offset already are.

## Decisions settled here

- **Controls are functions, not nodes.** A checkbox is a `row` of a box
  and a label; a slider is a `row` of a track and a thumb raised as
  pointer events; a drop-down is a button plus an `overlay` list; tabs a
  `row` of buttons plus the selected panel; a table a column of rows; a
  dialog an `overlay` with a scrim; a tooltip an `overlay` raised above a
  target; a menu a `column` in an `overlay`. The primitives already exist,
  so a new node class would duplicate layout, style and the diff for no
  behavior the functions cannot compose. This is the project's own rule —
  a construct must earn its place — applied to widgets: none of these
  removes a whole class of mistakes the way `for` or `begin/catch` do, so
  none is a node.
- **The state is the model's.** A control takes what it shows and the
  tags it delivers; it holds nothing. A checked flag, an open menu, a
  selected tab, a slider's value and a table's first visible row are the
  application's model, exactly as focus and a scroll offset are. A control
  with local state would be a second model, which Layer 5 forbids.
- **Events are the ones the seam already has.** A control calls back with
  the registry tags `view` is handed: a click tag for a toggle, a tab and
  a menu item; an `on_input` tag for a slider's value through the pointer;
  a field's tag for a search box. The vocabulary adds **no sink and no
  payload**: a control that needs a value reads it from a `Box` the
  application passes, the way the metal desktop does. This keeps the
  callback tier — one `Events`, one `Pointer` — untouched.
- **The vocabulary is one module, `widgets`, in the core package.** It is
  pure Emo like `scene` and `debug`, so the interpreter and every compiled
  target run it; a backend sees only the primitives it already knows. It
  ships in `emo/ui`, reached as `widgets.*` once the package is required.
- **What is a control and what is a placement.** A **separator** and a
  **tooltip** are placements the tree could always have built (a one-pixel
  `spacer` with a fill, an `overlay` above a target) and land here as
  helpers; a **dialog** is an `overlay` plus a focused field and a couple
  of buttons; a **menu** is a `column` of items in an `overlay`. None adds
  a node; each earns its place by being the one spelling the application
  would otherwise copy forty times.

## The surface

```emo
// toggle.emo's sibling module, `widgets` (pure Emo, the core package).

// A box a person clicks to check or uncheck; the tag is the click's.
def checkbox(checked Bool, tag Int64, label String, style ui.Style)
  ui.Node

// A track and a thumb; the tag is an `on_input`'s, and the value rides the
// pointer. `value` is 0..100.
def slider(value Float64, tag Int64, style ui.Style) ui.Node

// One of a set; `selected` marks it. The tag is the click's.
def tab(label String, tag Int64, selected Bool, style ui.Style) ui.Node

// A drop-down: the button, and (when open) its items in an overlay.
def dropdown(label String, open Bool, items Array[ui.Node],
             tag Int64, style ui.Style) ui.Node

// A table: the header row and the body rows, each an Array of cells.
def table(header Array[String], rows Array[Array[String]],
          style ui.Style) ui.Node

// A dialog over a scrim, with a title, a body and its buttons.
def dialog(title String, body ui.Node, buttons Array[ui.Node],
           style ui.Style) ui.Node

// A menu: a column of items.
def menu(items Array[ui.Node], style ui.Style) ui.Node

// A tooltip: text in an overlay above a target.
def tooltip(target ui.Node, text String, style ui.Style) ui.Node

def separator(style ui.Style) ui.Node
```

## Acceptance

- Each control builds a tree of primitives only, so it runs on the
  interpreter and all five compiled targets and needs no backend change.
- A widget corpus renders every control through the debug backend and is
  byte-identical on the interpreter and all five compiled targets.
- The terminal, Web and native backends render the corpus's screen
  through the primitives they already lay out; no backend learns a new
  node.
- `dune build` and `@fmt` clean; every existing golden byte-unchanged.

## Tasks

- [x] **T102.1** — `checkbox`, `slider`, `separator` and `tab`, over a
  `row`, a `button` and a filled `spacer`; core assertions.
- [x] **T102.2** — `dropdown`, `menu` and `tooltip`, over an `overlay`
  and a `column`; assertions.
- [x] **T102.3** — `table` and `dialog`; assertions.
- [x] **T102.4** — The widget corpus: every control through the debug
  backend, pinned on all five targets and wired into the umbrella gate.
- [x] **T102.5** — Docs and trackers: `docs/ui.md` and its zh mirror,
  `docs/emo-ui-missing.md` §2, the plan and task trackers, and
  `CHECK.md`'s settle record.

## Risks

- **A control is only as good as its pieces.** A slider built from a
  track and a thumb gets the thumb's drag from the pointer, not a native
  slider's; a table built from rows has no column virtualization yet. The
  trade is deliberate: the functions compose with every backend on day
  one, where six new native controls would not.
- **The state is boilerplate.** A control that holds nothing means the
  application writes the flags — the gap note's "forty pieces of
  bookkeeping". That is the model's job by design; a component-local state
  is a later design, not this step.
- **A drop-down's overlay and the focus.** An open drop-down paints above
  its siblings but does not capture the keyboard; a keyboard-operated
  menu needs the focus model (step 98) the application already drives.
