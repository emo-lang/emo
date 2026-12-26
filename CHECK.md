# CHECK

Pending design decisions — deliberately kept out of the README until they are settled. Settled entries and the dated records live in `CHECK.done.md`; a reference to an entry or a record that is no longer here points here. The open entries are ranked as a work queue in `TOFIX.md` (copied out 2026-12-19); fix through either file and keep the two in step — an entry that leaves here takes its item there with it.


- Concurrent `emo build` runs of different entries in one working directory clobber fixed-name `.emo-build` intermediates (2026-12-23, branch `develop`, found by the TOFIX T-26 round): **found, not fixed — `Emo_cli.build_file` (`src/emo_cli/emo_cli.ml`) writes every build's sources to fixed names under `<cwd>/.emo-build` (`main.c`, `main.ml`, `emo_c_runtime.c`, `emo_c_runtime.h`, `emo_defs.h`, `emo_ocaml_stub.c`, `ffi_stubs.c`), and compiles `main.c` from there.** Two builds of different programs sharing a cwd race on those files — one can overwrite `main.c` or `emo_defs.h` while the other's `cc`/`ocamlopt` is reading it, failing the build or linking the wrong program. External scripts and tests read `.emo-build/main.c` and `.emo-build/emo_defs.h` by name (`test/emo_cli/emo_cli_test.ml`, `devtools/wayland-smoke.sh`, `devtools/wayland-face-smoke.sh`), so moving the names needs those call sites or per-build copies kept alongside them. The T-26 round made the cache files (`cache-<digest>`, `ts-<digest>`) and `deliver` atomic via write-to-temp + `Unix.rename` and preserved the protected read-only output refusal, so cache reads no longer see half-copied binaries, but the intermediate source files themselves are still per-cwd shared names. Dune's sandbox gives `dune test` processes separate cwds, so this bites two builds run concurrently outside sandboxing in the same package directory.
- A `const` in a `receive` branch with an early `return` releases outside its scope on `c` (2026-12-22, branch `develop`, found by the T-17 round's socket-over-mailbox probe): **found, not fixed — reproduced on a socket-free 12-line program (`scratch/t17-socket-kind/recv-bug/`).** `def worker(boss Pid) Void { receive { msg then { const m = msg; println(m); return } } }` passes check and fails `emo build --target c`: the emitted C declares `m` inside a nested block in the branch and emits its unwind cleanup (`emo_release(m); m = (emo_value)0;`) after the block closes, so `cc` fails with `use of undeclared identifier 'm'`. Both a typed and an untyped `const` hit it (in the probe, `const m = msg` and `const handle = m.get("h")` were both named in the unwind); the same program with `return` replaced by falling off the branch end compiles. **Lead:** the `receive` branch's owned-list unwind snapshot taken at branch entry — `unwind_lines` walks bindings added inside the branch that a jump to the branch's outer label crosses, or the branch body opens a C block narrower than the label its cleanup emits after. Left alone here because the fix is `receive` branch scope bookkeeping in `src/emo_codegen/emo_c.ml`, unrelated to socket kinds; the T-17 probe avoided the shape (no `return` inside the branch).
- The metal renders fewer kinds than the interpreter — `to_string()` on a `Tuple` is not a method on `riscv64`, and neither is it on a dynamic receiver of a kind the by-name table does not list (2026-12-20, branch `develop`, found by the T-13 round's neighbor probes, `scratch/t13-pid-tostring/probes/tuple_print`, `tuple_dyn`, and `kinds_dyn`, the runs in `after.txt` and `kinds.txt`): **found, not fixed — `println((1, 2))` ends the image with `emo runtime: cannot convert this value to a string yet`, and a Tuple read out of a gradual position (a bare `Map`'s `get`) and asked `to_string()` with `emo runtime: no such method on this value`, where the interpreter and `c`, `ocaml`, `typescript`, `wasm`, `wasi`, and `beam` print `(1, 2)`; a `Map` or an `ArrayBuilder` out of the same position and asked `to_string()` meet the same sentence, where the interpreter prints `{"a": 1}` and `ArrayBuilder[]`; all exit 70 now (the exit door landed with T-13) where they exited 0 before.** The renderer has no arm for the tuple's tag — `emo_to_string` (`src/emo_codegen/emo_riscv.ml`) dispatches on 0, 2, 4, 8, 16, 18, 20, 22, and 26 and everything else meets `msg_kind` — and the by-name dispatch lists its kinds one by one (`emo_dyn_method`: the immediates, the scalars 0/2/4/8/10, 16, 18, 20, and the instance's 14; a 6, a 12, a 22, and a 26 fall to `.Ldm_fail`). Not probed: a `Ref`, and an instance of a class without its own `to_string` through `println`. A closure's `to_string()` is not this entry's — the hosted targets disagree about it already (`<arrow block>` on the interpreter, `a value the beam cannot render` on `beam`, a `NoMethodError` on `typescript`). **Lead:** a tuple arm in the renderer (the elements through `emo_join_string`, the array's own walk); and, the class's answer so the table cannot drop the next kind's arm again, the dispatch's fail door answering `to_string` for every kind the renderer knows.
- `to_string()` on a static `Map` or `ArrayBuilder` receiver refuses at the `riscv64` build (2026-12-20, branch `develop`, the T-13 round's neighbor probes, `scratch/t13-pid-tostring/probes/map_static` and `builder_static`): **found, not fixed — `const m = { "a": 1 }` then `m.to_string()` exits 65 with ``emo build: the riscv64 target does not support the Map method `to_string` yet`` (the `ArrayBuilder` the same sentence with its own kind), where the interpreter and the five other compiled targets print `{"a": 1}` and `ArrayBuilder[1]`.** The refusal is loud, at the build, and by name — not the T-13 shape, which passed the build — and the renderer already draws both kinds (`emo_to_string`'s tags 26 and 22): the static `MapType` and `BuilderType` matches in the method send fall to `refuse` where the `Bytes` match has a `"to_string"` arm of its own. **Lead:** one `"to_string", []` arm on each, calling `emo_to_string` — the `Bytes` arm's shape.
- The smoke ride's Alt+2 beat refused once, and the refusal does not reproduce (2026-12-20, branch `develop`, the user's run of the gate through dune on the tree that became `5bebd4bf`; re-checked from the built test executable the same day, the three runs' screendumps and logs, the ride's model lifted, and the rerun scripts under `.zcode/scratch/t30-chord/`): **found, not fixed, the verdict line unseen — `run.sh` ended at the `chord under focus` assertion (`projects/emo-os/run.sh`, the `apps_is` after Alt+2): the pasted tail had the ride's last monitor command as its `screendump .chord.ppm`, so every beat before it had passed; the assertion's own line (`run.sh: at the chord under focus the pixel at … is …`, or the dock strip's digest) sat above the tail, and the scratch was dune's action temp dir, gone with the run.** Not reproduced in three runs from `_build/default/test/emo_os` (`./emo_os_test.exe test smoke 0`, which leaves the scratch under `$TMPDIR`): an idle host — the whole gate green, both boots, 438 s; a host under ten busy loops — green, 672 s; and a guest slowed about nine times (the gate and two loops at background QoS, the ride reaching the beat at 947 s) — the beat's screendump put through the ride's own model with no mismatching pixel and the dock strip at its corpus digest. So the obvious race is not it: the beat awaits `shortcut desk 1`, a line said before the switch, and leans on `sleep 1` for the landing, yet a nine-times-slower guest still lands the switch inside that second. Leads: the verdict line (which check, which pixel or which digest) off a rerun that fails; whether the failing run was the arm64 host's or the VM's (GNU tools, a slower TCG); and, unproven until then, the one cheap hardening — awaiting the chrome's own `desk 257`, said after the switch's compose and unique to the beat in both boots' logs, in place of the pre-switch line. For the record, the ride passes end to end on the arm64 host now, both boots, idle and loaded: the stale-beats entry (now in `CHECK.done.md`) describes a red that no longer reproduces.
- A process parked in `receive` never triggers the deadlock gate on `typescript` either, and a root that ends inside a resumed `receive` does not stop the run there (2026-12-20, branch `develop`, found by running the T-12 round's probe suite on the other hosted targets, `scratch/t12-wasm-deadlock/after.txt`): **found, not fixed — every all-blocked probe (`d01`–`d06`) ends with exit 0 and no word: the last `receive` parks on a promise nothing resolves (`await new Promise((res) => _waiters.set(pid, res))`, `receive` in `src/emo_codegen/ts/ts_core.ts`) and Node's loop, with no handle and no timer behind it, drains; the program's own output is all it prints, where the interpreter, `c`, `ocaml`, and `beam` refuse with E3012 and the count.** `s01` — a message no branch matches — is the same silence. No count of `_waiters` is consulted anywhere. The second, on `r01`/`r02` (the root parks, one process resumes it, and its branch wakes a second on the way out): the run prints `root got 7`, `root done`, then `woken: 7` — on the interpreter, `c`, and `ocaml` the answer is `woken: 7`, `root got 7`, `root done` (a send yields there) and on `beam` `root got 7`, `woken: 7`, `root done`, every one ending with the root's own line. The emitted root calls `E.endRoot()` in its wrapper's `finally`, which a trailing `receive` reaches only through the answer's microtask hops (`taken`, `receive`, the emitted `await`); the woken task's continuation — queued by the branch's send — runs between the branch's body and that call, so its `_endIfShutdown()` finds `_shutdown` still false. `nodeShutdown`'s comment states the guarantee the shape loses ("synchronously, before the microtasks a preceding send queued run"), and the `root_end` group's typescript pin keeps a root whose last statement is not a receive. Leads: the gate — when the loop drains with waiters parked, refuse with the scheduler's sentence in the target's envelope and exit 70; the root's end — mark the shutdown before the root's receive answer unwinds, or defer a send made from inside the root's resumed branch.
- A `receive` whose head matches no branch is refused on `wasm`, the message lost, where every other target keeps it queued (2026-12-20, branch `develop`, the same run, `scratch/t12-wasm-deadlock/probes/s01_nonmatching_message` and `s02_match_behind_nonmatching`): **found, not fixed — `receive { 1 then { … } }` with a `2` in the mailbox ends `ABORT: no case branch matched this value`, exit 1, on both wasm legs (hosted and wasi), whether the dispatch is inline (`recv_take` then the dispatch — `s01` and `s02` both reach it that way) or the driver's resume (`rt_driver_resume` pops the head before it calls the handler): the dispatch's no-match leaf is `case`'s refusal (`dispatch_branches`, reached from `emit_receive_handler` and from the inline dispatch, `src/emo_codegen/emo_wasm.ml`).** With a `1` queued behind the `2` (`s02`) the program still aborts where the interpreter, `c`, `ocaml`, and `beam` print `got one`, `root done` — the matching message is never reached; `s01` on the interpreter is the deadlock (the receiver stays parked, E3012). The tour states the restriction — "the Wasm backend in this tree dispatches the head only" (`docs/intro/tour.md`) — but not its consequence, and `docs/intro/concurrency.md` promises the rule with no target exception ("non-matching messages stay queued"). Lead: the dispatch scans the mailbox for the first match and parks when none arrives (the message back at the head) — the c runtime's and the typescript core's own loop — or, until then, the checker refuses a `receive` whose branches can be exhausted on the wasm target, loudly at the build.
- A spawn of a zero-argument def draws the host compiler's unused-variable warning on `c` (2026-12-20, branch `develop`, seen on every probe package that spawns one — the `c-build` lines of `scratch/t12-wasm-deadlock/after.txt`): **found, not fixed — `const p = do waiter()` builds with ``main.c:8:14: warning: unused variable '__args'``: the generated spawn thunk opens with `emo_value *__args = emo_process_spawn_args();` and reads it only when the spawned def takes parameters (`emit_spawn_site`, `src/emo_codegen/emo_c.ml`).** Noise for a legal program — the generated-identifier sibling of the unused-binding entry below; the `(void)__args;` the function heads carry is the shape.
- The `c` target releases a receive binding outside its C scope, and the build dies in the generated `main.c` (2026-12-20, branch `develop`, found by running the T-11 round's probe suite on the other hosted targets, `scratch/t11-recv-rebind/after-c.txt`): **found, not fixed — three of the 36 probe packages fail `emo build --target c` with `error: use of undeclared identifier` in the generated C: `p07_branch_local` (`emo_release(half)` — a `const` bound inside a receive branch, under a nested `if` that rebinds on one path), `p16_nested_receive` (`emo_release(m__r2_0)` — the inner receive's pattern binding, a receive inside a receive branch), and `p18_two_receives_in_loop` (`emo_release(b__r2_0)` — the second receive's pattern binding in one loop turn).** The interpreter and `ocaml` (36/36 of the suite) run all three, `typescript` and `beam` (since T-11) run them too; one shape is behind the three: a receive's pattern binding, or a binding local to its branch, is released where the C identifier is no longer in scope (`src/emo_codegen/emo_c.ml`'s receive lowering; not looked at further this round). Loud and at the build — the C compiler refuses — never silent.
- A `break` or a `continue` inside a `receive` branch fails the `typescript` build, and two `return` shapes out of a branch answer wrong there (2026-12-20, branch `develop`, the same run, `scratch/t11-recv-rebind/after-typescript.txt`): **found, not fixed — every probe package with a `break` or a `continue` written inside a `receive` branch (14 of them: `n01`–`n04`, `n07`, `j01`–`j09`) ends ``emo: internal error, uncaught exception: Failure("ts: `break` outside a loop")`` — the emitter's loop walker does not descend into a receive's branches, so a jump that binds to the loop around the receive reads as outside every loop; `c` runs them all, `ocaml` 36/36, `beam` since T-11; no typescript-built corpus program has the shape — the corpus's one `break` inside a receive is `projects/emo-playground/runner.emo:439`, ocaml and c alone.** Two more on `typescript`: a bare top-level `return` inside a receive branch does not end the run — `n06` prints `got 1` and then `not reached`, where the interpreter stops at `got 1` (the docs' rule, `docs/intro/syntax.md`: "A bare `return` ends a module's top-level run the same way — directly, or inside a top-level `if`, `case`, `receive`, or loop"); and a valued `return` from inside a branch inside a loop prints nothing — `n05` answers `answer 8` on the interpreter and an empty output with exit 0 on `typescript`. Not looked for: whether the `return` pair is the receive's own doing (both probes reach their receive through a spawned sender).
- The loop body weaver's plain `if` arm lets the else path keep what its rebind replaced (2026-12-20, branch `develop`, found in the T-11 round's claim probes, `scratch/t11-recv-rebind/leak/b05_if_else_alone`): **found, not fixed — in a loop body whose `if` is the last statement (no join follows), `emit_loop_body`'s `If` arm weaves the then arm and the else arm from one `saved_owned`, but a tail-mode arm never runs `release_gained_exit` (the non-tail `[s]` arm's exit, the one that restores the list to its mark), so the then arm's fall-through leaf empties `env.owned` and the else arm is woven from the empty list: a counted loop-threaded binding rebound in both arms has its replaced value released on the then path and kept on the else path (`src/emo_codegen/emo_beam.ml`, `emit_loop_body`'s `Emo_ir.If { cond; then_; else_ } :: rest` arm).** `b05`: `while acc.length() < 2000 { if turns % 2 == 0 { acc = acc.append(1) … } else { acc = acc.append(2) … } }` ends at 1,002,000 rows — the 1,000 else-turn arrays (1,001,000 element rows and their counts); the same loop with one more statement after the `if` goes through the join arm, which resets `env.owned <- saved_owned` per branch (`emit_branch`), and ends at 0 (`b04`). A threaded `receive` inside an `if` arm inherits the hole — the ownership flags `emit_recv_gate` reads are false on the else path, where the list is empty (`l07_receive_in_if_in_loop`, 1,002,001 rows; the output is right, the memory is kept) — which is how it was found. Not fixed here: the fix is the join's own line at the plain arm (restore `saved_owned` before the else arm is woven), but it changes the Core of programs with no receive in them, and the T-11 round kept its emitter surface to the receive; it belongs beside the two leak shapes below — a third, same safe direction: memory kept, no value dropped. `scratch/t11-recv-rebind/make_leaks.sh` writes the probes and `rows.sh PATTERN` reads the row counts once `main` answers.
- A binding a def never reads draws the host compiler's unused-variable warning on `ocaml` and `c` (2026-12-20, branch `develop`, seen while building the T-10 round's test pin, probes `scratch/t10-assign-closure/aside/w2_unused_local`): **found, not fixed — `def f(n Int64) Int64 { const unused = n + 2  return n }` builds and runs on both targets, and the build prints `Warning 26 [unused-var]: unused variable v_unused.` for the generated `.ml` and `warning: unused variable 'unused' [-Wunused-variable]` for the generated `main.c`; the Emo checker says nothing about the unused binding, and the same binding at the entry's top level warns on neither.** Noise for a legal program, and nothing more; whether the Emo checker should be the one to speak (a W-code of its own, with the emitters naming their locals `_`) or the two builds should silence the host lint is a call.
- A Void body's call does not answer one thing on every target, beyond the bare trailing expression (2026-12-20, branch `develop`, found in the T-10 round's survey — 34 packages under `scratch/t10-assign-closure/probes/`, `survey.sh`'s tables in `before.txt` and `after-ocaml.txt`): **found, not fixed — the sibling of the bare-trailing-expression entry below, reached the same way: `println(f())` where `f` is a Void call. The interpreter answers `void` for every form. `ocaml` answers `void` for a body that falls off a store, a binding, a loop, or a send since the T-10 fix; `wasm` answers `()` and `typescript` `nil` for those same forms (each its own rendering of the empty answer — `ts_core.ts:798` prints `nil` for `null`/`undefined`); and `c` refuses the observation itself (`emo build --target c`: ``the c target does not support `Void` out of the dynamic world yet``, exit 65).** The divergences, by form: (1) a trailing binding — `-> { n = 2  const k = n + 1 }` — answers the bound value on `typescript` and `beam` (`3`); (2) on `beam`, an assignment, an element store, or a send last in a body answers the stored or the sent value (`n = n + 1` → `2`, `arr[0] = 5` → `[5, 2, 3]` itself, `p <- 1` → `1`), and a module `var`'s assignment or an empty block ends `runtime error: a value the beam cannot render`; (3) a bare `return` answers `false` on `typescript`, `wasm`, `beam`, and `ocaml` — the lowering writes the valueless return as `Const (L_bool false)` (`src/emo_ir/emo_ir.ml:1055`) and only the `c` emitter reads the constant as bare (`emo_c.ml:2983`); (4) a bare call last in a Void body — `-> { println("x") }`, `-> { "abc".upper() }` — answers the callee's value on `typescript`, `beam`, and `ocaml` (`x`, `ABC`) where the interpreter drops it and answers `void`: its rule is that only a closure callee is the tail call whose answer is the body's (`eval_stmt`'s tail arm), the lowering's `void_tails` marks that exit for Void defs alone, and the ocaml emitter's tail `Effect` answers any expression's value. Not looked for: whether a tail `receive`'s `true` on `typescript` is a form of its own or (4) showing through, and whether the empty answer's three spellings (`void`, `nil`, `()`) are recorded anywhere. The lead is a decision before any backend moves — the interpreter's `void` is the docs' own rule (`docs/intro/syntax.md`: "A block that ends without `return` is a Void block") — then per backend: the fall-off forms close as Void, the bare return's placeholder stops leaking, and the tail-call rule narrows to closure callees. **Updated 2026-12-22 (the T-18 round):** `wasm` no longer answers `()` for the Void value — its Void is now a `$vvoid` struct (its own type, `is(Void)` true, rendered `void`, equal to another Void and unequal to `()`), so the wasm half of the `()` rendering divergence above is closed; `typescript`'s `nil`, `c`'s dynamic-Void refusal, `beam`'s `'ok'` render refusal, and the bare-return/bare-tail divergences stay as recorded.
- A loop or a `receive` inside an arrow block that captures a binding fails the `beam` build (2026-12-20, branch `develop`, found in the T-10 round's survey, probes `scratch/t10-assign-closure/aside/` — `v3_read_only_loop`, `b6_tail_while_captured`, `b7_nontail_while_captured`, `v7_receive_capture`, and the `for` shape `probes/p26_for`): **found, not fixed — an arrow block holding a `while`, a `for`, or a `receive` and capturing any outer binding (a read is enough: `while i < limit { i = i + 1 }` with `limit` the entry's `var`, or a `receive` arm that reads `m`) ends ``emo_run: unbound variable '_f2' in main/0`` and `emo build: erlc failed on …/.emo-build/emo_run.core`, exit 70, where the interpreter, `wasm`, and `ocaml` run the program.** The controls pass on `beam`: the same loop, or the same `receive`, in a closure that captures nothing (`b1_while_closure`, `b2_for_closure`, `b3_receive_closure`), and a def's loop writing its module's own `var`s (`v4_def_module_var`). Read off the generated Core: the capturing block is an inline fun — `let <_f2> = apply 'emo_tag_retain'/1 (fun () -> … case apply '__loop_4'/4 (_i3, _limit1, _f2, 'false') of …)`, and at a `receive` site the same with `apply '__recv_gate_9'/4 (_dlref, _f5, _m4, _me3)` — the loop function's and the receive gate's threaded parameters carry the block's own function variable, and a Core Erlang `let` is not recursive, so the fun's body cannot see the name it is being bound to; the control's loop is `__loop_3'/2 (_i, 'false')` and threads no function. Not looked for: why a capture puts that variable among the block's live bindings (a cell key, or the fun itself re-threaded for a re-entrant call).
- A `receive` inside an arrow block fails the `wasm` build (2026-12-20, branch `develop`, found in the T-10 round's survey, probes `scratch/t10-assign-closure/aside/b3_receive_closure` and `v7_receive_capture`): **found, not fixed — `me <- 7` then `const f = -> { receive { v then { println(v) } } }` and `f()` ends under `emo run --target wasm` with node's ``WebAssembly.compile(): Compiling function #138 failed: struct.new[0] expected type (ref null 58), found ref.func of type (ref 25)`` and no output, exit 1; the interpreter and `ocaml` print `7`.** A `receive` in a def is the corpus's ordinary shape (`examples/pipeline`) and builds; the closure body is what differs. Not looked for: which `struct.new` the validator names — the arm handler's struct or the enclosing block's — and why the handler's `ref.func` carries another function type there.
- The ocaml emitter defines every class constructor twice (2026-12-20, branch `develop`, read off the generated `.ml` in the T-10 round — `scratch/t10-assign-closure/probes/p18_init_field/.emo-build/main.ml`): **found, not fixed — `emit` writes `<Class>__new` once inside the functions' `let rec` group (`src/emo_codegen/emo_codegen.ml`, "Class constructors join the same recursion group") and again as a plain `let` after the method registrations ("the constructor per class"); the bodies are identical and the second shadows the first, so a call from inside the group reaches the first and every later call the second.** Harmless, one duplicated definition per class in every generated program. The plain `let` is the elder (T14.2) and the group copy the fix that let a def or a method construct its own class (T14.4, the same day); the tidy-up is to drop the later `let` and let the group's comment carry the reason.
- Two stale generated manifests under `projects/emo-ui/.emo-build/` fail the manifest parse (2026-12-19, branch `develop`, found in the T-03 round's corpus-wide `emo check` sweep over every `package.emo` — 4,924 files): **found, not fixed — `.emo-build/consumer/package.emo` and `.emo-build/probe/package.emo` still write their deps entry in the pre-T11.9 identifier-key shape (`emo_lang/ui = "0.1.0"`), so `emo check` refuses them at parse time with E2015 (`a manifest assigns to a package field or to a dependency's name`) on today's develop, before the evaluator runs.** Untracked build artifacts: git neither tracks nor lists them, and the emo-ui gates regenerate them from the committed sources when they run, so nothing shipped reads them. Left as found: they red only a whole-tree sweep like this round's; if the gates that write them ever run on a tree whose reader is strict-first, the regeneration itself is the fix. Every committed manifest (the other 4,922) answers clean.
- The checker admits a module-qualified call of a const holding a plain value; the interpreter refuses it at run time (2026-12-19, branch `develop`, found when the emosh golden went red after the T-01 fix, probes `scratch/t01-diverge/checker-hole/` and `scratch/t01-diverge/checker-hole-local/`): **found, not fixed — `println(lib.sig())` where `lib` is a sibling module declaring `const sig = 15` passes `emo check` clean, and the interpreter refuses it at run time with E3007 (`Int64 is not callable`, exit 70); the same shape on a LOCAL const is refused statically (E4009 naming the type). The compiled targets followed the interpreter only since the T-01 fix — before it, the lowering served the call as the const's thunk read, which is how the shape survived in the corpus: `projects/emo-shell/builtin.emo:353` wrote `var sig = os.sig_term()` over `stdlib/registry/os`'s `const sig_term = 15`, the ocaml and c goldens ran it happily for weeks, and the interpreter — the reference — refused the same line all along (the emosh fixtures never run on it). The corpus's one live site is fixed to the paren-less read this round; the sweep (`scratch/`-free corpus: every registry package's top-level consts joined against bare and dotted zero-arg calls) found no other.** Not fixed here: the static gate — why the checker's callable test sees a local const's Int64 but not a module-qualified const's (the dotted read's type lands gradual/Unknown before the call is judged). The strict-first fix is the checker's E4009 on the dotted shape, with the same blast-radius sweep as any new diagnostic (the corpus is now clean of the shape, so the refusal starts with zero live hits).
- A bare trailing expression as a block's last statement answers five ways (2026-12-19, branch `develop`, found in the T-01 round, probe `scratch/t01-diverge/bare-body/probe_bare_body.emo`): **found, not fixed — `const twice = -> (x Int64) { x * 2 }` then `println(twice(21))` (top level or inside a def; `emo check` clean): the interpreter prints `void` — the docs' rule (`docs/intro/syntax.md`: "A block that ends without `return` is a Void block") — `c` refuses at the build (`the c target does not support this expression statement yet`), `beam` and `typescript` print `42`, and `wasm` prints `()`.** Found while probing T-01's neighbors; unrelated to the const-thunk fix that surfaced it. Not looked for: how far the divergence reaches (an `if` body's last bare expression, a `case` branch's, a def's — defs already refuse the shape by E4017's every-path-must-`return` rule when a return type is declared), and which answer the language wants — either the targets learn the Void rule (beam/ts/wasm ending their bodies as `Void`) or the docs' rule changes.
- A `do` spawn at the entry's end delivers its child's output on `typescript` and `wasm` alone (2026-12-19, branch `develop`, found in the T-01 round, probe `scratch/t01-diverge/do-spawn/probe_do_spawn.emo`): **found, not fixed — `do work(5)` as the entry's last statement prints `child saw 5` on `typescript` (the Node host's driver waits for spawned tasks before `endRoot`) and on `wasm` (the same wait in the Emo-written wasm host), and prints nothing on the interpreter, `c`, and `beam` — the root exits without joining its children.** True for a real zero-param def's spawn exactly as for a const-bound callable, so it is not the const-thunk path's doing and predates the T-01 fix (the old lowering of a thunk spawn was `Do_spawn` of the thunk itself, which delivered nothing anywhere). Not looked for: what the joining hosts' drivers wait on exactly (the drained-tasks bookkeeping), and what the contract should be — join at root end (making `typescript`/`wasm` the rule) or exit-without-joining (making the interpreter's silence the rule, and `sleep`/`receive` the way to wait). One probe per directory: the `c` build treats sibling `.emo` files as one program's modules, so a divergence probe beside another refuses the whole directory's build — the reason the two live apart.






