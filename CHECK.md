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

**`Registry.on(msg)` gives every equal message value one tag, and two
buttons sharing a value break the web backend's press-lock (found
2027-01-01, not fixed).** `on` dedupes by `reg[i] == msg`, so a
toolbar pill and a watchlist pill registered with the same
`Chart(coin: 2)` share one tag; the backend's press-lock resolves the
tag with `frame_of`, which answers the FIRST frame carrying it, and
the click delivers only when the release lands on that frame — a click
on the second widget is swallowed. Worked around in
`~/mzevo/run/emo/daqing/tradingview` by giving the watchlist its own
`Pick` message; the core needs a decision — per-name tags the way
`on_input` has them, or a press-lock that accepts any frame carrying
the pressed tag — and the same question covers the macos/gtk `box.emo`
copies, which carry their own `event_of`.

**The web corpus never drives `point()` (found 2027-01-01, not
fixed).** The convergence corpus steps the shared application through
`deliver`/`deliver_text`/`deliver_key` only, so the whole pointer path
— hit-testing, the press-lock, the canvas forwarding — has zero golden
coverage; both browser bugs fixed on 2027-01-01 lived on that path and
the corpus stayed green throughout. The corpus grows pointer steps
(move, press, release, a canvas hover) once the press-lock question
above is settled, so the pins name the settled semantics.

**`emo build` does not reject a module reference cycle that `emo run`
rejects (found 2027-01-01, not fixed).** A page whose `shell` and
`app` modules referenced each other built cleanly as wasm
(`E5003` silent) and the interpreter run of the same tree raised
`E5003 module reference cycle`; the check lives on the run path only.
The gate belongs where the module graph is walked, not where the
interpreter happens to start.

**A struct named like a built-in core structure resolves construction
locally but method calls against the built-in (found 2027-01-02, not
fixed).** In a probe file declaring `struct Box[T]` — plain init or the
new `:field` sugar alike — `Box.new(7)` checked and ran, and
`b.get()` then died at run with `E4001 NoMethodError: Box[Int64] has no
method get`, while the byte-identical program renamed to `Wrap[T]`
(checker) / `Cell[T]` (the tour's own `emo run` program) works on every
backend. The checker passes the call and the interpreter's dispatch
misses it, so the two resolve the shadowed name differently; the same
shape presumably covers every built-in core name (`Box`, `Bytes`,
`List`, `Map`, `String`, `Array`, `ArrayBuilder`, `Atomic`, `Tuple`).
Found during the `:field` probe round (scratch
`.zcode/scratch/field-sugar-20270102-152207`); pre-existing, unrelated
to the sugar, left for its own fix — the compiler should reject or
correctly scope a declaration that shadows a built-in type name.
