# EmoOS — Development Tasks

The standalone tracker for the EmoOS project (the kernel package `emo_os`
under `projects/emo-os/`). EmoOS is its own project: it does **not** write
into the Emo compiler's `docs/TASKS.md`. Compiler-side work (atomics,
Stage B, image packaging) is executed in the Emo tree on feature branches
with its own ground rules, but every task is tracked here.

## How to use this file

- **Numbering:** `T<step>.<n>` — the step numbers are EmoOS steps
  (this file), unrelated to the compiler's `plan/step-NN` numbering.
- **Working in spare time:** tasks within a step are ordered; any prefix of
  completed tasks leaves the tree in a consistent state. A step boundary is
  the checkpoint: the kernel boots, the goldens are green, and — for the
  compiler-side steps — `dune test` is green.
- **Ground rules:**
  - Never start the next step on a red build.
  - Strictness first: reject early with a clear diagnostic. No auto-fixing,
    no implicit additions, no silent fallbacks.
  - Milestone aliases (`M1`, `S1`, `S2`, `M2`…`M6`) match the README's
    milestone table; the mapping is listed below.
  - Check items off here as you go, and refresh the README's milestone
    table when a step completes.

## Milestones

| Milestone | Steps | Exit criteria | Status |
| --- | --- | --- | --- |
| M1 — Bare-metal bring-up | 0 | The freestanding image boots under QEMU and prints through the SBI console; the `run.sh` smoke is green. | complete |
| S1 — Memory primitives | 1 | Atomics + volatile `peek`/`poke` + `fence()` on every target that admits them, loud refusals elsewhere, goldens green. | complete |
| S2 — riscv64 Stage B | 2 | Typed bodies keep `Int64` in registers; boxing only at escape points; an MMIO read allocates nothing; every existing riscv64 golden byte-identical. | complete |
| M2 — Cooperative kernel | 3 | `spawn`/`send`/`receive` on metal, the round-robin scheduler, the interrupt-driven UART console, and the dual-run parity harness. | complete |
| M3 — User mode | 4 | U-mode user ELFs behind the ecall gate, the syscall stub package, a user program runs — and fails alone. | complete |
| M4 — Process memory | 5 | Per-process arenas with quotas, reclaim on death, the physical frame allocator. | complete |
| M5 — SV39 | 6 | Per-process address spaces, the trampoline, a page fault kills only the offender. | complete |
| M6 — FS, shell, EmoUI | 7 | The virtio-blk filesystem service, the shell REPL, the EmoUI console — the single-language closure demo. | complete |
| M7 — The screen | 8 | The virtio-gpu driver as a process, the screen carve, `present` as the flush, the desktop's gate verbs. | complete |
| M8 — Glyphs & pointer | 8 | The bitmap font, the pointer sprite and driver, the input merge — the Elm loop on the metal. | complete |
| M9 — Windows | 8 | The compositor's composition walk, drag and focus, the kill-and-restart acceptance. | complete |
| M10 — The desktop | 8 | The fb backend whole, the dock, the first apps. | complete |
| M11 — Honest multi-app | 8 | The corpus apps as disk ELFs: loaded by the filesystem, per-image segment tables, per-process gate checks. | complete |
| M14 — The HD desktop | 9 | The mode, the compositor's corners and shadows, the constant fill, `win_close`'s unmap — the kernel side of the desktop's HD face, with [`projects/emo-desktop`](../../emo-desktop) M14. | complete |
| M15 — Motion | 10 | The compositor's damage rectangle, the press-at and the move-at, the scale's values, the minimize's stash — the kernel side of the desktop's first animation, with [`projects/emo-desktop`](../../emo-desktop) M15. | complete |
| M25 — Notifications | 11 | The `notify` service in the `fs.emo` lineage — its pages, the pending ring, the mailbox loop, the supervisor's restart — and the gate's verbs 27 and 28, with [`projects/emo-desktop`](../../emo-desktop) M25. | complete |
| M26 — The clock | 12 | The goldfish RTC's page and the time verb (29) — the bar's clock and the calendar read wall time, with [`projects/emo-desktop`](../../emo-desktop) M26. | complete |
| M27 — Workspaces | 13 | The comp page's workspace word per stack slot and the walk's filter — the four desks are the compositor's own, with [`projects/emo-desktop`](../../emo-desktop) M27. | complete |
| M30 — The skin's ground | 14 | The format word and the alpha blits, `win_format` and `win_shape` — the desktop's ARGB surfaces, corners and shadows, with [`projects/emo-desktop`](../../emo-desktop) M30. | complete |
| M34 — The clipboard | 15 | `clip_set`/`clip_get` as the gate's own pair — the bytes on `.emo_clip` outlive the apps and the compositor's restarts, with [`projects/emo-desktop`](../../emo-desktop) M34. | complete |
| M36 — The global shortcut layer | 16 | The input service parses the Alt chords below every app and answers the stream's `0x5343` event to the panel owner, whatever window holds the focus, with [`projects/emo-desktop`](../../emo-desktop) M36. | complete |
| P0 — The desktop's ground | 17–18 | The display driver's own run and its supervisor, the flush timeout, the value-kind message leak's counting road, the ten-minute soak — the machine survives a session before the planned M37–M42, the unkernel roadmap's P0. | complete |
| M38 — The terminal | 19 | The pipe's watch (verb 69), the spawn's binding copy, the exec doors' 0..2 pipe copy and the relative wheel's route to the focused window, the compiler's `fork_self` and the watch's one-seat coalescing — the session's kernel half ahead of its consumer; the desktop's A38.2 is complete (its metal pins captured) and A38.3's caret, scrollback and SGR subset landed (tabs open), with [`projects/emo-desktop`](../../emo-desktop) M38. | complete |

## Step 0 — Bare-metal bring-up (M1)

Recorded post hoc — the work predates this tracker; the artifacts are in
the tree.

- [x] **T0.1** — The freestanding `riscv64` image: the tagged value model, the bump allocator over `.bss`, the SBI legacy console ecalls (a7 = 1 print, a7 = 8 poweroff), boot profile A (OpenSBI enters `emo_start` in S-mode at `0x80200000`; non-boot harts park), the generated linker script, wrap-around `Int64` arithmetic, strings, tuples, boxes, closures, content equality.
- [x] **T0.2** — The QEMU smoke: `run.sh` boots the ELF under `qemu-system-riscv64 -machine virt`, waits for the payload's serial line, and fails loudly otherwise.

## Step 1 — Memory primitives (S1)

Pure compiler work; no OS code. Design settles before any emitter moves.

- [x] **T1.1** — The atomic memory-model design note in the Emo tree (`docs/atomics.md` + `docs/zh-CN/` mirror): sequential consistency only, the op set, `Atomic` as Box's synchronized sibling in `core`, the `Int64`/`Bool` scope, `compare_exchange` returning `(Bool, Int64)`, the per-target support matrix, and the data-race semantics (unsynchronized cross-context sharing of a Box field is undefined).
- [x] **T1.2** — `CHECK.md` decisions recorded: the atomic semantics; `peek`/`poke` defined as volatile (never elided, never reordered against each other); `fence()`.
- [x] **T1.3** — The language surface: `Atomic` in `core` with the op set and `fence()`; the checker accepts `Int64`/`Bool` payloads and refuses everything else by name; parser/checker tests.
- [x] **T1.4** — Hosted targets: the interpreter (exact no-op), `c` (`__atomic` builtins), `ocaml` (the `Atomic` module; CAS-loop fallbacks for `fetch_and`/`fetch_or`/`fetch_xor`).
- [x] **T1.5** — Managed targets: `ts` and `wasm` as exact no-ops under the cooperative scheduler; `beam` via the runtime's `atomics` array (the full set; the bitwise `fetch_*` as compare-exchange loops — `docs/atomics.md` supersedes the earlier `counters` line).
- [x] **T1.6** — `riscv64`: `amoswap` / LR-SC / `fence` full set as runtime helpers in the generated image.
- [x] **T1.7** — Goldens: one cross-target corpus answered byte-for-byte on every target that admits the ops (`examples/atomic_cell`, all seven); refusal goldens for every non-scalar payload, through the type position and the constructor (BEAM's CAS needs none — the `atomics` array serves it, per T1.5); a riscv64 golden under QEMU.
- [x] **T1.8** — `peek`/`poke`: the volatile raw-memory builtins `CHECK.md` defines (T1.2), with the surface settled in [`docs/raw-memory.md`](../../../docs/raw-memory.md) — `peek8`/`poke8` over `Byte` (the byte lane, unsigned 0–255), `peek64`/`poke64` over `Int64`, addresses `Int64`, `poke` answering `Void`, the width set `{8, 64}` (the 32-bit lane waits for `Int32`). `riscv64` lowers them as volatile `lbu`/`ld`/`sb`/`sd` runtime helpers — landing the `Byte` immediate in the value model beside them — the six hosted targets refuse by name at check time (E4028; a target admits them iff the program owns the address space), and goldens pin both: RAM roundtrips on both widths plus the 16550's line-status register under QEMU, and a refusal golden per hosted target.

## Step 2 — riscv64 Stage B (S2)

Why this is its own step: in the dynamic value model one MMIO read
allocates a boxed `Int64` that nothing ever reclaims — a polling loop
exhausts the heap. Unboxing is a prerequisite of the kernel primitives.

- [x] **T2.1** — The typed calling convention: a fully typed signature gets raw-register params and results (`Int64` in a register, `Float64` in an f-register); boxing adapters at typed↔dynamic call boundaries. Landed 2026-10-26: top-level `def`s only — methods, constructors, and closures keep the dynamic convention (the runtime's by-name dispatch passes tagged words and cannot know a signature; extending needs trampolines, a later task) — with the psABI's two independent banks (`Int64` raw in `a0..a7`, `Float64` raw in `fa0..fa7`, every other known type the tagged word both sides share); the adapters are the callee's entry boxes and exit unbox, the call site's arg unboxes and result box (bodies still emit dynamic — T2.2 melts them away); a tail call requires matching result representations, else the plain call plus this function's own return-label adapter; a const thunk's memo slot holds the raw result. The value heap grew 64 → 96 MiB for the T2.1→T2.2 window: the boundary adapters allocate, and `examples/fib`'s `count_down(1000000)` rides ~61 MiB of them on top of fib's own cells — past the old end, still far inside QEMU virt's 128 MiB (the `peek_poke` playground at `0x87000000` stays above the new end). Goldens: `examples/typed_calls` (bank-interleaved int/float params, the 100k tail chain, Int64 wrap at the bounds, Bool/Byte/String tagged params, a Void result, the const memo hit, method and closure calls beside the convention) byte-identical on the interpreter, `c`, `wasm`, `beam`, and `riscv64` under QEMU; all nine prior riscv64 goldens byte-identical.
- [x] **T2.2** — Escape-point boxing: locals and arithmetic stay unboxed; a value boxes only where it escapes (container element, field, closure capture, message, dynamic-call boundary). Landed 2026-10-26: a fully typed def emits a **native body** — representation is per-expression (`Int64` raw in `a0`, `Float64` raw in `fa0`, everything else the tagged word both conventions share), so locals, arithmetic, comparisons, conversions, and loop variables run unboxed and the result answers raw with no exit adapter. The escape points, and only these, box: container elements, field writes, closure captures, interpolation parts and `println`, every dynamic callee's arguments (method calls, dynamic-signature defs, first-class blocks), `Box`/`Atomic` payloads, and a `case` scrutinee — whose pattern bindings hold tagged words and drop out of the raw set, unboxing again on read so the rule stays universal. A dynamic producer's result crosses back through an unbox keyed on the expression's static type; `peek64` unboxes its helper's cell until T2.3 inlines the load. Dynamic-signature functions emit exactly as before. `examples/fib`'s `count_down(1000000)` now recurses allocation-free (`add`'s body: 24 → 15 instructions, 3 heap calls → 0; the formal hot-loop corpus count lands with T2.4). The value heap stays at 96 MiB — the T2.1→T2.2 window closed, the headroom stays for dynamic bodies' per-operation boxing. Goldens: all riscv64 QEMU goldens byte-identical; a native-body stress corpus (while/for loops, array indexing, string building, case with bindings, float loops) verified interpreter-identical under QEMU — it caught the case-binding double-box on the way (fixed: unbox-on-read for tagged numeric locals). Found, not fixed, on the way: the IR's `decl_type` maps `Byte` and every applied annotation (`Array[Int64]`, `Box[Int64]`, class/interface names) to `Unknown`, so defs with such signatures stay on the dynamic convention — correct, just not native; enriching it touches every backend's `fparams` assumptions and is its own task.
- [x] **T2.3** — `peek`/`poke` lowered to unboxed raw `Byte`/`Int64` — an MMIO read allocates nothing — with the volatile ordering preserved through emission. Landed 2026-10-26: in a native body each builtin is its one inline volatile instruction (`lbu`/`ld`/`sb`/`sd`) at the raw address, in program order — a `peek64` answers the raw payload, a `peek8` re-encodes the byte as the immediate, a `poke` decodes or moves its raw operand — no helper call, nothing allocated. Dynamic bodies keep the runtime helpers (their tagged world must box the answer regardless), so the interpreter-parity corpus is untouched. The zero-allocation pin is load-bearing in `examples/peek_poke`: a typed `burn` def reads one byte four million times — at 32 bytes a read that would be 128 MiB, past the 96 MiB heap, a loud failure — and prints the checksum (`peek64` gets a native roundtrip beside it).
- [x] **T2.4** — Re-verification: every existing riscv64 golden byte-identical; a before/after instruction count for a hot-loop corpus (`count_down`-style) recorded in the step trail. Done 2026-10-26: the full `dune runtest` suite is green with all ten riscv64 QEMU goldens byte-identical through T2.1–T2.3 (verified after each task; the peek_poke corpus itself grew the T2.3 pin). The count, taken from real images — the same `count_down` program built by the T1.8 compiler (pre-Stage B) and by this one:

  | per call, `count_down(n Int64) Int64` | T1.8 (dynamic) | post-S2 (native) |
  | --- | --- | --- |
  | instructions in the function | 43 | 33 |
  | heap calls per level | 1 (`emo_box_i64`) | 0 |
  | heap allocation per level | one 32-byte cell | 0 |

  and both images boot to the same `0`. The bigger multiplier is `add`'s (24 → 15 instructions, 3 heap calls → 0, recorded with T2.2); a tail-call-heavy function's dynamic form was already lean, so its honest ratio is smaller — the allocation elimination is the point, and it is total.

## Step 3 — The cooperative kernel (M2)

- [x] **T3.1** — Package-carried native sources for `riscv64`: per-package `.S` sources compiled into the image; the freestanding runtime (boot stub + linker script) becomes a package-provided component — a kernel package owns its image — while the default runtime stays for ordinary programs. Landed 2026-10-26: the c target's package-carried-native shape, carried over — the tree is the package, sources auto-collected, the manifest stays data. Every `.S` in a package's tree assembles into the image beside the program; a `runtime.S` is the package's boot stub and a `link.ld` its linker script (fixed base names, either optional, at most one provider each — two refuse with E5013); the root package's own tree rides in, so the kernel package owns its image as the root. Each shape is honored by its one target — the C shapes by `c`, the riscv64 shapes by `riscv64` — and every other target refuses outright (E5007) in both directions. The compiler's runtime splits into the boot stub (replaceable) and the runtime body (always the compiler's; `emo_program` is global so a stub in its own object reaches it), and the package's object links first — OpenSBI enters at the load address, so the stub must open `.text`. Goldens: `examples/native_image` (stub magic, plain-source data through a stub-parked pointer, a script-only symbol — all three in the output, under QEMU); the unit suite pins collection (root and dependency), the two-directional refusals, and the conflict; all prior riscv64 goldens byte-identical on the default path. The decision record: CHECK.md, 2026-10-26.
- [x] **T3.2** — The `emo_os` package: `package.emo` renamed from `emo/os` to `emo_os` (deps syntax verified); the kernel-only `core` layering enforced — stdlib requires refuse on the kernel target. Landed 2026-10-26: the manifest now carries the flat name the READMEs already wrote — a manifest name is plain data (the registry's owner/name rule lives in the publish path alone, and the kernel never publishes), verified by `emo build` and `emo emoji build` and the QEMU boot. The layering gate sits at the front of the build's resolution: on `riscv64`, a require of a name the bundled standard library publishes refuses with E5014 at the require's site — whether or not the manifest pins it, preempting E5006 and the resolution target gate — while a typo'd unscoped require keeps its E5009 and a scoped require stays legal (a kernel service is an ordinary package declaring the target). Unit tests pin the pinned and unpinned refusals and the unknown-require answer; the decision record: CHECK.md, 2026-10-26.
- [x] **T3.3** — Processes on metal: `spawn`/`send`/`receive` unblocked on `riscv64` — green threads on the boot hart, the context switch as the callee-saved swap plus `sp` in the `.S` shim, per-process stacks, copy-on-send mailbox semantics matching the hosted `emo_sched` reference. Landed 2026-10-26: the riscv64 runtime gains the process world — 64 non-reused slots (context, pid, state, bounded 32-word mailbox) plus 64 64-KiB stacks in `.bss`; `emo_schedule` saves the callee-saved set plus `sp` into the outgoing slot, picks the next runnable FIFO, and switches; spawn does not yield, send snapshots the message (the copy-on-send `emo_copy_deep` — Atomic shares the cell), wakes a parked receiver and yields the sender; receive scans oldest-first and parks on no match; the root exiting ends the program; an empty run queue is the loud deadlock. Pid = pointer kind 9; `self_pid` answers a boxed Pid; `==` is identity; `to_string` renders `<pid N>`. The golden `examples/processes` pins int messages, a Box message, a tuple message with both elements bound, a guarded fan-in with a non-matching message left queued, a send to a dead pid dropped, `self_pid`, and pid printing — byte-identical under QEMU. Decision record: CHECK.md, 2026-10-26. Found and fixed on the way: the deep copy's element loop stopped one block word short (the header counts payload words, the elements end at word `header`), which broke a tuple message across the wake-and-rescan path — `copy_deep` now bounds at `header + 1`.
- [x] **T3.4** — The scheduler: round-robin first, with the priority and quota fields present; send-time priority donation wired behind the fields (dormant until priorities are settable); the wait graph held by the scheduler. Landed 2026-10-26: dispatch stays round-robin — the run queue is the FIFO ring and `emo_schedule` pops its head. Every slot now carries the scheduler's policy words beside its context, pid, state, and mailbox: the process's **own priority**, its **effective priority**, and its **CPU quota** (the slice budget in ticks the tick of T3.6 will consume; 0 is the unassigned value until then); a child inherits its spawner's own priority and quota at spawn, its effective starting at its own. The wait graph the scheduler holds is the slot table itself — who is parked (the state word) and what work each process is holding for whom: the mailbox became two rings, the message and **the priority it carries** (the sender's effective priority at the send), and a process's effective priority is **the maximum of its own and the priorities its queued messages carry** — the asynchronous form of the README's "the priorities of the processes waiting on it" — raised at enqueue (the send-time donation, in `emo_send`) and re-formed from the remaining messages at dequeue (`emo_mb_remove`), so it is always a function of the graph and never a stale residue; the synchronous edge — a process blocked on one specific process — arrives with the synchronous kernel call (T4.2) and extends the same graph. Dormant by construction: no surface sets a priority, so every one is 0 and the dispatch reads none of them — every riscv64 golden stays byte-identical. Verified: the full `dune runtest` suite green (all twelve QEMU goldens); `examples/processes` grew the T3.4 pin (six carriers into one mailbox, pulled out in a scrambled order so every dequeue lands on a different ring position and shifts both rings behind it); a 60-process scratch corpus (30 scrambled ints, 15 tuples, 15 boxes — 61 of the 64 slots) ran interpreter-identical under QEMU; and the dormant chain was driven live under gdb against the golden's own image, priorities injected into the slots — the first child inherited own 3 and quota 11, a child's effective 7 rode into the root's ring and raised the root 3 → 7, and the dequeue dropped it back to 3 — with the serial output unchanged. Decision record: CHECK.md, 2026-10-26.
- [x] **T3.5** — The UART driver, polling: the 16550A at `0x10000000` on `virt` through `peek`/`poke`; `println` leaves the SBI console; SBI stays for poweroff. Landed 2026-10-26: the driver is ordinary Emo in the kernel's `main.emo` — `uart_init` (no interrupts until T3.6, divisor, 8N1, FIFOs enabled and cleared), `console_put_byte` (poll the line-status register's transmitter-empty bit, then one byte-wide `poke8` to the transmit holding register), `console_read_byte` (poll the data-ready bit, one `peek8` of the receive buffer) — both fully typed, so their bodies are native: one inline volatile load or store per poll step, zero allocation on the console path. The runtime's print path gained one indirection point: a `emo_console_hook` word in `.bss`, checked by `emo_console_emit` — zero means the legacy SBI putchar ecall (the default boot stub leaves it, so every hosted-path image and all twelve riscv64 goldens are untouched), non-zero is a tail call with the raw byte in `a0`, the psABI discipline. The kernel's boot stub (T3.1's package-owned component) parks the raw entry of `console_put_byte` in the hook after the `.bss` clear — the stub references the def by its module-prefixed label, which is now `.globl` (top-level defs are global; T3.6's trap shim will reach its handler the same way). SBI keeps exactly one duty: the shutdown ecall in the stub and in `emo_fail`. Goldens: `projects/emo-os/run.sh` grew three assertions — the kernel echoes a line fed after boot (the read lane's proof; OpenSBI's boot takes the UART first, so input written before the payload polls never arrives), the `-d int` trace counts exactly **one** `supervisor_ecall` for the whole boot (the poweroff — `println` made zero), and QEMU exits on its own (the SBI poweroff still ends the machine). Decision record: CHECK.md, 2026-10-26.
- [x] **T3.6** — Traps and the tick: the `stvec` entry shim, `sstatus`/`sepc` save-restore, `sstc` `stimecmp` (SBI `set_timer` fallback) driving the tick; the ISR discipline enforced — no allocation in an ISR body, preallocated ring, ack + enqueue + wake. Landed 2026-10-27: the kernel package owns `trap.S` (the shim, the timer init, the resume stub, the ring) beside its `runtime.S` stub, and its own `link.ld` places the ring at a fixed address in the free RAM above the heap — the kernel's Emo reads it with `peek`/`poke` like any device. The shim lays a 544-byte frame on the interrupted process's own stack, two sections: the top 208 shaped exactly like the scheduler's context frame — which is what makes preemption a context switch (`emo_sched_preempt` points the victim's slot at it, swaps the ra slot for the resume stub, re-queues the victim, and jumps into the scheduler's pick) — and the rest below it, restored through negative offsets once the scheduler's pop has brought sp back to the interrupted value; every general and floating register, `sstatus`, `sepc`, and `scause` round-trips. The timer transport is probed by attempting the capability itself — Sstc is an ISA delegation, not an SBI extension, so nothing can be asked: the first `stimecmp` write either works or traps as an illegal instruction, and the shim answers the probe (state word, `sepc` + 4, sret) — with the legacy SBI `set_timer` ecall (a7 = 0) as the fallback transport, chosen per boot. The dispatch is `scause`'s: the supervisor timer interrupt runs the discipline — ack (re-arm at the 10 ms interval), enqueue (a sequence number into the ring's free slot, store fence, then the producer cursor; drop-counted when full), wake (the quota step: the dispatch loaded the incoming slot's quota into the runtime's slice countdown, the tick consumes it, and a spent slice preempts — unassigned quotas of 0 stay dormant, so every cooperative golden is untouched) — and any other trap is the loud failure. The ISR discipline holds by construction: the shim and everything it calls are assembly over fixed words, no `emo_alloc` is reachable from a trap. The race it all hangs on is closed in the runtime: every scheduler-state mutation (schedule, yield, park, send, spawn, done) opens a masked region — `csrci sstatus, 2` — and unmask on every exit the resumed process flows through, the switch recording the mask in its context frame's spare word so a process preempted or parked mid-region resumes still masked; a timer interrupt therefore never lands inside a scheduler region. Goldens: the kernel's `run.sh` boots twice — `sstc=false` (the fallback visibly driving the tick: one `set_timer` ecall per re-arm) and `sstc=true` (the stimecmp transport: exactly one ecall for the whole boot, the poweroff) — both pinning the tick proof: a 100M-iteration typed sweep whose exact checksum is the register-file pin under dozens of interleaved traps, the tick-count verdicts, the echo, and the self-exit. The dormant quota chain was driven live under gdb against a scratch image: quota 2 injected, the preempt path hit within two ticks, the victim's frame verified in the slot (ra slot = the resume stub, `scause` = 0x8000…005, the spare word carrying the pre-trap SIE, the resume landing at `X + 208` = the interrupted sp), and the preempted sweep finishing with the exact checksum. Decision record: CHECK.md, 2026-10-27.
- [x] **T3.7** — The interrupt-driven console: the input ring drained by a console process; reader processes block on the ring. Landed 2026-10-27: the receive line rides the PLIC — the trap shim's init wires the UART's IRQ 10 into S-mode context 1 (priority 1, enable bit, threshold zero — OpenSBI leaves the context's threshold at 7, masked, and the kernel owns the context now) — and the shim's external-interrupt branch runs the ISR discipline on the console's line: claim through the PLIC, drain the UART's FIFO into the input ring (a preallocated 128-byte channel in its own section at a fixed address the kernel's `link.ld` gives it, single-producer single-consumer with a store fence before the cursor, a full ring leaving the bytes in the FIFO for the line to re-raise), wake the device-waiter, complete the claim. The wake is a new scheduler state: `device_wait` — a raw builtin beside the peek/poke lanes (checker-registered on `riscv64` alone, refused by name everywhere else like the rest of raw memory; the interpreter refuses it by name) — parks the caller in state 4, a state only the device world wakes (`emo_sched_wake_console` flips the first state-4 slot to alive and re-queues it; a send does not wake it — requests queue in its mailbox for the next pass), the resume being exactly the call's return. The console process is ordinary Emo: it sleeps in `device_wait` while the ring is empty, then hands each byte to the oldest unread request; readers block on an ordinary `receive` — the mailbox is the wait queue, no bare-memory rendezvous. The race this hangs on is closed in the runtime: the deadlock detector learned the idle loop — a switch with nobody runnable waits in `wfi` when a state-4 waiter exists (the timer and the devices can land), and is still the loud deadlock otherwise; and the timer dispatch loads each slot's quota into the slice countdown, so a preemption cannot steal an in-flight slice. Two latent bugs surfaced and were fixed on the way: the trap shim had no `.align 2`, so compression could leave `stvec` pointing at a 2-byte-aligned address — the vector mode bits made every trap land in the weeds; and a spawned process's initial context frame never wrote the spare word recording the mask state, so every child was born with interrupts masked and never knew — invisible until a spawned process needed to observe ticks (T3.6's goldens were all root-process). Found, not fixed: `do builtin()` lowers as a spawn whose "closure" is the builtin's return value — the honest form for a statement park is the plain call `device_wait()`, which is what the kernel writes. Goldens: `projects/emo-os/run.sh` boots twice (`sstc=false`, the SBI `set_timer` fallback visibly re-arming; `sstc=true`, the stimecmp transport with exactly one ecall for the boot) — both pinning the tick proof (the exact 100M-sweep checksum, the tick verdict), then five console deliveries in request order (`0:97` … `4:101`), the echo of a line fed only after the reader's request was already pending (the console demonstrably slept in `device_wait` first), and the machine's own exit. All twelve riscv64 QEMU goldens stay byte-identical. Decision record: CHECK.md, 2026-10-27.
- [x] **T3.8** — The dual-run parity harness: kernel-service logic runs under the hosted interpreter against fake devices and under QEMU against real ones; outputs asserted byte-identical; the QEMU smoke wired into `dune test`/CI. Landed 2026-10-27: the corpus is the console service in `examples/parity_fake` and `examples/parity_metal` — one service block (an interface over ready/read/send, the line-assembly and echo logic) held byte-identical between the two files by cut markers, with the harness asserting the prefix; the fake device is arrays and boxes on the interpreter, the metal device is the 16550A's LSR/RBR polled through raw reads and a raw output ring — the hot receive loop lives in fully typed top-level defs so the poll allocates nothing. The hosted leg rides the interpreter examples' auto-discovery (its expected.txt is the contract); the metal leg is a feed-driven boot in the new `test/emo_os` suite — the harness waits for the greeting on the serial log, feeds the same twelve bytes through a named pipe, transforms the payload after OpenSBI's banner, and asserts byte-identity with the same expected file. The suite also wires the kernel's `run.sh` smoke into `dune test`: it builds the kernel into a scratch copy of the project tree and runs `./run.sh`, whose own assertions (both timer transports, the tick proof, the five console deliveries, the echo, the self-exit) decide the test. Found and fixed on the way: **the interface dispatch table on `riscv64` carried one entry per class — the interface's first method only — so every method call through an interface jumped to the first method's address** (single-method interfaces, which every golden used, worked by accident; a two-method interface sent `send` to `read`, which spun on the emptied FIFO and burned the heap through the caller's per-iteration boxing). The table now carries one slot per interface method in the interface's own order, and the dispatch multiplies the class id by the row width and reads the method's slot; single-method interfaces emit the same jump shape they always did. Found, not fixed: `do builtin()` lowers as a spawn (T3.7's note), and the riscv64 target refuses array-element assignment (E2015) — the corpus writes its shared service without either. Verified: `dune runtest` green with the new suite in it, all twelve riscv64 QEMU goldens byte-identical through the dispatch fix, and the parity legs byte-identical to each other. Decision record: CHECK.md, 2026-10-27.

## Step 4 — User mode (M3)

- [x] **T4.1** — The user ELF profile: a second riscv64 image shape (U-mode entry, own stack, no runtime CSRs); the kernel loads it and enters via `sret`. Landed 2026-10-27: the shape is the compiler's, selected by `emo build --profile user` beside the default `kernel` profile — `--profile user` on any other target refuses, an unknown name refuses by name, and a package's own `runtime.S`/`link.ld` still ride in above either profile (T3.1 unchanged). The user image boots with the compiler's U-mode stub (no hart check — a0 is the kernel's; .bss clear, own stack, `emo_runtime_init`, `emo_program`, then the shutdown ecall, which lands in the kernel), links at 0x87100000 — the pre-SV39 user window's base, a page above the kernel's fixed rings, under the top of the board's 128 MiB (SV39 replaces the fixed window with address spaces) — and sizes .bss as a guest: one 64 KiB stack (the per-process stack size) over an 8 MiB heap, the process world unchanged; the kernel profile emits byte-for-byte what it did. The kernel carries the user image (`user.S` embeds the built ELF via `.incbin`, the assembler's include search resolving the path, so the build runs from anywhere) and loads it in Emo (`user.emo`): the boot stub parks the blob's bounds in a new handoff page (`.emo_user` at 0x87002000, the link.ld's third fixed section) and zeroes the entry word; the loader — fully typed defs, so the copy loop is one volatile byte load and store per step, zero allocation — parses the ELF64 header (magic, class, machine, sane program-header table), copies each `PT_LOAD` into the window and zeroes its tail (the user image's .bss — stack and heap included), bounds every segment to the window, and parks the entry; every refusal is loud and stages nothing. Entry is `emo_os_user_boot` (trap.S, beside the resume stub it joins): the entry word zero returns to the stub's poweroff, otherwise `sepc` = the entry and `sstatus` keeps what the kernel left but three bits — SPP cleared (sret enters U-mode), SPIE set (S-mode interrupts return on), FS set Dirty (the floats run). The gate's door exists: the shim answers exactly one U-mode ecall — a7 8, the shutdown request the user stub exits with — by taking the SBI poweroff, and any other verb is the loud failure (`a user ecall the gate does not answer`); the syscall dispatch (T4.2) replaces the single answer with the table. Ticks land during U-mode and round-trip through the same shim (the frame on the user's own stack; the root slot's quota is 0, dormant), and the illegal-instruction probe state is settled to 3 after init so a user program's stray illegal instruction is the loud failure it looks like, never the probe's answer. Found and fixed on the way: **`collect_files` walked through nested packages** — the module walk has always left a directory holding its own `package.emo` out entirely, but the shape walk did not, so the kernel tree's user programs would have leaked their `.S` into the kernel's image (two `runtime.S` candidates, E5013); the walk now applies the same rule. The pins: `run.sh` grew the serial chain — the five console deliveries, then `user: staged <entry>` (0x87100000, the window's base), then the user program's own greeting `U-MODE 500500` (explicit bytes plus a computed sum — U-mode has no console service yet, and riscv64 refuses array-element assignment, so the digits ride a recursion), then the self-exit — under both timer transports; `dune runtest` grew the profile suite (the two refusals, the two load addresses, the user stub and sizing in the emitted text) and the nested-package shape pin; the emo_os harness builds hello (profile user) into the scratch tree before the kernel, exactly as the README recipe does. All twelve riscv64 QEMU goldens byte-identical; `emo_cli` 325 green. Decision record: CHECK.md, 2026-10-27.
- [x] **T4.2** — The syscall gate: ecall dispatch in the kernel; the ABI (numbers, register marshaling, error convention) fixed and documented; supervisor checks on every pointer argument (range and permission). Landed 2026-10-27: the gate is real — [`docs/syscalls.md`](syscalls.md) (with the zh-CN mirror) is the contract, and the kernel side is ordinary typed Emo. **The user side exists first**: `ecall(verb, r0..r5)` joins the raw-machine family (`peek`/`poke`/`device_wait`) — checker-registered on `riscv64` alone, refused by name everywhere else (E4028; the message names the machine's gate rather than raw memory) — lowering in a native body to the inline instruction with no boxing (the seven words evaluate, spill, and load raw; the first cut reused the dynamic-callee argument helper and boxed the args, which the very first boot caught: the gate received cell pointers as its verb and refused everything), and in a dynamic body to a runtime helper that decodes the seven cells, runs the instruction, and boxes the answer. **The ABI is one register**: `a0 >= 0` is the payload (`write` answers the byte count), `a0 < 0` is a refusal whose reason is `-a0` — 1 unknown verb, 2 out of range, 3 no permission, 4 bad argument; a refusal is an answer, not a fault, and the caller's registers round-trip untouched. The verb set: 0 `exit` (never returns — a handler that cannot return has no return path to marshal, so the trap entry takes it before the dispatcher; the T4.1 shutdown verb 8 is retired) and 1 `write(buf, len)`. **The dispatch is the shim's two instructions plus Emo**: verb 0 branches to the SBI poweroff, everything else loads the verb and the six words from the trap frame, calls `gate.dispatch` (module `gate`, fully typed — it runs inside the trap on the caller's own stack and allocates nothing), stores the answer into the frame's `a0` slot, advances the frame's `sepc` past the `ecall` (a synchronous exception — without the +4 the same ecall re-executes forever, the second thing the first boot caught), and srets home. **The checks are the loader's record**: staging now parks a segment table in the handoff page (eight slots of start/end/`p_flags`, one per loaded `PT_LOAD`), and every pointer argument must lie inside one segment — overflow-safe (`len > end - buf`, never `buf + len > end`), all-or-nothing across segments — carrying the permission the access needs; a range some segment covers but no writable one covers is reason 3, a range nothing covers is reason 2. The gate's `write` rides the kernel's own polled console byte by byte — syscall dispatch is core kernel code, called directly (the architecture's own rule); the console service process arrives with T4.4. Goldens: the hello program's serial line grew `gate 500500 r3 r2` — one `write` that answered (this line's own bytes, sent from a buffer the program poked into its own data segment) and two refusals, the text segment (reason 3) and the kernel's memory (reason 2), each printed by the same gate that refused it — under both timer transports, with the stub exiting through verb 0; the `ecall` refusals are pinned at check time beside the rest of the raw family. All twelve riscv64 QEMU goldens byte-identical. Decision record: CHECK.md, 2026-10-27.
- [x] **T4.3** — The syscall stub package: user-side stubs over the raw ecall — its own package, distinct from the hosted `os` package; the typed Emo surface is the only thing user code sees. Landed 2026-10-27 (the package named `emoos` at first, renamed `syscall` the same day — two letters from `os` was a misread waiting to happen): the package is **`syscall`**, in the bundled registry (`stdlib/registry/syscall`), admitting the `riscv64` target alone — its own package in name, admission, and surface. Two stubs: `syscall.exit()` (the exit verb; never returns) and `syscall.write(buf, len)` (the write verb, answering `(R.ok, the byte count)` or `(R.error, why)` — the gate's numeric reasons translated into the error convention's messages: a refusal is a String that names itself, because `(R.error, why)` binds `why` as the String it is, whatever the ok slot carries). The raw `ecall` lives in those two bodies and nowhere else a user program writes; the ABI stays `docs/syscalls.md`, which gained the user-surface section (EN + zh). **The layering gate learned the profile** (EmoOS T3.2's premise moved: with a user profile, riscv64 is no longer the kernel's alone): `compile_inputs` carries the profile, and on riscv64 the kernel profile keeps the strict rule — a bundled require refuses E5014, `syscall` included, because the kernel builds on `core` alone and never requires its own userland — while the user profile is an ordinary program whose packages declare their own targets; a hosted-only require gets past the layering gate and refuses at the solve, by the solve's own answer (`syscall: no build for target`), never E5014's. The demo reaches the gate only through the stubs now: hello requires `syscall` (pinned, lockfile committed), and the `gate 500500 r3 r2` line is the same proof riding `syscall.write` — with the refusal reasons mapped back to the ABI's numbers for the line. Found on the way, working as designed: the lockfile's checksum caught the stub changing under a pinned version — `checksum mismatch for syscall@0.1.0` — and the refresh is the explicit regeneration path (a fresh resolve at first build; `emo deps resolve` itself resolves under the `c` target alone, a limitation for riscv64-only projects noted, not fixed — the first build resolves correctly). All twelve riscv64 QEMU goldens byte-identical; `dune runtest` green with the two new layering pins (the user profile standing the gate down, the kernel profile refusing `syscall`) and the emo_os smoke building hello through the dependency. Decision record: CHECK.md, 2026-10-27.
- [x] **T4.4** — Kernel services as processes: the console service (read/write) and the process service (spawn/exit/wait) answering the gate. Landed 2026-10-27; the close-out — the exit's slot reclamation and this record — 2026-10-28: two ordinary Emo service processes behind the gate — `console_service` (the write verb prints its buffer through the polled driver and answers the count, the read verb answers the next console byte through the device-wait, the boot demo's older bare-pid readers ride the same loop, the kinds separated by the request word's height) and `process_service` (spawn carves a 64 KiB stack above the user image and starts the child at the image's program, refusing −5 when the stacks run out; exit records `(pid, code)` in the exit table and answers a waiting parent; wait answers from the table or parks holding the pending-wait pair — one wait transaction at a time, the stated bound) — each announcing its pid to the root, which parks the raw numbers in the handoff cells the shim posts by. **The routing**: the gate's dispatch answers what needs no service and returns a route (`-(1000 + op)`) for the rest; the shim packs the request word `op << 32 | caller-pid` (the reply's addressee rides the request), posts it (`emo_gate_post` — the service wakes), and the caller parks state 5 (gate-wait, its trap frame IS its context); the service's `gate_reply(target, answer)` lands the word in that exact parked frame's a0 slot and switches it back alive. **The exit is the one route that never answers, and the close-out's reclamation is the death made honest**: the shim's exit route marks the caller's slot done (state 3, the same state a returning entry thunk writes) instead of parking it as a gate-wait no reply would ever relieve — the slot stops claiming a transaction at the ecall itself, a send to the exited pid drops instead of queueing into a mailbox nobody drains, a stray reply to it is the loud service bug instead of a resurrection (the zombie at 5 was resurrectable — a reply flipped it alive past its own exit), and the frame stays on the dead process's own stack for T5's arena reclamation. The exit table holds eight unreaped exits; a ninth is dropped and its eventual waiter walks into the loud blocked deadlock — the stated bound, the full-table rework its own piece if it ever earns one. **Three faults the spawn/wait round trip caught and fixed on the way** (the failure record lived in `docs/temp-spawn-wait-problem.md`, retired at landing, its substance in CHECK.md): the child's jump-to-0 was its slot holding the trap frame's base where the switch-in protocol reads the switch-section base (`emo_user_spawn` stores frame + 336, and the user-exit stub — moved into the compiler's runtime body, the user profile assembles without the kernel package — rides the frame's ra slot so a top-level fall-off exits); the reply path rebuilt targeted (`gate_reply` takes the target beside the answer and refuses loudly on a pid not parked in a 5, the argument cells split per service, the process service holds `pending_waiter` beside `pending_target`); and the shim's answer test `>= -1000` swallowed `route_process_exit`, which *is* −1000 (strict `>` now, the exit a route like its siblings). **The pins**: `run.sh`'s ordered chain grew `born` (the child re-enters the image's top level, finds the token the parent poked, prints through the gate) and `wait 7` (the parent's wait answered by the child's exit) — under both timer transports, with the machine's self-exit; the reclamation itself is scheduler-internal, so it verifies under gdb against the golden's own image — at the exit's recording (a hardware watchpoint on the exit count), the child's slot (pid 8, slot 7) reads state 3 with the root still gate-waiting beside it (state 5, the answer in flight) and the services in their own states: a finished process holding no transaction. Found and fixed on the way: `Pid == Pid` on metal was hardcoded false — `emo_eq_deep`'s kind-18 arm now compares payloads, the language-level bug the demo's pid work surfaced. Decision record: CHECK.md, 2026-10-28.
- [x] **T4.5** — The weak-isolation window, documented: what U-mode can and cannot reach pre-SV39, in the README and the kernel's docs. Landed 2026-10-27: [`docs/isolation.md`](isolation.md) (with the zh-CN mirror) is the window's standing record — the route and why it is priced this way, the flat map (the firmware behind its PMP lock, the kernel image with the 96 MiB heap and the process world, the three fixed rings, the user window, the MMIO), what U-mode can reach (every load and store untranslated; the raw family admitted by target, not profile — the process service's own words included, the greeting's direct UART poke the golden's own proof; the gate the one sanctioned door, a U-mode ecall never reaching OpenSBI), what it cannot (privileged instructions — today the loud failure ends the machine, T4.6 confines the kill; the firmware's PMP-locked region; the gate's refusals are answers, not faults), the defense inventory meanwhile (instruction privilege, the gate's supervisor checks, the copy semantics, Step 5's per-process accounting; what does not defend — the MMU, PMP for S-mode memory, trap containment until T4.6), and why the window is accepted (bounded in time and in kind; SV39 turns the software checks into hardware ones without changing the contract). The README's isolation-route bullet states the same and links the note (EN + zh); syscalls.md's supervisor-checks paragraph links it where the checks' pre-SV39 form is stated. No code moves — the goldens and `run.sh` already pin the reach the document describes. Decision record: CHECK.md, 2026-10-27.
- [x] **T4.6** — Goldens: a user program prints through the gate; a misbehaving program's loud failure kills only itself. Landed 2026-10-28: both proofs ride `run.sh`'s ordered serial chain under both timer transports. **The print**: the `gate 500500 r3 r2`, `echo 88`, `born`, and `wait 7` lines are all the gate's — `syscall.write` through the console service (T4.2–T4.4), already pinned; the task's new half is the kill. **The kill**: the shim's exception dispatch now splits on the saved `sstatus.SPP` — a trap from the kernel's own code stays the loud machine-wide failure (that is the kernel's bug), a fault from U-mode is the offender's alone: the shim calls the kernel's typed `fault_report(pid, scause, sepc)` on the offender's own stack (the gate's precedent — typed Emo inside the trap, zero allocation, the polled console) and prints `user fault <pid> cause <scause> at <epc>`, marks the slot done (state 3, the exit route's reclamation), abandons the frame, and picks the next process; the root's death ends the machine as its exit does. The misbehaving program is hello's second spawned pass: a `doomed` token claimed on entry (the good child re-enters the same top level and must not follow), its line through the gate, then one load at `0x80000000` — the firmware's PMP-locked region, the one range the hardware refuses to a lower privilege, probed first (a misaligned `peek64` does not trap under QEMU; the firmware region does, cause 5) — and the parent does not wait on it (a killed process never exited; its wait would block forever, the stated bound). The chain pins the survival: `doomed`, `user fault 8 cause 5` (the epc moves per build and is not asserted), then `born` and `wait 7` — the good child's spawn/wait round trip completing after the kill. **Two latent faults the kill surfaced, both fixed**: ① `emo_gate_reply` opened a 16-byte frame and stored its second argument at `16(sp)` — eight bytes past the frame, into the caller's own spill slot (the reply's answer silently overwrote a live local of the service that replied; the frame is 24 bytes now); ② **the switch-in unmask window**: a trap frame's switch section carried the pre-trap SIE in its spare word, so `emo_sched_pick` re-enabled interrupts two instructions before the resume stub read the frame's rest section — an interrupt landing there laid its own 544-byte frame over the rest section (`sstatus`, `sepc`, `ra`) of the process being switched in, and the resume then `sret`ted into garbage. The kill made the window hit deterministically often: `fault_report` prints for ~4 ms with SIE masked, so a timer is pending at the kill's pick, and the very next unmask takes it. The trap frame's spare word is now 0 — a trap frame switches in masked and its `sret` restores SIE from the saved SPIE, the one place that restore belongs — in both the shim and `emo_user_spawn`'s synthetic frame; the baseline (T4.4's demo, one spawn, no fault) never widened the window enough to show it. The flake was 1-in-3 before the fix, 12-for-12 after, with a 10-round no-fault control (two spawns, the doomed pass exiting normally) at 10-for-10 isolating the kill as the trigger. **Also fixed on the way**: `run.sh`'s `-d int` trace shared the serial's stream and split lines non-atomically — the trace is on its own stream now (`$log.trace`), the serial assertions read the pure serial, and the ecall count reads the trace. `dune runtest` green with all twelve riscv64 QEMU goldens byte-identical through the runtime fixes; `@fmt` green. **Step 4 complete — M3.** Decision record: CHECK.md, 2026-10-28.