- The twin's relative paths double the host cwd into the mapping under a redirect or root mount (2026-12-19, branch `develop`, the T-04 round): **found, not fixed — probed.** The twin's `absolutize` (`stdlib/registry/wasm/0.1.0/internal/wasi.emo`) joins a relative path against `emo.os_getcwd()` — the raw host process cwd — before `guest_resolve` maps it, so under a mount whose guest and host differ (`--dir ./out::/`, or `emo run --target wasm`'s own grant shape `--dir <cwd>::/`), a relative path maps to `<host root><host cwd>/<path>` — the cwd spliced twice — and answers ENOENT: running `emo-wasm --dir ./out::/` from a directory outside `./out`, a module's `file.write("a.svg", …)` lands nowhere (`file: cannot write a.svg: No such file or directory`), `os.getcwd` refusing beside it (`not granted (the grants cover ./out)`), while the Node reference host — which joins the module's own (guest) spelling of the cwd, the answer its `os.getcwd` gives — resolves the same relative write into the mount (`scratch/t04-node-grants/twin/`, the runner built on `c`). The recorded usages never walk this road: same-place mounts (`--dir HOST`) agree byte-for-byte on every road probed (the fixture's `(".", ".")` shape included, the cwd's guest spelling being the identity), and the redirect examples in both READMEs spell absolute guest paths (`/a.svg`), which map correctly on both hosts. The fix is the twin's own round: `absolutize` joins the guest cwd (the inverse map's answer) instead of the raw host cwd — the same one-line shape the Node host carries — with the fixture's goldens re-checked (they pin same-place roads, which stay byte-identical). Left alone here because the twin is the `wasm` package's compiled surface (fixture-pinned, `["ocaml", "c"]` targets) and the divergence is unreachable in every recorded invocation; the entry exists so the next twin round knows the road is open.






- Strings nested inside a container do not quote in every target's debug form (2026-12-23, branch `develop`, found on the way out of the TOFIX T-23 round): **found, not fixed — `debug_value` on the interpreter (and its `emo_ocaml_runtime.ml` twin) and `emo_debug_dyn` in `emo_c_runtime.c` recurse through `Tuple`, `Array` and `List` (`ArrayBuilder` on the interpreter and OCaml alone), so a String inside a container inside a Map value or an instance field still renders quoted (`println({ "k": ["a", "b"], "t": ("x", "y") })` answers `{"k": ["a", "b"], "t": ("x", "y")}` on the interpreter, `ocaml` and `c`). The other debug helpers quote only when the immediate value is a String and pass every container to plain `to_str` (`map_dbg` in `emo_wasm.ml`, `toStrDbg`/`toStrDbgP` in `ts_core.ts`, `emo_map_dbg` in `emo_beam.ml`, `emo_kv_string` on `riscv64`), answering `{"k": [a, b], "t": (x, y)}` there (probed in `scratch/t23-debug-quote/nested_check/`). C's `emo_debug_dyn` also falls through to `emo_render_dyn` on an `ArrayBuilder` where the interpreter recurses. Distinct from T-23's control-character escaping, which now matches everywhere.** Lead: whether the debug form recurses everywhere (one `debug_value` per runtime) or only immediate strings quote; then one helper per runtime matches it.


- The windowed line has no cursor movement and the grid no scrollback wheel (2026-12-08, branch `feat/modern-emo-os`; the user's live report drove the first half fixed same day): **the glass's two drops are fixed — the line longer than the row now wraps to the next row and the bottom's reach scrolls the rows up one (the top row the price, the caret holding the last row), the window widened to 80 by 22 (880x560) so the shell's longest line (the help's 78 bytes) lands whole; the user's two symptoms (the help cut at 44 columns, the Enter that answered nothing once the fourteen rows ran out) both gone, the metal's folds pinned through both boots.** Still open: the arrows (the line's caret kernel is A33.1's road), the scrollback wheel behind the glass (a ring plus a repaint offset), and the ANSI subset (the banner's SGR cyan folds as drops — the window shows the banner plain where the serial shows it colored).

- `poweroff` in the terminal window ends the window, not the machine (2026-12-08, branch `feat/modern-emo-os`): **decided for the MVP, recorded for the ruling — the exit verb is the boot pass's, and a window's image is no boot pass, so the window's `poweroff` exits the terminal app whole; the machine's off switch is the serial console's `poweroff` (or the window's `Ctrl+Q`).** Whether the word should reach the machine from a window (a desktop power-off verb the panel owns) is the M40 Control Center's question; the terminal takes no side until it does.

- The keyboard's device events had no reader in the desktop loop (2026-12-08, branch `feat/modern-emo-os`): **fixed same day — the desktop loop grew the keyboard arm (emo-desktop M28's keyboard half on the metal's own keys): the open panel and the locked face consume the key's byte the seat's translation names (`key_byte`, the US layout's Shift layer), the modifiers the two scratch cells keep across their presses and releases, and a key when neither face holds the machine's ear stays the focused window's own. The launcher's and the lock's faces take the focus at their opens — the keyboard's ground rule serves the first asker and the era's poll parks first reading no keys, the panel's line starved without the focus — and the gate's sendkey beat walks the user's whole path (the panel reopened, `ter` narrowing the catalog to the terminal's row, Enter launching it, the window's mount the wire's proof). Boot 1 runs the whole golden green end to end, the physical path verified. Open: boot 2's sendkey beat timed out once (`panel key 20` never delivered — the wake-loss race class the tick's re-broadcast names, or boot 2's own state).**

