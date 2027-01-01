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

The list is closed (2026-12-28): Q4 and the four wallpaper items —
the picker's arrow keys, the right press's occlusion, the v2 art's
repaint cost and the thumbnail quality — are settled and moved to
`CHECK.done.md`; every tracker entry is checked off.

## The wasm web track (opened 2027-01-01)

**The tree's ocamlformat state disagrees with the local formatter
(found 2027-01-01, not fixed).** Running `dune build @fmt` on this
machine promotes repo-wide reformats of files the canvas-door work
never touched (17 files backed up at
`/Users/daqing/protected/tmp/20270101-*-fmt-drift/`, then restored);
develop's formatting was produced by a different ocamlformat version.
The new code is hand-formatted to match the tree's current style, and
`@fmt` stays unrun until the version question is settled.

**`projects/emo-wasm` (the Emo twin) does not carry the canvas doors
(found 2027-01-01, not fixed — a documented limitation).** A canvas
module fails to link there with the missing import named; the surface
is the browser host's and the no-op legs are the Node host's. The twin
grows the doors when a trigger needs drawing there.
