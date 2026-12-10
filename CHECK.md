# CHECK

Pending design decisions — deliberately kept out of the README until they are settled. Settled entries and the dated records live in `CHECK.done.md`; a reference to an entry or a record that is no longer here points here.

- The presses' press-ats stop being delivered after the seat's first maximize toggle (2026-12-10, branch `feat/modern-emo-os`): **found, not fixed — the M39 A39.2 ride's double-click beats: the first toggle lands whole (`seat max 1`, `comp 480 228 3615198424`, the wire's own), and every press after it times out — the pointer ring's pushes continue (the button's down `ptr push 1`, the moves `ptr push 3`, the press-ats `ptr push 4`), the input service's stream takes stop, the terminal's read parks on, and `seat reset` never arrives. Before the toggle the same presses delivered (`stream press 38` twice, the probe data the removed diagnostics took). The probe order for the next session: (1) the era poll's drain of the chrome-share moves (types 2/3) against the app's press-at at the ring's head — the poll is parked at the parent's era gate and the presses' move-at steps precede the press-ats in the ring, so the head's judgment may hold the press-at behind moves the poll no longer drains; (2) the toggle's own writes (`win_scale`, `win_move`, the present's compose) against the held reads' judgment — the focus the toggle never touches, but the comp's state the serve's eye reads may move; (3) whether the press-at's *pushes* after the toggle even carry the right shape (the ring's word's type halves, the beats' btn/abs choreography's own). The beats and the machinery are in the tree (the A39.2 box's record); the delivery is the desktop era's app-window presses' first test, so this may be a pre-existing serve gap the first test surfaced, not an A39.2 regression.**

- The metal ride's choreography carries the Dec 8–9 changes' own staleness past the probe and the resize eras (2026-12-10, branch `feat/modern-emo-os`): **found, partially fixed, the rest the ride-restoration round's — the Dec 8–9 commits (the pill restyle, the close-vanish, the counter command's refusal, the terminal's position, the volume's growth) left `run.sh`'s beats and the chain's pins stale, and the M39 ride walked into them one era at a time: the dock-press coordinates (the old shelf's tile 1 at x 76; the pill's tiles at 890+), the `.screen` and `.client` display beats' screendumps racing the vanish's composes (the probe's and the reborn client's holds now take the state while every surface stands — the M39 record's), the launcher's catalog filter (`ter` matches `counter.elf` too; `term` the four keys), the terminal's mount comp (`comp 250 400` was the old position's; `comp 250 270` the current's), the boot's volume counts (`blk 8192` → `blk 16384`, `fs ls 8` → `fs ls 11`, the first boot's `files 9` → `files 10`), the ledger's pin (`frames 2025 1737` → `2828 2537`), and the counter session's dead road (the REPL's refusal since M38's freeze guard; the beat and the chain's lines out). **The run's remaining red: the apps' frames' assertion — the corpus's digests include the terminal's session's frames (`frame 1302292983`, the golden's `type h` script's) the metal's beats never produce (the metal's session rides `echo x`, the M38 record's own "the frames this section pins are the metal's own fold, not the hosted script's" applied to the session's *section* but not the apps' whole-corpus digest sweep) — the sweep's scope and the eras past it (the device keys' route to a session's seat: the Shift+arrow resize asks the ride's delivery could not reach; the serial bytes 0x02/0x05 the road that works) the ride-restoration round's, riding the M39 phase's preamble's debts.**

- The dash session's metal pins are the next capture (2026-12-08, branch `feat/modern-emo-os`): **found, not run — A38.2's child session landed in code (the compiler's `fork_self`, the wrapper's `syscall.fork`, the terminal's two pipes, the child's dup onto 0..2 and `execve dash.elf`, the parent's watch, the local line and its echo, and the boot's dash word), but the default build carries no dash, so `run.sh`'s terminal section still pins the in-place line. The EMO_DASH desktop's first ride owes the child session's frame digest (the `term_digest` under the dash path) and the drain counts as dash's prompt and the echo land, and `run.sh` wants the branch: a dash-carrying volume's serial says `dash.elf` at the install, the in-place default does not. The fork itself is compiled and linked (the helper in the app image's R E segment, the resume in the same) but no metal run has executed verb 52 from an Emo caller yet.**

- A key racing the child's death can kill the terminal (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — the parent's write end loses its reader at dash's exit, and the kernel's `pipe_do_write` raises SIGPIPE on a readerless pipe; the Emo app installs no disposition, so a key already queued before the death can end the terminal whole (the exit event queues before later keys, and the session's `alive` flag closes the ordinary window, but the race stands). The fix is a signal surface's — `sig_mask` and a handler wrapper in `syscall.emo`, the session's writes parked under SIG_IGN — or the input service's; not taken.**

- A windowed session's children speak to the serial console, not the window (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — the terminal's session is the corpus's def set run in place (`terminal.elf`), so its own lines land in the grid, but a command's child (the `exec uutils.elf …` shape, `exec_args`) gets a fresh descriptor table at its new pid, and its console bytes ride the console service to the serial line while the window sits quiet.** The road the tracker's M38 names — the session as a child process over the pipes — has its kernel half landed (verb 69 `pipe_watch`, the ready event the input service answers for the held reads; the spawn's binding copy), but its birth wants the fork verb (52), and the fork's caller side is a shim the Emo runtime does not have: the C library's `fork.s` saves the callee-saved state and hands (sp, entry) to the gate, and the Emo surface names neither a def's address nor a context frame — a compiler round of its own. The spawn verb is no road: its child builds off the boot image's global table (`space.build`'s own note), so a spawn from an exec'd image runs the caller's entry on the boot image's memory (measured 2026-12-08: the spawned child faulting at the arena's identity, `user fault 36 cause 13`), and the exec'd caller's fresh table at exec_args is the fresh-pid fact above. When the shim lands, the C library already routes fd 0..2 by the binding map (`emo_posix.c`'s `fd_kind_of`), so a `dash.elf` session inherits the pipes whole. **Updated with A38.2 (2026-12-08):** the shim stands — the compiler's `fork_self` and the terminal's forked dash session over the pipes — and the dash shape closes this gap; the in-place shape the entry was found on is the fallback now and keeps its serial console children.

- The windowed line has no cursor movement and the grid no scrollback wheel (2026-12-08, branch `feat/modern-emo-os`; the user's live report drove the first half fixed same day): **the glass's two drops are fixed — the line longer than the row now wraps to the next row and the bottom's reach scrolls the rows up one (the top row the price, the caret holding the last row), the window widened to 80 by 22 (880x560) so the shell's longest line (the help's 78 bytes) lands whole; the user's two symptoms (the help cut at 44 columns, the Enter that answered nothing once the fourteen rows ran out) both gone, the metal's folds pinned through both boots.** Still open: the arrows (the line's caret kernel is A33.1's road), the scrollback wheel behind the glass (a ring plus a repaint offset), and the ANSI subset (the banner's SGR cyan folds as drops — the window shows the banner plain where the serial shows it colored).

- `poweroff` in the terminal window ends the window, not the machine (2026-12-08, branch `feat/modern-emo-os`): **decided for the MVP, recorded for the ruling — the exit verb is the boot pass's, and a window's image is no boot pass, so the window's `poweroff` exits the terminal app whole; the machine's off switch is the serial console's `poweroff` (or the window's `Ctrl+Q`).** Whether the word should reach the machine from a window (a desktop power-off verb the panel owns) is the M40 Control Center's question; the terminal takes no side until it does.

- A Strike instance's methods refuse to dispatch from an app image on the metal (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — the terminal's first cut computed its grid bounds off the strike (`fs.advance(fs.glyph_of(\"M\"))`, `fs.line_height()`) and died at mount: `user fault 35 cause 13 at 0x87101d8a` (inside `emo_dyn_method`) loading a garbage receiver, the same PC across three different builds, the frame digest never reaching the wire. With the metrics gone (the corpus's own 44x14 bounds) the same image mounts, presents, and folds to the hosted digest (`frame 1285670929` on the wire, run 4).** The editor constructs a strike and hands it to `ui_fb.backend` — the strike's methods run inside the ui_fb package, same-package — and no app before this one called a Strike instance method from its own side, so the cross-package instance dispatch has never been exercised on a riscv64 app image. Not looked for: whether the fault is the class table's registration for package-carried classes in app profiles, or the dispatch's receiver shape; the terminal keeps the corpus's constant bounds until the dispatch is fixed, and the fix would want a bound-computing def inside `ui_fb` regardless (the pixels' arithmetic the package's own).

- The keyboard's device events had no reader in the desktop loop (2026-12-08, branch `feat/modern-emo-os`): **fixed same day — the desktop loop grew the keyboard arm (emo-desktop M28's keyboard half on the metal's own keys): the open panel and the locked face consume the key's byte the seat's translation names (`key_byte`, the US layout's Shift layer), the modifiers the two scratch cells keep across their presses and releases, and a key when neither face holds the machine's ear stays the focused window's own. The launcher's and the lock's faces take the focus at their opens — the keyboard's ground rule serves the first asker and the era's poll parks first reading no keys, the panel's line starved without the focus — and the gate's sendkey beat walks the user's whole path (the panel reopened, `ter` narrowing the catalog to the terminal's row, Enter launching it, the window's mount the wire's proof). Boot 1 runs the whole golden green end to end, the physical path verified. Open: boot 2's sendkey beat timed out once (`panel key 20` never delivered — the wake-loss race class the tick's re-broadcast names, or boot 2's own state).**

- The desktop golden's launcher fixture pins the painted row count, not the catalog's (2026-12-08, branch `feat/modern-emo-os`): **fixed same day — `paint_launcher(s, f, line, names, n, sel)`'s `n` is how many rows the panel paints, and the fixture's calls carried the old five-app count while the catalog grew the terminal's row — the golden painted five rows, the metal's real panel painted six, the folds structurally apart (`985765101` against `3690392675`). The fixture's `n` follows the catalog's count now, the golden regenerated, and the metal's fold matches the corpus's digit for digit.**

- A window's close leaves a 1-shade restoration band the desktop model cannot express (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — after the terminal's close, the freed rect's band carries pixels one shade off the wallpaper's formula, and the offset's row tracks the model's skip bound exactly (`(343,756)`, then `(343,772)`, then `(343,756)` again at boot 2 — always the first pixel the walk checks past the skip, the band's whole width off by the same shade).** The RLE on the volume is formula-exact (decoded and compared byte for byte: the volume's pixel at every measured point equals the model's wall), and the comp's undisturbed wallpaper pins clean at thousands of pixels every beat — so the offset lives in the close's own restore: `comp_clear`'s flat-background store (T8.13's "the background, not its last frame") meeting the wallpaper's damage repaint at the boundary, its blend one rounding shy of the source. In boot 2 the band reached the M28 launcher's fold (the panel's first row over the band), which is how the gate met it. The gate's terminal section asserts the close through the exit trace and the dock's count; the terminal-out beat's pixel walk is withdrawn (CHECK.done's candidate), and the comp round — the restore path's blend at the damage boundary — is the next session's first candidate.

- The dock has no terminal tile (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — the terminal mounts by the REPL's `exec terminal.elf` (the editor's own first road) and the dock's tiles stay counter/files/editor; a fourth tile changes the desktop golden's ten dock digests and the chrome's geometry pins together, so it waits for the tile round that wants it (the tracker's M40 reskin or the launcher's enumeration).** The volume carries `terminal.elf` (the boot installs it), and `exec terminal.elf` from any console line opens the session.

- The value-kind leak caps the machine's fixed arenas under sustained desktop churn (2026-12-07, branch `feat/pass-all-tests`): **partially fixed — the compositor's own wall is seated, the runtime's leak debt stands.** The soak's first red was the compositor's instance dying of its own heap (`heap gone in process 16`, `comp gen 3` right behind it) at the sixth churn cycle: the comp's respawn spawned on whatever run word the last bracket left — the services' four blocks or a neighbor's leftover — the machine's busiest process on the smallest seat, the churn's retained transients spending it, every restart's fresh instance inheriting the same shrunken word. The seat is the compositor's own bracket now (`frames.arena_for_comp`), and the churn's fragmentation forced the seat out of the buddy entirely: the boot reserves the seat whole (48 blocks claimed at the region's top beside the screen carve, outside the freelist — the apps' 129-block image runs never lose their run to it, the margin the seat's earlier buddy-backed bracket ate in the golden ride's editor exec, `take_run 129 no: 357 88`), the take hook swaps per bracket (`frames.comp_seat_take` answers the reserved range, `runtime.S` parks the two entries), and the death's walk home leaves the seat claimed (the give's range guard). The comp's death left the churn entirely: the no-exec probe's ten minutes of panel-and-slide churn ran zero `heap gone` where the unfixed image died twice inside three. The layer beneath is the runtime's own, the debt `frames.emo`'s profile comment already names ("the value kind's leak is the runtime's own"): the same probe ran on past the comp's wall and spent the **root's** 32 MiB image heap — `user heap 1 gone` at roughly twelve minutes of pure churn, the machine's end (the exit route's `dma ok`, `frames 2593 2328`) — roughly 2.5 MiB a minute of retained transients reaching whoever's arena is next largest. The frame region itself stayed healthy throughout (largest 604 of 948 at the death; the soak's quiet ledger flat, held 226→232 over four cycles). Open: the reclamation round — whether the metal runtime grows a collector (the GC doors the `gc_metal` demo drives are the seed), or the transient shapes (the interpolation's strings, the received tuples) take deterministic frees; until then every fixed arena is a clock, the comp's reserved seat moved the machine's first strike from six cycles to the root's half hour, and the ten-minute soak's window is green inside that margin while a half-hour of pure churn is not.

- `dom`'s parser copies its open-tag stack one entry at a time (2026-12-07, worktree on `develop` at `8cedb768`): **found, not fixed — `open_pushed_at` appends one entry per recursive call, and an array append copies the array it grows, so nesting `d` levels deep copies 1 + 2 + … + d elements into the stack the children run with, and the whole document about N³/6 element copies and N²/2 calls: at the 512-level cap 22.5 million copies and 131,000 calls. On a compiled target or under V8 that is nothing — the Node host parses 512 nested `<div>`s in under a second — and under the Emo interpreter it is the whole run: the relaxed parse of 64 nested `<div>`s takes 7 s under `projects/emo-wasm`, of 128 takes 27 s, of 256 takes 131 s, and of 513 does not finish inside 900 s on its own — most of `dom_relaxed`'s 1,277 s run under the runner — which is why `dom_relaxed` is the slowest example under the runner now that its call stack no longer kills that test (`CHECK.done.md`).** Both parsers share it — `element_with_children` is the strict parser's road too — and no test shows it: the examples nest a handful of levels. The fix's shape is one append per level, `open.append(name)`, which copies `d` elements at level `d` — 171 times fewer at the cap — and makes no call per entry; whether the stack is copied at all is the decision behind it, since the comment above `open_pushed` names the contract the copy serves (sibling runs never see each other's pushes).

- The GC conformance corpus has no generator on this machine (2026-12-06, worktree on `develop` at `8cedb768`): **found, not fixed — wabt 1.0.42, installed through Homebrew on 2026-12-06 and still the newest release, is the newest `wast2json` there is, and it does not read the GC text: at the testsuite's `4be0857b` (2026-12-03) sixteen of the seventeen `test/core/gc/*.wast` files fail to parse — `type-rec`, `type-canon`, and `type-equivalence` with them — because `anyref`, `struct.new`, `(rec …)`, and `(array i8)` are syntax errors to it, with `--enable-gc` as without it, and its binaries hold none of those tokens.** What it does read is the typed function references and the tail calls (`--enable-function-references`): `call_ref`, `br_on_null`, `br_on_non_null`, `local_init`, `ref_as_non_null`, `ref`, `return_call`, and `return_call_ref` vendor at that pin to 74 cases and 143 commands, and the `c` leg passes every one — none pending, none failed — a scratch measurement, since the lists are not in the tree. The MVP lists are untouched and their pin stays. The roads: a dumper of our own on the spec's own parser — the reference interpreter's declared dependencies (`dune` ≥ 2.9, `menhir` ≥ 20220210, OCaml ≥ 4.14) are all in the opam switch, so it would be a local build and install nothing; it has not been tried — writing the `wast2json` shape for every family file, GC included; the function-references half vendored now and the GC half left for a wabt that grows the text; or the whole of T107.7 waiting for that wabt.



- The Emo wasm runner runs compiler-built modules about a thousandth of V8's pace (2026-12-06, worktree on `develop` at `8cedb768`): **found, not fixed — a boxed loop iteration costs about 0.8 ms and a compiler-emitted call 0.6–1.2 ms under `projects/emo-wasm` built on `c`, where V8 finishes the same million iterations in under a second; `examples/fib` (fib(20) plus a million-iteration count-down) does not finish in five minutes, both measured before the frame machine.** A hand-written MVP loop costs about 1.3 µs per instruction and a lone GC instruction adds a few microseconds — the same numbers before and after step 107 — so the cost is not the GC instructions. The sampler puts it in the interpreter's re-decoding: a `Reader` object allocated per instruction step, `end_of` rescanning a block's bytes, and field reads by name. The frame machine (`CHECK.done.md`, 2026-12-07) took the second back in part — a block's end is scanned for where a branch out of it or an `else` needs it, no longer on every block entered — and the seventy examples the proof finishes in its first pass take 186 s under the runner where they took 323 s, `sql_demo` 128 s where it took 406, `typed_calls` 106 s where it took 119; the other two costs stand, and so does the verdict. The compiler's code multiplies it — a struct allocation per boxed value, a call per arithmetic operator, an `if` per dispatch. The fix's shape is a decode-once instruction cache per function body, which is a redesign of step 22's lazy validator rather than a patch; until then the runner is for programs that print, not programs that compute.

- A closure's capture of a `var` is not one thing on every target — **found, not fixed (2026-12-07, worktree `ab21` at `a13f937a`).** The semantics the interpreter, `ocaml`, and `typescript` already share: a captured `var` is a live cell — a read sees the latest write, a write inside the closure lands where the definer reads, and the binding outlives its block when the closure escapes with it (`make()` returning the block still answers the written value); each execution of a binding site births its own cell, so a `var` bound in a loop body pins per iteration (three closures kept in an array answer 0, 1, 2, not the last value). The same-block window is the only legal shape — E4012 fences every capture from a block that provably encloses the arrow (`docs/var-escape.md`), and a `for` header's variable cannot be captured at all. The `c` target carried the same snapshot the other stragglers still do until 2026-12-07, when it was fixed on this worktree (uncommitted, `src/emo_codegen/emo_c.ml` only): a captured `var` binds into a box — every execution of the site births the cell, the closure takes the box itself, reads and writes dereference — and the write shape that used to refuse (`the c target does not support assignment to \`x\` here yet`, because `closure_free` filed an assignment's target under "bound") now compiles. `beam` carried its own snapshot and `wasm` captured nothing at all — both fixed the same day (CHECK.done.md): beam's cell is one shared row of the `emo_cells` table keyed by a fresh ref; wasm's closure struct grew the captures array beside the code pointer and a captured `var` rides the same `$vbox` cell the two ends dereference. Eight probes in `scratch/varcap/probe/` (`run.sh TARGET FILE`, targets `beam` / `c` / `typescript` / `wasm`) byte-match the interpreter on all four: read-after-write 2, writes propagate 2/3/3, the escaped cell 2, per-iteration 0/1/2, const capture still snapshotted at 7, nested closures 13/10, recursion pinning per generation 203 where the snapshot answers 3, a `String` cell `ab`. **The one straggler left, found, not fixed:**

  - `riscv64` snapshots by value, and its write shape refuses with a message about something else. The by-value capture is a stated stance, not an accident — `closure_free`'s comment reads "Capture is by value — mutable state is Box's job" (`src/emo_codegen/emo_riscv.ml:683`), and `emit_closure_creation` (`:3035`) copies each captured slot's current word into the record at creation, so `x = 2` after the block answers 1 where the interpreter answers 2 (read probe and escape probe both). An assignment inside the block makes the var drop out of the capture set the same way the c target's old walk did (`Assign_var` files its target under bound, `:736`), the body's read then finds no slot, and `slot_offset` (`:478`) refuses with `a reference to \`x\` here (module-level constants shared with defs land later)` — that message's audience is a def naming a module-level const, not this. Open: whether the metal target learns the shared cell (every read/write through an EMO_BOX hop, on the hot path, with the GC's retain/release accounting to re-walk) or keeps by-value capture with the write shape refusing — loudly, under a message of its own.
  - `wasm` captures nothing at all: **fixed the same day (2026-12-07, CHECK.done.md)** — the closure struct grew the captures array, `const` captures ride it as values, captured `var`s bind into `$vbox` cells both ends dereference, and the eight probes byte-match the interpreter.

- A process parked in `receive` never triggers the deadlock gate on `wasm` — **found, not fixed (2026-12-07, branch `feat/fix-c-target`).** `receive { 1 then { … } }` at the entry with no sender: the interpreter refuses with the scheduler's E3012 (`all 1 waiting processes are blocked; no message will ever arrive`, exit 70); `wasm` prints nothing and exits 0 — the entry parks, the driver finds everyone blocked, and the program just ends. `beam` refuses with the same sentence (its gate landed 2026-11-26). Found while smoke-testing the capture work's park path; the smoke's real payload (a captured `var` written inside the resumed branch) answers byte-identically on the interpreter and `wasm` (101). Not looked for: whether the driver's loop has the blocked-set bookkeeping the beam gate compares (the `emo_blocked` table's twin), or whether a spawn-with-no-root-work shape differs.

- A `return` inside an arrow written at the program's top level answers nothing on the compiled targets — **found, not fixed (2026-12-07, branch `feat/fix-c-target`).**

  Not looked for: whether the checker should tighten the same-block window itself (today the closure can escape the block and the cell is what keeps the program honest — the docs' "worst-case reading" the approximation accepts), and what the `harmony` target does with the shape (not probed; no toolchain here).

- A `return` inside an arrow written at the program's top level answers nothing on the compiled targets — **found, not fixed (2026-12-07, branch `feat/fix-c-target`).** `const make = -> { … return f }` at the entry's top level type-checks clean, the interpreter answers the closure, and `c`, `typescript`, and `beam` all print nothing and exit 0 — the entry's output vanishes whole, not just the closure's. Found through the escape probe's first shape; the probe now escapes the closure through an outer binding instead, and the shape itself is unprobed beyond that. Not looked for: where each target's entry delivery drops the returned value (the entry wrapper's own `return` door is the suspect), and whether a `return` inside a `def` at top level behaves the same.

- An assignment-bodied closure fails the `ocaml` build — **found, not fixed (2026-12-07, branch `feat/fix-c-target`).** `const inc = -> { n = n + 1 }` — an arrow whose last statement is an assignment — type-checks clean, but `emo build --target ocaml` dies in the generated `.ml`: the body's `try … with Return_signal v -> v` lowers the assignment to `unit` where the runtime's value type is expected (`This expression has type unit but an expression was expected of type Emo_ocaml_runtime.Emo_eval.value`). The interpreter, `c`, `typescript`, and `beam` all answer the shape; the probe suite runs the `ocaml` leg by hand for now (`scratch/varcap/probe/run.sh`'s header). Not looked for: where the ocaml emitter decides a closure body answers its last statement's value, and which other statement forms trip the same unit-vs-value mismatch.

- A path that names a directory of modules lists none of them (2026-12-05, branch `develop`): **found, not fixed — with `shop/order.emo` and `shop/pricing.emo` in a project, `shop.` answers an empty completion list, where `shop.order.` answers `order`'s declarations as usual.** A bare word now completes the root (`sh` gives `shop`), so the path leads one dot in and stops: `member_items` resolves a receiver only to a module, a container, or a builtin type, and `shop` names no module — `resolve_module_prefix` finds none at `["shop"]`. Listing the next segments wants a rule first: for the project's own tree they are the submodules under the path, but `internal/` is subtree-private (E5001) and must not be listed from outside its subtree, and a package's entry module already answers its top-level declarations at the same dot (`json.`), so whether its submodules join that list is open too.

- Two builds materializing one dependency into the shared cache at once can end in E5007 (2026-12-05, branch `develop`): **found, not fixed — two `emo build` processes started together from two projects that pin the same packages can end one of them with `error[E5007]: ~/.cache/emo/<name>-<version>-<digest>/package.emo.materializing.<pid>: No such file or directory`, pointed at the project directory, exit 65.** Two of three rounds failed that way and five later rounds all passed, so the window is timing-dependent. Reproduced with compilers built from `61f3f309` and from `3f217eb6`, so it predates the module-level `http.with_timeout` it surfaced under. The message is `Emo_pkg.Registry.materialize`'s `Error` raised through `dep_error` (`src/emo_project/emo_project.ml`, the loop that fetches and materializes each lock entry); the name in it is the per-process temp `materialize_file` writes before the rename (`src/emo_pkg/emo_pkg.ml`). Not traced: `materialize_file`'s handler retries an ENOENT once behind a fresh `ensure_dir` and reports a second failure as `cannot materialize …`, so the way the raw temp-name message escapes is not yet understood. It matters wherever builds run side by side — dune's rules, or two terminals.

- A statement that is not a field assignment is silently ignored inside a `package` block (2026-12-05, branch `develop`): **found, not fixed — `package { println("…") … }`, `package { return 1 … }`, and `package { break … }` all pass `emo check` and `emo deps resolve` with exit 0 and no diagnostic.** The manifest reader is strict about its fields — a missing one is E5101, an unknown one or a non-literal value is E5103, and a field assigned inside an `if` is refused as missing — but `Emo_eval.run_restricted`'s `handle_stmt` matches only an assignment or a binding, and any other statement falls through unexamined: it is never evaluated and never refused, so a control-flow statement and a side-effecting call alike vanish without a word. Found while closing the top-level `return` (CHECK.done.md): the manifest path never reaches that statement, which is why it neither died before nor refuses now. The field checks are untouched by this. Open: whether the manifest profile should refuse every non-assignment statement in a `package` block by name (the strictness rule — no silent fallbacks), and with which code — the E51xx manifest family or a parse-time refusal in the manifest profile.

- An `Exception` that is constructed and then read answers five ways (2026-12-04, branch `feat/http-proxy`): **found, not fixed — `const e = Exception.new("boom")` followed by `e.message` (or `e.data`) prints `boom` on the interpreter and the `ocaml` target, ends on `c` with `runtime error: a value of the wrong type was used where a type was expected` (exit 70, the same inside a def), ends on `typescript` with `uncaught exception: boom` (exit 70), crashes the `wasm` compiler with `Failure("wasm: unknown class Exception")`, and fails on `beam` at run time (`emo_run:main()`); `e.to_string()` refuses at the `c` build with ``the c target does not support the class `Exception` yet``, and the construction itself refuses at the `riscv64` build the same way.** `emo check` is clean on every target. Only the `raise` operand works everywhere — the same raise ends with `uncaught exception: boom` on the interpreter and `c`. Surfaced by a named-argument probe that printed a constructed exception's message. Not looked for: what the c target's cell carries for the instance, and whether the five targets should learn to construct the instance or the checker should refuse the construction outside a `raise` on them.

- `to_string()` on a `Pid` is not a method on `riscv64` (2026-12-04, branch `feat/http-proxy`): **found, not fixed — `self_pid().to_string()` ends the program with `emo runtime: no such method on this value` where the interpreter and the five other compiled targets print `<pid 1>`; and `emo run --target riscv64` still exits 0 after that error.** A four-line probe pins it, and it is the same with and without this branch's spawn change (run against a compiler built from the previous commit). Surfaced by a spawn probe that printed a received pid: on `riscv64` its output stopped at the first line and the run still reported success. Not looked for: where the metal target's method table drops the `Pid` arm, and whether the exit 0 is the runner's or the kernel's.

- Binary data through a `String` is not byte-transparent on `typescript` — **found, not fixed (2026-12-04): `read_line`, `read_exactly`, and `read_all` decode each read's bytes as UTF-8 into a JS string and `write` encodes it back, so a lone byte at or above 0x80 — half of a multi-byte sequence, or any byte of a binary protocol — becomes U+FFFD and is written back as three bytes.** A byte-at-a-time tunnel relay written in Emo corrupts a TLS ClientHello on its way through, and the TLS server answers alert 50 (`tlsv1 alert decode error`); the same relay is byte-identical on the interpreter, `c`, and `ocaml`, where `net.md`'s "Emo strings are byte strings" holds. No program in the tree relays binary data through a `String` on that target — `net.tls_wrap` and the `http` package's proxy tunnel ride Node's own socket — so nothing is red today. Not looked for: a byte-carrying read on that target (a `Bytes`-answering door, or a Latin-1 string lane). Confirmed 2026-12-05 on the suite's own tunnel case (`a client from with_proxy tunnels https through the proxy`) and on the same program with a client from `http.with_timeout`: three of three on `typescript`, on compilers built from `3f217eb6`, from `61f3f309`, and from this tree; the same program through a byte-transparent Python relay answers `200 origin saw POST over tls` three of three.

- A float divided by zero is not one thing on every target — **found, not fixed (2026-11-24): `1.0 / 0.0` is a runtime error on the interpreter (E3005, exit 70) and on `ocaml` (`Failure("division by zero")`), an infinity on `c`, `typescript` and `wasm`, and `badarith` on `beam`; a float that overflows (`1.0e200 * 1.0e200`) is an infinity on the first five and `badarith` on `beam`.** Each measured on its own, one package a probe. Found through the calculator, where a division by zero is one key press: with no catch, it ended the application on two targets and printed an infinity on three. The beam half of the overflow was already known (the float spellings round, 2026-11-21: an Erlang float is finite by construction); the division's four-way split is new to this record. The application's answer is its own — a range of `1e100` and operations that check before the arithmetic — and says nothing about the language's. Which is the rule is a decision: the same expression ending the process on one target and answering an infinity on another is the divergence the operand order was. `riscv64` was built, not run (no machine here).

- A pixel store on `beam` copies the canvas's whole `Bytes` — **found, not fixed (2026-11-24): the same 46,080 `set_u32_le` calls take 2.0 s into a 368 KB canvas and 18.7 s into one ten times its size, so filling a canvas is quadratic in its area there.** Measured while gating the calculator on the framebuffer: a frame cost 8.2 s on a 384x240 canvas against 0.03 s for its layout, fifty-three frames took 8.5 minutes and came out byte-identical, and the gate's `timeout 120` had turned them red — the "M25 frame-beam family" the fb gate's own comment names, now with its cost model. The entry paints a 256x148 canvas and its `beam` leg is the page session's seven frames; the measurement stands in `apps/calculator/check.sh`. The desktop's own large-canvas goldens carry the cost still. Not looked for: where in the beam lowering the copy happens.

- Cross-module macros: **settled (2026-11-10) — the program's macro table, qualified applications, and shadowing; package-boundary macros stay open.** The macro table is one raw scan over every registered file collecting each `// #macro` def under (module path, macro name) — raw meaning no expansion, because the scan must not recurse through the parse cache it feeds; memoized on the project record. The application spelling is qualified, the same path shape a value reference takes (`// @eq_macros.derive_eq`, any path depth; the directive lexer accepts dots between name segments only), the body runs in the *applying* module's expansion, and each module's own expansion erases its own macro defs — a macro module ships nothing. Bare names resolve locally only, and a same-name local macro shadows the outside one (nearest wins, verified live: a local identity macro renaming the wrapped def answers a call the outside version would leave undefined). The macro-domain gate sees outside macros as pseudo defs keyed by the dotted spelling — real signature, a `Role_macro` directive (the window that lets the `Syntax` parameter resolve), a body returning the `Syntax` name — so arity (E4306) and type conformance (E4307) hold across modules, and E4300 names the module when the path or the macro under it is missing. The pilot `examples/derive_shared` applies one derivation from a sibling module to two classes — byte-identical across the interpreter, the c binary, and the TypeScript output. Open, recorded: macros across **package boundaries** — the table already carries every registered file including fetched packages, so the only decision left is the visibility rule (whether a package's macros need a deps entry to apply, mirroring E5008); the shadowing message for an unknown module path says "the module declares no macro" rather than "no such module" — true either way, kept for one message shape.

- A `const` that shadows an outer `var` of the same name has no semantics the paths agree on: **found 2026-10-21 (T45.2), not fixed.** `emo check` is clean on

  ```
  var r = pair(1)
  if r[0] == 1 {
    const r = pair(10)
    println(r[0])
  }
  println(r[1])
  ```

  and the paths answer three different ways: the interpreter rebinds the outer name for the rest of the function and prints 10 then 11; `c` scopes the const to the branch and prints 10 then 2; and the other four refuse — `ocaml` fails to compile (the branch const is emitted unboxed while the later read dereferences the outer boxed cell, `!v_r` on a non-ref), `typescript` builds and crashes at run time on the same boxing mismatch (`r.v` of an unboxed tuple), `wasm` traps, and `beam`'s erlc refuses with `unbound variable` (the branch-scoped name is pruned after the branch and the following read dangles). The DEFLATE packer met it first — a `const r` for one `put_bits` tuple inside the literal branch shadowing the function's `var r` — and the package now declares `r` once and only assigns it in branches; nothing else in the registry or the examples shadows this way, which is why six passing suites never noticed. **Fixed 2026-11-14 (T83.1); the fork decided for the refusal.** A block binding — a `const` or `var` statement, and every name a destructured binding introduces — whose name matches an outer binding of the same function frame is E4029 naming both spans: the silent rebind of a `var` by a same-named `const` is the mistake class strictness exists for, and the six targets could not agree what the name meant afterward. The refusal scopes by the frame: a def's locals shadowing the module's names is the ordinary shadowing every scoping allows (the frame's own bindings live at or past the frame's base depth), and a `case` arm's pattern names stay exempt — the arms are child-scoped on every path, and the interpreter's flat world is exactly the `if`/loop bodies, which is where the disease lived. The interpreter's flat rebind retires with the refusal: no legal program reaches the divergence. The corpus sweep caught one live shadow the registry had carried through six green suites: `emo-playground`'s `run_code` rebound its `code` parameter (the String submission) with the Int64 exit code a few statements later — every read after the shadow wanted only the exit code, so the flat rebind had answered by luck; the binding is `raw_code` now, and the declare-once-assign-in-branches style stays the idiom. The same sweep's check runs wrote the four registry lockfiles whose manifests declare deps but had none (`bufio`, `http`, `json`, `wasm`).

- A builtin method chained on a user-class method call mis-reads its receiver: **found 2026-10-21 (T45.3), not fixed.** Giving `Buffer` a `to_bytes` beside its `to_string`, one probe pair split the forms:

  ```
  const bytes = b.to_bytes()
  return bytes.length()         — 8, the real byte count
  return b.to_bytes().length()  — 0
  ```

  the chained form answers 0: the inner call's result is gone by the time the chained builtin reads its receiver — and `to_string` delegating as `return self.to_bytes().to_string()` answered the empty string, which emptied every SVG the moment the renderers finished into bytes (the `plot_demo` golden shrank to a line of `</svg>`, and the same chain in a `finish()` took the SVG printlns out of the demo's output entirely). The company the shape keeps is narrow: a builtin on a builtin-method result (`numbers.get(name).length()`, `x.to_int64().to_string()`) and on an interface-method result (`marks[k].y_labels().length()`) answer correctly and have sat in the goldens for steps — the mis-read needs a **class** method in the sender position, which the registry had simply never written. The package now binds first and calls after (`const bytes = r.finish()` in `svg`/`terminal`; the `Buffer` assembly written twice rather than delegated), the interpreter-side twin of the `c` target's `emit_const_thunk` drain that T48.2 removed. **Fixed 2026-11-14 (T83.2).** The drain was the tail-call sniff: `eval_stmt`'s return-position and statement-position method calls evaluated the sender once to sniff whether it is an instance (the tail-call fast path), and the non-instance fallback re-evaluated the whole expression — the sender ran twice, and a draining sender answered its second, empty result. The dispatch now splits at the value: `eval_method` evaluates the receiver once and hands it to `call_method_value`, and the sniffs' fallbacks dispatch the receiver they already hold, so no expression in a sender position runs twice (the statement-position bare call's fallback re-evaluated its callee the same way; it reuses the value too — the interpreter's flat `Binding` never opened child scopes under `if`/loops, which is why the drain hid there while `case` arms, scoped on every path, never showed it). The five compiled targets never had it — the probe the entry never ran, answered through the golden: `examples/builtin_names` grew the draining `Buffer` (`to_bytes` empties the chunks it answers, the plot shape the registry dodged), the chained (`buf.to_bytes().length()`), the delegated (`to_string` answering `self.to_bytes().to_string()`), and the return-position (`return buf.to_bytes().length()`) forms, and the golden rides the interpreter, `c`, `wasm`, and `beam` suites as before, now beside the typescript and ocaml legs it joined (`ts_golden` and bootstrap in `emo_project_test`) — every target answering the real count. The package-side dodges (bind-first, the `join()` name) stand as they are; revisiting them is optional now, not owed.

- A big `Array` index is a list walk on `beam`: **found 2026-10-21 (T45.5), dodged by representation, not fixed.** `deflate` over the 230,640 filtered-scanline bytes of a 320 × 240 figure ran **19 minutes** on `beam` and 3 seconds on the interpreter, because a beam `Array` is an Erlang list and `data[i]` is `lists:nth` — every hash-probe and every byte of every match extension walked to its position. The bytes now live in `internal.png.Pack`, 4096-byte chunks in a `Map`, written once front to back and read at random — `binary:at` on one chunk, constant time on every target — and the same figure runs on `beam` in **4 seconds**, its output byte-identical. The renderer's sample grid took the same shape the day the same wall showed through it (`rows`: one `Bytes` a sample row in a `Map`, one color index a sample in a `Chain`-style chunk table); `Chain` and `Pack` are the package's answer to a flat byte store that no target's `Bytes` set can survive at this size. The runtime owes the honest fix — an O(1)-indexed array on `beam` — and until then, per-byte random access at PNG scale goes through the package's chunked stores. **Fixed 2026-11-16 — the array is the self-contained tagged tuple `{'emo_array', Inner}`, and `element/2` on the inner tuple is the read** (**re-homed 2026-11-16 to per-element rows, see the element-assignment entry below — the single tuple fell to the same O(n) wall one level down: `ets:lookup` copies the whole stored term per read**). The old representation was a bare Erlang list, so `data[i]` was `lists:nth` — a walk per read, the 19 minutes — and the honest fix keeps the house's tagged-shape convention (`emo_bytes`/`emo_list`/`emo_map`/`emo_builder` all wear one) while staying a plain immutable value: the tag rides the payload (`{'emo_array', Tuple}`, no per-process key), so an array crosses a process boundary by the VM's own term sharing, exactly as the list did — no re-registration at the send, and none of the pd-tag class's cannot-cross problem. The emitter wraps the literal and lowers a static-typed index to `element(I+1, element(2, B))`; the runtime's seams took the tag one by one: the dynamic `emo_index`'s dispatch, `emo_eq`'s arm (sizes, then the `emo_eq_tuple` walk over the inners, so arrays of tagged values compare element-wise), `emo_to_str`'s arm ahead of the generic tuple arm (the tag must not read as a `(a, b)` tuple), `emo_array_to_str` unwrapping before the join, `emo_array_append` rebuilding the inner tuple (the functional append the checker types), `emo_builder_to_array` tagging its copy, `length`'s dispatch growing the `tuple_size` arm ahead of the list catch-all, and the three helpers whose answer is an array — `String.split`'s `binary:split`, `Map.keys`, `Map.values` — tagging their results. Two seams the sweep itself caught, each a program the first cut crashed: `List.new(array)` stored the tagged tuple as the deque's front list (`badarg` on the first `++` — it unwraps with `tuple_to_list(element(2, …))` now), and `printf`'s data argument *is* an Emo array whose formatter walked `[H|T]` patterns (`if_clause` — `emo_printf` converts once at the entry, the machinery inside staying list-shaped). Verified: the full beam golden list re-run by hand, 61 examples byte-identical against their `expected.txt` (`sql_demo`'s erlc `unbound variable ___inst_recv` refusal is pre-existing on develop, byte-identical before and after this change); the O(1) probe — 230,640 elements, a full pass plus a stride-7 pass of indexed reads, then append, a tuple of arrays, interpolation, a Map holding an array, `keys`, and `split` — answers byte-identically with the interpreter, build and run together in **0.95 s** on `erl`, where the recorded pathology spent 19 minutes in the walks. The package-side chunked stores (`Chain`/`Pack`) stay — honest performance structure now, no longer the correctness dodge.

- An `Array` literal past ~253 elements stops assembling on `riscv64`: **found 2026-10-31 (the EmoOS boot banner), dodged by splitting, not fixed.** The banner's byte text went out as one 265-element `Array[Byte]` literal and the user image's build died in the assembler — `sd a0,2048(sp)`, `addi sp,sp,-2144`, illegal operands. An array literal materializes through a stack frame the emitter sizes from the literal's length, and each element's store addresses its slot with a 12-bit immediate: the frame crossed 2048 bytes and every store past offset 2047 refused. The 175-element literal it replaced had sat under the bound; the examples' largest literal is far under it, which is why six passing suites never noticed. The banner now goes out five row literals of 53 (`hello/shell.emo`), poked to consecutive offsets. **Fixed 2026-11-01 (T8.7's first piece, the font blocker's recommended route) — exactly the fix the entry predicted, plus the sites it did not name.** Three sites carry the 12-bit bound: the literal's spill stores (`sd a0, off(sp)`), the container's fill stores (`sd t0, 16+8i(a0)`), and — the banner's own first failure — the frame's prologue and epilogue (`addi sp,sp,∓size`; the 265-element banner's frame was 2144 bytes). The emitter grew two shapes: `sp_frame_adjust` (the frame size past 2047 rides `li t6`/`sub sp`) and `sp_store` (a spill past 2047 goes through the same scratch — t6, which no emitted path holds across an instruction), and the wide literal's fill walks the spilled elements into the block through two pointers (a `seqfill` loop, O(1) text for any n) while every literal that fits the immediate keeps today's unrolled stores byte for byte. The tail-call sites' frame unwind (`ld ra; addi sp; tail`) rides the same adjust. One emitter find on the way: the prologues write the module buffer (`gput`) while the bodies and epilogues write the frame's own (`put`) — the const thunk's adjust landed at the function's end until the helper took the buffer choice, and the first wide image jumped through a zero return address. The probe golden `examples/wide_literal` (a 600-element `Array[Int64]` summed, indexed at both ends, beside a 253-element literal on the unrolled path) runs the interpreter-identical bar under QEMU in the riscv64 examples list; the EmoOS golden's own proof chain (the fault reports' epcs shifted with the new code shape) rides the same compiler.

## The remaining work — one list (recorded 2026-11-05)

Every open task in one place, mirrored from the tracker it belongs
to; an item is checked off here the day its tracker entry is. The
compiler's standing debts carry no plan step yet — they are listed
here so they cannot drift, and enter `docs/TASKS.md` when a step
claims them.

**EmoOS — [Step 8's open tail](projects/emo-os/docs/TASKS.md),
closed 2026-11-06:**

- [x] **T8.19** — the desktop shell era, kernel side: `parent_for`,
  the exit event ring, the death kick, the comp verbs' slot staging
  (closing the `comp_args` race). Landed 2026-11-06 from the archived
  prototype (`protected/tmp/20261105-a12-prototype/`) — which proved a
  mid-work snapshot; the record is the dated section below.
- [x] **T8.20** — the mailbox's send-send window, closed at the park
  (the compare against the scan's own count under the mask; landed
  2026-11-06 with the forced interleaver's reproduction — the record
  is the dated section below).
- [x] **T8.21** — preemption — the honest four's remaining one (the
  boot stub assigns the root's slice, every process inherits it, the
  spinner is the busy app the golden proves it with; landed
  2026-11-06 — the record is the dated section below).
- [x] **T8.22** — generic IPC — the honest four's fourth — measured
  2026-11-06 and closed: no path demands it; the rule stays standing
  law with the reopen trigger named (the record is the dated section
  below). Step 8 whole.

**emo-desktop — [M12 complete](projects/emo-desktop/docs/TASKS.md):**

- [x] A12.1 — the app image profile, landed 2026-11-05 (`9f7eaa4`;
  the ledger `frames 507 446`).
- [x] **A12.2** — the desktop shell era's landing and acceptance (the
  kernel half is T8.19): the tiles launch the disk ELFs, the exits
  light the tiles out, the REPL grows feed/exec, `run.sh` carries
  the era's golden. Landed 2026-11-06 with T8.19; the ledger of the
  era is `frames 510 446`.

**The compiler track — the four debts the metal surfaced, landed
2026-11-05 as [EmoOS T8.23–T8.26](projects/emo-os/docs/TASKS.md)
(their decision records in the dated section below):**

- [x] **T8.23** — `decl_type` enriched (Byte, applied annotations,
  declared names); the return/fall-off representation reconciliation
  it surfaced; golden `examples/typed_sigs`.
- [x] **T8.24** — `Bytes` whole on riscv64 (the earlier note that
  "`Bytes.new` alone is lowered" was wrong: nothing of Bytes was);
  golden `examples/bytes`, the bufio/plot gradual holes it exposed
  closed in the packages themselves.
- [x] **T8.25** — `ArrayBuilder` on riscv64; golden
  `examples/array_builder`.
- [x] **T8.26** — typed method bodies, complete 2026-11-05: the
  boot acceptance's red was two roots — the interface tables' rows
  all carried the first class's slots (the class was missing from the
  lookup key), and the exec'd child's handoff page reached the trap
  shim's first-entry arena hand carrying its recycled frame's stale
  bytes. Neither was the typed-body machinery; the resolution in the
  dated section below.

**emo-ui — [the open questions](projects/emo-ui/docs/TASKS.md)
(registered 2026-11-05):**

- [x] **Q1** — whether the array-children spelling earns a literal at
  all — settled 2026-11-06: **neither earns its place.** B landed on
  every target (T8.25); the real views in the tree are small and
  mostly fixed lists, the builder appearing in exactly one view in
  the wild; D's editor half and build place have no customer; C is
  dominated. The reopen trigger is named in the composition record's
  dated update: a real screen whose builder statements outnumber its
  widget calls.
- [x] **Q2** — where the `.emoui` translator (the working D prototype)
  sits — settled 2026-11-06, following Q1: **the standing is the
  demo's.** It ships nothing and grows nothing until Q1's named
  trigger fires (a real screen whose builder statements outnumber its
  widget calls); then it becomes the seed of a shipped D, and its
  undone editor support and span-accurate error mapping are the first
  work.
- [x] **Q3** — how a backend that keeps its widgets tells which old node
  a new one continues (reconciliation) — settled 2026-11-24: **position
  and kind, with `ui.keyed` overriding position.** `ui.diff` is the
  core's, once; AppKit, GTK and the DOM keep what it keeps; the rule is
  [`projects/emo-ui/docs/ui.md`](projects/emo-ui/docs/ui.md)'s, and the
  landing is the dated entry at the top of this file.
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

Q1 and Q2 are design decisions, not scheduled tasks; they settle in
[`docs/emo-ui-composition.md`](docs/emo-ui-composition.md) and block
nothing. So is Q4: it settles in the core's package references.

**emo-desktop — [A13, the macOS face](projects/emo-desktop/docs/TASKS.md),
landed 2026-11-06 (the kernel half is [EmoOS T8.27](projects/emo-os/docs/TASKS.md)):**

- [x] **A13** — the wallpaper (role 4), the header bar, and the
  desktop's icons — the volume's documents and prefix-folders,
  selected, entered, left by `..`, refolded after every
  volume-touching command. The round's find (the repaint that weighed
  a boot) in the dated section below.

**emo-desktop — [M14, the HD desktop](projects/emo-desktop/docs/TASKS.md),
opened 2026-11-06 (the kernel half is [EmoOS Step 9](projects/emo-os/docs/TASKS.md)):**

- [x] **A14.1** — the primitives: one rounded rectangle, three verbs
  (`rounded`, `stroke`, `shadow`) — the hosted targets and the metal
  agreeing on the card's eight digests, the costs measured. Landed
  2026-11-07; the record is the dated section below.
- [x] **A14.2** — the type: Inter and JetBrains Mono rasterized at
  generation time into a sixteen-level grid, `ink` the coverage blit,
  proportional advances in the measure. Landed 2026-11-07; the record
  is the dated section below.
- [x] **A14.3** — the mode, the desktop's side: the wallpaper's art
  and the windows' places from the mode, the goldens at 1920×1080.
  Landed 2026-11-07; the record is the dated section below.
- [x] **T9.1** — the mode, the kernel's side: the carve at 8 MiB grown
  downward, the budget measured, the kernel heap 64 → 32 MiB the
  round's lever. Landed 2026-11-07; the record is the dated section
  below.
- [x] **A14.4** — the chrome: the header and the dock translucent by
  the wallpaper's formula, the icons drawn. Landed 2026-11-07; the
  record is the dated section below.
- [x] **A14.5** — the windows: the shared title bar, the apps
  reskinned, the antialiased pointer. Landed 2026-11-07; the record is
  the dated section below. M14 complete.
- [x] **T9.2** — the compositor's corners and shadows, the cursor
  plane's coverage blend. Landed 2026-11-07; the record is the dated
  section below.
- [x] **T9.3** — `win_close` unmaps the run's leaves from the owner's
  table before the blocks go back, the translations fenced; the desk
  pass's `c` closes and reopens, the map over the reused blocks the
  proof. Landed 2026-11-07; the record is the dated section below.
- [x] **T9.4** — the constant fill, the compiler's side (A14.2's
  lever): integer-literal aggregates fill from a `.rodata` blob of
  their static cells. Landed 2026-11-07; the record is the dated
  section below.