- A window's close leaves a 1-shade restoration band the desktop model cannot express (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — after the terminal's close, the freed rect's band carries pixels one shade off the wallpaper's formula, and the offset's row tracks the model's skip bound exactly (`(343,756)`, then `(343,772)`, then `(343,756)` again at boot 2 — always the first pixel the walk checks past the skip, the band's whole width off by the same shade).** The RLE on the volume is formula-exact (decoded and compared byte for byte: the volume's pixel at every measured point equals the model's wall), and the comp's undisturbed wallpaper pins clean at thousands of pixels every beat — so the offset lives in the close's own restore: `comp_clear`'s flat-background store (T8.13's "the background, not its last frame") meeting the wallpaper's damage repaint at the boundary, its blend one rounding shy of the source. In boot 2 the band reached the M28 launcher's fold (the panel's first row over the band), which is how the gate met it. The gate's terminal section asserts the close through the exit trace and the dock's count; the terminal-out beat's pixel walk is withdrawn (CHECK.done's candidate), and the comp round — the restore path's blend at the damage boundary — is the next session's first candidate.

- The dock has no terminal tile (2026-12-08, branch `feat/modern-emo-os`): **found, not fixed — the terminal mounts by the REPL's `exec terminal.elf` (the editor's own first road) and the dock's tiles stay counter/files/editor; a fourth tile changes the desktop golden's ten dock digests and the chrome's geometry pins together, so it waits for the tile round that wants it (the tracker's M40 reskin or the launcher's enumeration).** The volume carries `terminal.elf` (the boot installs it), and `exec terminal.elf` from any console line opens the session.



