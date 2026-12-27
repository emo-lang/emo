# CHECK

Pending design decisions — deliberately kept out of the README until they are settled. Settled entries and the dated records live in `CHECK.done.md`; a reference to an entry or a record that is no longer here points here. The open entries are ranked as a work queue in `TOFIX.md` (copied out 2026-12-19); fix through either file and keep the two in step — an entry that leaves here takes its item there with it.

## The remaining work — one list (recorded 2026-11-05)

Every open task in one place, mirrored from the tracker it belongs
to; an item is checked off here the day its tracker entry is. The
compiler's standing debts carry no plan step yet — they are listed
here so they cannot drift, and enter `docs/TASKS.md` when a step
claims them.

**emo-ui — [the open questions](projects/emo-ui/docs/TASKS.md)
(registered 2026-11-05):**

- [ ] **Q4** — what the first application could not say — registered
  2026-11-24 from `apps/calculator`: four words the calculator needed
  and the core has no spelling for, each worked around by the
  application and decided by no one yet. *A length with a unit:* a
  `Style` number is a cell on a terminal, a point in a window and a
  pixel on the web. *A node's equal share:* `grow` divides what is left
  after each child's own width, so keys are one width only where a
  label is measured in characters. *A label by code point:* the
  terminal measures and the framebuffer paints a label a byte at a
  time. *A leaf's own height:* a key is one line tall wherever a cell
  grid or a glyph's line box is the unit. The calculator's README
  carries each with its evidence, beside two gaps this record already
  named — no keyboard, and a `Style` that says layout and nothing else.

Q4 is a design decision, not a scheduled task; it settles in the
core's package references.

- [ ] **The picker's arrow keys** — the wallpaper picker's selection
  moves by mouse and Enter/Esc only; ←/→ were left unwired (the
  launcher's byte vocabulary has no arrow bytes mapped yet), the
  desktop's right-press ladder and `wpick_byte` the places. Why not
  now: the arrow bytes' seat-mapping is a winbuf-round of its own, and
  the mouse path carries the feature whole.
- [ ] **The right press's occlusion** — the wallpaper menu opens
  wherever the bare-desktop left press would clear the selection
  (`tile == -1 && py >= header`), windows' rects unknown to the
  shell's ladder; a right-click over a window's spot opens the menu
  the same way the left-click selects through one. Same-shape-as-left
  is the decision; a per-window occlusion test wants the stack's walk
  exported to the shell (a kernel-side verb or query).
- [ ] **The v2 art's repaint cost** — every desktop repaint re-decodes
  the wallpaper whole (the architecture's shape since A13); with a
  photo art that is ~518K typed 2×2 fills per icon click under TCG
  (tens of ms). A decode-once/repaint-blit split is the standing
  optimization, parked until the ride says it hurts.
- [ ] **Thumbnail quality** — the picker's cells sample the 960×540
  source 3×3 into 320×180, then the dialog shows them 1:1 — the
  sampling's own softness is the source's, not a second scaling; a
  finer thumbnail wants a second encode pass (a smaller EMOWALL2 per
  candidate) and the volume's room for it.
