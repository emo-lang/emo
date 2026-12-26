# CHECK

Pending design decisions — deliberately kept out of the README until they are settled. Settled entries and the dated records live in `CHECK.done.md`; a reference to an entry or a record that is no longer here points here. The open entries are ranked as a work queue in `TOFIX.md` (copied out 2026-12-19); fix through either file and keep the two in step — an entry that leaves here takes its item there with it.

- The twin's relative paths double the host cwd into the mapping under a redirect or root mount (2026-12-19, branch `develop`, the T-04 round): **found, not fixed — probed.** The twin's `absolutize` (`stdlib/registry/wasm/0.1.0/internal/wasi.emo`) joins a relative path against `emo.os_getcwd()` — the raw host process cwd — before `guest_resolve` maps it, so under a mount whose guest and host differ (`--dir ./out::/`, or `emo run --target wasm`'s own grant shape `--dir <cwd>::/`), a relative path maps to `<host root><host cwd>/<path>` — the cwd spliced twice — and answers ENOENT: running `emo-wasm --dir ./out::/` from a directory outside `./out`, a module's `file.write("a.svg", …)` lands nowhere (`file: cannot write a.svg: No such file or directory`), `os.getcwd` refusing beside it (`not granted (the grants cover ./out)`), while the Node reference host — which joins the module's own (guest) spelling of the cwd, the answer its `os.getcwd` gives — resolves the same relative write into the mount (`scratch/t04-node-grants/twin/`, the runner built on `c`). The recorded usages never walk this road: same-place mounts (`--dir HOST`) agree byte-for-byte on every road probed (the fixture's `(".", ".")` shape included, the cwd's guest spelling being the identity), and the redirect examples in both READMEs spell absolute guest paths (`/a.svg`), which map correctly on both hosts. The fix is the twin's own round: `absolutize` joins the guest cwd (the inverse map's answer) instead of the raw host cwd — the same one-line shape the Node host carries — with the fixture's goldens re-checked (they pin same-place roads, which stay byte-identical). Left alone here because the twin is the `wasm` package's compiled surface (fixture-pinned, `["ocaml", "c"]` targets) and the divergence is unreachable in every recorded invocation; the entry exists so the next twin round knows the road is open.

- Strings nested inside a container do not quote in every target's debug form (2026-12-23, branch `develop`, found on the way out of the TOFIX T-23 round): **found, not fixed — `debug_value` on the interpreter (and its `emo_ocaml_runtime.ml` twin) and `emo_debug_dyn` in `emo_c_runtime.c` recurse through `Tuple`, `Array` and `List` (`ArrayBuilder` on the interpreter and OCaml alone), so a String inside a container inside a Map value or an instance field still renders quoted (`println({ "k": ["a", "b"], "t": ("x", "y") })` answers `{"k": ["a", "b"], "t": ("x", "y")}` on the interpreter, `ocaml` and `c`). The other debug helpers quote only when the immediate value is a String and pass every container to plain `to_str` (`map_dbg` in `emo_wasm.ml`, `toStrDbg`/`toStrDbgP` in `ts_core.ts`, `emo_map_dbg` in `emo_beam.ml`, `emo_kv_string` on `riscv64`), answering `{"k": [a, b], "t": (x, y)}` there (probed in `scratch/t23-debug-quote/nested_check/`). C's `emo_debug_dyn` also falls through to `emo_render_dyn` on an `ArrayBuilder` where the interpreter recurses. Distinct from T-23's control-character escaping, which now matches everywhere.** Lead: whether the debug form recurses everywhere (one `debug_value` per runtime) or only immediate strings quote; then one helper per runtime matches it.

- An uncaught data-carrying raise renders its `data` on three paths only (2026-12-19, branch `develop`): **found, not fixed — `raise Exception.with_data("disk blew", { "op": "connect", "peer": "10.0.0.1:443" })` ends with `uncaught exception: disk blew (data: {"op": "connect", "peer": "10.0.0.1:443"})` on the interpreter, `c`, and `wasm` (the wasm sentence prefixed `ABORT: `), but with `uncaught exception: disk blew` on `ocaml` and `typescript` — the data Map rides the throw and the uncaught render drops it — and on `beam` the crash dump shows the raw Erlang term (`{emo_raise,<<"disk blew">>,{emo_map,…}}`) where every other path renders the Emo sentence; the `riscv64` build refuses the data-carrying raise outright (`the riscv64 target does not support an exception with a data map yet`).** With the construction gate in place (CHECK.done.md, the exception-construction round) the raise is the only observation channel an exception has, so the render is the whole story. Found on the way out of that round, probing the raise path on all seven legs (`scratch/t02-raise/data.emo`). On the same probe: `emo run --target beam` of the uncaught raise exits 0 — the Erlang shell's nocatch ends the boot and `erlang:halt(0)` reports success, the T-13 shape on `beam`. Not looked for: whether the hosted runtimes' uncaught handlers can share the interpreter's render rule, and where the beam entry should translate the nocatch into a loud exit.

- A non-finite float is still buildable through two doors on five targets — **found 2026-12-19 (branch `develop`, the T-05 round; found-but-not-fixed):** the round made float arithmetic refuse non-finite answers on every target (`division by zero`, E3005; the new `float overflow`, E3015; an out-of-range literal E1006 at compile), which leaves `sqrt` of a negative and `Float64.from_bits` of a non-finite bit pattern as the only doors that still build an infinity or a NaN — `sqrt(-1)` answers `nan` on the interpreter, `ocaml`, `c`, `typescript` and `wasm`, and refuses on `beam` (the raw `internal: badarith`), while `from_bits` refuses non-finite bits on `beam` alone (`from_bits met a NaN payload`); `riscv64` has no `sqrt` method at all (`emo runtime: no such method on this value`, the T-13 method-table family) and was not probed for `from_bits`. Under the finite-only rule these are the last leak: a program can manufacture a non-finite value on five targets, and the moment it meets arithmetic the program refuses (`float overflow`) — the boundary holds, the manufacture does not. **Lead:** refuse the non-finite result at `sqrt` (the math package already raises on a non-finite input at its own doors) and converge `from_bits` on the BEAM refusal; the `beam` sentence for the sqrt door rides the same round. Entry: "A non-finite float is still buildable through two doors on five targets".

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

**emo-ui — the harmony backend's v2 tail (registered 2026-11-29):**

- [ ] **H1** — the native-widget round: the tree serialized across the
  `.ts` seam and mapped to ArkUI components (`@Builder` recursion),
  `Style` to ArkUI attributes, so a page is real widgets with the
  platform's type, focus and hit testing — the pixel route stays the
  fallback.
- [ ] **H2** — text input and IME on the page: a kept field over
  ArkUI's `TextInput`, the focus model mirrored the way AppKit's
  `makeFirstResponder` is.
- [ ] **H3** — the clock: `clock_frame` over a vsync source
  (`DisplaySync`), `clock_timer`/`clock_after` over the page's timers
  behind the family gate the v1 refusal reserves.
- [ ] **H4** — the strict-`.ets` closure of the emitted core: the
  246-diagnostic census (204 `arkts-no-any-unknown`) worked down into a
  closed value union, so the runtime itself compiles under the rules
  the .ets page already lives under.
- [ ] **H5** — scroll physics, keyed diff to ArkUI's own diffing, and
  accessibility on the page.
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