- Two builds materializing one dependency into the shared cache at once can end in E5007 (2026-12-05, branch `develop`): **found, not fixed — two `emo build` processes started together from two projects that pin the same packages can end one of them with `error[E5007]: ~/.cache/emo/<name>-<version>-<digest>/package.emo.materializing.<pid>: No such file or directory`, pointed at the project directory, exit 65.** Two of three rounds failed that way and five later rounds all passed, so the window is timing-dependent. Reproduced with compilers built from `61f3f309` and from `3f217eb6`, so it predates the module-level `http.with_timeout` it surfaced under. The message is `Emo_pkg.Registry.materialize`'s `Error` raised through `dep_error` (`src/emo_project/emo_project.ml`, the loop that fetches and materializes each lock entry); the name in it is the per-process temp `materialize_file` writes before the rename (`src/emo_pkg/emo_pkg.ml`). Not traced: `materialize_file`'s handler retries an ENOENT once behind a fresh `ensure_dir` and reports a second failure as `cannot materialize …`, so the way the raw temp-name message escapes is not yet understood. It matters wherever builds run side by side — dune's rules, or two terminals.

- An uncaught data-carrying raise renders its `data` on three paths only (2026-12-19, branch `develop`): **found, not fixed — `raise Exception.with_data("disk blew", { "op": "connect", "peer": "10.0.0.1:443" })` ends with `uncaught exception: disk blew (data: {"op": "connect", "peer": "10.0.0.1:443"})` on the interpreter, `c`, and `wasm` (the wasm sentence prefixed `ABORT: `), but with `uncaught exception: disk blew` on `ocaml` and `typescript` — the data Map rides the throw and the uncaught render drops it — and on `beam` the crash dump shows the raw Erlang term (`{emo_raise,<<"disk blew">>,{emo_map,…}}`) where every other path renders the Emo sentence; the `riscv64` build refuses the data-carrying raise outright (`the riscv64 target does not support an exception with a data map yet`).** With the construction gate in place (CHECK.done.md, the exception-construction round) the raise is the only observation channel an exception has, so the render is the whole story. Found on the way out of that round, probing the raise path on all seven legs (`scratch/t02-raise/data.emo`). On the same probe: `emo run --target beam` of the uncaught raise exits 0 — the Erlang shell's nocatch ends the boot and `erlang:halt(0)` reports success, the T-13 shape on `beam`. Not looked for: whether the hosted runtimes' uncaught handlers can share the interpreter's render rule, and where the beam entry should translate the nocatch into a loud exit.

