# Step 98 — Focus

**Milestone:** M45 — EmoUI v2: the interactive surface · **Prereq:**
step 97 (the pointer and the seam's second sink) · **Related:**
`docs/emo-ui.md` (Layer 5), `docs/emo-ui-missing.md` (§1),
`projects/emo-ui/` · **Status:** landed (2026-11-28) — T98.1–T98.8. The pure paths (corpus,
debug, SSR, terminal) and the browser golden run; AppKit and GTK compile
with the focus verbs and their window legs run on their hosts.

## Why this step exists

The toolkit has always owned the keyboard: a field takes the typing
because AppKit, GTK or the page says it has the focus, Tab moves on by
its own rule, and the application cannot ask which control holds the
keyboard. That is fine for a form with one field and wrong for anything
with a chart and a search box — a global key has to know whether the
person is typing.

This step moves the focus **model** into the core: the application owns
which control is focused, the toolkit mirrors it, and Tab is the
application's move.

## Goal

An application can say which field is focused, receive Tab and
Shift-Tab as keys, move the focus with a pure helper, and place a
field's caret; every backend that owns a field mirrors the decision to
its toolkit.

## Decisions settled here

- **Focus is application state, not a toolkit fact.** The model holds
  the focused control's name; `view` marks that field with
  `ui.focused_input`, and the backend gives the toolkit the focus. The
  core never reads the toolkit's focus back in v1 — a click into a
  field is a click message, so the application still learns it and
  updates the same state. Reading the toolkit's focus back needs an
  event the seam does not carry; it waits for an app that needs it.
- **A field's focus and caret are values on the node.** `TextInput`
  gains `focused` and `caret`; `ui.focused_input(value, event, caret,
  style)` builds one, and `ui.text_input` stays the simple form
  (`focused = false`, `caret = -1`). A node is a value, so the diff
  keeps the widget and the backend applies the change.
- **The focus order is the application's list.** `ui.next_focus(names,
  current)` and `ui.prev_focus` move through the names in the order they
  are given, wrapping. The core cannot compute the order in `update` —
  `update` receives no tree — and the application already knows its
  fields; a computed order would be a second source of truth.
- **Tab is a key.** The vocabulary gains `key_shift_tab` (1017) beside
  `key_tab` (9). A backend forwards both on the focused field's tag and
  **consumes its toolkit's own traversal**, so the focus moves once, by
  the application's rule. This is the same discipline as Enter: what the
  toolkit would do on its own, the application decides instead.
- **The caret is steering, applied on change.** `caret >= 0` places the
  caret (a collapsed selection) in the field; a backend applies it only
  when the value changed from the tree it last painted, so typing does
  not reset the caret every frame. Reading the native caret back is
  deferred — the trigger is an editor that needs it.
- **Fields only, in v1.** A button can take keyboard activation in a
  toolkit, but the model's ask is the typing control; a focused widget
  that is not a field waits for a keyboard-activatable control.
- **Backends without a toolkit focus say so.** The terminal and the
  framebuffer have no first responder: they accept the model and deliver
  the Tab key from their script or the raw loop, and the terminal's
  screen is unchanged. SSR renders `autofocus` on the focused field,
  because a page load can honor that and nothing else.

## The surface

```emo
def text_input(value String, event Int64, style Style) Node
def focused_input(value String, event Int64, caret Int64,
                  style Style) Node

// TextInput's new accessors
def focused() Bool
def caret() Int64          // -1 leaves the widget's own caret alone

def key_shift_tab() Int64  // 1017

def next_focus(names Array[String], current String) String
def prev_focus(names Array[String], current String) String
```

`focused_input` is one of the core's positional constructors; a field
that is not focused is `text_input`, and a focused one with no caret
opinion passes `-1`.

## Acceptance

- `next_focus`/`prev_focus` wrap, and an unknown current name starts at
  the first (or last) name.
- A focused field carries the flag and the caret; `keyed` preserves
  both; the diff keeps the widget.
- The debug backend steps a Tab on the focused field's tag and the next
  render's other field is focused; the same transition bytes are pinned
  on the compiled targets.
- AppKit, GTK and the DOM focus the flagged field and place the caret
  when it changed; they consume Tab/Shift-Tab and deliver the key.
- The browser stub page records `focus` and `setSelectionRange`, and a
  golden pins the two fields' focus moving on Tab.
- The existing goldens are byte-unchanged; `dune build` and `@fmt`
  clean.

## Tasks

- [ ] **T98.1** — The node and the vocabulary: `TextInput`'s `focused`
      and `caret`, `focused_input`, `key_shift_tab`, `keyed`'s copy, and
      the debug form's suffix only when focused (so old goldens hold).
- [ ] **T98.2** — The order helpers: `next_focus`/`prev_focus` with
      wrapping and an unknown current name; core assertions.
- [ ] **T98.3** — The loop test: a two-field app whose Tab moves the
      focus, stepped through the debug backend and pinned.
- [ ] **T98.4** — The terminal and SSR: the scripted Tab step; a
      focused field renders `autofocus`.
- [ ] **T98.5** — AppKit: `ui_focus` and `ui_set_selection`, the field
      delegate's `doCommandBySelector:` for Tab/Shift-Tab, and the
      backend applying focus and caret on change.
- [ ] **T98.6** — GTK: `ui_focus` and `ui_set_selection`, the key
      controller's Tab/ISO_Left_Tab, and the backend applying both.
- [ ] **T98.7** — The DOM: `dom_focus` and `dom_set_selection`, the
      keydown Tab/Shift-Tab with `preventDefault`, a stub page that
      records both, and a focus golden.
- [ ] **T98.8** — Docs and trackers: `docs/ui.md`,
      `docs/emo-ui-missing.md`, the plan and task trackers and their zh
      mirrors, and `CHECK.md`'s settle record.

## Risks

- **Two focus owners.** The toolkit can move focus on its own (a click,
  accessibility). The model catches up on the next click message, and
  Tab is consumed so it cannot diverge silently; a click that focuses a
  field without a message (a button inside a form) is the gap v1 names.
- **The caret and IME.** A chosen caret fights an input method's
  composition. `caret = -1` for "leave it alone" is the escape, and the
  first IME app decides whether a richer delivery is needed.
- **Diff identity.** A field whose focus changed must keep its element
  or widget; only the event (its listener) and the class (a rebuild) are
  identity. The backend applies focus and caret on the kept widget.