**emo-desktop — [M15, motion](projects/emo-desktop/docs/TASKS.md),
opened 2026-11-08 (D9's deferral cashed in):**

- [x] **D10** — the budget measured before anything moves: the
  composition's own per-frame cost is what an animation rides, and it
  is on record before any animation or compositor mechanism is
  chosen. Landed 2026-11-08; the record is the dated section below.
- [x] **A15.1** — the composition's cost measured (about 230 ms a
  whole-screen composition at 1080p, the mailbox microseconds), the
  blend's division retired at the four sites, sixteen locks
  regenerated; the misapplied identity the goldens caught. Landed
  2026-11-08; the record is the dated section below.

**EmoOS — [Step 10, motion's kernel side](projects/emo-os/docs/TASKS.md),
opened 2026-11-08 (the damage decision the number named):**

- [x] **T10.1** — the compositor's damage rectangle: one bounding box
  the ops mark and the composition walks and flushes only, the
  painted records beside the stack, the generation's first composition
  the whole mode; the raise's stale record the model's pixel caught.
  Landed 2026-11-08; the record is the dated section below.

**emo-desktop — [A15.2, the first animation](projects/emo-desktop/docs/TASKS.md),
landed 2026-11-08 (M15 complete):**

- [x] **A15.2** — the three apps' windows rise into place and sink on
  close, the pacing the present's own reply (D12: the frame callback's
  park deadlocks a solo client), the slide's comp lines the golden's
  record and the launch-era dock/header sums the scheduler's own.
  Landed 2026-11-08; the record is the dated section below.

**emo-desktop — [M16, the window's own menu](projects/emo-desktop/docs/TASKS.md),
landed 2026-11-08 (M16 complete; EmoOS T10.2–T10.4 beside it):**

- [x] **A16.1–A16.5** (D13) — the bar's one round button and the
  dropdown it opens (Maximize, Minimize, Quit), the menu once in the
  seat the three apps share; the press-at wire (EmoOS T10.2), the
  minimize's hidden entry with the dock tile's way back and the popup
  fold at every focus move (T10.3), the maximize the scale seam's own
  whole multiple with the scaled walk (T10.4), the bar a drag handle
  on the move-at's steps (A16.5, T10.5, landed 2026-11-09). Landed
  2026-11-08; the record is the dated section below.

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