- A non-finite float is still buildable through two doors on five targets — **found 2026-12-19 (branch `develop`, the T-05 round; found-but-not-fixed):** the round made float arithmetic refuse non-finite answers on every target (`division by zero`, E3005; the new `float overflow`, E3015; an out-of-range literal E1006 at compile), which leaves `sqrt` of a negative and `Float64.from_bits` of a non-finite bit pattern as the only doors that still build an infinity or a NaN — `sqrt(-1)` answers `nan` on the interpreter, `ocaml`, `c`, `typescript` and `wasm`, and refuses on `beam` (the raw `internal: badarith`), while `from_bits` refuses non-finite bits on `beam` alone (`from_bits met a NaN payload`); `riscv64` has no `sqrt` method at all (`emo runtime: no such method on this value`, the T-13 method-table family) and was not probed for `from_bits`. Under the finite-only rule these are the last leak: a program can manufacture a non-finite value on five targets, and the moment it meets arithmetic the program refuses (`float overflow`) — the boundary holds, the manufacture does not. **Lead:** refuse the non-finite result at `sqrt` (the math package already raises on a non-finite input at its own doors) and converge `from_bits` on the BEAM refusal; the `beam` sentence for the sqrt door rides the same round. Entry: "A non-finite float is still buildable through two doors on five targets".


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