## Step 5 — Process memory (M4)

- [x] **T5.1** — Per-process arenas: a bump heap per process with the quota enforced at `emo_alloc`; exhaustion is loud and confined. Landed 2026-10-28: the slot table grew the arena pair — the cursor at 576, the end at 584, the stride 592 — and `emo_alloc` charges the current slot's pair instead of the one global cursor; the root's arena is the whole image heap (set by `emo_runtime_init`), and every spawned process's arena is a 64 KiB carve from the root's top, its end closing above the carve, so the root can never reach into a child's arena and a child's exhaustion is its own (the first cut carved at the cursor's edge and dropped the root's end onto its own cursor — the root could never allocate again; the top-carve is the fix). Spawn-time arena exhaustion is the machine's loud end (`no arena left for a new process`), the process table's ceiling in memory; no pool section, no link.ld change. **Exhaustion is the profile's**: a kernel image's spawned process dies alone — `heap gone in process N` on the console (a decimal printer the runtime grew), the slot done, `emo_sched_pick` carrying on, the fault route's reclamation reached from the allocator (masked, the dead frame abandoned, the arena unclaimed until T5.2) — the root's exhaustion stays the machine-wide failure; the user image's allocator instead says the gate's **verb 5**, and the shim's −104 route reports `user heap <pid> gone` through the kernel's typed `heap_report` and ends the caller done — the root riding verb 5 ends the machine, as its exit does. **The cross-image handoff** makes the user side honest: the user image's runtime is its own instance, so its stub parks the addresses of its root slot's arena words in its cell page (0x87fff008/0x87fff010, beside `emo_program`), and the kernel's trap shim saves the cells' cursor into the leaver's slot at every trap with SPP = 0 and restores the passer's cursor and end at every resume into U-mode — the user image's `emo_alloc` (reading its own slot table, like any image) always charges the pass the kernel is running. The boot pass is the kernel's own root still, and its progress rides a dedicated boot pair in the kernel's `.bss` instead of the root slot — whose words the spawn carve reads as the kernel heap's (the first cut poisoned the root slot with a user-heap cursor and the second user spawn refused loudly; the boot pair is the fix). The kill's registers follow the ABI: the slot pointer on `s0`, the pid on the stack across the print calls. Stated out of scope: a user program mixing its own green threads with gate spawn; reclamation, message charging, and the frame pool are T5.2/T5.3. Goldens: `examples/arena_gone` (a runaway green child burns its own 64 KiB and dies inside it — the report between the root's lines, the root and `<pid 2>` surviving; riscv64 golden, beyond the interpreter), and hello's third spawned pass — the greedy one — whose `run.sh` chain grew `greedy` and `user heap 9 gone` between the fault report and `born`/`wait 7` under both timer transports (five consecutive smoke rounds green on top of the suite's two); the profile suite pins the arena words, both exhaustion tails, and the user-only cells; all twelve prior riscv64 QEMU goldens byte-identical. Decision record: CHECK.md, 2026-10-28.
- [x] **T5.2** — Reclaim on death: exit returns the arena to the frame pool; message copies charged — copy-in to the sender's quota, copy-out to the receiver's heap. Landed 2026-10-28: **the pool** is a freelist of 64 KiB blocks (`emo_arena_pool`, the link in a waiting block's first word) — every spawn, green and user alike, pops a block first and carves from the root's top only when the pool is empty, so a dead process's arena is the next process's; T5.3's frame allocator generalizes it to stacks and page tables. **Reclaim is `emo_arena_reap` at every death** — the entry thunk's return, the kernel profile's arena kill, and the shim's exit route, fault kill, and heap kill — and it reclaims only when the slot is done, its arena still claimed (the new flag at 600; the root's never is), and nothing it sent is still queued (the new count at 592); otherwise the death leaves the arena where it is. **The pin is the count of queued messages**: `emo_send` raises the sender's count at every enqueue and writes the sender's slot into a third mailbox ring (608..; the stride 592 → 864), `emo_mb_remove` shifts all three rings, lowers that sender's count, and reaps it — a sender already done whose last queued message this was gets its arena back at the receive that cleared it, never earlier; a gate request posts a 0 sender (nothing pinned). **Copy-in is the send's snapshot** (the sender's arena, the sender's quota, as T5.1 left it); **copy-out is the receive's `emo_copy_out`**, placed between the pattern test and the bindings (the bindings destructure — a copy at the remove would leave element words pointing into a reclaimable arena), cloning what the snapshot shared — cells, Pids, Strings verbatim, closures with their captures recursed, containers, Boxes by unbox/recurse/rebox — with the Atomic alone staying shared, and a shared Atomic pinning the sender's arena for good (the copy sets a flag the remove reads) rather than dangling under it. **The sender ring, not the word, decides what is a value**: the first cut told gate requests by their height and the kernel trapped at the good child's exit — op 0's request word is the bare pid, and pid 10 reads as a Box pointer; `emo_copy_out_at` reads the ring instead. Found on the way: the clone loop ported from `emo_copy_deep` dropped its second bound store and came one element short (the processes golden's tuple lost its second half — the deadlock after `4` named it). Stated bounds: a receiver dying with messages queued pins its senders' arenas for good (a leak, never a dangle); a receive nested in a guard clobbers the shared-Atomic flag (unsupported). Goldens: `examples/outlives` (a boxed message correct through the copy-out, the sender's arena home at its death; riscv64, beyond the bare interpreter like every process example); all thirteen prior riscv64 QEMU goldens byte-identical; the kernel chain unchanged under both transports, five consecutive smoke rounds green; and the gdb forensics — on `arena_gone` the kill's reap turns `pool nil` into `pool = 0x86300000`, the dead child's block base; on `outlives` the remove's reap returns on a live sender and the pool stays nil; on the kernel the four readers' deaths fill the pool LIFO, doomed and greedy pop readers' blocks, and born pops doomed's own reclaimed block — a killed pass's arena reused by the next spawn. Full `dune runtest` green; `@fmt` green. Decision record: CHECK.md, 2026-10-28.
- [x] **T5.3** — The physical frame allocator: a raw-memory freelist backing arenas, stacks, and (later) page tables; bounded caches for long-lived services. Landed 2026-10-28: **the allocator is kernel Emo over raw memory** — `frames.emo`, the README's untyped-memory discipline (`Int64` addresses, `peek`/`poke`, bit masks). The region is the free RAM between the kernel image's end (`__emo_bss_end`, which the boot stub passes, rounded up to a block) and the tick ring's page at `0x87000000`, handed out in **64 KiB blocks of sixteen 4 KiB frames** — the quantum a process's arena and a user process's stack each take; M5's page tables split blocks into single frames on the same page. The structure is a freelist: a free block's first word links to the next, the head on the allocator's own fixed page (`.emo_frames` at `0x87003000`, beside the free and total counts, the region's bounds, and the take and give tallies), and a **claimed bitmap** makes every give strict — a base that is not a claimed block of the region (a double give, a foreign base) is the loud machine end (`frames: bad give`), never a corrupted list. **The runtime asks through two hooks**, the console hook's pattern: `emo_block_take_hook` and `emo_block_give_hook`, zero in every image whose stub leaves them — the plain program and the user image keep T5.2's pool and T5.1's carve, every prior riscv64 golden byte-identical — and parked by the kernel's boot stub at the raw entries of `frames.take` and `frames.give`. With them parked, every spawn — green `emo_spawn` and user `emo_user_spawn` alike — takes its arena block from the allocator, and `emo_arena_reap` gives it back at the death through the same hook, under T5.2's pin rule. **Stacks**: a user process's stack is a block the process service takes before it spawns (`user_spawn` receives the block's top; the slot's new word at 864 — the stride 872 — remembers the base), and the reaper gives it back at every death — the exit route, the fault kill, the heap kill — unconditionally, since nothing pins a stack; T4.4's bump above the user image (twelve stacks, never reclaimed) is retired, and a spawn the allocator cannot back is the gate's refusal 5 before anything is taken (a pass costs two blocks, its stack and its arena). Green processes' stacks stay their slots' own in `emo_pstacks`: a slot is never reused, so neither is its stack, and routing them through the allocator would reclaim nothing. **Bounded caches for long-lived services** are what the allocator makes possible and what the kernel's services practice: a service's working set is the blocks it holds — the two services keep their one arena each for the whole run and allocate nothing per request (their loops are typed bodies over raw words) — and a service that needs scratch takes blocks it can count and give back, never a bump heap that only grows; the process service's bookkeeping (the exit table, the pending-wait pair) stays the fixed cells T4.4 gave it. **Every def in the module is a native body over raw words** — the hooks run inside the scheduler's masked regions and the account inside the trap, so nothing may allocate — verified on the image: no `emo_alloc` is reachable from the module, the const thunks included. **The pins**: the machine's last line is the allocator's account, `frames <taken> <given>`, printed by the trap shim's exit route and by the stub's own shutdown, and `run.sh`'s ordered chain ends with `frames 12 10` under both timer transports — the six green spawns' arenas plus a stack and an arena for each of the three user passes taken; the four readers' arenas and both blocks of each user pass given back; the two services keeping theirs. The forensics under gdb (breakpoints on `take` and `give` through a full boot, fed as `run.sh` feeds): the six takes walk the region up from its base, the four readers' deaths give their blocks back, doomed's spawn takes two of them and greedy's the next two (the doomed pass parks at its gate line, so the parent's second spawn lands before the fault), doomed's kill gives its two back, and **born's two takes are exactly doomed's two blocks** — a killed pass's memory serving the next spawn — then greedy's heap kill and born's exit return the rest, the tallies landing on 12 and 10. The profile suite pins the hooks, the stride, the slot's stack word, and the hookless pool path in both profiles' emitted runtime; `dune runtest` green with the kernel smoke in it; `@fmt` green. Decision record: CHECK.md, 2026-10-28.
- [x] **T5.4** — Accounting goldens: a runaway process exhausts its own quota alone; the survivors continue. Landed 2026-10-29: `examples/survivors` — the golden the set was missing. Three children spawn against three arenas, the runaway between two spenders; the ordering is the scheduler's own determinism (every quota 0, no preemption, FIFO): the root parks at its receive, the children run in spawn order, and the runaway's report (`heap gone in process 3`) lands between the spenders' turns — of the four boxed messages the root collects, only the first (101) was allocated before the death; 301, 102, and 302 are boxes a survivor allocated after the runaway was already gone, each snapshot charged to its sender's quota, each copy-out landing in the root's heap, the root summing all four (`total 806`) and ending the machine itself. The completed set: `arena_gone` (a lone runaway, the root surviving), the kernel chain's greedy pass (the user image's exhaustion through verb 5), `outlives` (a message correct through a dead sender), the `frames 12 10` account — and now the survivors, the other quotas unaffected and still spending across a death. **Found and fixed on the way, the first boot caught it: mixed-type arithmetic in a native body violated the representation rule** — `emit_binary`'s dynamic-operand branch (`total = total + b`, `b` a receive pattern binding) answered the helper's tagged word where an expression typed Int64 owes the raw payload in `a0`, and the assignment stored the result cell's address as the value (a two-message probe printed 2150695040 for 402); the fix applies the Call arm's rule to the dynamic arithmetic — `unbox_if_numeric` after the `emo_add/sub/mul_dyn` call — and the kernel never hit it (its receive branches keep arithmetic in typed helpers and fixed cells). Pins: the example registered in the interpreter-skip list and the riscv64 golden list; three consecutive boots byte-identical; full `dune runtest` green with all fifteen riscv64 QEMU goldens byte-identical through the fix; the kernel smoke unchanged under both timer transports. **Step 5 complete — M4.** Decision record: CHECK.md, 2026-10-29.

## Step 6 — Address isolation (M5) — SV39

- [x] **T6.1** — Sv39 machinery in Emo: page-table structures on raw memory (the untyped-memory discipline), `satp` and `sfence.vma` shims, the kernel's high-half layout. Landed 2026-10-29: **the kernel runs under Sv39 in the high half, on a table it builds for itself in Emo before its first line.** The layout (`docs/sv39.md`, with the zh-CN mirror): every kernel address is the physical one plus `koff` = `0xffffffc000000000`, the base of Sv39's upper half — as an `Int64` −2³⁸, so a kernel address is negative and a user address positive — and `link.ld` links the image at the high alias of the load address while every section's LMA stays physical (the ELF entry is the physical alias; QEMU enters at the load base regardless). **The structures** are `sv39.emo`, the untyped-memory discipline over frames the allocator hands out: entries `PPN << 10 | flags`, the three-level walk by nine bits, `map` (a leaf at any level, every leaf accessed and dirty), `map_range` (megapages wherever both addresses sit on a 2 MiB boundary with 2 MiB to go, 4 KiB pages elsewhere), `lookup` (the software walk), and `boot`, which maps the image by the linker's page-aligned permission boundaries (text RX, rodata R, data onward RW to the RAM's top), the UART's page and the PLIC's 4 MiB, and — until T6.2 — the window as two gigapages with U (RAM at identity RWX, the first gigabyte of MMIO RW), then walks its own table for the addresses the next instructions depend on and answers the root's physical address; every rule is strict (a leaf met on the walk, an address mapped twice, a range off its boundary — each the loud end). Five frames, one block: `frames.emo` grew `frame_take`, the 4 KiB unit split sixteen off a block onto its own freelist on the allocator's page, and its currency is now the kernel address throughout. **The shims** are `sv39.S`: `emo_os_satp_switch` (fence, the write, fence, the value answered) and `emo_os_sfence`. **The boot** runs the stub at the physical alias only long enough to clear `.bss` and write a three-gigapage boot table (RAM at identity so the next fetches land, RAM and MMIO at the high alias), turns satp on, and jumps up; hooks, trap init, runtime init, and the allocator's boot run high on the boot table; `sv39.boot` builds the real table, the shim switches, the stub keeps the satp read-back on a new fixed page (`.emo_sv39`, `0x87004000`) and sets SUM. **Two aliases, two explicit translation points**: the kernel reaches user memory by the user's addresses with SUM (the gate's buffers, the loader's copies, the trap frames on a user stack); the arena handoff at the user's cells adds and subtracts `koff` (the slot's words are kernel addresses, the cells the user's), and `frames.give` translates a physical base — the runtime names a dead pass's stack by the address the pass ran on — before judging it. **Found on the first spawn: SUM is the kernel's, not the frame's** — the runtime's synthetic frame carries a bare `sstatus`, so the first resume of a spawned pass dropped SUM and the next trap's frame store onto the user stack faulted into a storm; the resume stub now sets SUM on every return. **The reach is unchanged**: the two gigapages give U-mode exactly what the window gave, so `isolation.md` keeps its account (updated to say the window is now a mapping), the kill golden's cause 5 stands (the firmware is in the window's gigapage, PMP still refuses), and T6.2's per-process tables are what close it. The pins: `run.sh`'s chain opens with `sv39 8 0x8…` — the program's own check of the live satp's mode and root against the table's record, the loud end otherwise — and closes with `frames 13 10` (the page tables' block beside the twelve), the rest byte-identical to the pre-T6.1 chain under both transports, three consecutive rounds identical; the kernel could not run at all untranslated, so the chain is itself the proof satp is on; QEMU's monitor reads back the eight mappings with their bits and `satp 0x800000000008676f`, `stvec` high, SUM set. `dune runtest` green (`emo_os` with the smoke from the scratch tree, the two new files in its list); `@fmt` green. Decision record: CHECK.md, 2026-10-29.
- [x] **T6.2** — Per-process address spaces: user page tables (code RX, data RW, stack, kernel pages without U) built at spawn; context switch = `satp` swap + `sfence`. Landed 2026-10-29: **every user process — the boot pass and each spawned pass — runs paged on its own Sv39 table, built in Emo (`space.emo`, the untyped-memory discipline) at the spawn; the switch is the scheduler's pick.** The tables: `space.build` (the runtime's build hook, parked by the kernel's stub — zero in every image without per-process spaces, the block hooks' pattern) runs inside `emo_user_spawn`'s masked region with the dressed slot and maps, over frames the allocator hands out: the kernel's whole half without U (`sv39.map_kernel`, factored from the boot builder, which records the linker's permission boundaries on the Sv39 page so every table draws the same picture), the image's segments from the loader's parked table with their ELF permissions translated plus U — the boundary page where this ELF's text and data share a 4 KiB page takes the union, two segments claiming one page at different physical addresses is the loud end — the user cells page, the pass's own stack block and arena block at the identity of their physical addresses, and the root's physical address into the slot's new space word at 872 (the stride 880; 0 = the kernel's own table, every green process's). U-mode's world is exactly those pages: everything else is an unmapped fault or mapped without U — **the weak-isolation window is closed**. The kernel half in a user table carries **no supervisor's low window**: the window is megapages and the user's pages are 4 KiB ones in the same half of the same tree, a table carrying both dies of "a leaf blocks the walk" — and a table the kernel runs on inside a trap needs nothing the pass's own mappings lack, so the window (the load address to the RAM's top at identity, RW, no U — the loader's copies, the handoff cells, the gate's answers into parked trap frames) lives in the kernel's own table alone, replacing the T6.1 U gigapages; the kernel's table maps no U anywhere now. The switch: `emo_sched_pick` — the one place every switch flows through — carries the incoming slot's space word through the resolve hook (`space.switch`: word 0 resolves to the kernel's root; a cache on the Sv39 page, third word, answers −1 when `satp` already names the target, so the kernel's processes switch among themselves fencelessly) and the write hook (`emo_os_satp_switch`, fence-write-fence), before a register of the incoming process is loaded and inside the masked region; the slot pointer rides s1 across the calls (a1 is the caller's to lose — the first boot's freeze was the resolve spending a1). The boot pass gets its table at stage time: the loader builds it after parking the segment table and before parking the entry (a failed build leaves the entry zero, the machine never enters U-mode), parks its physical root in the handoff page's space cell (`0x870021c8`), and the enter shim (`emo_os_user_boot`) takes it into slot 0's space word (`emo_space_set`, a new runtime entry), adopts it into the switch's cache (`space.adopt`), and switches satp before the sret — the boot pass's word is in its slot before its first trap can preempt it. **The gate's write now copies**: the check and the copy-in are one trap (the send snapshot's discipline) — bytes land in a staging page on the handoff page (2048-byte capacity, over-long is reason 4) and the console service prints from the kernel's copy on its own table, which maps none of the caller's memory; the direct read-through-the-window the service did is retired with the window. **The greeting rides the gate**: the pass's own table maps no UART, so hello's direct 16550A pokes became `syscall.write` rides — the same bytes on the wire, and the weak-window's last golden is gone on purpose. **Found and fixed on the way, the first boot caught it: the synthetic frame's zero loop was off by one** — `emo_user_spawn` cleared 552 bytes for a 544-byte frame (`ble` where the bounds say `blt`), writing eight zero bytes past the stack top, and the word past a pass's stack top is the next 64 KiB block's freelist link; since T4.4 the extra word always landed in a claimed block's first cell (invisible), but the boot pass's table took one more block and moved the adjacency onto the free list — the allocator's chain lost its head to eight zeros (`no arena left` at the greedy spawn, the ledger and watchpoints under gdb naming the block and the `ble`). Found on the way, fixed on the way: the pick's hook calls clobbered a1 (caller-saved, the resolve is ordinary Emo) — the slot pointer moved to s1, a register the outgoing context has already surrendered. The kill golden's cause moved with the tables: the doomed pass's load at `0x80000000` is now the **load page fault, cause 13** — its own table maps nothing there, where the window's RAM gigapage made the same access PMP's access fault, cause 5; the fault route needed no change. The pins: `run.sh`'s chain under both timer transports, three consecutive rounds identical — unchanged except the kill line (`cause 13`) and the last line (`frames 17 10`: the thirteen plus the four blocks the tables' frames split, kept for the whole run like the services' arenas); QEMU's monitor reads the kernel's table back as seven mappings, not one carrying U, the supervisor's window identity `rw-` beginning at the load address (the firmware still in no mapping); `dune runtest` green with the stride pin at 880, the space-hook pins (both profiles carry the three words zero, the pick's resolve, and the build call), and the emo_os suite carrying `space.emo` in its scratch tree. `docs/sv39.md` grew the per-process section (with the zh-CN mirror); `docs/isolation.md` is rewritten as the closed window's record (with the zh-CN mirror); `docs/syscalls.md` states the staging bound and the copy-in (with the zh-CN mirror); the READMEs state the per-process tables (EN + zh). Decision record: CHECK.md, 2026-10-29.
- [x] **T6.3** — The trampoline: trap entry through the user-mapped trampoline page, `satp` swapped in transition, `sret` home. Landed 2026-10-30: **a trap out of U-mode no longer obeys anything the pass chose.** The entry is `trap.S`'s trampoline, the one page every address space maps (`link.ld` gives the `.emo_tramp` section its own page-aligned page at the end of the text — `map_kernel`'s text RX carries it into each table, no U: the supervisor's to execute, not the user's) — and `stvec` lands there for every trap, kernel and user alike. The path is chosen by a swap, not a register: `sscratch` holds the running pass's **trap anchor** while user code runs — the identity address of its fixed trap frame, armed by every return into U-mode (`emo_os_anchor_arm`) — and the sentinel 0 while kernel code runs; `csrrw sp, sscratch, sp` puts the anchor into sp (a user trap) or 0 (a kernel trap, whose two-instruction path undoes the swap and hands the interrupted sp back to the shim, which proceeds byte-for-byte as it always has, framing on the interrupted kernel stack). The user path saves every register sp-relative into the anchor frame before one is spent, parks the interrupted sp in the **word below the frame** — the slot the T6.2 off-by-one loop once wrote past the stack top, now named — zeroes the sentinel, and ends the transition mid-page: the kernel's own table comes through the switch's resolve/write pair (the pick's own discipline, so the Sv39 page's cache stays true about what `satp` holds), and the dispatch that follows runs on the kernel's table **and the kernel's trap stack** (8 KiB of `.bss`), reading the frame through the base both prologues park in `emo_os_trap_frame` — never through sp, whose value now differs by path. **The anchor is memory no execution uses for live data**: a spawned pass anchors at the bottom of its own stack block (the frame at block+552, the sp slot below — beneath any call chain the block's top can grow; a descent that deep is the overflow the block's edge used to swallow), the boot pass anchors in its own trap page, the fixed page under the cells page (`0x87ffe000`, mapped rw without U by `space.base` into every table — the image's stack is the stub's own and the heap is live data, so the page is the one scratch that is the boot pass's alone). The frame region is scratch while the pass runs and the frame while it is stopped — a pass cannot run and be stopped at once, so nothing user-side reaches a parked frame, and the next trap rewrites every word before any is read. **The sret home**: the resume's user path brings the pass's own table back through the resolve/write pair — a resume the answer and home paths reach directly rides no pick, and the trampoline left the kernel's table live — re-arms the anchor, restores the registers while sp is still the frame's top, and moves sp **last**, by its own self-relative load from the slot below the frame; the kernel path zeroes the sentinel and keeps its sp. **The synthetic frame moved with the anchor**: `emo_user_spawn` builds it at the block's bottom (the zero loop now bounds the frame and its sp slot — the old stack-top hazard is gone with the location), parking the initial sp in the slot, so the pass enters U-mode at the top of its stack and its first trap lands on its own frame. **Found on the way, the chain caught all three**: the first sketch framed at the stack's top and took the boot pass's anchor from the segment table's end — the frame landed on the user image's slot table and, worse, on any pass's own live call frames once its depth passed the frame's height, so the anchor moved to memory no execution reaches; the dispatch first ran at sp = the frame base and its own calls wrote return addresses into the interrupted-sp slot below (and parking the frame base in `sscratch` would have leaked a stale anchor across the pick into kernel mode), so the base moved to the word and the handler to the kernel's stack; and the resume's first tail restored `t0`/`t1` *after* moving sp to the user's value — the loads read the user's stack, not the frame (the stub's sp region sat in the `.bss` the clear loop had just zeroed: `t0` came back 0 and the pass's first store faulted) — the frame reads happen while sp is still the frame's top, and the sp moves last. The resume's satp pair is also what a direct resume needs: without it the answer path's `sret` landed in U-mode on the kernel's table, an instruction page fault at the pass's own text. **The pins**: `run.sh`'s chain is **byte-identical to T6.2's** under both timer transports, three consecutive rounds — the crossing changed, not the behavior; the kill report's epc moves per build and is not asserted (the cause stays 13, the load page fault in the doomed pass's own table); `frames 17 10` unchanged — the trampoline costs no allocation; QEMU's monitor reads `stvec` at the trampoline page's address, **page-aligned** (the section is alone on its page), `sscratch` 0 while a kernel process runs, `satp` the kernel's table, and the seven mappings of T6.2 with the text one page longer; watchpoints at the anchor catch the trampoline's save landing there with `sscratch` holding the interrupted user sp. `dune runtest` green — 333, with the new pin in both profiles (the anchor arithmetic `addi t4, t6, 552` and the initial sp parked `sd t5, -8(t4)`); `@fmt` green. The kernel changes are `trap.S` (the trampoline, the anchor arm, the frame word, the trap stack, the resume's home) and `link.ld`'s page; `space.emo` maps the boot trap page; the compiler change is `emo_user_spawn`'s frame location and its sp store. Decision record: CHECK.md, 2026-10-30.
- [x] **T6.4** — Page faults: the offending process is killed loudly; the kernel survives. Demand paging stays out of scope. Landed 2026-10-30: **a page fault is a kill, not a question — and since T6.4 the kill names the address.** The machinery was already the fault route's (T4.6's split on SPP, T6.2's cause 13): the three page-fault causes — instruction fetch 12, load 13, store 15 — arrive like any exception the gate does not own, the offending pass's slot ends done, the frame is abandoned, the blocks go home, the machine continues. The task's additions, in order. **stval joins the frame**: both trap prologues — the shim's and the trampoline's — save it beside `scause` and `sepc`, in the rest section's one free word (offset 328, past `fa7` — the only slot the 336-byte section still had), and the fault route passes it as the report's fourth word: `user fault <pid> cause <c> at 0x<epc> addr 0x<stval>` — for a page fault the address the walk never reached, for the other exceptions whatever the hardware recorded (an illegal instruction's bits, or zero). The address is asserted in the chain where the epc is not: it is the program's own constant, stable across builds. **The store-fault pass**: hello's fourth spawned pass (`smash`, between the runaway and the good child — it runs while the parent parks at the good child's spawn, the doomed pass's discipline) says its line through the gate, then one `poke64` at `0x40000000`, an address its own table maps nowhere — the store page fault, cause 15, `addr 0x40000000` in the report; the parent does not wait on it, as it does not on the doomed pass (a killed process never exited). **Demand paging stays out of scope, by decision and by construction**: nothing inspects the address to fill a mapping — no demand paging, no copy-on-write, no swap; there is no consumer of a filled page yet, and a handler that could invent mappings would be the one component the tables' strictness could not reach. A fault in S-mode (a miss in the kernel's own table) stays the machine-wide loud failure — a supervisor page fault is a kernel bug, never a process's. The pins: `run.sh`'s chain under both timer transports, three consecutive rounds — grown by `smash` and its report between the runaway's and the good child's lines, both fault reports now naming their addresses (`addr 0x80000000`, `addr 0x40000000`, both asserted), the good child's round trip still answering after the three deaths; the last line `frames 19 12` — the smash pass's stack and arena beside T6.2's seventeen (given back at its kill), its table's frames drawn from the splits' leftovers, no block of its own; `docs/sv39.md` grew the page-faults section (with the zh-CN mirror); the READMEs state the kill-named-by-address (EN + zh). `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-30.
- [x] **T6.5** — Isolation goldens: a user store to a kernel address faults and dies alone; DMA buffers stay physically contiguous through the allocator. Landed 2026-10-30: **the closure is pinned from both ends — the store the pre-SV39 window used to let through, and the buffer M6's devices will ask the allocator for. Step 6 complete — M5.** The kernel-address golden is hello's fifth spawned pass (`reach`, after the smash pass, before the good child — it runs while the parent parks at the good child's spawn, the killed passes' discipline): its line through the gate, then one `poke64` at the kernel's own image by its high-half address (`0x80200000 - 0x4000000000` = `0xffffffc080200000`) — unlike the smash pass's unmapped store, **the mapping is there in the pass's table, without U, and the walk reaches the leaf: it is the permission that fails** — the same store page fault, cause 15, the kernel address named in the report (`addr 0xffffffc080200000`, asserted in the chain, stable across builds). The parent does not wait on it, as on the other killed passes. **The hex printer became unsigned-faithful to do it**: a kernel address is negative as an `Int64`, and `fault_hex`'s divide-by-16 recursion would have printed its sign — the printer is a top-down walk now (`(n >> shift) & 15` from shift 60, leading zeros skipped), the arithmetic shift keeping every nibble true and the sign bits being the top digits; every prior output byte-identical. **The DMA golden is the machine's last act beside its account**: the exit route calls the kernel's typed `dma_report` before the frames line — after everything this boot took, split, and gave back, `frames.take()` must answer one whole block, block-aligned (`& 65535` checked), a distinct pattern word lands in each of the block's sixteen 4 KiB frames and every one reads back (the range one piece of writable RAM, not sixteen addresses that happen to answer), and the block goes home — `dma 0x…0000 ok` on the wire, the check's own take-and-give on the ledger the account prints right after. The discipline it pins for M6: a device's DMA buffer comes from `take` (the 64 KiB block, physically contiguous by the allocator's unit), never from sixteen `frame_take`s — the frames the page tables split never rejoin a block. The check runs in the exit route's trap (the fault report's discipline: typed Emo, raw words, zero allocation — `take`/`give` are the allocator's own account, the fault route's reaper precedent). The pins: `run.sh`'s chain under both timer transports, three consecutive rounds — grown by `reach` and its report between the smash pass's and the good child's lines, the `dma` line before the last, the tally `frames 23 15` (the reach pass's stack and arena, its table splitting the fifth table block — the splits' leftovers ran out — and the check's own pair); the four killed passes' reports and the good child's round trip after them — the machine surviving every offender. `docs/isolation.md`'s cannot-reach bullet names the three pinned kills (with the zh-CN mirror); `docs/sv39.md`'s outstanding section says Step 6 has nothing left (with the zh-CN mirror); the READMEs state the closure and the DMA buffer (EN + zh), and the milestone table turns M5 complete. `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-30.

## Step 7 — Filesystem, shell, EmoUI (M6)

- [x] **T7.1** — The virtio-blk driver as a process: virtqueues over `peek`/`poke`, DMA-coherent buffer discipline. Landed 2026-10-30: **a kernel Emo process owns the device — the slot scan, the modern-layout negotiation, the split virtqueue on one allocator block, the request loop — and one sector goes out through the queue and comes back (`blk 2048 ready`, `blk rw ok` on the chain).** The driver (`blk_service` in main.emo, the services' shape): it scans the eight virtio-mmio transports for DeviceID 2 (the FDT walk's shape — QEMU's `-device virtio-blk-device` lands on the buses by enumeration order, bus 7 today, and the scan makes the driver immune to it), negotiates the modern layout (reset, ACK, DRIVER, `VIRTIO_F_VERSION_1` alone in the high feature word, FEATURES_OK verified, the queue's three 64-bit addresses registered low-then-high by single `poke64`s — both halves plain address registers — QueueReady, DRIVER_OK), reads the capacity from the config space, and answers the boss from its mailbox: the request word packs `op << 32 | sector`, a write's data word follows as its own message, the reply is a message back; the driver's whole state is its body's locals across the receives. **The queue is one 64 KiB block from `frames.take()`** — the DMA-coherent discipline T6.5 pinned: desc table at +0, avail ring at +0x1000, used ring at +0x2000, the request's header, data, and status byte above them, every address the device sees physical (`sv39.pa_of`), the block held for the service's life like the services' arenas. One request in flight at a time, descriptors 0..2 reused, the serial service's discipline; the doorbell after `fence()`. **The completion wait is polled** — the console's pre-T3.7 discipline, bounded (ten million spins, then the loud end): the interrupt-driven wait needs a park that checks a condition cell inside the scheduler's masked region (a check-then-park race the ISR's wake cannot close alone), a runtime piece the FS service's concurrency earns (T7.2); the virtio IRQ stays unwired and the external-IRQ handler still refuses what it does not know. **Three finds on the way, two of them compiler bugs fixed**: ① the kernel's table did not map the virtio pages — `map_kernel` now carries the eight transport pages beside the UART's and the PLIC's, every table's picture (no U); ② byte-composed 32-bit MMIO writes are illegal on modern virtio (each byte offset is its own register access; the unmapped neighbors faulted the device to a reset, the trace caught it) and a 64-bit poke touches the neighbor register — so **`peek32`/`poke32` joined the raw family**: `Int64 → Int64` (zero-extended) and `Int64 → Int64 → Void` with the value's width runtime-guarded (the loud end, `Byte.from_int64`'s rule; the `Int32` arithmetic type stays deferred) — checker, IR, interpreter refusal, both riscv64 paths (inline `lw`/`sw` in native bodies, boxed helpers in dynamic ones), the refusal suite extended; ③ **`Assign_var` flipped a local's slot convention at a conditional assignment** — a numeric local declared raw, reassigned a tagged word inside a branch, read after the branch: the skipped path still held the declaration's raw word while every later read unboxed (the read request skipped the write's data receive, the slot held raw 0, and the call site dereferenced address 8 — tval named it); the slot's convention is now fixed at its declaration and never moves, every store converting the produced word into it. The pins: `run.sh`'s chain under both timer transports, three consecutive rounds — `blk 2048 ready` between the tick verdict and the console deliveries, `blk rw ok` between them and the staging line, the pass pids shifted one (a third service), the ledger `frames 25 15` (the driver's arena and queue block beside T6.5's twenty-three); the disk a 1 MiB raw image `run.sh` creates when absent (`-global virtio-mmio.force-legacy=false`, the transports report version 2); `docs/raw-memory.md` states the 32-bit line (with the zh-CN mirror); the READMEs state the block device (EN + zh). `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-30.
- [x] **T7.2** — The filesystem service: the authoritative-versus-rebuildable state split and the crash-restart semantics settled in their own design note first, then implemented (cache rebuilt from disk; the mount table durable). Landed 2026-10-30: **the service that owns the disk's layout, on T7.1's driver, with the line between the disk's state and its own drawn for real — and the restart that line was drawn for.** The design note first ([`docs/fs.md`](fs.md), with the zh-CN mirror): authoritative is the disk — the superblock with the mount table in it, the name table, the data sectors — and nothing else; rebuildable is the service's memory — the copies of both, the free map (never on the disk: it is a function of the name table, and a second copy would be a second authority), the request bookkeeping — derived from the disk at every start and trusted from nothing else; write-through, no write-back cache, no flush verb. The disk: 512-byte sectors, the superblock in 0 (`EmoFS-01`, the generation incremented and written back at every mount, the size, the mount table — the volumes served, one entry today: `root`, its name table at sectors 1–8 and its data region from 9, read back from the disk by every instance and drawn from no constant but the format's), the name table's 64 entries of 64 bytes (a name of up to 24 bytes, the size, the extent, the generation), a flat namespace, a file one contiguous extent. The commit points: a write allocates in the memory map, writes the bytes to fresh sectors, writes the entry's sector — the one atomic sector write that is the commit — then frees the old extent in memory, so a crash at any point leaves a disk that names only bytes it holds; a blank disk is formatted by the first mount. **The restart**: a kernel service dies alone two ways — the arena kill (no collector, so a long-lived service reaches it; the restart turns a lifetime limit into a maintenance event) and its own return (the stop a kernel client asks for) — and both meet the runtime's new **death hook** (`emo_death_hook`, the console/block/space hooks' pattern: zero in every image whose stub leaves it, called with the dead pid at the entry thunk's return and the kernel profile's arena kill, after the slot is done and before the reclamation), which the kernel's stub parks at a trap-shim routine that clears the filesystem's pid cell when the dead pid is the service's and posts `256 << 32 | pid` to the **supervisor** — a kernel process the root spawns once, which takes the service's cache block from the allocator once (the block outlives the instances; each overwrites it from the disk), spawns the service, parks its pid in the cell the gate routes by, forwards the Pid to the root, and on a notice naming the current instance refuses every client the dead one left parked (reason 5 — a busy request slot is a parked gate caller), clears the slots and the stash, spawns the next, and parks its pid. **The gate**: verbs 6–9 (`file_write`, `file_read`, `file_list`, `file_remove` — the `syscall` package's four new stubs; reason 6, `no such file`), every pointer argument checked and copied at the gate into one of **four request slots** on the filesystem's new pages (`.emo_fs`, three pages at `0x87005000`), the slot's index riding the route above the op (`-(1000 + op + 16 × slot)`, the request word `slot << 36 | op << 32 | pid`), a fifth caller refused 5. The service is the first whose transaction waits on another process — the driver's reply — so a request that arrives mid-transaction goes to a **stash** of raw words on the same pages and is served in order after it (the stash and the mailbox one FIFO; a raw word under any pattern but a catch-all reads as a pointer, so the service's receives are catch-alls and typed defs decode); and a request that arrives in the gap between one instance's death and the next one's parking goes to the same stash with the caller parked but not posted (the shim's post-less park), so the next instance serves it first — the alternative, refusing, let a client that retried without parking starve the instance it waited for: the first scratch burn saw 383 refusals and the restart's mount line only after the pass parked on something else, a cooperative kernel having nothing to take the processor back with. The read's and the list's bytes land in the caller's buffer through the supervisor's low window while it is parked. Kernel clients speak a six-tuple `(op, from, name, name_len, buf, len)` answered by a message, op 0 the stop. **The driver's protocol** grew for a client that is not the root — a tuple `(op << 32 | sector, from, buf)` answered to `from`, ops 3 and 4 a whole sector from and into the client's buffer (the device sees its physical address; the cache block is the contiguous range T6.5's discipline promised), op 5 the capacity, the reply echoing the sector so a message that is not the reply ends loudly — and **T7.1's word-in-a-sector self-test is retired**: it wrote sector 3, the name table's, and a self-test that corrupts the filesystem under it is the thing it was meant to rule out; the mount is the sector proof now. **Found on the way, fixed on the way: `emo_gate_reply`'s epilogue released 16 bytes of the 24 its entry opened** (T4.6 widened the frame for a1's spill and the epilogue kept the old 16): eight bytes of the caller's stack leaked per reply — invisible to the console and process services, whose loops never return — and a wild `ra` for the filesystem's serve-and-return, which jumped to its own answer at the first gate write (`epc 0x258` = 600, the file's size; the trace named it). Also found: a receive's tuple bindings are tagged words and a typed callee takes raw ones — the first kernel-client request answered -1 because the op reached `serve` as a pointer; the stores into `Int64` locals are the conversion, which a raw gate word must never take. **The pins**: `run.sh` zeroes the image before the first boot, so the two legs are one story — the legacy boot formats (`fs formatted`, `fs gen 1 files 0`), its restarted instance counts the root's file (`fs gen 2 files 1`), the file reads back through it (`fs restart ok`); the sstc boot finds the volume the first left (`fs gen 3 files 2`, no format line) and restarts to gen 4 — and both carry hello's `fs rw ok` (600 bytes through the gate, two sectors, byte for byte) and `fs ls 2` (a third file written and removed), the kill pids shifted three (the supervisor and two instances), and `frames 30 17` (the supervisor's and both instances' arenas, the cache block, and the root's scratch block taken; the first instance's arena and the scratch block given); three consecutive rounds byte-identical. The arena-kill half of the restart is forensics, not the chain: a scratch hello that burns one-byte writes until the instance's arena dies — `heap gone in process 11`, the restart's `fs gen 3 files 3` immediately after, the read through the restarted instance answering, exactly one refusal (the in-flight request, abandoned); the burn stops at that refusal because more rounds spend the driver's own arena, the documented bound (the driver is not supervised — restarting it needs a way to reach a service by a number, the next piece when a session outlives it). `dune runtest` green (`emo_cli` 334 with the death-hook pin in both profiles and the reply epilogue's; the `emo_os` smoke with `fs.emo` in its tree), `@fmt` green (a T7.1 `emo_eval` formatting debt promoted with it). `docs/syscalls.md` states the verbs, reason 6, and the pages (with the zh-CN mirror); the READMEs state the service and the restart (EN + zh). Decision record: CHECK.md, 2026-10-30.
- [x] **T7.3** — The shell: a REPL process over the console and filesystem services; the command set settled in the shell design note. Landed 2026-10-31: **the machine's foreground is a user pass — the boot pass of the user image itself — and the boot stops ending by itself.** The design note first ([`docs/shell.md`](shell.md), with the zh-CN mirror): the proof chain is the top level's preamble, and when it ends the top level calls the REPL instead of exiting — `poweroff` is the way off, the boot pass's exit verb, the same route that ended the machine when the proof was the whole program. **Everything crosses the gate**: every byte in and out rides the console service's read and write verbs, every file operation rides the filesystem service's verbs — the shell speaks the `syscall` package's stubs and nothing else, ordinary typed Emo in U-mode on its own table, the first resident of the machine that is neither kernel nor service, and the standing demo that the user side is the same language as the supervisor underneath it. **The line is built by the shell**, one blocking read at a time — the console below it is raw bytes: printable ASCII joins the line and is echoed back (nothing else echoes), backspace and DEL erase the last character (`\b \b`), CR and LF both end it (echoed as one bare LF, the kernel's own `println` discipline), every other byte is dropped by name, and the line's bound is 120 bytes — bytes past it are dropped **and not echoed**, the missing echo the tell, the gate's staging bound's strictness on the surface. **The command set is seven**, lowercase and exact — `help`, `echo`, `ls`, `cat`, `write`, `rm`, `poweroff` — parsed by one rule (leading spaces skipped, the command word to the first space, the argument verbatim after it, spaces included) and strict the way the platform is: a command that takes no argument refuses one, one that takes a name refuses a second and refuses none, an unknown word answers `<word>: unknown command`, an empty line re-prompts silently, and the file commands are quiet on success — silence is the Unix convention, and the golden proves the effect through the next command (`ls` sees what `write` wrote; `rm` is proven by the `cat` that refuses after it). **The refusals come back as one line, `<command>: <message>`** — and the message is the hard part, because the riscv64 backend refuses every String method by name (equality is the whole String surface): the shell maps the stubs' messages back through string equality (the proof chain's `reason_num` shape) onto its own bytes, poked once at REPL start from byte-array literals — the texts are arrays read one element at a time into raw memory, no array-element assignment anywhere (the target refuses it), and the mapping is total over what the stubs can say to a shell whose buffers are its own writable segment. **The scratch is the shell's own**, above the proof chain's in the image's read-write segment: the line, the list's and the read's buffers, and the texts. **Bounds stated**: starting a program is not a command of this set (the closure demo, T7.5, decides how a program begins from the shell); one volume, a flat namespace, no flags, no paths, no environment; the REPL allocates in the boot pass's arena and no collector exists yet — the lifetime bound every user pass lives under; one reader at a time, the console service's oldest-request discipline. **The feeds are chunked**: a line goes to the UART in pieces no longer than twelve bytes with pauses between — QEMU delivers a burst before the guest's ISR drains the 16550's receive FIFO, and an overrun drops bytes, so the golden's delivery stays boring. **The pins**: `run.sh`'s chain under both timer transports, three consecutive rounds byte-identical — grown by the REPL's exchange between the proof chain's last line and the exit route's: the first prompt, the `help` line, the echo command's echo, the list naming `hello.txt`, the boot file's bytes read back through the gate (`cat boot.txt` — the file the kernel root wrote through the first instance, read by a user program, nothing staged by the test), `cat: no such file` after `rm`, `bogus: unknown command`, and `poweroff` reaching the DMA line and the frames account (`frames 30 17` unchanged — the REPL spawns nothing and takes no blocks); the write proven by a line-order check the echoes cannot fake (the second `ls` answers `note.txt` on the line right after `hello.txt`); the ledger, the ecall counts, and every prior line unchanged. `dune runtest` green (the `emo_os` smoke with `shell.emo` in its scratch tree); `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T7.4** — EmoUI on EmoOS: the console renderer driven by the kernel's console path — kernel + shell + UI in one language, the closure demo. Landed 2026-10-31: **the machine's third kind of resident — an application — runs between the proof chain and the shell: a user pass that builds a declarative node tree, lays it into a cell grid, and repaints it per key, every byte through the gate.** The design note first ([`docs/ui.md`](ui.md), with the zh-CN mirror): the hosted EmoUI core's spine carried to the console's currency — because the riscv64 String surface is equality only, a `Text` carries an **address and a length** (the shell's byte-array-literal discipline; the arrays read one element at a time into raw memory, no array-element assignment anywhere, the target refuses it), the style measures in whole cells (`Int64` `padding` and `gap` — the hosted `Align`/`grow`/fixed sizes, `Scroll`/`TextInput`/`Image`/`Spacer` stay hosted: a carried value the renderer would ignore is a silent fallback, and a node kind nothing renders is a construct without its place), the tree composes as EmoUI trees do (the four lowercase factories `column`/`row`/`text`/`button`, `.new` never in the tree, children array literals — `ArrayBuilder` is refused at its construction site on this target, so nothing in the spine reaches for it), and the walk narrows with `is()` — the interface dispatch table the T3.8 fix made real, exercising it for the first time on metal. **The frame is one write**: a `32×8` grid in raw memory, `(width + 1)` bytes per row, the last byte of every row a newline poked once at start, so the whole frame — `height` lines of exactly `width` bytes, trailing spaces the frame's own — rides the write verb at once (264 bytes against the staging bound's 2048); each repaint clears the cells, walks the tree (the TUI box model's arithmetic, minus the parts the console has no consumer for: a column stacks, a row lines up, padding insets, gap separates, sizes intrinsic), and a draw past the grid's edge is clipped. **The loop is the Elm loop, typed** — model, `update(model, tag)`, `view(model)` — with the console's event source in the loop's seat: one blocking byte from the read verb, mapped by the application onto a tag (the tags are the application's constants; a full repaint needs no tag stability, so the hosted loop's Registry stays hosted), the unmapped byte dropped by name, nothing echoing — **the frame is the answer**. **The demo is the counter**, the Elm architecture's own example at the console's scale: the title, the count, the three buttons `[a plus]  [b minus]  [q quit]`; `a` and `b` through update (the count clamped at 0 and 999 — a fourth digit is a frame the currency cannot show, the clamp the honest answer), `q` ending the pass, whose exit answers the parent's wait and lets the REPL take the console. The pass is the token-cell discipline's: the parent pokes `ui_cell`, spawns, and parks at the wait — the console's one-reader discipline is the pass's alone while it runs, the REPL's first read waits until the exit has answered. **The kernel changes nothing** — the gate routes the read and write verbs it has routed since T4.2; the whole task is user-side, `run.sh`, and the note. **Two finds on the way, both the frame's own bytes naming them**: the first frame on the wire showed `EmoUI nn EmoOS` — the title literal had dropped the `on`'s `o` (14 bytes either way, the text wrong); and the buttons rendered `[a plus ]` — the closing bracket was placed at `x + 2 + len`, one cell past the span the intrinsic width promised, leaving a gap cell inside the bracket; both fixed and the frame exact. **The pins**: `run.sh`'s chain under both timer transports, three consecutive rounds byte-identical — grown by the pass's exchange between `wait 7` and the REPL's first prompt (the first frame the moment the pass is spawned — the title line, `count 000`, the buttons row — `count 001` after the first key, the quit key ending the pass, the second `count 000` unasserted: the first occurrence already proves the frame), the keys fed one byte at a time (no chunking — the overrun risk is a burst's), and the ledger `frames 33 19` — thirty plus the pass's stack and arena taken at the spawn and given back at its clean exit, its table splitting the sixth table block — with the DMA line and the account unchanged in shape; every prior line byte-identical. `dune runtest` green (the `emo_os` smoke with `ui.emo` in its scratch tree); `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T7.5** — Close-out: the full-boot golden (power on → shell prompt → a user program runs → a filesystem roundtrip), the milestone table refreshed, the README brought to post-M6 truth. Landed 2026-10-31: **the story the milestone promised is now the boot's own order, and the decision the shell had deferred is made: the REPL starts the machine's program.** The full-boot golden's beats — power on, the prompt, a user program runs, a filesystem roundtrip — had one inverted: the console renderer pass (T7.4) ran between the proof chain and the shell, before any prompt. The move is the task's substance: **the shell's `counter` command starts the pass** by the proof chain's own spawn discipline — the token cell poked (`sh_ui_cell`, main.emo's `ui_cell`), the child re-entering the image's top level and claiming it, `ui.run()` painting and answering keys until the quit key, the exit answering the shell's `wait` — because the spawn verb carries no arguments and the image is the one program the machine has; the command names what it runs, and a second program reopens the name (a `run` with nothing honest to run would be a construct without its place — the bound the shell note stated when it deferred the question). The proof chain's UI spawn block retires — the pass, its token branch, and its scratch are untouched; the console's one-reader discipline holds by the same shape (the REPL parked at the wait while the program owns the console), and the feed's `help` queued behind the quit key rides the FIFO order: the child's read takes the `q` and quits, the REPL's read takes the rest — the handoff needs nothing but the ring. **The help line is the eight commands now** (`commands: help echo ls cat write rm counter poweroff`, 52 bytes), and the byte-exact golden caught the layout sin the growth committed: the help text at its old slot overran the prompt's by four bytes, and the wire showed the tail `powe` followed by the prompt's own `emo>` — the texts' slots shifted eight bytes apart, the length and the slots now agreed. **The harness learned to die cleanly**: an `await` failure now kills the machine before exiting — the survivor's fifo, log, and disk poisoned the next run (a stale QEMU holding the log while the new run's writes buffered, the SIGPIPE naming it). **The ledger is untouched by the move**: the same take/give events, later in the boot — `frames 33 19`, the counter pass's stack and arena taken at the spawn and given at its exit, its table splitting the sixth block. **Step 7 complete — M6 complete: the single-language closure demo is the machine.** The pins: `run.sh`'s chain under both timer transports, three consecutive rounds byte-identical — the first prompt, the `counter` exchange (the frames, the keys, the prompt's return), the eight-command help line, the filesystem roundtrip (`write`/`ls`/`cat`/`rm`), `poweroff` reaching the exit route, the DMA line and the account. `dune runtest` green (the `emo_os` smoke with the new exchange); `@fmt` green. The READMEs state the closed milestone (EN + zh); the milestone tables (this file and both READMEs) carry M6 complete; `docs/shell.md` and `docs/ui.md` (zh-CN mirrors alongside) state the command and the moved pass. Decision record: CHECK.md, 2026-10-31.

## Step 8 — The desktop's kernel side (M7–M11, with [`projects/emo-desktop`](../../emo-desktop))

The desktop is its own project now ([`projects/emo-desktop`](../../emo-desktop),
decided 2026-10-31): the boundary is the gate, and this step carries
the half of every desktop milestone that lives below it — the drivers,
the compositor's mechanism, the verbs, the address-space and frame
plumbing, the ABI documents, and the smoke's display leg. The
desktop-side halves are
[emo-desktop's tracker](../../emo-desktop/docs/TASKS.md); the research
record and the decision points (compositor home, M7's present shape,
font route, pool scheduling, resolution baseline — all decided
2026-10-31) are the
[desktop assessment](../../emo-desktop/docs/assessment.md), and the
protocol's stability contract is [`docs/desktop-abi.md`](desktop-abi.md)
— verbs 10..16 are reserved for the desktop segment, frozen by the
numbering rule the day they land.

- [x] **T8.1** — The virtio-gpu driver as a process (M7): the `blk_service` shape on DeviceID 16 — slot scan, modern-layout negotiation, the queue on allocator blocks, polled completion first; the 2D path (`resource_create_2d`, `attach_backing`, `set_scanout`, `transfer_to_host_2d`, `resource_flush`) as the whole need. Landed 2026-10-31 (after T8.2 — the carve the driver's backing names was already the allocator's exclusion): **the display's driver is a kernel process on the block driver's shape, and the machine's first pixels have crossed the device.** The slot scan walks the same eight mmio transports for DeviceID 16; the negotiation is the block driver's (reset, ACK, DRIVER, `VIRTIO_F_VERSION_1` alone — no VIRGL, no EDID: the 2D path needs neither — offered through the sel-register dance the 64-bit poke rides, FEATURES_OK verified), the control queue lives on one 64 KiB block from the allocator held for the service's life, and the completion wait is polled — the blk discipline whole: descriptors 0..1 reused, one command in flight, the doorbell after a fence, a bounded used-ring poll; the cursor queue is untouched (the pointer plane is M8's). **The mode is the device's answer, never a constant** (the protocol's second seam): `GET_DISPLAY_INFO` comes first, and its response is the header plus one pmode per scanout — the rectangle first, the enabled flag after — the first pmode's rectangle being what the resource, the scanout, and every flush take; `RESOURCE_CREATE_2D` makes the resource at the baseline's format (B8G8R8X8 — XRGB8888, the decision point's) at the display's size; `RESOURCE_ATTACH_BACKING` hands the device one mem entry — **the screen carve, physical, the whole 4 MiB** (T6.5's DMA discipline: one contiguous range the allocator's exclusion keeps so); `SET_SCANOUT` points scanout 0 at the display's rect; and a flush request runs `TRANSFER_TO_HOST_2D` (the whole rect, offset 0) then `RESOURCE_FLUSH` — **present is the flush, the M7 shape's whole of it**. **Three finds on the way, all named by the response's own bytes**: ① the protocol's structs carry fields the command names hide — `transfer_to_host_2d` is 56 bytes (rect, offset, resource_id), `resource_flush` 48 (rect, resource_id), `set_scanout` puts the rect first and the two ids after it — and `resp_display_info` has **no `num_displays` field at all**: the header plus sixteen pmodes, 408 bytes (QEMU's build assertion is the truth; the first parse's phantom field answered garbage), so the response buffer is 512 — the protocol's largest answer; ② this QEMU's display default is 1280×800, so **the decided baseline lives in the device properties** (`-device virtio-gpu-device,xres=1024,yres=768` — the platform's own decision point), the driver reading whatever the device says; ③ the mailbox words decode in typed defs (the riscv64 emitter refuses the operators on a dynamic value — T7.2's discipline, caught at the first build). **The mailbox**: op 0 flushes (the request word echoed), op 1 answers the mode packed — the `output_info` verb's kernel side will ride it (T8.4) — an unserved op comes back negated, and any OK the device refuses is the loud end. **The root's flush smoke** rides it: the mode from the driver's answer, the paint (a deterministic row gradient through the kernel's high alias of the carve — a fully typed native body, zero allocation, the frame's scale priced at word stores, the assessment's blit rule), the flush — and the device's two OK replies are the pipeline's proof: the pixels left the carve's physical bytes and reached the display (`gpu 1024x768 ready`, `gpu flush ok` on the chain; the screendump leg that makes the golden's eyes is T8.8). The kill pids shifted one (the driver is the fourth green service) and the ledger is `frames 38 21` — the driver's arena and queue block, held for its life. Three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.2** — The screen carve (M7): a fixed 4–8 MiB cut at the top of the allocator's region, `frames.emo`'s `region_end` moving down, the carve handed to the first full-screen pass; the resolution per the assessment's decision point. Landed 2026-10-31 (ahead of T8.1 — the carve is the allocator's half of M7 and waits on nothing; the first flush arrives with the driver and the verbs): **the region's end moved down to a fixed 4 MiB carve at its top, display memory the kernel hands out whole and once.** The size is the assessment's decision point honored: the resolution baseline is 1024×768 XRGB8888 — a 3 MiB buffer — and the carve is the floor of the assessment's 4–8 MiB range, the buffer with a MiB beside it (the cursor plane's sprite memory when M8 asks); the base is `0x86c00000`, physical, 2 MiB-aligned, and no `frame_w`/`frame_h` constant exists anywhere — the real mode is the enumeration verb's to carry (T8.4, the protocol's second seam), the carve's size is the one place the decision touches. The boot loop bounds at the new `region_end`, so the carve is the freelist's exclusion by construction — never a block, never on the ledger. **The hand is the allocator's own def**: `frames.screen_take()` answers the carve's kernel address once (the one-shot word on the allocator's own page, boot-zeroed with the rest of it) and 0 after — there is no give: the full-screen pass is the machine's desktop for the machine's life, and a restart would be the compositor's own piece (T8.6), not the allocator's. **The grant's channel is the cells page** — the one crossing every table maps: a token cell (`0x87fff040`) any spawner pokes (the proof chain today, the shell's desktop command tomorrow) and the claimed pass reads, the spawn-with-no-arguments discipline's kernel-side half; the process service reads the token **at the spawn** — the carve's mapping must exist before the child's first store, and the build runs inside `user_spawn` — and the grant crosses in a pending cell (`0x870029e0`, past the write's staging area: **the first boot caught the collision** — the cell sat inside `gate.emo`'s `stage_buf`, user bytes landed in it, the build mapped a phantom grant, and the range check was the loud end). **The mapping is space.emo's build consuming the pending cell**: the carve at the identity of its physical addresses — the pass paints it where the display's device will scan it out of (T8.1) — RW with U, megapages (both ends 2 MiB-aligned, and no block of the region can sit there — the carve is the region's exclusion — so the two megapage leaves cost no table beyond the entries the low half's middle already carries); a spawn without the grant builds a table that maps none of it, and a pass that paints anyway dies of the store page fault that kills any offender. **The proof is the chain's first full-screen pass**: the token poked, the spawn granted, the child claims the token, paints one pattern word per 64 KiB across the whole 4 MiB, and exits; the process service reads the words back through the kernel's high alias — one RAM, two tables — and prints `screen 0x86c00000 ok` before the waiting parent is answered, the base asserted in full (stable across builds, unlike the DMA block's; the DMA line's tail is a regex check now, the two lines ending alike). **The carve was handed once**: the second screen spawn is the resource refusal before anything is staged (`screen r5` — the reason number, the stack block untouched), the pass that would have claimed it never runs, and the token is cleared by the hand that poked it. The ledger: `frames 36 21` — the screen pass's stack, arena, and the seventh table block taken, its two blocks given back at its clean exit, the carve itself in no count. Three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.3** — The virtio-input driver and the input service (M8): DeviceID 18, the event stream merged with the UART's bytes, the `input_read` verb's kernel side. Landed 2026-10-31 (verb 12 whole — the kernel side and the `syscall` package's stub with it, the desktop segment's first verb, the number frozen the day it landed): **the machine's input is one service, the console the machine's output.** The input service (the drivers' shape: the slot scan for DeviceID 18, the modern negotiation, `VIRTIO_F_VERSION_1` alone — the input device offers no features) owns both sources. **The serial's bytes**: the UART's input ring (T3.7) is this service's to drain — the read verb (gate verb 2) and the boot demo's bare-pid readers take the next byte from it, the device-wait park moving here with the ownership (the shim's wake — the runtime's `emo_sched_wake_console`, the name it booted with — wakes the first state-4 slot, and this service is the machine's one device-waiter); the console service keeps the write verb and refuses any other message as the kernel bug it is. **The device's events**: the eventq (queue 0) with sixteen 8-byte buffers pre-posted on one allocator block held for the service's life; the statusq is untouched (the pointer sprite's M8 piece). **The merge** is the one order the two sources can name without a clock — the bytes first, then the device's — and verb 12 answers the next event of that stream packed into one word (type in bits 48..63, the code above the low word, the value in it; the device's types verbatim — 0 the separator, 1 a key, 2 a relative move, 3 an absolute one — and 0x454D "EM" the machine's byte event), the ABI in `docs/syscalls.md` (+zh). **The device's line is wired** — the first virtio IRQ the machine answers: the driver parks its transport's PLIC number in a cell the shim's external branch reads (0 = not wired, the loud end it always was), sets the PLIC's priority and the enable bit (the read-modify-write — the UART's bit already set), and the ISR's whole duty on that line is the wake (the eventq holds the events; the drain recycles each buffer through the avail ring). The check-then-park bound the console lived under holds here too: a read parks before the delivery (the goldens' await discipline); an event the sixteen buffers cannot hold at the moment it fires is the one event the service loses. **The gate**: verb 2 routes to the input service's pid cell now, verb 12 beside it (`route_input_event`, −1012) — the desktop segment's first route; the gate refuses the rest of 10..16 by name until their verbs land. **The stub**: `syscall.input_read()` (the package's tenth body, the lockfile refreshed — **the bundled registry rides dune's `_build` copy, so a stub change needs the compiler rebuilt before the resolve sees it**: the first resolve after the edit answered the stale checksum, the second the true one). **The proof is the chain's input pass**: parked on the merged stream (`keys?` on the wire), the run's hands answer it — **the monitor socket is run.sh's hand now** (`-monitor unix:…` and one HMP `sendkey q`), the device's key event arriving through the wired IRQ (`key 1 16 1` — EV_KEY, KEY_Q, pressed), then the serial's byte riding the same stream (`byte 75` — fed after the key, the bytes-first rule holding): one stream, two sources, one reader. The console deliveries (`0:97`…`4:101`), the echo, and the shell's every byte flow through the new owner byte-identically. The kill pids shifted one (the driver is the fifth green service) and the ledger is `frames 43 23` (the driver's arena and queue block held for its life; the input pass's stack, arena, and the eighth table block given back at its clean exit). Three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.4** — The desktop's gate verbs (M7–M9): the segment 10..16 (`present`, `output_info`, `input_read`, `win_new`, `win_close`, `win_focus`, `win_move`) under the stability contract — buffers as capability objects in an authorization table, present an atomic commit, the first verbs' ABI documented in `syscalls.md` as they land. Landed 2026-10-31 (the verbs the milestones' substance has earned — 10 and 11 here, 12 with T8.3; 13..16 land with the window buffers and the compositor's mechanism, T8.5 and T8.6, the task's own "as they land"): **the desktop segment's commit and enumeration are on the wire, and the authorization table has its first entry.** **Verb 10, `present(grant, x, y, w, h)`** — the shape the ABI freezes, the damage rect aboard from the first landing (the assessment's own client paragraph) — commits the buffer the grant names: the gate checks the arguments' sanity (a rect empty or negative-coordinate is reason 4) and the authorization, the display service judges the rect against the mode (reason 4, its reply), and the commit is **atomic** — the transfer to the host resource and the flush to the scanout both complete before the answer lands, so a frame is whole on the display or the machine ends loudly, the scanout showing the old frame until the flush's own completion. **The authorization table's first entry**: the screen carve's grant — the holder's pid, parked by the process service the moment it handed the carve out (T8.2's hand gained its gate-side half); a caller that is not the holder is reason 3, a grant id the table does not hold is reason 4 (the window grants are T8.5's — the segment's numbering frozen, the namespace's growth additions-only). **Verb 11, `output_info(index)`** — the protocol's second seam, the list not a constant: the index is the enumeration's shape, the answer packs the output's rect (width in bits 32..63, height in bits 0..31), an index no output answers is the service's reason 4 — one display is the first answer, not the only shape. **The routes** (−1010, −1011) post to the display service's own pid cell (the gate's routing grew its desktop rows; the shim's decode splits the segment — verb 12 to the input service, 10 and 11 to the display service), and the present's five arguments stage in the service's own arg cells (a present and a write can sit parked at once — T4.4's per-service rule). **The display service grew the gate's arms** beside its kernel-mailbox tuple arm — the catch-all's two-arm receive, the tuple and the word worlds each their own — and its flush is the factored `gpu_present` the boot smoke and the verb share. **The stubs**: `syscall.present` and `syscall.output_info` (the package's twelfth body; the lockfile refreshed — the `_build` registry lesson of T8.3 holding: the compiler rebuilt before the resolve saw the stubs). **The proof rides the chain's passes**: the screen pass asks the mode (`output 1024x768` — the device's own answer through verb 11), commits the frame it painted (`present ok` — the transfer and the flush completing before the line, the pixels on the display before the readback verify names the carve), and the input pass — no display grant — meets the table's edge (`present r3`, the permission refusal). The ledger and the pids are untouched by the verbs (cells, not blocks). Three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.5** — Window buffers (M9): `frames.take_run(n)` — contiguous runs of blocks — `space.build` mapping them incrementally into the owner's table, the gate checking every present against the authorization table. Landed 2026-10-31 (with verbs 13 and 14 — the buffer's lifecycle is one unit; 15 and 16 wait for the compositor's stack, T8.6): **a client's display memory is a grant, the buffer's whole lifecycle is on the wire.** **`frames.take_run(n)`**: the claimed bitmap is the free map (a zero bit is a block on the freelist), so the scan walks the region's indices for the first n consecutive zeros, claims them, and unlinks them in one pass over the freelist (a claimed bit marks a node gone); the answer is the run's base, kernel address, contiguous by construction; the give-back is the block give, one block at a time, the claimed-bit checks making each strict. **The mapping is the live table's own act**: `space.map_run(root, base, len)` maps the run at the identity of its physical addresses, RW with U, into a table a `satp` already names — the new entries whole words the hardware walk either misses or sees complete, and the `sfence` after them — **the raw family's address-translation fence** (`docs/raw-memory.md` + zh), the builtin this task added to the compiler (riscv64 alone, the family's admission rule; the spawn-time build owes no fence — it writes a table nothing walks yet). **The grant rides the request**: the shim stages the caller's space word at every ecall, and the gate's dispatch — inside the caller's own trap — copies it into the request's arguments; the staged cell alone would race (the parent's wait beside the child's win_new — the first boot's map landed in the parent's table, the child's paint was the store fault that named it). **The gate's window checks**: verb 13's size bound (four megapixels, reason 4), verb 14's owner (reason 3) and id (reason 4), and verb 10's window path — the row's owner and the damage rect within the buffer's extent — beside verb 13/14's staging of the space root. **The display service owns the lifecycle**: win_new takes the run, picks the row (the authorization table's eight rows: id, owner, base, blocks, w, h, ready, the damage rect), maps, and answers the buffer's frame number above the grant id (**the frame number, not the byte address — a base above 0x7fffffff would sign-extend the word, the stub reading the grant as a refusal: the second boot's mark caught it**); a window present records the ready flag and the damage rect (the compositor's tick, T8.6, is the reader); win_close gives the run back block by block and empties the row. **Two finds on the way, both the machine's own silence naming them**: the gate's `grant_row_of` returned the row's address — the kernel's alias, negative as every kernel address is — and the caller's `row < 0` not-found check read every matched row as a failure (the present's phantom refusal; the function returns the row's **index** now, the address the caller's to compute); and the display service's first receive wore the drivers' tuple pattern until the gate's bare words taught it the catch-all (T8.3's lesson, re-learned at the second service). **The proof is the chain's window pass**: `win 1` (the grant), `win ok` (the buffer painted and read back — the mapping is the proof), `win shown` (the commit recorded), `win closed` (the run home) — the lifecycle's four lines and the clean exit; the input pass's `close r4` pins the unknown-grant refusal. The ledger: `frames 50 29` — the window pass's stack, arena, and the ninth table block beside the run's four taken at win_new and given at its close. Three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke and the checker's new sfence case; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.6** — The compositor's mechanism (M9, per the decision point): the service's kernel-side shape — the fixed pages, the request slots, the supervisor's restart — if the decision keeps it in the kernel image. Landed 2026-10-31 (D1's kernel-image service, the fs.emo lineage; with verbs 15 and 16 — the stack's verbs — the desktop segment complete through 16): **the compositor is a kernel service whose state outlives its instances, whose stack's verbs are on the wire, and whose composition carries a window's frame into the carve.** **The fixed pages** (the link.ld section .emo_comp at 0x87008000, one page above the filesystem's): the generation the restart increments, the display's mode (the init's query to the display service — never a constant, the protocol's second seam), and the window stack (eight entries of grant, x, y — the position the blit places a window at, the compositor's policy). **The request slots**: the compositor's own argument cells (the grant, the position, the damage rect — the compositor's transactions and the display service's can sit parked at once), and the gate's routing: verb 15 `win_focus(grant)` and verb 16 `win_move(grant, x, y)` (the x even — the blit's word granularity — reason 4) route to the compositor's pid cell (−1015, −1016), the owner and the id the gate's checks; and **verb 10's window path reroutes** (−1017): the gate's window checks stand (the row's owner, the damage rect within the buffer's extent), and the composition request lands at the compositor. **The composition**: the stack's entry (created at the first present, position 0,0), the **blit** — the window's rows into the carve at the stack's position, word stores, the frame's scale priced at them (the assessment's blit rule) — and the display service's flush (the fullscreen transfer+flush through the display service's own mailbox protocol), the requests that arrive while the flush is in flight stashed and served after (the fs's stash discipline, four deep), the row's ready flag and damage rect recorded, and the answer after the flush: **the frame lands whole** (the protocol's sixth seam). **The blit's proof**: the window pass prints its buffer's sum and the compositor prints the carried sum — the two lines' numbers match (`win sum 2803875840` / `comp 0 0 2803875840`), and the move's recomposition names the new position (`comp 16 32 2803875840`) — one sum, two views, one RAM. **The supervisor's restart**: the fs supervisor's shape — the shim's death hook posts every death to the compositor's supervisor too, whose own instance's death is the restart (the pages' generation one higher — `comp gen 2` on the wire) and any other death is the dead owner's windows reclaimed (the runs back to the allocator, the rows to the table — T8.5's stated bound's payoff). **Found on the way, fixed on the way, the machine's own silence naming them**: the shim's death routine carried the dead pid in a0 across its first post's call — the callee owning a0 — so the second post's notice word carried the clobbered register and the compositor supervisor's instance check silently failed (the restart skipped, the deadlock the scan named); the routine keeps the pid on its own frame now. And the compositor's init receive bound the mode reply straight into a typed callee — the tagged binding reaching op_of as a pointer, the mode words garbage (T7.2's lesson, re-learned at the third service: the stores into typed locals are the conversion). And the display service's tuple arm carried the same lesson (the catch-all's debug line printing a raw gate word crashed emo_to_string on an unhandled kind — the debug lines stripped, the conversion stores in place). **The pins**: `comp gen 1` and `comp gen 2` (the restart), `comp 0 0 2803875840` and `comp 16 32 2803875840` (the compositions, the move's), the window lifecycle's lines (T8.5's, beside them); the ledger `frames 53 30` (the compositor supervisor's and the compositor's two instances' arenas — the first given at its stop); three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-10-31.
- [x] **T8.7** — The compiler track beside the ladder: the wide-literal codegen fix (CHECK.md 155, the font blocker), the N-block arena, the frame-scoped autorelease pool on riscv64 — Emo-tree tasks serving the desktop, tracked here. First piece landed 2026-11-01: **the wide-literal codegen fix, exactly the fix CHECK.md 155 predicted plus the sites it did not name** — the frame's prologue and epilogue (`addi sp,sp,∓size`: the banner's 2144-byte frame was the first failure), the literal's spill stores, and the container's fill stores all carry the 12-bit immediate's bound; the emitter grew `sp_frame_adjust` and `sp_store` (the big offsets through t6, the emitted code's scratch) and the wide literal's fill walks the spilled elements into the block through two pointers (the `seqfill` loop, O(1) text for any n), every literal that fits keeping today's unrolled stores byte for byte. The tail-call sites' unwind rides the same adjust. **The find on the way**: the prologues write the module buffer (`gput`) and the bodies the frame's own (`put`) — the const thunk's adjust landed at the function's end until the helper took the buffer choice, and the first wide image jumped through a zero return address. The probe golden `examples/wide_literal` (a 600-element `Array[Int64]` summed and indexed at both ends, beside a 253-element literal on the unrolled path) is in the riscv64 QEMU examples list, interpreter-identical; the EmoOS golden rides the same compiler, its fault reports' epcs shifted with the code shape, two runs byte-identical; `dune runtest` green; `@fmt` green. Decision record: CHECK.md, 2026-11-01 (the entry is the fix). **The N-block arena and the pool remain** — the chain shape the first attempt built (blocks threaded through their first words, the slot's head word as the chain's existence marker, the allocator walking at exhaustion and the reap walking home) reached a real architectural finding before it came back out: under EmoOS the gate children's arenas cross two slot records — the kernel's, where the spawn dresses the child, and the user image's, whose slot 0 is the cell pair the shim hands through every U-mode boundary — and the chain's extra blocks want the build to map them and the run's length shared between the kernel's hook and the runtime, which is the kernel-side decision point the design owes, not a runtime-side chain. The attempt is recorded in CHECK.md, 2026-11-01; the pool's port is scoped there beside it. Second piece landed 2026-11-01 — **the frame-scoped autorelease pool, the c model's reclamation shape crossed whole to the metal**: the refcounts in the header word's height, the per-arena freelist whose head travels with the arena, the frame pool areas zeroed in the prologue, every birth pooled and every statement boundary drained, the reads claimed, the escapes retained through write barriers, the bindings released at scope exit, every method answering a claimed word, self-tail recursion as a rebind loop; the value kinds (Tuple, Array) shared by value and never walked (their identity words' claims the documented leak); the kernel's raw words (`op << 32 | pid`) seen through by a RAM-address test in retain and release. All sixteen riscv64 goldens byte-identical, the EmoOS chain three rounds byte-identical on both transports (`frames 53 30`), `dune runtest` 336 of 336, `@fmt` green; the nine finds on the way and the decision record are CHECK.md, 2026-11-01. **Two of the three pieces are landed; the third — the N-block arena — came back as a kernel-side decision point** (the contiguous run at the spawn, `frames.take_run`'s machinery, the run's length the kernel's to decide), recorded above and in CHECK.md. **The decision, made 2026-11-01: the kernel-side run lands as its own task, T8.9 below** — the piece leaves this box with its conclusion named; T8.9 landed the same day, and the box closes with it: three pieces, three landings.
- [x] **T8.8** — The display leg (M7): `run.sh` grows the golden's eyes and hands — QEMU monitor `screendump` PPM checksums, `sendkey`/`mouse_move` injection, `-display none` for the asserted leg, `-display cocoa` for the hand-driven ride. Landed 2026-11-01: **the golden's assertions reach the screen itself — the monitor's screendump takes the display's PPM and all 786,432 pixels read back against the composition history's union — and the ride's machine has a face: its screen is a window.** **The eyes are a whole-screen model, not spot checks**: once the compositor's moved copy has landed (`comp 16 32` on the wire), the HMP `screendump` writes the display's PPM — the 16-byte `P6 1024 768 255` header plus 1024×768×3 bytes, the dump itself naming the mode the device answered — and a python check walks every pixel against the boot's writers in their order: the flush smoke's gradient beneath (blue 64, red and green the row's masked multiples), the screen carve's proof pattern over it — the T8.2 pass's words, written after the smoke (the golden's own line order is the history), one per 64 KiB at (0, 16·i), the display's first 3 MiB making i = 8..47 visible (i ≥ 48 sits past the resource's extent, a row past the scanout's last) — and the window's two copies over both (the first at (0,0), its rows surviving wherever the move's blit does not reach — the blit never erases — the second at (16,32), written last, holding the overlap; the blue lane is the row, 0x57494E00 + row). A wrong pixel anywhere is the loud end, the message naming the coordinate, the got, and the model's word. **Three finds on the way, all the model's first run naming them**: ① the PPM's red channel read 0x49 where the pattern word starts 0x57 — the word's bytes meet the format's BGRX and the PPM's RGB in opposite orders, the 0x57 the pad byte the PPM never shows; ② the first check's failure at (0,128) was the union missing a writer — the pattern words stand on the display because every window present's flush is whole-screen (the display service's op 0 transfers (0,0,gw,gh)); a damage-rect-only flush would have left the smoke's gradient the last word over them — the pixels prove the flush's shape; ③ each pattern word's second pixel is black — the pass's 64-bit store carries its 32-bit pattern in the low word alone, the zero high half a real pixel: the one writer on the machine whose 8-byte pair is not `c | (c << 32)`. **The hands grow only where a consumer stands**: `sendkey` already rode the golden (T8.3); `mouse_move` waits for its plane — the pointer has no sprite and no cursor queue serviced (T8.1's deferral, M8's), an injection nothing reads would be a hand waving at nobody. **The legs are named where they belong**: the asserted leg's QEMU line says `-display none` outright — the screen has no window, its truth is the screendump; the ride's (start.sh) says `-display cocoa -serial mon:stdio` — the machine's screen is a cocoa window, the same baseline the golden asserts, the serial console still the terminal on the mux `-nographic` used to keep (Ctrl-A C the monitor, Ctrl-A X the exit). **The keyboard rides because the boot demands it**: the input service's slot scan ends loudly without a DeviceID 18 (`input: no input device on the virtio buses`) — start.sh's ride had carried no input device since the machine grew one, T8.3's own leg had broken the ride's boot, and the display leg's start.sh pass repairs it (the gpu and keyboard devices aboard). **The failure discipline is await's from birth**: a dead pixel check kills the machine before exiting — the survivor's fifo, log, and disk poison the next run (T7.5's lesson); the screendump is a gitignored artifact beside the block image. Pins: the model's zero mismatches across the whole screen; the header and size pinned; three consecutive rounds byte-identical under both timer transports; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-11-01.
- [x] **T8.9** — The N-block arena, the kernel side (T8.7's third piece, the decision point's answer landed as its own task per the 2026-11-01 decision): the spawn answering a child's arena a contiguous run — `frames.take_run`'s own machinery (T8.5) at the spawn's take hook, one take instead of N — the run's length the kernel's decision to make, the build mapping the run whole before the child's first fetch, and the length known to both sides of the boundary (the kernel's spawn hook and the runtime's allocator and reap; the user image's slot 0 is the cell pair `0x87fff008`/`0x87fff010` the shim hands through every U-mode boundary — whatever carries the count crosses where both slot records see it). The first attempt's chain shape and its two finds (the `.bss` stride sized by the slot record, the chain-existence marker's load-bearing edge) are CHECK.md, 2026-11-01 — the record this task builds on, not the shape it builds. Landed 2026-11-01: **a child's arena is a contiguous run the kernel hands at the spawn, its length the kernel's parked word, and the run is one range to the allocator, the build, and the death.** **The hook pair**: `emo_arena_take_hook` beside the block take — the kernel stub parks `frames.take_run`'s entry — and `emo_arena_run_len` beside it, the stub's own `li`; both words the kernel's decision, zero in every image whose stub leaves them (the plain program and the user image keep the pool and the carve, their one-block arenas the walk's first and only iteration). **The spawn** (`emo_spawn` and `emo_user_spawn` alike): one take of the parked length, the cursor at the run's base, the end at base + length · block, the freelist head word zeroed at the run's top, and **the base in a word of its own — slot offset 880, the slot table's first growth since T3.3** (880 bytes were every word named; the stride is 888 now, the `.bss` sized with it — the first attempt's `.bss` find, met the honest way). **The build** maps the run whole from the base word to the end word — the length never its guess, the cursor no longer the base it reads. **The reap** walks home block by block from the base to the end through the give hook (the give's strictness per block), the pool image pushing each block the same way; the hook address reloaded after every give — the callee owns its t-registers. **The length channel, resolved**: the first attempt's "length known to both sides" is the slot record's own two words — the base the spawn writes and the end the shim already hands — no new cell, no arena-top word: the kernel's build reads what the runtime's allocator and reap read. **The field find — the region is 71 blocks**: the first constant, four (256 KiB), carried the boot through every service and pass and was refused at the window pass's `win_new` (reason 5, the resource refusal — the pass's `?` grew into the reason's own line, `win r5`, the neighbors' `present r3`/`close r4` pattern, kept), and a probe named it — `s17/114/71`: 17 free, 114 taken over the run, **71 blocks in the whole region** — the kernel profile's 96 MiB heap (the T2.1 headroom, "the headroom stays") leaves the allocator 4.4 MiB between the image's end and the carve, and four-block arenas beside every resident's stack, table, and buffer run overrun it. **The landed constant is two** (128 KiB) — the mechanism carries any length unchanged; four is the number the region asks for, and the heap's budget is the lever, the kernel-side decision CHECK.md leaves to the user. The process service's spare test rides the constant (`1 + arena_run`): a spawn the allocator cannot back is the refusal the caller sees, never the runtime's loud end. **The pins**: the ledger `frames 77 45` (was 53 30 — every child's arena a run of two, every death two gives), every other line of the chain unchanged beside it (`comp 16 32 2803875840` landing, the window lifecycle whole, the screendump's model at zero mismatches); five consecutive rounds green under both timer transports, the PPM byte-identical across the last three; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-11-01.
- [x] **T8.10** — The compiler track's fourth piece, met at the desktop's first frame (emo-desktop A7.2): `Float64.to_int64` lowered on riscv64. Landed 2026-11-02: **the truncation toward zero every hosted target answers, `fcvt.l.d … rtz` on the raw double** — fa0 in a native frame, the boxed cell's bits otherwise — where the static table knew `Byte.to_int64` alone and the dynamic dispatch knows `to_string` and `length`, so the fb core's box model, reading its pixel counts off a style's `Float64` fields, met an `emo_fail` at its first `padding().to_int64()`. Pinned in `examples/floats` (the riscv64 QEMU golden, three conversions: a fraction, a negative, an integral value), interpreter-identical. The same landing moved the user image onto the desktop's packages — `hello/package.emo` requires EmoUI's core, the fb core and the first frame beside the stub, `start.sh` stages the four into the registry the build resolves from (`EMO_REGISTRY` names the one registry; the stub rides along), the `dune` smoke stages the same files, `hello/ui.emo` is `console_ui.emo` (the module path `ui` the dependency's) — and the screen pass paints the first frame through the core before its proof pattern, its digest on the wire (`frame 1234944000`), `run.sh`'s first screendump folding to the same number and its second's model built on the first. The finds the metal gave back — a method body's boxed `Int64`s against the arena, the user runtime's `emo_fail` silent from U-mode, the def-value gap the Elm loop waits on — are CHECK.md, 2026-11-02; the desktop-side record is emo-desktop's tracker, A7.2. Pins: `run.sh` three rounds byte-identical under both transports, `frames 77 45` unchanged; `dune runtest` 336 and the smoke green; `@fmt` green.
- [x] **T8.11** — The pointer plane (M8, the kernel side of emo-desktop A8.2): the second virtio-input device — the tablet, absolute axes — as a driver of its own, its events into the merged stream, and the compositor's cursor plane: the desktop's sprite composited in software over the carve, moved by the pointer's reports, presented by the rectangle it touched. Landed 2026-11-02: **the pointer is on the display and in the stream, and the plane that moves it is the compositor's.** **Why software, why a second process**: the display's screendump is the golden's eye and a device cursor never reaches a screendump, so the pointer the golden can see is the one the carve holds — the compositor composites it (the save-under its own half of the sprite memory), hides it around every window blit, and presents the one rectangle the old and new places lie in (the display service's mailbox grew op 2, a rect flush, the rect in the tuple's third word); and the input service drains its keyboard only while a read is parked on it, so a pointer that must move whether or not anyone reads is a device-waiter of its own — the pointer driver parks on the device world and on every wake walks its ring to the end, each event into the pointer ring (the UART's shape: the ring the merge reads, 32 deep, a full ring the drop) and each absolute X or Y into the position cells, a report's separator stepping the generation and posting one notice to the compositor (one at a time, the flag the coalescing). **The two devices are told apart by their config**: ABS_INFO's size byte — the keyboard answers none, the tablet its range, and the range is what the compositor scales the position by, never a constant (the display's mode by the axes' maxima). **The kernel's surface grew two words** (the raw family's admission rule, riscv64 alone): `gate_post(pid, word)` — the shim's own post for a gate route, from a kernel process, one service telling another by the cell that names it (the first notice rode `gate_reply`, which refuses a target not parked in the gate, and the driver died of it: `a service replied with no gate caller waiting`) — and `device_wake()` — the ISR's wake from process context, for a driver whose ring another device-waiter reads (a send does not wake a 4, and the ISR that woke the driver is gone). **The runtime's wake is a broadcast now**: every state-4 slot re-joins the run queue — two device-waiters on one wake, the one the event was not for re-parking at no cost; the first-only wake would have starved the second. **Found on the way, fixed**: the shim's input branch completed the PLIC claim with `a0` after the wake call had clobbered it — the first input interrupt was the last a device could raise, harmless for one sendkey, fatal for a moving pointer; the claim id rides the frame now, and the IRQ cell became a mask, one bit per wired line. **The sprite is the desktop's** (`fb/pointer.emo`, a Wayland client's cursor is the client's): the screen pass writes it into the carve's last 64 KiB past the proof pattern's line — the header after the pixels, so a torn read is no sprite — the contract in `docs/desktop-abi.md`. **The hand is QMP's**: the monitor's `mouse_move` queues relative motion, which an absolute device has no handler for and QEMU drops; `input-send-event`'s absolute report, over a second socket, is the hand that names a position (`16384, 16384` — the display's center on the device's 0..32767 axes). **The pins**: `pointer ready`; the pass's `move 0 16384` and `move 1 16384` after `byte 75` — three sources, one stream; the compositor's one `pointer 512 384` between the byte and the window pass (its order against the pass's lines is the scheduler's, so each is placed on its own); the second screendump's model grown by the sprite, read off `pointer.emo`'s rows, zero mismatches over the whole screen with the window copies composited around it; the four offenders' pids one higher (`user fault 18` … `21`, the driver ahead of every pass) and the ledger `frames 80 45` (the driver's two-block arena run and its queue block); `run.sh` green under both timer transports, the `dune` smoke pointed at the sprite's file beside the frame's; `@fmt` green. Decision record: CHECK.md, 2026-11-02.
- [x] **T8.12** — The compiler track's fifth piece, met at the desktop's Elm loop (emo-desktop A8.3): program-wide def values lowered on riscv64. Landed 2026-11-03: **a def named without its call is a capture-less closure record over the def** — born and reclaimed like a block literal's, its code the def itself when the signature is all tagged words and an adapter thunk otherwise, which unboxes the caller's words into the typed banks in ascending order, boxes a raw answer back and answers the false immediate for a Void def — so `ui.run(view, update, model, backend)` lowers for the metal and the screen pass runs EmoUI's loop unchanged, the counter's defs as values. Pinned in `examples/def_values` (the riscv64 QEMU golden, interpreter-identical: a typed def through a `Block`, the two banks shuffled, a String def as its own code, a Void def, a dynamic def handed another, the loop's shape with the defs in Boxes, six hundred records through the freelist, a const holding the loop read from a def). **Four emitter finds on the way, all fixed** (CHECK.md, 2026-11-03): a tail call through a block reloaded only its owning arguments after the drain, so a raw Int64 reached the callee as the drain's pool address; a static Box's `read` and `replace` claimed at their own site and again in the method wrapper keyed on the payload's type — a `Block` payload the loud overflow, an instance or interface payload one release too many; a const thunk's `return` tail-called past its memo store, a module-level const built by a constructor a fresh instance per read from a def; and a field store or a Box `replace` of an identity value kept the old word in t1 across the retain and the new word in t2 across the release — both the runtime's to spend — so the field held `3`, every object a field holds on the metal reached through it for the first time by the loop (the kernel's fields hold numbers and strings, whose retain returns before it touches t1). The kernel changes nothing: the screen pass's loop reads the merged stream through verb 12 and presents through verb 10, both as they were. Pins: `run.sh` three rounds byte-identical under both transports, `frames 80 45` unchanged; the riscv64 goldens 18 of 18; `dune runtest` and `@fmt` green.
- [x] **T8.13** — The compositor's stack, the roles and the walk (M9's kernel side, emo-desktop A9.1): verb 17 `win_role(grant, role)` — the surface a buffer becomes on the stack, the protocol's third seam — verb 18 `input_info(index)`, the input side of the second seam, and the composition itself grown from a blit to the walk. Landed 2026-11-03: **the buffer that declares a role is a surface, the stack acts on surfaces alone, and the composition is the whole stack, bottom to top, over a carve cleared to the compositor's own background.** **The role** (`win_role(grant, role)`, routed to the compositor on mailbox op 19 — the route numbers are the mailbox's, not the verb's: op 17 is the window present's composition and op 18 the pointer's notice, T8.11, so verb 17's request rides −1019 and verb 18's −1018 posts to the input service, whose mailbox holds 2, 12 and 18): the gate bounds the role to the vocabulary (0 toplevel, 1 popup, 2 subsurface, 3 panel — past it reason 4) and checks the owner and the id; the compositor makes the stack's entry there and nowhere else (grant, x, y at the origin, the role — entries 32 bytes now), refuses a second declaration (a surface's role does not change) and refuses 1..3 **by their number** — the protocol carries no text (the seventh seam), and the caller, who chose the role, is the one to name it (`role popup r4`, `role subsurface r4`, `role panel r4` on the wire, the machine's window pass asking for each knowing the answer); a full stack is reason 5, the resource refusal a client's ask earns, not the machine's end the old `halt` was. Every stack verb — focus, move, the present's composition — answers reason 4 for a grant that declared no role: `present r4` is the surface's absence on the wire, the gate's own checks having passed. **The walk**: the composition clears the whole carve to the compositor's own background (`0x303038`, the desktop's slate, `run.sh`'s model naming the bytes), then blits every surface whose row is ready, in the stack's order, at its position — the last entry over the rest, a moved window's old place the background again — the sprite hidden around the walk and shown after, the fullscreen flush, the answer after it (the sixth seam), the comp line `comp <x> <y> <sum>` carrying the presenting surface's position and the words the walk carried. The stack is pruned before the walk: an entry whose grant the table no longer holds — the buffer closed, or its owner dead and its rows reclaimed — leaves, so the composition never reads a row that is nobody's and the death notice's reclaim (T8.6's) drops the dead owner's surfaces in the same pass. **The focus raises**: `win_focus` records the focused grant and moves its entry to the stack's top — the next composition paints it over the rest, which is how the desktop's shell puts a clicked window forward. **Verb 18, `input_info(index)`**: the input service answers the index-th pointer's axes — the maxima its driver read off the device's config, packed as the display's mode is — the range a client scales the stream's absolute reports to the display by, as the compositor scales its cursor; the gate stages the index in its own argument cell, the service judges it, an index past the one pointer is reason 4. **Found on the way, fixed on the way**: the display service's rect transfer posted offset 0 — the fullscreen transfers it had only ever served were correct by coincidence, and the cursor plane's rect flushes (op 2) copied the carve's top-left bytes into the host canvas at the sprite's rectangle; the uniform backgrounds every earlier golden composited over hid it until the windowed desktop's first drag, whose screendump's extra window named it — `offset = (y * width + x) * 4` now. The compositor's page moved with the entries (the stash past the cursor plane's cells); the window pass of the proof chain grew the role refusals, the role-less present and the declaration, its `win` lifecycle whole beside them. **The pins**: the machine's wire — `role popup r4`, `role subsurface r4`, `role panel r4`, `present r4`, `desk range 32767 32767`, the desk pass's two windows' compositions and their drag to (96, 160) and home to (576, 384); `run.sh` green under both timer transports, three consecutive rounds byte-identical on both, the ledger `frames 90 54`; `dune runtest` green with the smoke; `@fmt` green. The desktop-side record — the shell pass, its windows, its drag and focus, the hosted twin, the const region the compiler grew for the shared-memo find — is emo-desktop's tracker, A9.1; the compiler finds are CHECK.md, 2026-11-03.
- [x] **T8.14** — The death-side reclaim (M9's kernel side, emo-desktop A9.2): the dead owner's windows go home when the owner dies without closing — T8.5's stated bound's payoff, landed inside the service. Landed 2026-11-03: **the trap shim's three death routes — the fault kill, the heap kill, the exit — write the dead pid into the comp page's dead-owner cell before the reap, inside the death's own masked region, and the compositor reads and clears the cell at its next composition.** The cell is the comp page's own (+448, past the stash's cells); a zero means nobody died since the last look, the write is one store the dying pass's route can always afford, and the read sits at the op-17 walk's head — the one place the service's whole state (the grant table's rows, the stack's entries) is quiescent — so the reclaim never races a flush or a walk. **The reclaim** is the walk's own half of it: `comp_reclaim(pid)` gives every run of every row the dead pid owns back to the allocator block by block, empties the rows, and the prune the walk runs anyway takes the surfaces off the stack — an entry whose grant the table no longer holds leaves; the wire names the work when there was any (`comp reclaim <pid>`, silent when the dead owner held nothing — the composition must not drown in per-death lines). **The supervisor's notices drop**: the shim's death hook (T7.2's) still posts every death to the compositor's supervisor — its own instance's is the restart — and a user pass's notice falls out of its receive; T8.6's "any other death is the reclaim" was the supervisor's half of the debt, and the cell is where it landed instead: inside the service, where the stack's walk and the reclaim cannot interleave. **Found on the way, fixed on the way**: the compositor's flush wait (`comp_await_flush`, T8.6's stash discipline) tested the Unknown receive binding against the reply **before** the op_of dispatch — and the pointer's notice, a raw `op << 32` word wearing the Int64 tag in its low five bits, queuing while a flush was in flight, reached `emo_eq_deep` as if it were an Int64 cell and the load of its payload faulted (the desk era's first composition died between the frame's digest and the comp line, the trace's `tval` naming the notice word itself). The dispatch goes first now: raw gate words (`op_of >= 0`) stash and wait their turn, the reply test stays on the kernel-cell branch (`op_of < 0` — the kernel's sends are cells, the arithmetic shift of their pointers negative) where every word walked into is a real cell. The lesson is the machines': a raw word posted beside Emo's own sends must never meet an `==` on an Unknown binding — op_of is the only question a raw word answers safely. The proof chain grew the clients (the desktop-side record is emo-desktop's tracker, A9.2): the parent's spawns gated by its `read()` yields, the first client dying by the fault route with `client up <grant>` its last line, the reborn one closing clean and `client back` through the parent's wait. **The pins**: the machine's wire — `comp 96 320 2102906880` (the client's frame alone, the T8.5 window's entry pruned), `client up 2`, `user fault 26 cause 15`, `addr 0x20000000`, `comp reclaim 26`, `comp 512 320 4174893056` (the reborn frame alone — a stuck surface would double the carried sum), `client up 3`, `client back`; the client screendump's model (the reborn window's rows where it stands, the dead client's old rect the background, the sprite out of both rects); the ledger `frames 104 66` (the clients' two: each spawn's arena, stack and table, each win_new's four-block run — the dead one's every block home through the fault's reap and the reclaim, the reborn one's through its exit and its close); `run.sh` green under both timer transports, three consecutive rounds byte-identical on both; `dune runtest` green with the smoke; `@fmt` green. Decision record: CHECK.md, 2026-11-03.
- [x] **T8.15** — The growth contract's five increments (M9's kernel side, emo-desktop A9.3): the roles' substance through verb 19 `win_parent`, the negotiation's fields through verbs 20 `win_format` and 21 `win_scale`, the frame callback through verb 22 `win_frame`, the protocol's version through verb 23 `desktop_version` — each an addition under a new number, never a rewrite. Landed 2026-11-03: **the surfaces' other roles walk, the buffer's format and scale are words on its row, the compositor's answer is the machine's tick, and the protocol states its own version at the front door.** **The binding** (`win_parent(grant, parent)`, routed to the compositor on mailbox op 20 — route −1020): the gate checks the caller owns both grants and that they are two; the compositor's stack knows the roles — a popup's or a subsurface's entry takes the parent word (entries 40 bytes now), a toplevel's or a panel's refuses it, the parent must be a live toplevel, and a second binding re-points the first (a surface's role does not change; its parent is not its role). The walk paints every free-standing surface in the stack's order with its children immediately above it at their offsets, then the panels over everything — the shell's chrome the one layer no window covers — and the blit is clipped to the mode (a parent-relative surface rides its parent's moves; the rows past an edge are nobody's to store). The prune cascades: an entry whose parent's entry is gone leaves with it, the passes repeating until the stack is still — the binding's one-level rule (a parent is a toplevel, never another popup) making one round of cascades the whole depth. The move's bounds and the composition line speak the absolute position. **The fields** (`win_format(grant, format)`, verb 20, and `win_scale(grant, scale)`, verb 21): the gate answers itself — the negotiation's shape is the protocol's front door's to carry, no service between — checking the caller owns the grant and the value is one the compositor carries (XRGB8888 = 0; scale 1), recording the word on the row (+96, +104 — the row grew 96 to 112 bytes, the fresh row's fields zeroed at `win_new`), refusing the rest by their number. **The callback** (`win_frame()`, verb 22, mailbox op 21 — route −1021): no arguments, no grant — the callback rides the display's rhythm, not one surface's; the caller parks, the compositor's ring (four deep, a fifth the resource refusal) holds the pid, and the composition's completion answers every parker after the presenting caller's own reply — virtio-gpu has no vblank; the composition is the machine's frame pulse, and this is the animation story's client side. **The version** (`desktop_version()`, verb 23): the gate answers 1. **Found on the way, fixed on the way — the console's one write stage buffer, named by two writers**: the frame callback's beat parked two console writers at once for the first time in the machine's life (the client's line and the woken pass's), and the single stage buffer printed the last stager's bytes for both — `client up 2` never reached the wire wearing its own name. The console grew the fs's request-slot shape (T7.2's): four slots on the console's own page (`.emo_console`, link.ld's new section at 0x87009000 — the fs's slot routes' `op + 16 × slot` seats would collide with the compositor's mailbox ops 15 to 21, so the route stays −1001 whole and the slot's index sits in a per-pid cell the gate writes and the service reads and clears; a process parks per ecall, one cell per pid is the whole of the race), a fifth concurrent writer the resource refusal. **And the dead-owner cell held one death**: the parked pass's exit landed between the client's fault and the next composition, its death overwriting the client's in the one seat — client1's windows stuck in the stack, the reborn frame's carried sum the doubled arithmetic (`1982832640 = (client + client) mod 2³²`). The dead owners sit in per-pid cells now (256, the comp page's own, the shim's write bounds-checked): one write per pid ever — a slot is never reused — so the service's clear cannot race it; a death past the array is the reclaim that never runs, the documented bound. The route's three writes (fault, heap, exit) grew the bounds check, and the first seat's old address (+448, the stash's second slot — a second stashed word would have walked over a dead pid) moved out with it. **The pins**: the machine's wire — `role toplevel r4` (the second declaration, the by-number refusal surviving the roles' substance), `format 0 ok`, `format 1 r4`, `scale 1 ok`, `scale 2 r4`, `protocol 1`, the popup's composition at the parent's absolute place (`comp 48 32 2619455488`) riding the parent's move to (64, 64) on the display, `popup up`, `sub up`, `parent panel r4`, `panel up`, `parent gone r4`, `cb ok` inside the client era (its order against the dying client's lines the scheduler's — a positioned check, the pointer line's precedent); the moved window's composition read against the model of all five surfaces; the ledger `frames 108 70` (the roles' three buffers: one, one and two blocks — taken at their `win_new`s, home at their closes); `run.sh` green under both timer transports, three consecutive rounds byte-identical on both; `dune runtest` green with the smoke; `@fmt` green. The desktop-side record — the pass's beats, the model's arithmetic, the parking pass whose exit the machine keeps — is emo-desktop's tracker, A9.3; **with this M9 is complete on both sides of the gate**. Decision record: CHECK.md, 2026-11-03.Decision record: CHECK.md, 2026-11-03.

- [x] **T8.16** — The disk ELFs' kernel side (M11's kernel half, emo-desktop
  A11.1): the corpus apps become disk ELFs — loaded by the filesystem,
  per-image segment tables, per-process gate checks — and the boot image
  execs them by name. Landed 2026-11-04: **the machine installs its own
  apps onto the volume the first boot formats, and every exec after loads
  the image off the disk.** **The install**: the three apps' images ride
  the kernel beside the boot image (`user.S`'s three more `.incbin`s,
  their bounds parked at the handoff page's free tail by the boot stub),
  and the root, through the first filesystem instance, probes each name
  (op 7, cap 0 — the size off the name table, no bytes copied) and
  writes the blob when the probe says the file is missing
  (`installed <name> <size>` on the wire); the boots after find the
  volume (`kept <name> <size>`, the size the name table holds) and
  rewrite nothing. **The verb** (`exec(name, name_len)`, verb 24, the
  process segment's fifth op, route −1005 — the shim's process routing
  already carried the op): the gate judges the name like the
  filesystem's (inside one writable segment of the caller's own — the
  per-process check), copies it into the exec page's cells inside the
  trap, holds the busy cell from the staging to the service's pickup
  (a second request the resource refusal), and routes; the service
  copies the name out, clears the busy, and runs the transaction: the
  size probe, a scratch run from the allocator, the read (op 10 — the
  kernel client's read whose reply is a tuple, the sign the raw-word
  mailbox cannot confuse), the parse (the boot loader's checks — the
  magic, the class, the machine, the program-header table's shape, the
  window bounds), the image's own run, the segments copied at their
  link-address offsets, the record (the handoff table's own shape: the
  count at the head, eight 24-byte rows, the entry, the run's physical
  base and length), the pending cell, the stack, the spawn at the
  image's own entry. `image <bytes> <blocks>` names the load on the
  wire; the parent's `app <name> <code>` closes the era, the golden's
  own line. **Per-image segment tables**: the build hook reads the
  pending record and maps the image's rows at the run's offsets
  (`va → run_base + (va − floor)`), the per-pid image cell written at
  the spawn — one write per pid ever, the dead-owners' discipline —
  and the gate's pointer checks read the caller's record by the same
  cells (a zero cell names the boot image's global table, every pass's
  before A11.1 and the boot image's forever). **The translation half**:
  every kernel touch of caller memory — the gate's copy-in, the fs's
  landing of reads and lists, the bulk DMAs — walks the caller's own
  table (the space word the shim stages per ecall; the software walk
  over the kernel's alias of the table frames), a disk ELF's addresses
  being its own table's, the low window reaching only the boot image's
  identity. The bulk runs cross as one message per file's chunk (the
  fs sends one, the driver splits into the device's own `size_max`
  chunks — the per-sector message storm the install named being the
  leak that drained the service's arena a hundred bytes a sector), the
  DMA addresses the kernel's own alias, the driver translates.
  **The exec'd image's world**: its runtime's init reads the delta
  word (the run's base less the image's first page, parked on the
  cells page) and takes its arena from the values the build parked
  beside it (the slot's own run, physical — the identities its table
  maps), skipping the heap dress; its stub adds the delta to every
  arena pointer it parks, the boot pair parking only for the boot
  image; the shared cells serve its crossings by the owner cell and
  the death (the runtime's new image-give hook, the reap's first
  call) walks the image's run home block by block, restores the boot
  image's own cells (the pair, the program cell, the console hook —
  every shared cell the child's stub re-parked), and clears the
  record behind it. **The spend**: the kernel heap is 64 MiB (from
  96 — CHECK.md 2026-11-01's reserved lever), the region ~500 blocks,
  an exec's image run (the app images' ~12.7 MB span, 196 blocks)
  beside every resident; the arena run is 4 (256 KiB); the disk is
  4 MiB (8192 sectors, the free map width the capacity's own, 32
  words); the claimed bitmap grew to 32 words (2048 blocks — at eight
  words the wider region's scan overran the bitmap into the frame
  words and the freelist followed garbage); `blk 8192 ready` names the
  capacity. **Found on the way, fixed on the way**: the fs's
  per-sector tuples (above); the claimed bitmap's width (above); the
  fault report briefly carried a debug println (a trap-context
  allocation charging the dead pass's arena — the report's prints are
  the byte path's alone) removed before the pins; the arena
  run's both words saved at a crossing (an exec'd image's end is its
  heap's, the resume writing the run's back would starve it at the
  first allocation); the DMA addresses one convention (the driver
  translates; the fs hands the kernel alias). **The pins**: the
  machine's wire — `installed counter.elf <n>` (and its siblings) on
  the formatting boot, `kept <name> <n>` on the next, `image <bytes>
  <blocks>` per exec era, `app counter 0` / `app files 0` /
  `app editor 0` (the golden's closing lines), the three apps'
  sessions byte-identical to the corpus's frames (`apps/golden/`), the
  shell's list naming the three images beside the boot files, the
  ledger `frames 795 734` (the three execs' runs home at their
  deaths, the scratch runs transient, the install block home);
  `run.sh` green under both timer transports, three consecutive
  rounds byte-identical on both; `dune runtest` green (340 — the
  kernel heap's pin moved to the spent budget); `@fmt` green;
  `fb/check.sh` 134 ok (the winbuf package and the three programs'
  riscv64 lowerings pinned). The desktop-side record — the apps as
  packages, the sessions' bytes, the parent's exec flow — is
  emo-desktop's tracker, A11.1; **A11.2's two-image desktop is the
  next acceptance**. Decision record: CHECK.md, 2026-11-04.
- [x] **T8.17** — The multi-image desktop's kernel side (M11's kernel
  half, emo-desktop A11.2): two exec'd images resident at once, the
  focus routing, and the input stream served to the focused reader
  alone. Landed 2026-11-04: **the handoff goes private, the death
  goes per-pid, and the stream learns an owner.** **The private
  handoff page**: a 4 KiB frame per exec'd image (the transaction's
  own take, the record's word at +224), the build mapping it at the
  cells page's vaddr in the child's table — the classic cells page
  stays the boot image's, its stub's parks never stolen, and two
  images hand their arenas side by side, each through its own page
  (the delta word, the arena values, the program cell, the console
  hook — every cell the stub parks, on the image's own frame; the
  A11.1 shared-cell owner and the exec's aside/restores retired).
  **The trap shim's arena hand per-pid**: the save and the resume
  read the leaver's (or passer's) record by its pid through the exec
  page's high-half alias and serve the image's own pair on its frame
  — a zero record the classic cells, the boot-in path patient of the
  first mid-.bss-clear ticks (the zero guard its A11.1 shape lacked);
  `exec.entry_for` names each spawn's entry off its own image; the
  exec page's layout grew the records to 232 bytes (the private-page
  word) and moved the pending cell and the display's svc_screen cells
  with it; `image_home` walks the run home and drops the private
  frame (the frame allocator's no-return bound — the documented 4 KiB
  against the image's 196). **The focus routing**: the input
  service's hold cells (four seats on the handoff page's tail) park a
  read the focus does not name, the entitlement judge reads the
  compositor's focus cell through the grant table's row's owner (a
  dead focus serves whoever asks first), `input_peek_type` and
  `input_take_head` judge the head before the consume (keyboard SYNs
  ride past unseen), the compositor's press-raise (the pointer
  driver's press cell, the dirty poke, the walk's topmost hit) is the
  click-to-focus, and the kicks — the display's close and the comp's
  reclaim `gate_post`ing the input service — are the re-judgment a
  death waits for. The gate_post wake reaches a device-waiting
  service (state 4) beside the receiving one, and the ISR's second
  wake (`emo_sched_wake_input`) reaches a receive-parked input
  service beside the device-waiters. **Found on the way, fixed on
  the way — the ghost rows**: the routing cells (`comp_svc_cell`,
  `comp_args`, the pointer cells, `input_args`) sat inside the grant
  table's span (the table's eight 112-byte rows end at +0x2e80; the
  cells started at +0x2e00) — every compositor verb staged its
  arguments into rows 6 and 7, and the entitlement judge's
  `grant_row_of` matched a staged present's grant as a live row owned
  by nobody, holding the unfocused reader's read forever after the
  real row's close zeroed it. The cells moved past the table's true
  end (+0x80; trap.S's two hardcoded routes — the compositor's pid
  cell, the supervisor's — with them). The input service's park stays
  the receive (a device-wait park starves the mailbox: a reader's ask
  queued behind busy seats never dispatches — found, reverted); the
  judgment rides the mailbox's words (every reader's ask, the kicks),
  the loop's comment saying exactly that. **The pins**: the machine's
  wire — the duo's compositions (`comp 224 144`, `comp 576 384`), the
  counter's `add 1`/`sub 0` on the serial's bytes, the browser's
  `sel files.emo`/`open files.emo` after the click, `app counter 0`
  before `app files 0` (the waits' own order), the editor's era
  beside them; the ledger `frames 795 734` unchanged;
  `run.sh` green under both timer transports, three consecutive
  rounds byte-identical on both; `dune runtest` green (340);
  `@fmt` green; the fb gate 134 ok. The desktop-side record — the
  duo's sessions, the hosted twin's replay, the golden's hands — is
  emo-desktop's tracker, A11.2; **with this M11 is complete on both
  sides of the gate**. Decision record: CHECK.md, 2026-11-04.
- [x] **T8.18** — The tick's wake sweep: the lost-wake window at the
  device park closed. Landed 2026-11-05: **the tick re-issues the
  device wakes, so a delivery landing in the park's entry window costs
  a delay of one tick, never a lost reader.** The find — the desktop
  shell's second tile press arriving intermittently (thirty-odd rounds
  of the golden naming it, the pristine kernel reproducing it on the
  same script: a standing bug, not the round that found it): every
  device reader (`input_serve_read`, `input_byte`, the pointer
  driver's loop) asks its queues **with interrupts open** and only
  then calls `device_wait` — the park masks, writes state 4, switches
  — so a delivery landing between the peek's "empty" and the state
  word meets an ISR whose `emo_sched_wake_console` scans for a 4 that
  has not been written yet (the slot still reads 1, "a park that
  already ended is simply not found"), and the byte waits in the ring
  for a sleeper nothing ever wakes again. The receive park has no such
  window — `emo_gate_post` and `emo_send` enqueue masked, so the
  park's own protocol never splits a check from its sleep — and the
  device park cannot copy it: the check is typed Emo logic
  (`input_peek_type` over three sources) that cannot move into the
  generic stub. The input service's receive park carries the sibling
  window (its `input_hold_serve` judgment to the park, the ISR's
  `emo_sched_wake_input` finding state 1, the event in the ring with
  nobody to judge it), and the one sweep covers both — the re-issued
  wake's spurious pass is the broadcast discipline the wakes already
  promise (a waiter the event was not for re-checks and parks again).
  The sweep lives in the timer's ISR (`trap.S`'s `.Ltrap_ticked`):
  `emo_sched_wake_console` and `emo_sched_wake_input` before
  `emo_sched_tick`, whose return value the wakes' a0 must not spend.
  The candidates weighed: serve-never-parks (the held read's serve
  stopping at state 4 is the shape A11.2 tried and reverted — a
  device-wait park starves the mailbox — and returning to the receive
  park re-opens the sibling window the sweep closes); UART-ISR
  re-peek (the ISR cannot tell a slot about to park from one long
  running — both read state 1; the window is the park's side, not the
  wake's). **Found standing, not fixed — the mailbox's own send-send
  window**: `emo_mb_count` reads unmasked and `emo_send` leaves a
  word for a running target without a wake ("a live-but-running
  target needs nothing"), so a send landing between a receiver's scan
  and its state-2 write parks the receiver with a word queued — the
  harm differs (the sender yields, so an emptied run queue is the
  loud deadlock rather than a silent stall, and any later message
  wakes the pair), no reproduction exists, and the fix is its own
  round. The pins: `run.sh` green under both timer transports,
  thirteen consecutive rounds byte-identical on both (three plus
  ten); the ledger `frames 507 446` unchanged (the sweep's spurious
  passes allocate nothing); `dune runtest` green with the smoke;
  `@fmt` green; the fb gate green. Decision record: CHECK.md,
  2026-11-05.

## Step 8 — the open tail (recorded 2026-11-05, closed 2026-11-06)

The tasks above are M7–M11, all landed. What follows was everything
open on this side of the gate, given numbers so the remaining work
could carry progress; CHECK.md's "remaining work" list (2026-11-05)
mirrored it beside the desktop's and the compiler's. The tail is
closed 2026-11-06: T8.19, T8.20 and T8.21 landed, T8.22 measured and
closed — the whole of Step 8 complete.

- [x] **T8.19** — The desktop shell era, the kernel side: the
  `parent_for` table (`0x8700d000`), the exit event ring
  (`0x87002f50+`, eight 16-byte slots, the type word `0x4558`),
  the death's kick and broadcast, `comp_panel_cell` (`comp_page+40`),
  and the gate stub's slot staging for the compositor verbs
  (`comp_slot_take`, the route `-(1000+op+32*slot)`, the five-word
  envelope at `comp_page+2704`) — closing the `comp_args` single-cell
  staging race two concurrent clients can lose, the prototype's
  'moved 10 to 0,0' the proof. Landed 2026-11-06 from the archived
  prototype (2026-11-05, `protected/tmp/20261105-a12-prototype/`),
  whose standing blocker — the second tile's press lost over
  thirty-odd rounds — T8.18's sweep had already closed: the landing's
  first golden ran the press through. The archive proved a mid-work
  snapshot, and the landing wrote what it lacked. The death's half:
  the parent's cell written at the spawn and the exec (one write per
  pid ever), the death branch pushing the packed event
  (`0x4558 << 48 | pid << 32 | code`) and kicking the input service —
  the wait verb's table untouched beside it. The launcher's pointer:
  while a panel lives its owner is who the moves serve
  (`input_entitled_for`, the head's own verdict at every judgment) —
  without it the launcher's `px, py` age behind the focus's turns and
  a press names a tile the pointer left. The serve's ends: a serve
  parked on the device world swallows a kick — a mailbox word it
  never reads — so a wake that brings its reader nothing while the
  ring holds an exit event a held seat waits on hands the read back
  and lets the scan carry on (a head another reader's restarts it;
  the seat the news names may sit behind the cursor either way). The
  landing's finds: the editor's window still placed at the duo's
  spot (the launcher's is `48, 272`, the archived trio's own fold the
  proof), the shell's prompt cell inside the help text's new span
  (`exec` grew it past the prompt's seat — every text from the
  prompt on moved eight up), `m_badarg`'s first byte a typo in the
  archived byte table, and `run.sh`'s image and frame searches
  anchored to whole lines the REPL's echoes now share. The pins: the
  golden green under both timer transports, three consecutive rounds
  byte-identical on both; the ledger `frames 510 446` (the era's
  residents the honest count); `dune runtest` green with the smoke
  (352); `@fmt` green; the fb gate green (112). The desktop-side
  acceptance is emo-desktop's A12.2, landed the same round. Decision
  record: CHECK.md, 2026-11-06.
- [x] **T8.20** — The mailbox's send-send window, found standing at
  T8.18 and closed at the park itself: the receive site passes the
  scan's own count (`s0`, which reaches the park only when it has met
  that count — the mailbox's length can only grow across a park-bound
  scan, for the scanner alone removes) and `emo_park_receive` —
  masked from its first instruction — reads the mailbox's length once
  more before writing state 2. Grown past the scan's count, a word
  landed in the window between the scan's last read and the mask, and
  the call simply returns — no park, the receive site's scan restarts
  and the word is examined; equal, nothing landed since the read (the
  mask runs on through the state write, so no producer can slip past
  the check) and the words queued are the scan's own rejects — the
  selective receive's honest sleep, waiting for one its patterns
  accept. The compare is what the tick sweep could never be: a sweep
  of state 2 cannot tell a lost wake from a selective wait — both are
  state 2 with words queued, and the parked count is the scanner's
  own, so the sweep would wake every selective sleeper whose mailbox
  holds its own rejects, a spurious pass every tick forever, and buy
  a one-tick delay where the compare costs one load — the sweep
  rejected by the reason T8.18 itself recorded, the sweep is the
  remedy for a park whose check cannot move into the stub, and the
  receive park's check is one word in the slot. The new invariant — a
  state-2 slot's mailbox holds only words its scan saw — is what the
  send's and the gate post's state-2 wakes rest on, both producers
  covered (the compare is producer-agnostic). The window was also
  named latent this round: no surface sets the slots' quota word, so
  it is 0 everywhere and the tick's quota step answers dormant —
  nothing is ever preempted until T8.21 lands preemption — and no
  ISR-side producer enqueues mailbox words, so no honest run can open
  it — no reproduction existed because the interleaver does not exist
  yet. The round built one: a debug `call emo_yield` emitted between
  the drain and the park call (the count argument refreshed after —
  the yield spends a0), the window's own interleaver, against a
  scenario of a receiver, a sender of N messages and a root waiting
  for both announces. Pre-fix, N=2001: `sender done`, then the loud
  deadlock — `all processes are blocked; no message will ever arrive`
  — the receiver parked holding its last message, every run;
  N=2000's parity met the other recorded harm, any later message
  waking the pair and the run completing. Post-fix, the same forced
  window: clean, three rounds at both N. The knob removed; the
  shipped code is the compare alone, and the scenario runs clean on
  it three rounds. The scenario archived at
  `protected/tmp/20261106-t820-scenario/` (its README carries the
  debug emission). Found on the way, fixed: the fb gate's dock
  section was red before this round's first byte — every leg's build
  refused with E5007, `desktop/golden/package.lock`'s
  `emo_desktop 0.1.0` checksum disagreeing with the registry's
  content, the lock never regenerated when 785625f grew
  `emo_desktop.emo` (the T8.19 round's "fb gate green (112)" pin
  predates the source's final state, and the committed tree has been
  red since) — the stale lock moved aside, the toolchain wrote a
  fresh one, and the gate's count is the honest 134. The pins:
  `dune runtest` green with the smoke (352); `@fmt` green; `run.sh`
  green under both timer transports, three consecutive rounds
  byte-identical on both; the fb gate green (134, the dock's lock
  refreshed); the ledger `frames 510 446` unchanged (the compare
  allocates nothing). Decision record: CHECK.md, 2026-11-06.
- [x] **T8.21** — Preemption, the honest four's remaining one: the
  quota word the machinery has read since T3.6 is finally written.
  The machinery was whole and dormant — the tick's ISR has run the
  quota step and the preemption since T3.6 (`emo_sched_tick`
  answering 1 when the slice is spent, `emo_sched_preempt` re-queuing
  the victim at its trap frame and picking the next, the pick loading
  the incoming slot's quota into `emo_slice_left`, the spawn copying
  the parent's policy words) — but no surface set any slot's quota,
  so it was 0 everywhere and the step answered dormant. The landing
  is the store at the machine's door: the boot stub assigns the root
  slot's quota — five ticks, 50 ms of the 10 ms tick — right after
  `emo_runtime_init` dresses the root, and every process inherits it
  at the spawn. The proof is a busy app, the spinner
  (`fb/apps/spin/`, the fourth disk ELF — the stub parks its bounds
  at the handoff page's `0x87002200` pair, the first boot installs it
  beside the three, the volume carries it): a counted loop with no
  window, no message, and no yield, exec'd from the REPL's own
  command, its one announce only when the count is out. The
  announce's timing is the point: the runtime's println is a write
  ecall per byte and the shell's echo the same transaction
  granularity, so a line landing mid-echo weaves with the echo's
  bytes and never forms its literal — the count is sized past the
  echo's drain. The golden's order is the assertion: `echo spin
  still` fed while the loop runs is answered only because the tick
  spends the spinner's slice and the pick dispatches the shell — the
  cooperative hart would leave the echo nothing until the count was
  out; the golden demands the answer on the wire while `spin done` is
  absent, the done whole only after, and the pre-fix boot (the
  stub's store reverted) fails exactly there. Found on the way, two
  pieces: the runtime's `emo_procs` was table-local — the stub's
  quota store was the first cross-object reference to it and the
  kernel link refused — now `.globl`; and the boot's entry shim ran
  its table switch unmasked, a race older than the quota —
  `emo_os_user_boot` was S-mode on the pass's own table from the
  `satp` write to the `sret` with interrupts live, and a tick landing
  in the window ran the ISR's low-window wake reads on a table that
  maps none of them, the load page fault the kernel's loud end. Every
  boot since T6.3 had missed the window by microseconds; the
  spinner's eight bytes moved the boot's tick phase and the round's
  sstc boot died at `user: staged` — the fix is the pick's own mask
  discipline at the shim, the `sret` restoring SIE from the frame's
  SPIE. The pins: the golden green under both timer
  transports, three consecutive rounds byte-identical on both; the
  ledger `frames 616 551` (the spinner's cycle: the file's scratch,
  the 99-block image run, the spawn's four-block arena run and the
  stack all home at the exit; the handoff page the exec's documented
  leak, the +1 held); `dune runtest` green with the smoke (352);
  `@fmt` green; the fb gate green (134). Decision record: CHECK.md,
  2026-11-06.
- [x] **T8.22** — Generic IPC, the honest four's fourth — measured
  2026-11-06 and closed: no path demands it. The measurement is the
  machine's own traffic, read off the committed golden boot's serial
  (7,735 bytes, the session's whole console output) and the install
  lines' arithmetic, against the message economy the ABI actually
  runs. The bulk never rides a mailbox anywhere: the gate's write
  stages up to 2048 bytes in one message and answers in one; a file
  read or write is one request whose bytes the service lays into the
  caller's own buffer through the caller-table translation; the
  driver's sector requests carry a pointer, not the bytes (fs.md's
  ops 3/4); the desktop's pixels live in the window buffer's carve
  and `present(grant, x, y, w, h)` is six words — the portal pattern,
  share plus doorbell, already the shape wherever bulk matters. The
  one chatty boundary is fs↔driver, one request per sector: a boot
  that installs and then execs the four images moves their 2,618
  sectors twice — about 2,600 request-and-reply pairs, some 5,200
  messages, across the boot's
  minutes — tens of round-trips a second at the bursts, three orders
  under anything a 10 ms tick could feel, every message a
  pointer-and-words pair the copy discipline never fattens. The
  demand the desktop era actually surfaced — two clients' verbs
  colliding in the compositor's one staging cell — the gate absorbed
  with slot staging inside the verb protocol (T8.15, A12.1): the
  generalization's real demand arrived, and the existing mechanism
  took it. So the fourth closes the way the assessment's rule says it
  must: built never, measured now. The rule stays the tree's standing
  law, and the trigger that reopens the question is named — a
  portal-class service arriving (a network stack's per-connection
  namespaces, a second compositor family, a client-visible portal
  object) is the measured path the rule waits for; until one exists,
  generic IPC has no client and earns no place. No machine byte
  changed; the committed round's pins stand (`1e570c4`). Decision
  record: CHECK.md, 2026-11-06.
- [x] **T8.23** — `decl_type` enriched: the checker's `decl_to_type`
  mirrored over the IR's own symbol tables, so a signature's `Byte`,
  its applied annotations (`Array[T]`, `Box[T]`, …) and its declared
  class, interface and enum names reach the backends as the real
  types instead of Unknown — `Block` and the unresolvable stay
  Unknown, the dynamic convention's honest answer. Landed 2026-11-05
  with the round's find: a native frame's raw result had to be
  reconciled with the value it returns — an Unknown-typed expression
  (a bare Atomic's method, a dynamic call) reached the typed exit
  still tagged, so `unbox_result_mismatch` now unboxes at the return
  and the fall-off; the proof was `atomic_riscv64` printing a heap
  address where 42 belonged. Golden `examples/typed_sigs` — Byte
  roundtrips, an Array[Int64] parameter's indexed loop with the
  3.5-million-read allocation pin, Box, class and interface
  parameters — on every target including the QEMU leg. Decision
  record: CHECK.md, 2026-11-05.
- [x] **T8.24** — `Bytes` whole on riscv64: a String-layout block of
  its own kind (`[header][length][bytes]`, kind 10), `Bytes.new`
  zero-filled, the word accessors as bounds-checked helpers (the
  sets answering the masked value, the interpreter's own contract),
  `to_bytes`/`to_string` the raw reinterpretation both ways, content
  equality on the String's own comparator, and byte-payload clones
  in both `emo_copy_deep` and `emo_copy_out` — the generic word walk
  recurses per value, and bytes are not values. Two finds on the
  way: the checker had no `Bytes.new` constructor arm (its answer
  was Unknown; only the eval and the c backend answered by the
  node's shape), and that typing lit up `out.set`'s Int64 check
  inside stdlib code that had flowed gradual all along — bufio's
  and plot's chunk deques, fixed by carrying the bytes across a
  typed def's signature (`chunk_bytes`). Golden `examples/bytes` on
  riscv64, byte-identical. Decision record: CHECK.md, 2026-11-05.
- [x] **T8.25** — `ArrayBuilder` on riscv64: a builder block of kind
  11 (`[header][size raw][the backing Array word]`), growth a fresh
  double-sized backing whose live elements copy over (an Array
  carries no count, so the abandoned backing stays arena-resident),
  `push` answering the builder for chaining, `get` bounds-checked
  against the size, `to_array` an exact copy, element-wise equality,
  and the deep copies in both walkers (the size word is raw, no
  value the generic walk could copy). The renderer grew the two
  displays the interpreter always had — an Array's `[a, b]` and the
  builder's own `ArrayBuilder[a, b]` — over one shared join core.
  Golden `examples/array_builder` on riscv64, byte-identical.
  Decision record: CHECK.md, 2026-11-05.
- [x] **T8.26** — Typed method bodies, the arena's lever — **complete
  2026-11-05, the boot acceptance green: the round after the matrix
  found the red was two roots, neither of them the typed-body
  machinery**. The first: the interface tables' emission looked up
  its slots by (interface, method index) alone — the class never
  entered the key — so every row of a table carried the first class's
  decision: `ui.Backend`'s whole table zeros (its first class has no
  `mount`), the first interface call through it a jump through zero
  at the screen pass's first paint. The rows now carry their own
  class's slots (`iface_rows`, one row per class in the class id's
  order), and the `is` test scales its row by the interface's own
  method count — the same stride the dispatch rides. The second: the
  exec'd child's private handoff page reached the trap shim's arena
  hand at the child's first entry carrying its recycled frame's last
  owner's bytes — the child's stub parks the pair the hand reads, and
  the first entry runs before the stub does; a zero pair is the
  honest "nothing staged" the hand skips, a stale nonzero word is a
  pointer the kernel follows (the editor's third-exec crash: the end
  cell held a 5, the store went to koff+5). The exec now clears the
  page when it stages it — which is also why the hunt's matrix read
  as layout sensitivity: unreferenced runtime text shifts image
  sizes, image sizes shift the frame history, and the frame history
  decides whether the recycled pair cells happen to read zero. The
  landed pieces, all compiler-verified: the IR's `self` carries its
  class (it was hardwired to Unknown, which alone kept every method
  dynamic); a method whose signature resolves emits a native body on
  its own convention; the class-typed direct call rides the callee's
  own convention; the interface call the interface's declared one,
  the call site and every vtable slot sharing it; the by-name
  dispatch a tag-adapting thunk on the method table; one generalized
  convention adapter (`emit_conv_adapter`) serves both tables, the
  Float64-across-Int64 shapes refused loudly. Constructors and
  closures keep the dynamic convention. The acceptance: `run.sh`
  both transports, three consecutive boots byte-identical, the
  ledger `frames 507 446` unchanged; the full dune suite (352) and
  @fmt green. Decision record: CHECK.md, 2026-11-05.

- [x] **T8.27** — The desktop's macOS face, the kernel's half —
  **complete 2026-11-06: role 4 wallpaper, the background press's
  focus, and the double raise the focus verb had carried since
  A12.2**. The vocabulary grows its fifth word: the wallpaper is the
  surface the walk paints under every window — one to a machine (a
  second declaration the argument refusal), never raised, `win_focus`
  on it refused, and a ready one that covers the whole mode is the
  clear's replacement (the walk lays it and nothing beneath it; until
  then the slate stays what it was). The press that lands on no window
  and no panel names the wallpaper the focused surface — the
  background click is the desktop owner's, the keys and buttons that
  follow serving it, the windows unfocused the way a click on bare
  desktop unfocuses. The round's find rode alongside: the focus
  handler raised its entry twice — A9.1's original raise left standing
  behind A12.2's inserted one, and the second raise shifted the stack
  before re-reading the same slot, promoting the *old* top over the
  window being focused; dormant while every client focused a fresh
  top, loud the day anything focused below. The stale raise is gone.
  The acceptance: `run.sh` both transports, the desktop era's
  screendumps modeled to the pixel (the wallpaper's gradient and
  ribbons, the header bar, the icons' names in the font's own table),
  the ledger `frames 666 551` (the wallpaper's 48-block run and the
  header's two the +50). The desktop's side is emo-desktop A13.

## Step 9 — the HD desktop's kernel side (M14, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-06. The desktop's half is emo-desktop M14, whose
tracker records the milestone's decisions (D6–D9); the reasoning is
CHECK.md's (2026-11-06). The milestone's row joins the table above at
its completion.

- [x] **T9.1** — The mode — **complete 2026-11-07**. The machine's
  display at 1920×1080 (`start.sh` and `run.sh` name it on the device;
  the driver's `gpu 1920x1080 ready` stays the device's answer). The
  carve grows to 8 MiB — the frame's 7.91 MiB with the cursor plane's
  last 64 KiB past it — downward from the fixed cells at `0x87000000`:
  its base moves to `0x86800000`, nothing above it moves, and the
  region gives the carve its 64 more blocks. The budget measured on
  the machine: the wallpaper's surface 48 → 127 blocks, the header's
  and the dock's with it (+82 the desktop's own), and the editor's
  exec died `the kernel is out of a resource` — the disk ELFs' round's
  64 MiB kernel heap had spent the region the mode needed. **The
  lever's decision: the kernel heap 64 → 32 MiB** — its live users are
  the root's bump (a few KiB) and the const region at its top, the
  hooks serving every spawned pass from the region — 512 blocks back,
  no `-m` (the map's top stays `0x88000000`), and the trio fits with
  room beside it. `run.sh`'s screendump models at the mode (the PPM
  header's offset 16 → 17 bytes among the finds), the abs beats
  recomputed for the device axes, the ledger `frames 685 569` →
  `771 573` re-pinned. The acceptance: `run.sh` green under both
  transports three rounds at the mode, the screendumps modeled to the
  pixel, the dune pin (`.zero 33554432`) updated. Decision record:
  CHECK.md, 2026-11-07.
- [x] **T9.2** — The compositor's corners and shadows — **complete
  2026-11-07**. The walk masks each toplevel's corners at the face's
  radius (10) and lays its shadow beneath it — the coverage arithmetic
  emo-desktop A14.1 pinned, copied into the kernel's own hands (the
  kernel requires no desktop package): the signed distance to a
  rounded rectangle's edge, the fill's and shadow's coverage of a
  pixel, the source-over. The shadow's ink 0x80000000 at 16 pixels'
  softness paints the ring past the rect and, inside it, the four
  corner zones the mask leaves showing — never the interior the
  window covers whole; the blit word-copies the rows the shape makes
  whole and asks the shape's arithmetic of the corner zones' pixels,
  the window's word at its coverage of each over what the shadow
  left. A toplevel that covers the mode — the machine's fullscreen
  pass — is the screen and wears neither. The cursor plane blends its
  sprite by coverage where it stored opaque pixels (the one-bit
  sprite's bytes unchanged; the antialiased sprite's the next era's).
  `run.sh`'s model grows the same arithmetic — the rings it reads,
  the corner squares' clear pixels it verifies — and the window folds
  are taken over the window's own pixels (`round_digest`, the corner
  squares aside), the corpus pinning both. The finds (CHECK.md,
  2026-11-07): the corner blend's coverage must replace the window
  word's own top byte, never OR it — the client's pattern byte rode
  the alpha and the arcs painted too content; the shadow's corner
  spans need both corners on every corner row; the quadrant windows
  yield their shadows the ten pixels that reach the neighbor. The
  acceptance: `run.sh` under both transports three rounds (the
  corner-zone pixels verified against the model at every beat, the
  round folds over every window), the ledger `frames 774 576`.
  Decision record: CHECK.md, 2026-11-07.
- [x] **T9.3** — `win_close` releases a run it leaves mapped —
  **complete 2026-11-07**. Verb 14 gives the buffer's blocks back to
  the allocator and clears the row, but the owner's table kept the
  identity leaves — the closer could still write frames the allocator
  may already have handed to another process, and the same process's
  next `win_new` over reused blocks ended the machine (`sv39: an
  address mapped twice`). Found by emo-desktop A14.1's metal probe,
  latent since T8.5. The fix: the gate stages the caller's space word
  with the request (as `win_new`'s does) and the close unmaps the
  run's leaves from the owner's table before the blocks go back —
  `space.unmap_run` walks the exact sequence `map_range` mapped by,
  every leaf checked a leaf of the very page taken back, the
  translations fenced after — and the golden beat pins it: the desk
  pass's `c` closes beta and opens another window in the same life,
  the fresh map riding the very blocks the close gave back, the
  machine's survival the proof (pre-fix, the reopen was the double
  map). Decision record: CHECK.md, 2026-11-07.
- [x] **T9.4** — The constant fill, the compiler's side — **complete
  2026-11-07**. An array literal whose every element is a plain
  integer literal fills from one `.rodata` blob of its
  elements' static cells — the cells `cell_label` already mints for
  the dynamic literals, deduped by value — one word of image per
  element and a dozen instructions of text whatever the count, no box
  born at build time, below four elements the per-element path the
  shorter text. The frame's element temps (`expr_depth`'s count) stay
  reserved and go unused — the pre-pass keeps the simple predicate
  split. The images: the kernel −131 KiB, the user and app images −33
  KiB each, the exec'd image runs 103 → 102 blocks, the ledger
  `frames 688 572` → `685 569` (run.sh's pin remapped). The
  acceptance: the riscv64 goldens green whole (the 22, `wide_literal`
  and `glyph_lookup` among them), `run.sh` under both transports
  three rounds, the fb gate (151), the full dune suite (371), `@fmt`
  green. Decision record: CHECK.md, 2026-11-07.

## Step 10 — motion's kernel side (M15, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-08. The desktop's half is emo-desktop M15, whose tracker
records the milestone's decisions (D10); the reasoning is CHECK.md's
(2026-11-08). The milestone's row joins the table above at its
completion.

- [x] **T10.1** — The compositor's damage rectangle — **complete
  2026-11-08**. One bounding box (`comp_dmg_*` on the compositor's
  page, zero width the empty box) accumulates between compositions
  what has changed, and the composition walks and flushes only it:
  `comp_dmg_mark` unions a rect in — the shadow's pad beside every
  surface rect, the box even at both x edges (the blit's word pairs),
  clipped to the mode. The marks sit at the ops that unmake or make
  pixels: the present's own rect (op 17), the move's painted rect and
  its new one (op 16 — the painted record, not the entry's seat, so a
  drag's whole walk between two compositions marks only its two ends),
  the raise's crossed range (op 15 — already the topmost toplevel,
  nothing marked), and the prune's dead entries. The painted rect each
  slot last covered lives beside the stack (`comp_paint_*`, packed two
  words, riding the raise and the shifts) — the ops that unmake pixels
  mark from it, because the row that held the surface's size is
  theirs to lose. The generation's first composition marks the whole
  mode (the slate it meets is nobody's); after it, only the box. The
  walk clips itself in the blit, the masked blit (the word spans keep
  the anchor's parity), the shadow's spans and the clear; the flush
  carries the box — gpu op 3, the rect in the message's third word
  (T8.11's shape), the reply the result — and the box serves empty.
  The comp line's sum is the box's words; the pixels outside it are
  what the last composition left, and every screendump model in
  `run.sh` passes unchanged. **The find, fixed**: the raise copied the
  entry to the top without its painted record, and the entry inherited
  the removed slot's stale one — a closed window's shadow ring
  survived its own death by one blend step, the client-era model's
  pixel (23,25) naming it at (25,25,29) against the model's
  (26,26,30). The pins: `run.sh` green under both timer transports
  three consecutive rounds byte-identical on both — the comp sums
  re-pinned (18 of the pinned literals changed, every full-mode
  composition's unchanged, the ledger `frames 774 576` unchanged) —
  the full `dune runtest` green, `@fmt` green. The damage world's
  cost, measured by A15.1's probe on the scratch tree: a window-sized
  composition 27–44 ms (median ~36) against the whole-screen 230 —
  the record in CHECK.md, 2026-11-08. Decision record: CHECK.md,
  2026-11-08.

- [x] **T10.2** — The press-at, and the press's own composition —
  **complete 2026-11-08** (emo-desktop A16.2, M16). The pointer
  driver's left-button press pushes a second word into the ring: the
  **press-at** (type 4, the button's code, the position the axes last
  named packed raw — x in the value's high half, y in its low) —
  served to the focused window's reader by the focus's own verdict,
  the title bar's button the app's to judge, the pointer's moves
  still the panel owner's alone (no fanout, no race). The press's
  raise composes its own box: the raise, the fold and the hidden skip
  the press decided leave pixels no client's present will repair, so
  the press path walks the box before the sprite's move — empty box,
  the cheap early-out; the raise's z-order marks now ride
  `comp_raise_mark`, the helper op 15's inline loop became. **The
  fold**: a window that loses the focus loses its popups with it (op
  15 and the press's raise both) — a menu whose reader's attention
  moved is the next composition's wallpaper, never a latch left open.

- [x] **T10.3** — The minimize and the desktop's open — **complete
  2026-11-08** (emo-desktop A16.3, M16). The stack grew the hidden
  word beside the painted records (carried by the raise and the
  shifts, cleared at `comp_stack_add` — a reused slot's stale flag
  the walk's toplevel skip would have swallowed): verb 25
  `win_minimize(grant)` marks the painted rect, sets the word, folds
  the popups, lets the focus fall to the topmost visible toplevel or
  the wallpaper, and composes before the answer; verb 26
  `win_desk_open(pid)` is the dock tile's word — the window of that
  pid raised and focused, the hidden one unhidden first — under the
  desktop's own authority (the caller owns a panel; the desktop names
  its apps by pid), the compositor's mailbox ops 22 and 23 riding the
  gate's verbs 25 and 26. The walk skips a hidden toplevel's whole
  tree (the children ride the parent's iteration); the press's raise
  skips what it cannot show. **The find, fixed**: the desk_open's
  comp line read the entry's position after `comp_stack_raise` — the
  raised-from slot's stale words — the position captured before the
  raise now.

- [x] **T10.4** — The scale's values, and the scaled walk —
  **complete 2026-11-08** (emo-desktop A16.4, M16). Verb 21 accepts
  the whole numbers past one (below 1 stays the argument refusal):
  the walk carries the buffer at the row's multiple —
  `comp_surface_wh` the sizes every bounds check, hit test and
  painted record reads — the scaled blit's word pairs doubling a
  source pixel or gathering two across a straddle, the masked shape's
  corner zones per pixel at the carried arcs, the shadow at the
  carried size, the radius the design constant at screen scale. The
  win pass's strictness beat flips with the wire (`scale 2 ok`,
  `scale 0 r4`) and leaves the row at 1. **The find** (CHECK.md,
  2026-11-08): the exit event's delivery waits for the machine's
  next input event when the desktop goes fully silent — the golden's
  beat texture provides one (the pointer's park after every click),
  as every pre-A16 beat's motion did.

- [x] **T10.5** — The move-at — **complete 2026-11-09** (emo-desktop
  A16.5, M16's drag). While the pointer's button is down and the axes
  have moved since the last pushed place, each report's end pushes
  one more word beside the axes' own: the **move-at** (type 5, the
  press-at's packing — x in the value's high half, y in its low),
  served to the focused window's reader by the focus's verdict — the
  drag the seat speaks by its own `win_move` per step, the stationary
  hand pushing nothing (the dedup the driver's own cells keep), the
  ring's drops the smooth degradation they have always been. **The
  find, and the map's lesson**: the first cut of the drag's three
  cells landed on the input hold's seat zero (the desk drag's moves
  wrote axes into the hold's pid word — the reply-to-nobody the loud
  end), the second on the frame allocator's own head, free and total
  (the boot's arenas gone before the first spawn); the cells live in
  the twenty-four bytes the map leaves between the exit ring's tail
  and the allocator's page, and the map's comment keeps the
  neighborhood honest for the next address the kernel needs.

- [x] **T10.6** — The stash's interactive depth — **complete
  2026-11-09** (A16.5's first hand-driven session). The press's own
  composition (T10.2) walks and flushes inside the notice handler,
  and a real hand's clicks stretch that flush across whole-mode
  repairs — a client era landing its presents inside one overran the
  stash T8.6 set four deep, and the loud end froze the machine at the
  client era. Twelve deep now, the cells moved past the hidden words
  (+3264..+3359; the first cut of the twelve ran +440..+536 and would
  have written the frame callbacks' parks over). Two fresh golden
  rounds green, the sums unchanged.

## Step 11 — the notification service's kernel side (M25, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-12. The desktop's half is emo-desktop M25, whose
tracker records the milestone's decisions (D16); the reasoning is
CHECK.md's (2026-11-12). The milestone's row joins the table above at
its completion.

- [x] **T11.1** — The notification service (the `fs.emo` lineage):
  `notify.emo` in the kernel image — its own pages (`link.ld`,
  `trap.S`), the pid cell, the pending ring (eight entries, full the
  resource refusal, nothing evicted), the monotonic id, the mailbox
  loop (the gate's raw request words, typed defs, never
  pattern-matched), the stash for the dead-instance window, the
  supervisor's restart. **Written 2026-11-12; the kernel builds with
  it aboard (3.1 MB ELF); graded 2026-11-12 — the metal's rounds
  green** (`run.sh` exit 0 twice, both timer transports): the boot
  chain, the services' restarts, the desktop's eras and the frame
  allocator's books all hold with the service aboard; the two spawn
  slots it takes (the supervisor, the instance) moved every later
  pid by two, the pids `run.sh` pins re-pinned (18→20, 20→22, 21→23,
  `user heap 19`→`21`, 26→28), and the allocator's account moved by
  the queue's block (`frames 991 783`). **The raise's own decode was
  the first metal lesson (2026-11-12, A25.3's first run):**
  `notify_serve`'s `verb = 27 + (op & 31)` read every op — 27, 59, 91,
  123 — as verb 54, so each raise was served as a take and refused
  with reason 4; the desktop's take then answered an empty queue and
  no card appeared. The fix is `27 + ((op - 27) & 31)` (the low five
  bits *past* twenty-seven, the comment's own words), and the
  golden's first toast is the grade.
- [x] **T11.2** — The gate's verbs 27 and 28, and the trap's routes:
  the notify request slots the gate fills inside the trap (the
  title's and the body's byte bounds, `check_write` both), the
  routes −1027/−1028 with the slot riding −32 (verb = slot-0 op, the
  input service's own habit), the shim's decode branch
  (`t6 ≥ 27`, `(t6−27) & 31 ≤ 1`), the spawn and the supervisor
  wiring in `main.emo`, the take's first-taker ownership the
  service's to keep. **Written 2026-11-12, building; graded
  2026-11-12 with T11.1 — the same green rounds.** The desktop's
  half landed beside them (emo-desktop A25.2): the syscall stub's
  `notify`/`notify_take`, the metal provider's take, and the shell's
  card and panel — the first take claims the center, the service's
  owner rule answering as designed.

## Step 12 — the RTC's verb, the clock's kernel side (M26, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-13. The desktop's half is emo-desktop M26, whose
tracker records the milestone's shape (D17); the bar's clock has had no
wall time to read, and the board's goldfish RTC is its ground.

- [x] **T12.1** — The RTC's page and the time verb: `sv39.emo` maps
  the goldfish RTC's page (`0x101000`, the MMIO's own list beside the
  UART's and the PLIC's), and `gate.emo` answers verb 29 with the
  seconds since the Unix epoch — TIME_LOW at the page's head,
  TIME_HIGH at +4, the pair assembled, no service between (a device
  read, the gate's own). The syscall stub grows `time()` (the
  `(R, Int64)` answer), and the desktop image builds against it.
  **Landed 2026-11-13 — the desktop's `clock <epoch>` line is the
  proof.**
- [x] **T12.2** — The golden's beat: `run.sh` holds the machine's
  seconds against the host's own (`date +%s`, two minutes the run's
  travel) — the RTC is the same wall the host reads, so a drifted
  answer names the page, the alias or the high word — and the clock
  line joins the ordered chain at the desktop era's start. **Landed
  2026-11-13 — the line answered within the tolerance on both
  transports.**

## Step 13 — the workspaces' kernel side (M27, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-14. The desktop's half is emo-desktop M27, whose
tracker records the milestone's shape (D18 — the compositor's own
feature, no new hardware under it); the workspace verb family is
additions-only, and the trap's decode already passes the family's ops
to the compositor (the notify-maybe shape test reads 3, 4 and 2 —
nobody's notification).

- [x] **T13.1** — The comp page's words and the walk's filter: the
  workspace word per stack slot (beside the hidden words, the
  `comp_hidden` precedent — no entry stride changed), the
  active-workspace cell, the four words of the focus each workspace
  remembers, and the walk grown the toplevel's test (not hidden, the
  shown workspace's own — the children riding parents, the panels and
  the wallpaper always), `win_new`'s landing on the shown workspace,
  the focus's memory on a switch and its fall to the top toplevel when
  the workspace remembers none, and `win_desk_open`'s follow to the
  window's own workspace first. **complete 2026-11-14** — the words
  landed past the stash (+3360 up, the first draft's +3264 walking
  over the stash's twelve seats and zeroing its request words, the
  parked callers the metal's way of saying so); the walk's filter the
  one skip past the hidden's.
- [x] **T13.2** — The verbs end to end and the golden's beat: the
  gate's dispatch arms for 30 `win_workspace`, 31 `desk_show` and 32
  `desk_workspace` (the owner's check the stack verbs' own, the panel
  authority verb 26's, the routes −1030, −1031 and −1029 — the query's
  op 29, the seat's packing at thirty-two making 32 itself unusable),
  the compositor's decode arms (the assignment's repaint both sides of
  the move, the show's whole-mode damage, the query's packed answer),
  the stub's three, and `run.sh`'s workspace beats — windows on two
  workspaces, the pager's switch, an assignment moving a window —
  graded ×3 double transport byte-identical beside the desktop's
  A27.3. **complete 2026-11-18** — the beats landed at both eras (the
  desk pass's `w`-byte assignment dance, the desktop's pager switch
  and the launch-onto and the follow-back), every word the dances say
  unique so no minute tick answers an await early; each verb's
  composition prints its `comp` line inside the decode before the
  answer, and the sequence pins that order. The grade ×3 double
  transport byte-identical; the docs (desktop-abi, syscalls rows
  30–32, the READMEs, CHECK.md) ride the desktop's A27.3.


## Step 14 — the skin's ground: the format and the shapes (M30, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-18. The desktop's half is emo-desktop M30, whose
tracker records the milestone's shape. The walk's dependency problem
is already solved by construction — the whole-stack iteration with
the damage box's clip recomputes an alpha surface over whatever the
stack order puts beneath it — no new mechanism, the discovery the
opening records.

- [x] **T14.1** — The format word and the alpha blits: the format in
  the walk's rows (beside the scale's, zero the XRGB8888 the rows
  already mean), the gate's `win_format` arm accepting format 1
  (ARGB8888 — the byte the alpha rides in the word's top byte) with
  the bind-at-declaration rule (the second call reason 4, the role's
  own), and the walk's four alpha blits (plain, masked, scaled,
  scaled-masked — the src-over blend the package's `over()`
  verbatim, the half-up mix the walk's byte the hosted canvas's
  byte); every XRGB surface keeps the word-copy path. **complete
  2026-11-18** — the format word in the rows, verb 20's second value,
  verb 21's refusal of a scale on an ARGB row, the alpha blits (plain
  and masked — the scaled pair the refusal holds unreachable), and
  the ARGB rows' skip of the walk's mask and shadow (the buffer's
  alpha bytes the shape). The shell's launcher panel the first ARGB
  surface on the metal — its slab, caret and rows composited over the
  wallpaper's own bytes, the round folds meeting the desktop golden's
  pins; the beats' ×3 and the docs' final pass the desktop's A30.3
  (EmoOS's T14.2 beside it).
- [x] **T14.2** — The shape service and the beats: the radius and the
  softness per surface (the toplevels' 10 and 16 the defaults, zero
  the bare rectangle), the walk's panel and popup blits grown the
  masked and shadowed path the toplevels' arithmetic, and `run.sh`'s
  beats beside the desktop's A30.3 — an ARGB panel over the
  wallpaper, the shape's corners on a popup — graded ×3 double
  transport byte-identical; the docs (`desktop-abi.md`'s format and
  shape words, both languages) ride with it. **complete 2026-11-19** —
  the service's walk half landed with T14.1's commit and the beats
  with the desktop's A30.3: the wire names verb 33 (the toplevel's own
  defaults answered, the second call the bind refusal) and the popup
  declares six and six, the composition's word the corners' bytes; the
  full-model screendump check grew the popup's ring and mask. ×3
  double transport byte-identical; the docs both languages.

M31 (the wallpaper's RLE art, the palette's extraction, the icon
strikes) adds no step — the filesystem's verbs carry the art and the
shape arithmetic carries the icons, both landed.

## Step 15 — the clipboard's verbs (M34, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-23. The desktop's first cross-process resource: the
editor copies a row and the shell (or any app the focus moves to)
pastes it, and no app's memory can be the store — the source may die,
the compositor may restart, and every app is its own process. The
desktop's half is emo-desktop M34, whose tracker records the shape
(D19); the verbs are additions-only under the frozen numbering, the
gate's own pair with no service between: the bytes on `.emo_clip`, one
page above the notification service's, the length on the compositor's
page past the shape pads, so the state that outlives the compositor's
instances keeps the clipboard's claim with it. The copy runs inside
the caller's trap through its own table — the console's staging's
discipline — and a trap does not yield, so no reader sees half a
selection.

- [x] **T15.1** — The clipboard's page and the gate's pair: `link.ld`
  gives `.emo_clip` its page at `0x87007000`, the comp page's map grows
  `comp_clip_len` at `+3528`, and `gate.emo` answers verbs 34
  (`clip_set(buf, len)`) and 35 (`clip_get(buf, cap)`) itself — the
  write judged by the focused surface's owner (the input routing's own
  rule, a background caller reason 3), the pointer arguments judged by
  the caller's segments (`check_write`), the copy in and out one
  volatile byte at a time through `caller_pa` (`copy_to`'s new
  mirror). The stub grows the typed pair, the docs (`syscalls.md`'s
  rows and section, both languages; `desktop-abi.md`'s Tier C entry)
  ride with it, and `run.sh`'s beats drive copy/cut/paste through the
  editor. **Landed 2026-11-23** — the apps golden's session grew the
  clipboard's beats (copy, End, paste, Home, cut, d, paste), the copy
  a duplicate frame because it changes no pixel; five targets
  byte-identical, the kernel and the editor image build for riscv64,
  and the locks the syscall package's content moved re-pinned.

## Step 16 — the global shortcut layer (M36, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-23. Every key so far is the focused window's, and a
chord that must work from any window has no place above the gate —
each app would have to implement it, and a window that never reads
would swallow it. The layer is the input service's, below every app:
Alt is the layer's modifier (Ctrl and Shift stay the apps'), the
service parses a small chord table itself, and the chord's key is
consumed at the head whatever reader it was meant for — the reader
that asked goes back to the hold. The result is the stream's third
machine type, 0x5343 ("SC"), answered to the **panel owner's** held
read: the shell hears the chord whatever window holds the focus. The
desktop's half — the shell's dispatch, the chord home, the beats — is
emo-desktop M36's A36.1.

- [x] **T16.1** — The chord layer in the input service: the Alt state
  and the one pending shortcut on the input page's free tail past the
  pointer's ring (`input_alt_cell`, `input_shortcut_cell`),
  `input_peek_key` (the keyboard's head, seen and not taken) and
  `input_chord` (Alt held and a press of 1..4, the value the desk),
  `input_track` in the head's consume (Alt's press and release, and
  nothing else), the chord consumed in the serve before the focus's
  judgment (`input_serve_read` re-holds the reader and pends the
  event), and `shortcut_take_for` answering the panel's owner before
  the entitlement check in `input_hold_serve`. The event type and the
  layer's shape ride the docs (`syscalls.md`'s verb 12 section and
  `desktop-abi.md`'s stream, both languages). **Landed 2026-11-23** —
  the kernel and boot images build for riscv64; the beats and the
  desktop's record are A36.1. The vocabulary's later rows (Alt-Tab's
  cycle, the overview) are the desktop's B8 and B7, the delivery
  theirs for free.

## Step 17 — the desktop's session: the display driver's run (the session's report)

Opened 2026-11-23, from the machine's own report: a manual session
(three apps open, a drag, the launcher's spring) ended with
`heap gone in process 5` on the wire and a dead screen. The pid
arithmetic names the display driver (`do gpu_service` is the boot's
fourth spawn, pid 5); the compositor's early exit had already
restarted it twice (`comp gen 2`, `comp gen 3` on the wire), the files
app's arena had died at ~100 presents (`heap gone in process 19`), and
the driver's own death — no supervisor, and the compositor parked on
the flush's lost reply, with no timeout to break it — was the
irrecoverable one: every later composition waits forever.

The root is the value kind's message. Every service request is a
mailbox message: the receiver's copy lands in the service's arena and
the reply's copy in the sender's, and a boxed value kind is never
handed back by the bump allocator — the one documented leak (T8.7).
A service's arena is four blocks (256 KiB); the desktop's per-frame
flush path spends a few hundred bytes a frame, so a session of a few
hundred frames exhausts it. The supervisor lineage covers the
filesystem, the compositor and the notifications; the display driver
has none, and its death wedges every client.

- [x] **T17.1** — The display driver's own run: `frames.emo` grows
  `display_arena_run` (32 blocks, 2 MiB) beside the services' four and
  the user pass's sixteen, `frames.arena_for_display` writes the
  runtime's run word, and the boot brackets the driver's spawn with it
  (`main.emo`). The app budget was the session's other half: sixteen
  blocks leave a windowed app ~200 KiB after its strike (793–862 KiB,
  A17.4's measure), and 32 and 64 were both tried — `take_run 127 no:
  391 66` at 32 (the third resident's image run found the buddy's
  largest free run spent), the second app's refusal at 64 — so the
  constant stays sixteen with the measurement and the refusals
  recorded in its comment; the region's fragmentation and the
  127-block image runs are the lever the app budget wants, the
  runtime's value-kind leak the real fix. **Landed 2026-11-23** —
  `run.sh` exit 0 on both transports (the ledger re-pinned
  `frames 1918 1674`, the display's 28 extra blocks taken and never
  given), and the run also carried the global shortcut layer's first
  QEMU verification: the `shortcut desk 1`/`shortcut desk 0` chord
  beats now ride the ordered chain. The desktop no longer freezes; an
  app still dies of its ~200 KiB after a long drag session (relaunch,
  the clipboard survives) until the arena work lands. **Found on the
  way from the ride's own report**: the auto-ride waited on the
  compositor's `pointer <x> <y>` line — a one-shot printed at the
  plane's *first* notice — and a hand over the cocoa window (it opens
  under the pointer) takes that notice before the ride's QMP center
  move, so the wait timed out and the ride stalled with the machine
  parked, by design, at the proof chain's era gate (`win 0` on the
  wire, the screen its last frame). The ride's move is now
  fire-and-forget (`start.sh`); the golden, which has no mouse, keeps
  the line's pin.

## Step 18 — the ground: the leak, the driver's supervisor, the soak (the desktop's P0, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-11-27, from the unkernel roadmap's working list
([`docs/unkernel-plan-list.md`](../../../docs/unkernel-plan-list.md)):
the desktop's planned milestones (the tracker's M37–M42 rows) stand on
a machine that survives a session. Three tasks, hosted-first, graded
on both transports.

- [x] **T18.1** — The value-kind message leak (T8.7): the probe first —
  hosted, a process loops boxed values across the gate, the arena read
  each pass — then the message copy path's accounting (the gate's
  `copy_to`, the mailbox copy) so the receiver's boxed copies come
  home; the c target's frame-scoped pool is the fallback road, taken
  only if the message path will not close. Done when the probe's 10k
  messages leave the arena flat and `run.sh` is green.
  - **The counting road's second round (2026-11-29, on `feat/emo-os`,
    uncommitted):** the ping-pong corruption is fixed and the walk's
    serving is in place but disabled. *The corruption.* The freelist's
    push (`emo_release_walk`'s `.Lrel_free`, two stores: the link into
    the freed block, then the head swing) ran unmasked, and the timer's
    preemption slicing it — or slicing `emo_alloc`'s pop once the scan
    served the list — stranded the list on a stale link into a live
    block; the next pop stole that block's memory and the dispatched
    context died. All three windows are masked now (alloc's walk and
    fit, `emo_ident_new`'s walk, and the release's push), each with the
    entry-state save/restore — never a blind re-enable, alloc runs
    inside the spawn's own masked region — and the s-registers saved:
    `emo_ident_new`'s first cut wrote its mask bit over the caller's
    live `s0`, and the release's first cut built a 16-byte sub-frame
    and stored the bit at `16(sp)` — straight into the walk frame's
    `ra` slot, so the ret fetched address 2. *The serving.* The scan
    body sits in `emo_alloc` behind an explicit entry jump, disabled:
    with the list served, a spawn whose arguments carry a literal (the
    `arg1` shape: `do doubler(self_pid(), 21)` as the boot's first act)
    hangs where the no-literal spawn runs green, and `examples/
    processes` — whose first op is exactly that shape — still hung with
    every fix stacked. The round's forensics: gdb caught the freelist
    carrying a `.rodata` address (`emo_cell_0`, its header driven to
    `0xFFFFFFFF` by a retain/release round-trip on a static cell a
    message had shared) — the static/const marker (height
    `0xFFFFFFF0`, checked in retain and release, stamped by
    `emo_alloc_const`) was written for that and then withdrawn with the
    serving: its dormant checks alone, six instructions in retain and
    release, shifted the runtime's shape and `examples/processes` hung
    again with every check semantically dead — the TCG page-straddle's
    lesson at runtime scale, and the reason this round commits the
    masks only. *The deadlock the small flood died of:* gdb at the
    block read `runq head 2, len 0`, both slots parked on empty
    mailboxes; the earlier illegal-instruction loops were the walk's
    seq and map arms reading their own 40-byte sub-frames' `s3` as the
    serving slot (fixed: `48(sp)` and `s1`), and `emo_copy_out_at`'s
    first maskless cut let its last call spend `ra` (fixed: a frame).
    The probe (`examples/mailbox_probe`) still runs red — phase two
    dies at about two thousand messages with the child's freelist
    holding only single-word blocks (`[1][1][1]` at the death dump)
    while the three-word tuples never come home; the residual leak is
    the next round's entry, with the serving's enable, the literal-arg
    spawn's hang, and the marker's return on the same list.
    `examples/arena_gone` and `examples/survivors` now burn into an
    `ArrayBuilder` — boxes that escape — so the runaway children still
    die of their arenas once the serving lands, instead of riding the
    freelist flat.
  - **The message-cell round (2026-12-01, on `feat/emo-os`):** the
    count-zero sentinels on both clone loops never fired — the zero
    header is not born on the clone paths. The cycle dump's shape
    decoded one level deeper instead: the head block was the message
    cell itself, `[header zero][payload two]` — the boxed `i` of the
    flood with its header's count zeroed after the birth (the birth
    stamps count one; nothing on the clone paths writes the header).
    The next round watches the message cell's header zeroing directly:
    the write happens between the ring retain (header two) and the
    freelist push (header zero), inside the root's remove or the
    child's drain — a four-instruction window the death dump and the
    cycle dump can bracket.
  - **The zero-header round (2026-12-01, on `feat/emo-os`):** the
    cycle's dump caught the shape without any poison: the freelist's
    head block carried a **header of zero** — a count of zero never
    fits any request, so the block sticks at the head and the walk
    cycles through the links behind it (the cap fired at sixty-four).
    The heap-bounds guard at the push did not fire: every pushed block
    was a legitimate heap address — the zero header is written by
    something inside the heap, not by a foreign pointer. The candidates
    for the zero writer: a serve stamp whose request arrived empty
    (`emo_alloc(0)` exists in the string paths' length arithmetic), or
    a store through a stale pointer into a freed block sitting at the
    list's head. The commit lands the round's two instruments: the
    serve ring rewritten register-safe (the first cut reached through
    `a0` and stamped the ring index into the served header, wrapping
    the count to zero every sixty-fourth serve — its own zero-header
    writer, now out) and the heap-bounds poison guard at the push
    (a block outside `[heap_start, heap_end)` dumps its address and
    stops loudly). The serving stays disabled; the zero writer is the
    next round's gdb-watchpoint target, with the ring and the death
    dump as the readers.
  - **The underflow round (2026-12-01, on `feat/emo-os`):** the
    serving re-measured with the clone sizing fixed and the capture
    live — the flood's cycle fired again, and the cycle dump's shape
    decoded finally: `[zero header][payload two]` is the flood's own
    message cell UNDERFLOWED — a second release ran its refcount below
    zero, the header's count zeroed with it, and the block joined the
    list while the ring still believed it held a claim; every later
    copy of the same block carried the poisoned shape. The serving's
    double release is the single remaining bug, and the instrument
    that names it directly is designed: the underflow sentinel in the
    release walk — a release whose post-fall refcount reads negative
    dumps its block and the caller's return address and stops loudly.
    The commit keeps the serving disabled at the entry with all the
    instruments standing; the sentinel lands next round and names the
    double releaser.
  - **The capture round (2026-12-01, on `feat/emo-os`):** the bump
    failure's last gasp is captured now — `emo_alloc`'s exhausted path
    stores the dying request into `emo_diag_cap` and the losing cursor
    and end into `emo_diag_ring` before the jump, and the read confirmed
    the shape on both deaths: the flood child died asking for one word
    with its freelist holding a fitting count-one head (the serve did
    not run — the walk's entry jump sat in the build, the serving was
    off), and arena_gone's burn died with an empty list (its boxes are
    all retained by the builder — the arena's honest end). The round's
    hard lesson repeated: with the serving momentarily enabled by an
    in-flight patch, the flood's cycle fired again and the dump read a
    .text-tagged head — and the previous rounds' boot loops reproduced
    verbatim under long timeouts, so the timing artifacts and the real
    corruptions must be read apart by run length, never by a timeout.
    The temporary death dump is out; the capture stays. The next
    round: enable the serving with the clone sizing fixed and the
    capture in place, and read the flood's death numbers again — a
    non-empty fitting head at death with the serving truly on is the
    serve path's confession; an empty one names the leak's owner.
  - **The audit round (2026-12-01, on `feat/emo-os`):** every
    `emo_alloc` and `emo_ident_new` call site's request source is
    audited — the constants (one, three), the string paths (length
    plus one), the builder's growth (capacity times two plus one), the
    sort's buffers (count plus two), the closures (one plus the
    capture count), the clones (the count, behind the sentinels) —
    every request is at least one, and `emo_alloc(0)` does not exist
    in the codebase. The zero-header writer is therefore a store
    through a stale pointer — the use-after-serve family — and the
    hardening landed anyway: `emo_alloc` now names a zero-word request
    loudly (`a zero-word allocation`) instead of stamping a zero
    header that would stick at the freelist's head forever. The next
    round's two fronts: the stale-pointer store caught at the moment
    of the write (the console-in-critical channel problem, or the gdb
    watchpoint with a working recipe), and the strictness sweep of the
    remaining runtime stores that touch block headers.
  - **The sentinel round (2026-12-01, on `feat/emo-os`):** the two
    designed sentinels landed and both stayed silent through the
    flood's cycle: the release walk's refcount-underflow sentinel (a
    height of all ones after the fall — the double release's
    signature) never fired, and the clone paths' count-zero sentinel
    (a container cloning a zero-count source) never fired either. The
    zero-header block on the cycle's head is therefore neither an
    underflow nor a clone of a zero-count container: its header is
    written zero by a path outside the instrumented set. The
    remaining writers: an `emo_alloc(0)` caller outside the clone
    paths (the string length arithmetic adds one, but the other call
    sites' request sources are unaudited), or a store through a stale
    pointer into a freed block at the list's head. The commit lands
    both sentinels (the release walk stops loudly with the block and
    the releaser's return address; the clone loops stop with the
    tagged source word and the source block) with the serving
    disabled at the entry; the next round audits the remaining alloc
    call sites' request sources and, in parallel, answers the
    console-in-critical-path problem with a UART-independent channel
    so the instruments can finally see the write as it happens.
  - **The serving re-measure (2026-12-01, on `feat/emo-os`):** the
    clone sizing fixed, the serving came back on and the flood's cycle
    fired again — with the walk's dump reading the head as a tagged
    word pointing into **.text** (0x80203D86). A code-region word whose
    tag bits decode as a counted kind passes the retain/release
    filters (bit 31 set reads as RAM; the code bytes at its "header"
    happened to decode refcount one), so its release joined the
    freelist and the serve handed the code out as a block. The round's
    question for the next pass: who put a .text pointer into a dynamic
    slot — a return address, the spawn thunk's frame, or the death
    notice's shape — with the serve ring's log dumped at the cycle as
    the witness. The commit keeps the serving disabled at the entry
    with every instrument (the cap, the dump, the guard, the
    sentinels, the pick's validation) standing behind it, and the
    clone sizing stays fixed — the two facts survive any probe the
    next round adds.
  - **The clone-fill round (2026-11-30, on `feat/emo-os`) and the
    serving round after it (2026-12-01):** the clone fill's sizing was
    wrong twice over and is now right once: the clone's alloc request
    equals the container's count — the block is `[header][count
    words]` exactly, so a freed clone serves its own shape and the +1
    slop word that stood between every freed clone and its next
    request is gone — while the word-walk's bound stays `count + 1`
    (the elements live at words two through count; the first cut of
    this fix shrank the bound too and dropped every container's last
    element). With the serving on, the small programs ran clean and
    the floods still died, and the round's forensics answered two
    questions and closed two traps. *The answers.* The flood child's
    death dump (cursor, end, freelist head, head header —
    terminal-safe prints on their own line) read a fitting count-one
    head the walk left unserved on the first build and a head count of
    one with the serving off on the second — the leak is one block per
    message, the freed snapshot's count one against the clone's former
    request of two. *The traps.* The death dump itself
    null-dereferenced on an empty freelist (the head is zero, the
    header load fetched address zero, the trap panicked, the SBI reset
    returned, and the machine booted in a loop — fifty-seven thousand
    lines of it in one run), and the serve ring's probe clobbered `a0`
    inside the fit path, stamping the ring index into the served
    header and wrapping it to zero every sixty-fourth serve. Both are
    out; the console-from-critical path stays closed. The serving is
    disabled again at the entry (the flood's leak is the clone
    request's own history, now fixed, and needs a re-measure with the
    probe gone), the sentinels, the validation, the cap, the guard and
    the register-safe print stay behind it.
  - **Closed (2026-12-01, on `feat/emo-os`, uncommitted):** a full
    strictness sweep of `emo_riscv.ml` and EmoOS user/kernel bring-up
    uncovered and fixed every remaining blocker: (1) `emo_retain`'s
    dead branch skipped both `Array` and `Instance`; (2) `.Lrel_under`
    compared `srli` against 64-bit `-1` (switched to `srai`) and
    `.Lrel_free`'s heap-bounds guard was a tautological OR and read the
    head before masking; (3) `emo_builder_store` relied on `t5`
    surviving `emo_alloc` across serving, and `emo_arr_sort`'s copy
    loop kept `t0`/`t1` live across `emo_retain`; (4) `Tuple`/`Array_lit`
    took a birth retain without pooling in `pool_expr`/`emit_expr`,
    dynamic frames' `Let` and boxed numeric params lacked claims
    matching `Assign_var`'s barrier, `emo_atomic_rmw` omitted the
    Atomic's claim on its boxed replacement, `emo_map_keys` /
    `emo_atomic_compare_exchange` / empty `emo_builder_to_array`
    omitted birth claims, and `Bytes` clones double-claimed and left
    refcounts unmasked when sizing; (5) exact-fit (`beq`) in
    `emo_alloc`/`emo_ident_new`/`emo_alloc_bytes` stops smaller
    allocations from shrinking larger size classes out of reuse, and
    map backing frees now restore their count headers under the mask
    (and `.Lrel_map` preserves `s1`); (6) static literal cells and
    `emo_alloc_const` wear a positive `0x7FFFFFF0` marker (bit 63
    clear so raw-array `bltz` checks never misread const-region tagged
    arrays), and profile-gated IRQ macros avoid illegal S-mode
    `sstatus` CSR instructions in U-mode user/app ELFs (`emo_print_dec`
    moved into shared runtime); (7) adapter thunks retain boxed numeric
    results, pool addressing handles frame offsets >2047, `String !=`
    now negates `emo_string_eq`, early `return`/`break`/`continue`/tail
    paths unwind only currently live bindings via non-mutating
    `emit_unwind_owned` (preventing `f.ret:` from releasing
    uninitialized future locals), and `hello/main.emo`'s `greedy` proof
    escapes its boxes into an `ArrayBuilder`. Dead `emo_diag_cap` /
    `emo_diag_ring` removed. Verified: `examples/mailbox_probe` (20k
    messages across both phases) runs flat in <1s, all 27 riscv64
    examples match `expected.txt` byte-for-byte under QEMU, `dune build
    @fmt` is clean, and `projects/emo-os/run.sh` (two-boot desktop
    smoke, re-pinned to `frames 1964 1720`, 244 held vs 245 prior) is
    green.
- [x] **T18.2** — The display driver's supervisor and a flush timeout:
  `comp_supervisor`'s lineage grown onto `gpu_service` itself (the
  death hook, the restart into the same cache block), and the
  compositor's flush wait bounded, so a dead driver's lost reply
  cannot park it forever. Done when the golden grows a "kill the
  driver → it restarts → the screen recovers" beat and no wedge
  remains.
  - **Landed (2026-11-27, second round — uncommitted):** the two
    halves landed together, the protocol kept in tuple form.
    *The dispatch fix (the landmine's).* The value-word encoding read
    from `emo_riscv.ml`: a tagged word is the 32-byte-aligned cell
    home plus the tag in the low five bits (tag 0 the Int64 box — the
    word is the pointer itself, `emo_box_i64`; +8 the header, +16 the
    tuple's fields), the homes are the kernel's koff alias
    (`0xFFFFFFC0` high half) and the user RAM at and above
    `0x80000000` (bit 31 set), and the pattern tests walked any
    tag-matching word straight into `andi -32; ld 8`. The unified
    discriminator is a guard in `emit_pattern_test`'s three
    dereferencing arms (Tuple, L_int, L_string): after the tag test
    and before the walk, the word must prove its home — negative
    words read `-64` through `srai 32`, positive words carry bit 31 —
    everything else (the gate's `op<<32|caller` posts, the trap's
    death notices, every pid-tainted raw word) misses the arm and
    falls to the catch-all binding the services decode with `op_of`.
    Legitimate Emo traffic passes bit for bit; the ABI keeps every
    post's bit 31 clear, so the positive path needs no high-half
    check. The guard-alone tree rode the golden with the pins
    untouched (`frames 1925 1681` — the ledger counts block
    allocations, not instructions).
    *The restart mechanics.* The first round's single-word protocol is
    superseded, not needed: the guard made the tuple dispatch safe,
    so the mailbox keeps `(op << 32, sender, word)` tuples. What
    landed: the stop op 9 in the gpu's tuple arm (the instance's own
    return is the death, the fs stop's shape); `comp_gpu_num`
    (`koff+0x87002ff8`, the page-side truth the boot seeds and every
    restart keeps fresh); `comp_supervisor`'s gpu branch (the trap's
    comp block delivers every death notice already, the display
    bracket's arena, the reborn pid on the gate's cell and the page,
    the announce to the root, the wake tuple `op 7` to the
    compositor); the compositor's renewals (`comp_await_flush`
    returns Int64 now, the wake tuple shape-tested — the walk's own
    guard makes the test safe on any word — the flush re-sent to the
    reborn driver in `comp_compose`, `comp_cursor_place`, the mode
    fetch and the serve loop, `gpu_cur` read back from the page after
    every word). The boot drives the proof once: the stop, the reborn
    announce, `gpu restart ok`, and the desktop's first frame lands
    on the reborn driver.
    *The pins.* The restart shifts every later spawn's slot by one —
    the user-proof passes 20→21, 22→23, 23→24, heap 21→22, the fault
    beat 28→29, `frames` 1925 1681→1958 1713; the wire gains the
    reborn driver's ready line and `gpu restart ok` between the
    flush smoke and the first mount. The desk beats kept their
    values (`desk a 7`, `desk key 7 1` — the first round's `desk key
    8 1` was its own protocol's key-delivery breakage papered over,
    not a shift; the desk clients' slots do not move). The guard-era
    ride is green both legs, the traces carry one page fault each —
    the proof chain's own deliberate `addr 0x80000000` beat.
  - **The first attempt's findings (2026-11-27, kept for the
    record):** the restart exposed a pre-existing kernel-panic
    landmine — the gpu's receive dispatched its mailbox by the words'
    low-bit tags, and the gate's posts ride `op << 32 | caller`; when
    the caller's slot word ended in the 3-tuple's tag (6), i.e. the
    client's pid ≡ 3 (mod 16), the dispatch walked the raw post as a
    tuple box and the kernel took a load page fault (cause 0xd, tval
    `13<<32|0x26` — the editor's post at its shifted pid 19). The
    first round's protocol redesign (single-word words, the rect on a
    compositor outbox cell, the `gpu_serve_word` def) stalled on the
    value-word encoding and broke the desk pass's key delivery; both
    are moot under the guard.
  - **T18.4 — the desktop at boot, the terminal in emosh (landed
    2026-11-27, uncommitted).** The ride's ask, as built: the root's
    shell stage *spawns* emosh (verb 48 — a child of its own, the
    old verb 54 replace gone from this stage) and runs the desktop
    pass itself, held. The door: gate verb 66 `desk_release` (Tier C,
    the additions rule — every verb through 65 is taken), routed to
    the input service; the arm sets the one-shot release cell and the
    **sticky serial cell** in one flight, and the boot's shell stage
    flies it by its own raw ecall the moment the spawn lands — the
    release event (type 0x4552 "ER", beside "EM" and "EX") answers the
    held pass's first merged read and the era dresses, the terminal
    the shell's for its life. emosh grows the `desktop` builtin over
    the same verb (`os.desk_release()`, the extern family's newest
    member — emo_c.ml, emo_wasm.ml's raise list, emo_eval, the ocaml
    runtime, the checker's table, emo_c_runtime's `#ifdef
    EMO_GATE_EMOOS` body, the sysroot wrapper's define, and the os
    package's own def; the locks re-pinned, `just lock-refresh`'s 182
    ok). The two-lane serve, the shape the tracker called: verb 2's
    reads park in the hold beside verb 12's — **the old op 2 blocked
    the whole service inside `input_byte`, and a blocked shell read
    starved every other lane's word** — the seats split by their own
    word's op at the loop top, the byte answered the moment the UART
    ring holds one. The serial lane's ownership is two halves: the
    sticky cell from the door, and a parked verb-2 read between the
    shell's bytes — either one skips the merged stream's 0x454D heads
    (`input_entitled_for`), the lanes never crossing. And the serve
    loop's starvation guard: a parked byte seat with an empty ring
    parks the service on the device world **inside a loop that
    re-judges at every wake** — falling through to the receive would
    never re-run the judgment (a device line's wake of a receive park
    re-parks, the A11.2 rule), the seat starving behind the shell's
    typing. The exit table's expansion landed beside it (32 entries at
    `0x87002300`, the bound the append's own constant). Verified: the
    emosh era's ride dresses the era (the wire's `desktop icons 2`,
    `desktop apps 6`, the compositions' digests the golden's own) with
    the prompt alive, and the golden's two legs stayed byte for byte
    (the REPL knows none of the new paths — no verb 66, no op 2 seat
    before its own echo beat, no cell).
  - **T18.4 re-cut (2026-12-04) — the desktop at boot, the shell's
    image gone.** The emosh spawn is gone from the shell stage, and
    the ride that needed it with it: the root launches no shell and
    flies no verb 66 — it readies the Emo shell's line itself
    (`sh_init`, the banner, the first prompt) and runs the desktop
    pass, the only ride the boot has; the era's own poll (verb 67)
    serves the terminal's bytes to the desktop's line, and the finding
    below ("either emosh grows the door or the default ride mode is
    the decision's to name") is answered: there is no other ride. The
    `EMO_SHELL` build switch is gone — `emosh.elf` is neither built
    (c/build.sh), embedded (user.S's slot, runtime.S's bounds pair:
    the handoff pair at `+0x2230` stays unwritten) nor installed, and
    the boot image is five blocks the lighter for it. Verb 66
    (`desk_release`) left the gate, the shim's route table and the
    input service with its sticky serial cell: the era's poll judges
    the serial's lane by the parked verb-2 seat alone. Its caller side
    went with it: the `os_desk_release` extern (emo_c.ml, the wasm
    raise list, the ocaml runtime, the C runtime's gated body) and the
    sysroot wrapper's `EMO_GATE_EMOOS` define, which nothing else
    consumed. The legacy REPL
    ride — the bare prompt and its `desktop` word — is gone from
    hello/main.emo; the TCC ride, which rode it for its `tcc ready`
    marker, prints the marker before the desktop now. The golden's
    `feed 'desktop'` and the conformance probe's went with it, and the
    smoke fixtures' copy lists lost `emosh.elf`. The entry script's
    statements moved after its last def, their order kept: the day's
    E3002 rule (the entry script's def order is its eval order)
    refused the spawned passes' branches and the proof chain where
    they stood, between the defs they call. Verified: the images build
    in `start.sh`'s order, and a headless ride on a copy of the
    volume — the proof chain's beats fed the way `start.sh` feeds
    them — reaches `desktop icons 2` with nothing typed after `desk
    0`, `ls` and `echo` answer at the prompt, the screendump shows
    the wallpaper, the header and the dock, and `poweroff` ends the
    machine; the wire from the boot through the era's first
    composition is line for line the previous image's, the lines that
    moved being the clock's, the volume's generation, and the smaller
    kernel's (five more free blocks, the root table's address, the
    greedy pass's arena — and its diagnostic's return address, the
    hoisted call site's); a blank volume's first boot installs the
    five apps and no `emosh.elf`. A full rebuild re-hashes `main.elf`
    with nothing loaded the different: the C door's link names its two
    assembly sources by the driver's random temp objects (`cc*.o` FILE
    symbols in `chello.elf`'s symtab, twelve bytes outside both load
    segments), and the kernel embeds the file whole — the kernel's own
    link is byte for byte repeatable. The golden (`run.sh`) and the
    conformance probe were edited, not run.
  - **The proof chain is the explicit mode's (2026-12-04) — the plain
    boot takes no key.** The windows before the desktop were the proof
    chain: the user image's root ran every proof the machine grew —
    the greeting, the gate and read proofs, the filesystem roundtrip,
    the four kills, spawn/wait, the screen pass with its counter, the
    input merge, the window buffer's lifecycle, the client's kill and
    rebirth, the window shell's `alpha` and `beta` — on every boot
    before the shell stage, and the kernel's own five readers' proof
    (T3.7) waited for five bytes before it installed the apps and
    staged the image. The chain is asked for now: the **boot word**,
    one word on the user cells page's last word (`0x87fffff8` — the
    stub's and the shim's cells grow up from the page's base and never
    reach it), written before the machine starts by QEMU's generic
    loader (`-device loader,addr=0x87fffff8,data=0x50524f4f46454d4f,
    data-len=8`). The kernel reads it at its entry — zero is the plain
    boot, its readers skipped; the tag asks the chain; any other word
    is `boot word 0x…` and the poweroff — and the user image reads the
    same word at its first statement, the chain an `if` around the
    statements that were the top level's preamble, their order kept.
    `start.sh --proof` adds the device and feeds the beats; the plain
    ride waits for the icons' line alone, and `--hand` alone boots to
    the desktop with nothing to type. `run.sh` carries the device — the
    golden is the chain's own, its wire unchanged — and the gc-metal
    leg's boot carries it too (its kernel is this kernel). Verified
    headless: the plain boot on the existing volume and on a blank one
    reaches `desktop icons` in two seconds with no key typed, the
    screendump the desktop, `ls`, `echo` and `poweroff` answering; the
    proof mode's wire from `U-MODE 500500` to `desk 0` is the previous
    image's, ninety-one lines with one differing (the greedy pass's
    diagnostic return address, which moves with the image); `boot word
    0x1234` and nothing after it, the machine off; `start.sh` dry-run
    against a stubbed QEMU in all four flag combinations, the device on
    the command line for `--proof` alone. The dry run also showed the
    ride's live view of the wire noisy and racy: `tail -f "$log" -n +1`
    names two more files to BSD's tail (two errors and a header before
    every batch), and the log was truncated at QEMU's own redirect, a
    moment the tail could beat — the options now come before the file,
    and the log starts empty before QEMU opens it, the last run's wire
    never first on the terminal. The golden and the conformance probe
    were not run.
  - **Found by hand on the first plain boot (2026-12-04) — no
    pointer.** The desktop came up and the pointer was nowhere. The
    headless replay had missed it: its screendump took the desktop
    before any pointer moved, and a pointer nobody moves is a pointer
    nobody sees. The still reproduction: three QMP pointer moves left
    the plain boot's screendumps byte-identical, where the proof
    mode's each grew or lost an 11 × 17 arrow (90 pixels). The cause
    is the screen pass's second job. The pointer's drawing lives in
    the carve's sprite memory (`desktop-abi.md`), only a pass the
    carve is granted to can write it, and the one writer is
    `sprite_upload()` — called by the proof chain's screen pass alone.
    The plain boot skipped the chain, the sprite's header stayed
    RAM's zero (the physical dump at `0x86ff0040`), and the
    compositor's cursor plane looped over 0 × 0. The fix keeps the
    mechanism: the screen branch uploads the sprite first, whichever
    boot asked for it, and runs the counter only under the boot word;
    the plain boot's root spawns the pass once for the sprite alone
    (the pattern the kernel reads back at the exit is still the
    pass's last act — `screen_check` is the kernel's loud end without
    it), `screen 0x86800000 ok` the wire's one new line before the
    banner. Verified: the plain boot's sprite header is the proof
    mode's (`12 17 0 0`), each move's screendump differs by the arrow
    at the new place, the arrow seen in the crop; the proof mode's
    chain is the same ninety-one lines; a blank volume's plain boot
    the same. The lesson is in the tooling now: a desktop is verified
    with the pointer moved, not with the screendump of a desktop
    nobody touched.
  - **Found on the ride (2026-12-04) — the calendar opened over three
    apps took the kernel down.** The desktop-at-boot ride's wire ends
    at the popover's open: `comp 1636 32`, the bar's `comp 0 0`, then
    "the kernel took an unexpected trap". The fault is the
    compositor's — a load page fault in `comp_corner_pixel`, `stval`
    `0x19` — and its seat is the grant table: the seventh live surface
    (the shell's three, three apps, the popover) is the table's row six
    (`+0x2da0`), and the T18.4 follow-up's cells had been laid over
    that table — the input stash's ring at `+0x2d20` (rows four and
    five's words), its head and tail cursors at `+0x2da0`/`+0x2da8`
    (row six's id and owner), the era poll's liveness cell at
    `+0x2db0` (row six's base). `win_new` wrote the true base and the
    popover composed twice; the era's next poll poked the liveness
    cell, the base read 1, and the next composition over the popover
    read its pixels from address 1. The dump at the fault says the
    same words twice: row six `id 17 owner 1 base 1`, and through the
    three cells' addresses, `head 17 tail 1 live 1`. The input service
    wears the overlap too: its stash drain read the cursors as a
    mismatched head and tail, took row five's base (`0x…86660000`)
    for an ask, and read the dead row at `+ 0x86660000 × 8` —
    `stval 0xffffffc4ba302520`, the fault of two more replays, a
    second after the open. Deterministic on the unfixed image (gdb on
    the trap handler's two bad paths, a headless replay of the ride):
    the popover left open across the minute's turn is the
    compositor's fault every time — the bar's repaint is a
    whole-screen composition. The ring, its cursors and the liveness
    cell moved to the input ring's page past the chord's cells
    (`+0x1930..+0x19c0`; main.emo and gate.emo), the pointer's ring's
    own precedent — nothing in the tree reads or writes that stretch.
    Verified on the rebuilt image: the same replay crosses the
    minute's turn with the popover open (`comp 0 0` composed), shuts
    it and opens it again, the screendumps show the month grid over
    the apps, `poweroff` ends the machine; the boot's proof chain is
    untouched and the era's own line answers (`ls`, `echo`). Two
    findings beside it, both fixed the same day. The dead row's 256
    cells (`+0x2520` on the handoff page, to `+0x2d20`) ran past the
    screen's pending cell, the input and display services' cells and
    the grant table's first rows — only pids 0..151 lay in the free
    stretch, and a pid above them would have written those cells, not
    bits of its own; the row moved whole to the tick page's tail
    (`+0x800..+0x1000`, the tick ring ending at `+0x218`). And the
    popover's second open was not its first: `win_new` handed a run
    out uncleared (`take_run` claims, `give` links back — neither
    writes), the shut's four blocks were the next open's, and the
    panel's translucent ground and shadow (`carve_blend_at`
    composites over the word already there) painted over their own
    last frame — the frame's digest moved (`2109468233`, then
    `1116214834`) and the panel stood three to five levels lighter,
    its corners eighteen. `win_new` blanks the run before the mapping
    now, and the popover's every open is the one digest
    (`1157062189` — the first cut's own number was painted over the
    proof chain's leftovers). The shim's bad path names its seat
    before the loud end too — `kernel fault cause 0xd at 0x… addr
    0x…`, the frame's three words through a typed def of the user
    fault report's own kind, nothing dereferenced: this fault's seat
    was gdb's alone to find, and it took a dump of the grant table.
  - **Found on the way from the fork (2026-11-28):** the first fork of
    the desktop's era answered EAGAIN with the exit table long fixed —
    the diagnostic's numbers (`rows 115 room 85`) named the growth
    list: the fork's clone seats the parent's every grown row beside
    its own, and the shell's era's rows against the old two hundred
    seats refused it. The list moved past the signals' last span
    (`.emo_grow2` at `0x87048000`, the count at the head, a thousand
    and twenty-four rows), T1.4a's execargs keeping the old page's
    tail. The fork's own checks passed and the child's execvp answered
    the volume's honest `command not found` — the terminal's external
    commands live or die by the volume's contents, not the machine's.
  - **T18.4 — the design's first cut (kept for the record):** the
    pass was to be spawned *before* the emosh exec (the exec destroys
    the root's image, so the spawn must precede it) — the landed shape
    keeps the ordering but swaps the replace for the spawn: the root
    *is* the desktop pass, the child is the shell, and the race the
    design feared (the exec loader's staging buffer against the
    session's scratch writes) is structurally gone — the spawn
    completes before the first paint, the stages never overlap.
  - **Found on the way from the first ride (2026-11-27, the stock
    tree):** the exit table is eight entries (`exit_pids` at
    `0x87002120` through `exit_codes` at `0x87002160`), and the proof
    chain's boot leaves more unwaited children than that — after the
    desktop era every fork answers EAGAIN (`emosh: os: fork: Resource
    temporarily unavailable` at the shell's first external command).
    The table's size, and the reaping of the boot's own unwaited
    children, is the process service's task; emosh's side is the
    ecosystem tracker's (its M1's fork surface). Second finding: with
    the default `EMO_SHELL=1` the boot foreground is emosh, and emosh
    has no `desktop` door — the command is the Emo REPL's own, and no
    `desktop.elf` rides the volume — so the default ride cannot open
    the desktop at all; `EMO_SHELL=0` keeps the REPL whose `desktop`
    word opens it. Either emosh grows the door or the default ride
    mode is the decision's to name; the ride's own beats assume the
    REPL.
- [x] **T18.3** — The ten-minute soak: QEMU beats drive the loop —
  drag, open and close, the launcher, the editor, the clipboard —
  under both transports. Done when both run green: no `heap gone`, no
  wedge, a flat frame ledger.
  (landed 2026-12-07, branch `feat/pass-all-tests`) **`soak.sh` drives
  the plain boot's desktop era under both timer transports — the
  launcher's search launching the counter and the editor, the editing
  kernel's keys, the clipboard's chords, the calendar, the pager's
  slides, the notification panel — each transport for ten minutes
  (`SOAK_MINUTES`), the gate fourfold: no `heap gone` past the era's
  start, no beat the wire never answered (the wedge), the transports'
  own ecall proofs (the legacy boot's SBI re-arms, the sstc boot's
  single poweroff ecall), and the frame ledger's quiet baseline — the
  desktop's `frames <taken> <given>` line, one per twenty-fourth wake
  of the desk loop (the gate's verb 68 answers the two counters; the
  line rides the console's stager), sampled at each cycle's end and
  bounded by the holds the cycles explain: two and a half blocks a
  cycle (the two execs' handoff pages, the notification history's
  row). Both transports green: nineteen cycles each, the baseline
  270 → 310 (growth 40, the holds' own model), 49,639 supervisor
  ecalls on the legacy boot and exactly one on the sstc boot, no
  `heap gone`, no wedge, the machine's poweroff on its own. The seat
  the churn found first: the compositor's instance had been spawning
  on whatever run word the last arena bracket left — the services'
  four blocks — and the churn spent it by the sixth cycle, the
  supervisor's restart self-healing the desktop while an app mounted
  beside the death lost its session; the compositor's own bracket
  (`frames.arena_for_comp`, the largest honest run up to 48 blocks,
  the display driver's precedent) seats every restart honestly now.
  The wall the seat cannot move is the runtime's value-kind leak, the
  debt the profile's comment carries: twelve minutes of pure
  panel-and-slide churn spent the root's 32 MiB after the comp's wall
  was seated (`CHECK.md`) — the ten-minute soak's window is green
  inside that margin, the reclamation round is the tracker's next
  word. **2026-12-20:** that word is written — the runtime counts the
  kinds now (TOFIX T-14, `CHECK.done.md`): a String literal is a
  static cell, a built String or a numeric box is born with a claim the
  frame's pool holds to the statement's boundary, and the same
  panel-and-slide churn holds the desk's arena flat where the HEAD
  compiler's image spent about 0.4 MiB a minute of it. The
  desktop-era window has no drag of its own (the drag lives
  in the window-shell era, once per proof boot); the soak loops the
  interactive vocabulary the desktop era actually has.**

## Step 19 — the terminal (the desktop's M38, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-12-08, on `feat/modern-emo-os`: the desktop's planned
M38 — the session's window — as the modernization route's first
capstone. The kernel's half landed ahead of its consumer: the pipe's
watch (the wake the fork-shaped rung will ride) and the spawn's
binding copy (the spawn as the boot pass's own fork).

- [x] **T19.1 — The terminal window: the line as the image's own
  session.** The line left the boot image as its own corpus
  (`emo/shell`, staged from `projects/emo-os/shell`, hello's `shell.`
  references unchanged through the import) and grew the output's
  third route: the write the terminal's probe names the paper for —
  `route_grid` — lands in the corpus's ring (`out_take` the drain),
  the console and the pipe-at-fd-1 the other two. The terminal
  (`terminal.elf`, a disk ELF installed the apps' way, exec'd by the
  REPL's own command) is the corpus's grid over the machine's own
  line: the mono face at 16 pixels, the bounds off the strike's
  metrics, the seat's raw keys feeding the line one byte at a time,
  the update's key beat draining the ring into the grid — `type`
  said, the window answered; the `exec` word spawns its children the
  desktop's way (their console bytes the serial line's, the record's
  gap), `poweroff` ends the window's session, `Ctrl+Q` the loop. The
  hosted twin scripts the corpus's Quiet through the golden's own
  shorthand (the bare type word), thirty-six frames the gate folds to.
  The kernel's surface under it: verb 69 `pipe_watch(fd)` — the
  caller becomes the pipe's one watch, a write that lands bytes
  posting a ready event (`0x5052`, the fd above the pipe's id) the
  input service answers for the held reads beside the exit ring's own,
  whatever window holds the focus, the events on the pipes' seventh
  page, one pending seat a watched fd (A38.2) — and the spawn's binding
  copy (the ends the caller holds are the child's), the fork's own
  precedent. Both answered their consumer, the fork-shaped rung: the
  fork's caller side is the compiler's `fork_self` now (the A38.2
  record below), and the spawn-as-boot-image rule (T6.2's global
  table) stands for exec'd callers.
  - **The in-place child's streams (2026-12-26, the TOFIX T-46
    round):** the exec doors that start a new process (verbs 24 and
    48) copy the caller's pipe ends on 0..2 to the child, and the
    terminal's in-place session holds one pipe with fds 1 and 2 bound
    to its write end and the read end watched — an `exec` child's
    stdout and stderr fold into the grid on the ready event, the exit
    event leaving the pipe to the watch. `run.sh` pins the `pipechild`
    drain (`drain 14`) and the window's fold (`frame 2891134523`) with
    the bytes never on the serial log (`CHECK.done.md`'s entry).
  - **The wheel's route (2026-12-26, the TOFIX T-47 round):** the
    pointer driver's relative wheel events (type 2, REL_WHEEL 8 and
    REL_HWHEEL 6) ride the focused window's stream as the seat's
    share — `pointer_ring_stream_head` and the gate's verb-67 poll
    leave them to the focused reader while the ground's poll drops
    them — and the terminal's grid reads them as its scrollback
    offset. The line's caret kernel, the grid's history ring and the
    SGR subset landed beside it (the desktop's A38.3 record); the
    T-47 round's terminal beats re-pin the ledger pairs
    (`frames 3101 2809` default, `frames 3487 3192` dash).
  - **The window's power-off (2026-12-26, the TOFIX T-48 round):** verb
    71 `poweroff()` ends the machine through the root's exit route (the
    DMA proof, the frames account, the SBI poweroff) for the panel's
    owner, the root pass, or the focused surface's owner — a background
    caller is reason 3; the shell corpus's `poweroff` command calls
    `syscall.poweroff()`, so an in-place terminal window's word ends the
    machine instead of closing the window, while the boot pass's line
    (root) and the M40 Control Center's future row own the same route.
    The dash child session keeps dash's command set (no `poweroff`).
    `run.sh` ends the default build by typing `poweroff` in the window
    (the dash build keeps the REPL's); the default ledger pair re-pins
    `frames 3316 2827` (dash stays `frames 3487 3192`).
  - **The terminal's dock tile (2026-12-26, the TOFIX T-49 round):** the
    boot's dock grew its fourth app slot (`terminal.elf` in the names
    table, pids +24, `desk_running_mask` bit 8, the exit walk's slot 3,
    `desk_slot_of` to four, the press table's fifth tile `t`), the
    metal's icon twins the terminal mark (index 4), and `run.sh`
    launches the terminal section by pressing the tile with the dock's
    moved coordinates and pins the terminal-dot strip (`dock_line 11`);
    the hosted desktop golden's five-tile dock and eleventh frame
    landed beside it. The ledger pairs stand (`frames 3316 2827`
    default, `frames 3487 3192` dash).
  - **The closed window's restoration (2026-12-26, the TOFIX T-50
    round):** the close's own composition (`b4d4974a`, op 24) leaves
    the closed rect and its pad exactly the wallpaper formula — the
    desktop wallpaper covers the mode, `comp_clear` is skipped and the
    blit is a word copy — so `run.sh`'s `apps_is` drops its freed-rect
    skip (closed windows cast no shadow and are checked against the
    wallpaper like the rest) and the terminal section restores the
    immediate post-close full-mode walk (`.termout.ppm`).
  - **The launcher keyboard beat's anchor (2026-12-26, the TOFIX T-51
    round):** boot 2's one-time launcher timeout (`panel key 20` never
    delivered) was not a wake loss: the beat's absolute
    `comp 680 772` target of 10 had already been met by the first
    panel (12 comps from its two y=772 spring frames and key/close
    frames), so `sendkey t` could race the reopen click and feed the
    shell line instead of the panel. `run.sh` counts `motion spring 8`
    from a pre-press baseline, awaits the click's fresh spring line,
    then counts `t e r m` from that settled comp baseline. The tick
    wake sweep is untouched; `run.sh` exits 0 on both builds and
    boots from a blank disk, the ledger pairs standing (`frames 3316
    2827` default, `frames 3487 3192` dash).
  - **The kernel heap's lever (2026-12-08):** the two embedded images
    spent the third resident's margin — the editor's image run
    refusing at `take_run 129 no: 339 118`, the pool's base this
    image's bss end and the terminal's 911 KiB plus the session's
    first cut riding the kernel's rodata. A14.3's arithmetic taken
    further: the kernel heap's live users are the root's bump (a few
    KiB) and the const region at its top, so 32 MiB → 4 MiB and the
    region grows by the 437 blocks the desktop's next surfaces are
    the consumers of.
  - **The fork's caller side, and the watch's one seat (2026-12-08,
    the desktop's A38.2):** the language's `fork_self` builtin lands —
    `emo_riscv`'s `emo_fork_call` spills the callee-saved set, hands
    the saved sp and the resume label to verb 52, and the child
    returns through the same epilogue with 0 (the handoff page's
    `0x87fff090` recipe the way home) — with `syscall.fork` the typed
    wrapper. The watch coalesces to one pending seat a watched fd:
    the reader drains the whole ring on one event, so a second seat
    would wake a read the drain has already emptied; the ring's
    overflow still drops a *different* fd's newcomer. The desktop's
    dash session is the consumer; its metal ride's pins were captured
    in the TOFIX T-45 round (2026-12-26) — the forks now run from an
    Emo caller on an image-run stack and arena words, dash's prompt and
    the terminal's echo are the child session's drain counts, and
    `run.sh` branches on the serial's dash.elf install line
    (`CHECK.done.md`'s entry).

**The photo wallpapers and the desktop's picker (2026-12-09, uncommitted).** The machine's wallpaper became a choice: the two photos in `projects/emo-os/wallpapers/` (beijing, dark-road) converted at build time to the volume's `EMOWALL2` files — a header of three words (the magic, the display mode the v1 check keeps, the decode's scale above the palette's count), a 256-color palette, one index per 960×540 source pixel, the decode expanding each to a 2×2 block (`gen-photo-wallpapers.py`, the sips/BMP road Pillow's absence keeps, Bayer-dithered, deterministic) — embedded in the kernel beside the wallpaper's art (`user.S` blobs p1/p2 at the handoff page's 0x…22d0/d8) and installed at the first boot the art's way (`install_photo`, the install train's tolerant tail: a volume with no room for the photos is the skip's line, not the machine's end). The volume grew 4 → 8 MiB (`run.sh`'s dd, `start.sh`, `soak.sh`, the how-to's two languages; the fs's free map the disk's own answer, 256 words under the cache's 3584-byte gap), `start.sh` refuses a smaller old volume by name, and the smoke's counts follow (`files 9` / `files 10`, the install lines and the ls's window widened for the two new names). The shell's side (`hello/main.emo`): the choice file `wallpaper.choice` the boot's first read (the picker's verdict the volume's own — a candidate's 519,448 bytes read whole into the scratch's free tail at 262144, the header's magic/mode/scale/palette checked, the accent cached once per load), the decode's, the chrome row's and the accent's branches on the format word (`wall_fmt`), the candidates enumerated off the existing listing (`.rle` suffix, the machine's own file and the choice file hidden from the icons' view), and the two faces — the right press's menu (BTN_RIGHT 273, the bare-desktop predicate the left press keeps, no kernel change: the era poll already hands the buttons to the shell) and the picker's dialog (the candidates' thumbnails sampled 3×3 into the panel's cells, the selection's ring, the OK applying the choice — load, choice-write, wallpaper+chrome repaint, view refresh — and booting back into it). The shared painters live in `emo_desktop`'s new `emo_wall.emo` module (the package main's re-exports the consumers' doors, the nine-parameter wall the packing keeps: the row's dims and the source's span one word each); the golden grew the v2 fixture (a four-color palette, an 8×6 source), the decode's, the row's, the accent's, the thumb's and the two faces' digests (`wframe`/`wrow`/`wacc`/`wthumb`/`wmenu`/`wpick`/`whit`/`wgeom` — the dock's ten `frame` lines untouched), the accent's answer hand-checked (0x30B8C8 → 0x37D5E8 at the ink energy). Both images build; the metal's ride is the user's to drive. The ride's two finds, both fixed and re-ridden: the thumbnails' walk carved at the cell's width for the panel's stride (the sampled pixels sheared into a band over the title, the cells' papers the only paint left — the carve's width the panel's own `wpick_w` now), and the closed dialog a ghost — the display service's win_close freed the row and composed nothing, the walk's prune repainting only at a composition nothing scheduled (the calendar's close never showed it, its `desk_chrome` present the covering compose; the picker's apply closes last). The kernel answers with the close's vanish: the display service's win_close posts the compositor's op 24 after the row's release (the pointer notice's `gate_post` shape), and the compositor's op 24 prunes the dead entry, marks its painted rect the damage and composes — the disappearance on the display, every popover's close the compose's own (the menu's, the launcher's, the lock's, the toasts'). The vanish is silent on the wire; the ride's screendumps are the before/after.

**Updated 2026-12-28 (the emo-ui CHECK round):** the picker's arrow keys
now move the selection (`wpick_move` in `emo_wall`, Left/Right enter at
their end and clamp at the row's ends, `wpick_byte` accepting the key
codes); the thumbnails gain a second generator pass (`<name>.thumb.rle`,
scale 6, a 320×180 source) embedded and installed beside each photo
and painted 1:1, with the photo's 3× sampling the fall-through; and
the icon repaints under the photo art decode only the dirty cells or
the old icons' bounding box from the source (`desk_wall2_decode_rect`,
`desk_wall_repaint_cells`/`desk_wall_repaint_view`) instead of the
full 518K-block decode, the output pixel-identical. The desktop's bare
click and right press also test the exported stack (T20.2).

## Step 20 — the chrome's kernel half (M39, with [`projects/emo-desktop`](../../emo-desktop))

Opened 2026-12-09, on `feat/modern-emo-os`: the desktop's planned M39
— the chrome's behavior — as the plan list's P3
([`docs/unkernel-plan-list.md`](../../../docs/unkernel-plan-list.md)).
The kernel's half is three pieces the desktop's tasks ride: the
resize verb and its event (T20.1, landing ahead of its consumer the
Step 19 way), the stack's export to the shell (T20.2 — the
per-window occlusion want CHECK.md named), and the `sys_stats`
family (T20.3, the top bar's meters' ground). The kernel heap's 437
reserved blocks (T19.1's, "the desktop's next surfaces are the
consumers of") are the resize runs' first takers.

- [x] **T20.1 — `win_resize` and the resize event (emo-desktop M39,
  A39.1, landed 2026-12-10).** Verb 70 — toplevels only, the grant's
  owner's authority (the caller's space word the remap's table; the
  panel's cross-grant shape the named follow-up, the per-pid space
  cells' own) — the compositor's op 25 (the seats' mod-32 decode the
  op's bound, 24 the close-vanish post's): the new run the allocator's
  win_new path (`take_run`, the fresh run blank), the stack entry's
  run/size words swapped, the client's table remapped (the leaves out
  before the blocks go home, T9.3's half, the new run mapped at the
  identity), the old∪new damage marked (the painted record's pad the
  old's, the row's sizes at the walk's scale the new's), the compose,
  the win_new-shaped answer — the new base's frame number above the
  grant, the grant the surface keeps, the format and the scale and
  the shape the declaration's keeps. The resize event 0x5253 ("RS")
  on the merged stream to the resized surface's owner's held read —
  the events on the comp page's ring past the clipboard's length
  cell, the exits' and the pipes' side-channel words' own shape
  (push, the held-seat scan, the serve's loop top, the parked
  receive, the yield's for-held), the grant in the code field, the
  new size packed `w << 16 | h` in the value. The refusals by role,
  by grant, by size. **The ride's find, fixed the same day:** the
  trap shim's op-112 route was dead code — the notification shape
  test ate the ring carrier's number and the compositor's unclaimed
  move slot answered every verb-12 ask a lane seat's `-4` (the
  probe's read's refusal the M39 ride's diagnostic named) — the
  check rides before the shape test now. The wire probe asserts the
  self-resize's answer and comp lines, the event read back, the
  refusals by name, and the restore's re-map (the pattern's sum back
  at `comp 16 32 2015241062`); the terminal's re-flow's fold pinned
  (`4012110795`). `syscalls.md`'s row 70 and the event's paragraph,
  `desktop-abi.md`'s "The resize" (both languages). The docs and the
  metal's grade: the desktop tracker's A39.1.
- [x] **T20.2** — The stack's export to the shell: the query that
  names the stack's windows (grants, pids, sizes, positions) — the
  per-window occlusion test CHECK.md's want, the dock's stacks'
  ground (A39.3's). **Landed 2026-12-28 (branch `feat/fix-bugs`, the
  emo-ui CHECK round):** verb 72 `win_stack(buf, cap)` answers inside
  the gate from the compositor page's live stack — 64-byte records
  (grant, owner pid, absolute x/y, painted w/h, role, flags: bit 0
  hidden, bits 8..11 workspace), dead grants and orphaned children
  skipped, the root or the wallpaper's owner the caller. `syscall.win_stack`
  wraps it; the desktop's bare-desktop click and right-press menu skip
  visible toplevel rects (hidden and other-workspace ones excluded), so
  neither selects through nor opens the wallpaper menu over a window.
  Docs: `syscalls.md` + zh, `desktop-abi.md` + zh, `docs/stdlib/syscall.md`
  + zh.
- [ ] **T20.3** — `sys_stats`: the packed ledgers (the allocator's
  blocks taken and free, the uptime, the processes' count) — the top
  bar's meters' verb (A39.5's); a meter the kernel cannot measure
  truthfully is absent, never estimated (D15).
- [x] **T20.4** — The desktop-era press-at delivery to an
  application's seat after compositor state changes (emo-desktop
  M39, A39.2's ride, found 2026-12-10): the presses' press-ats
  reached the terminal's read before the seat's first maximize
  toggle (`stream press 38` twice, the probe data the ride's
  diagnostics took), and stopped after it — the pointer ring's
  pushes continue (the button's down, the moves, the press-ats),
  the input service's stream takes do not, the second toggle's wire
  word times out. The serve path's next probes: the era poll's drain
  of the chrome-share moves against the app's press-at at the ring's
  head, and the toggle's compose/present's effect on the held reads'
  judgment. The delivery's own A9.1-era shape (the desk pass's
  windows) stands; this is the desktop era's app-window presses'
  first test. **Complete — fixed in `5211a402` (2026-12-12), verified
  and closed 2026-12-24 (TOFIX T-15):** `seat_maxed` replaced the
  `seat_scale == 1` branch test (a 960-wide maximize keeps scale 1),
  left-button releases joined the stream's share while an app window
  holds focus so the seat's drag disarm hears the lift, and the ride's
  restore presses moved to the maximized bar (`abs 9901 7282`) instead
  of the bare wallpaper at the old bar's place (a background press
  steals focus to the wallpaper). Verified on `4ca7e3ea` (reproduced:
  `seat max 1` twice on a second bar double-click) vs `5211a402` and
  HEAD's sources (`seat reset` 3/3 each), and a full unmodified
  `run.sh` on `5211a402` exiting 0 on both timer transports with all
  A39.2 beats and goldens green; full record in `CHECK.done.md`
  (TOFIX T-15). **HEAD compiler confirmed 2026-12-24 (T-57 round):**
  after the riscv64 native `Check_arg`, `write_max`, T-57 physical
  arena-domain, press-position packing and relative-count `run.sh`
  anchors landed, unmodified repo `run.sh` from a blank 8 MiB disk
  exits 0 on HEAD's own compiler on both timer transports (1222 s,
  `_build/t15-verify/smoke-head-20261224-144138/run-sh.log`), every
  A39.2 beat and golden included.