- A Bytes-payload Atomic on beam fails `is(Atomic)` and `to_string()`, and `'emo_type_name'/1` calls it `Tuple` (2026-12-23, branch `develop`, the TOFIX T-22 round): **found, not fixed — BEAM encodes an Int64/Bool Atomic as `{'emo_atomic', Ref}` and a Bytes-payload Atomic as `{'emo_atomic_bytes', Pid}` (`emo_atomic_new` in `src/emo_codegen/emo_beam.ml`), but `'emo_type_name'/1`'s `name_arms` and `is`'s `kind_arms` `"Atomic"` arm only list `emo_atomic`. Probed on `beam` vs the interpreter (`scratch/t22-dyn-arg/beam-atomic-is/`): `a.is(Atomic)` answers `false` on `beam` where the interpreter answers `true` (and `'emo_type_name'/1` names the value `"Tuple"` via its generic `is_tuple` fallback — the misnomer that briefly tripped T-22's own parameter check), while `a.to_string()` ends the `beam` run with `runtime error: a value the beam cannot render` where the interpreter prints `<atomic>` (`emo_to_str` has no `emo_atomic`/`emo_atomic_bytes` arm either). T-22's `'emo_check_param'/5` is independent of the gap (it matches explicit per-kind shape arms including both Atomic tags and spells `emo_atomic_bytes` as `Atomic` in `got`), so T-22 left the shared helpers alone rather than moving BEAM `is`/render goldens mid-round. The roads are one tag arm in `kind_arms` (`tag_arm "emo_atomic_bytes" 1`) and one in `name_arms` (`<{'emo_atomic_bytes', _r}>` -> `"Atomic"`, ahead of the `is_tuple` fallback), plus `emo_to_str` arms rendering both Atomic tags as `<atomic>` (the interpreter's own string)."

- The wasm package disagrees with the reference on 16 of the second pin's 327 corpus cases (2026-12-25, branch `feat/to-fix-2`, found by the TOFIX T-32 round; `scratch/t32-wasm-spec/`): **found, not fixed — the new dumper (`devtools/wasm-spec-dump.ml`) generated the testsuite's `4be0857b` typed function-reference files and GC family (`gc/*.wast` plus `type-rec`, `type-canon`, `type-equivalence`) into 327 binary module cases, and running them through the package's case runner (`spec.emo`'s `cli.run`) on a scratch copy claims all 327 with 16 failures — every one a module the reference interpreter (`wasm.exe <module>`) and `wasmtime compile` both accept (exit 0).** The four `malformed` verdicts are the decoder refusing `gc/array_init_data.wast:216`, `gc/array_new_data.wast:137`, `gc/i31.wast:128` and `type-rec.wast:3` where the expected verdict is `ok`; the twelve `invalid` verdicts are the validator refusing `gc/array_copy.wast:54` and `gc/type-subtyping.wast` lines 37, 43, 68, 89, 283, 373, 540, 551, 565, 575 and 585, also expected `ok`. The other 311 agree (`claimed 327, pending 0, failed 16`; per-file runs give the same 16). Lead: the decoder's GC constant-expression and segment paths behind the `malformed` four, and the validator's subtype and recursion-group rules behind the `invalid` twelve; `scratch/t32-wasm-spec/mismatches.txt` lists them (the external verdicts in `mismatches-verified.txt`) and `scratch/t32-wasm-spec/sorted-order.stdout.txt` carries the run.

- The canonical type registry's arenas crash when the second pin's GC cases run in one process (2026-12-25, branch `feat/to-fix-2`, found by the TOFIX T-32 round; `scratch/t32-wasm-spec/crash.*`): **found, not fixed — the 327-case list in the generator's write order (the `gc` files first, `gc/type-subtyping.wast` last) ends after `gc/type-subtyping.wast:53 ok ok` with `error[E3004]: index 2056 is out of bounds for a length-2048 Bytes` at `internal/store.emo:32` (`le_load_loop`'s `data.get`), exit 70.** Ordering-dependent: the same 327 lines sorted by file name complete (`claimed 327, pending 0, failed 16`), the `gc` directory's 207 cases alone complete, and no single other file plus `gc/type-subtyping.wast` crashes; only accumulated registrations before it do. The failing read is a word in one of the registry's `internal/types.emo` arenas (`reg_kind`, `reg_off`, `reg_sup_off`, each born at 1024 bytes and grown to 2048 — 256 words), and `2056 = 257 * 8` names canonical id 257's word, so `reg_count` reached an id whose word was never pushed. Lead: the registration/rollback path (`register_members`, `reg_mark`/`reg_unmark`) or the arena growth when the canonical count crosses the 256-word boundary.

- The run-list codec does not read the GC reference words the dumper emits (2026-12-25, branch `feat/to-fix-2`, found by the TOFIX T-32 round; `scratch/t32-wasm-spec/pin2-runs.txt`): **found, not fixed — the second pin's generated run list (933 commands) carries the GC patterns `ref.array` (17), `ref.null` (9), `ref.extern:<n>` (15), bare `ref.extern` (4, any non-null externref), `ref.eq` (4), `ref.struct` (2), `ref.i31` (2) and `ref.host:<n>` (3), while `internal/runlist.emo`'s `value_ok` accepts only the scalar and MVP reference words: a probe of `gc/array.wast:97` (`= ref.array`), `gc/extern.wast:42` (`ref.host:2` argument) and `gc/extern.wast:53` (`= ref.i31`) answers `expected-word`, `argument-word`, `expected-word` (`claimed 0, pending 3, failed 3`).** `internal/value.emo`'s `matches` knows `ref.null`, `ref.extern:<n>` and `ref.func:<n>` only, and `parse_value` has no `ref.host:<n>` or bare `ref.extern` arm. Lead: extend the three — `ref.i31`/`ref.struct`/`ref.array` (`v[0]` the kind and `v[1] >= 0`), `ref.eq` (i31|struct|array), `ref.any` (any internal), `ref.exn`, bare `ref.extern` (host or wrapped kind, non-null), `ref.host:<n>` (the host kind and bits), and `parse_value`'s argument arms; the vocabulary is documented in `stdlib/registry/wasm/0.1.0/testdata/README.md`. T107.7's vendoring waits on it.
