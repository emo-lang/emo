# Raw memory — `peek`/`poke`, volatile by definition

## The decision

`peek8` / `poke8` / `peek64` / `poke64` join `core` as free functions —
the `fence()` precedent: bare names, no import, no wrapper type. They are
volatile by definition (settled with the atomic memory model,
2026-10-25): never elided, never reordered against each other. The
surface settled the same day: two access widths, the byte lane and the
word lane, and an admission rule that keeps them freestanding-only.

The demand is EmoOS: the 16550A UART is driven through its registers at
`0x10000000`, frames and page tables are words in raw memory, and the
kernel owns every address on the machine. The construct is raw memory
itself — the untyped-memory discipline the kernel's design already
names — given a checked surface instead of an escape hatch.

## The surface

| Builtin | Signature | What it does |
| --- | --- | --- |
| `peek8(addr)` | `Int64 → Byte` | a volatile byte load, read unsigned (0–255) |
| `poke8(addr, b)` | `Int64 → Byte → Void` | a volatile byte store |
| `peek32(addr)` | `Int64 → Int64` | a volatile 32-bit load, zero-extended |
| `poke32(addr, v)` | `Int64 → Int64 → Void` | a volatile 32-bit store; the value must fit 32 bits (0–4294967295), the loud end otherwise |
| `peek64(addr)` | `Int64 → Int64` | a volatile word load |
| `poke64(addr, v)` | `Int64 → Int64 → Void` | a volatile word store |
| `sfence()` | `→ Void` | the address-translation fence: the whole TLB, every address space (EmoOS T8.5) |

The translation fence joined with EmoOS T8.5 (2026-10-31), the window
buffer's demand: a page table a `satp` names — a window buffer's run
mapped into its owner's table after the spawn — owes the hardware the
flush before its walks may be trusted, the same discipline the `satp`
switch's own fences keep for the writes they make. The spawn-time build
owes nothing: it writes a table nothing walks yet. The instruction is
`sfence.vma zero, zero` — the whole TLB, every address space — and the
target rule is the family's: a target admits `sfence` iff the program
owns the address space (the per-target matrix below carries it with the
lanes).

The 32-bit line joined with EmoOS T7.1 (2026-10-30), the virtio-blk
driver's demand: MMIO registers are four bytes, and neither of the two
widths can express one — byte writes are separate register accesses
(each byte offset is its own register, and unmapped offsets fault the
device), and a 64-bit write would touch the neighbor register. The
line is decoupled from the `Int32` arithmetic type, which stays
deferred until it earns its own place: the value's width is guarded at
runtime — there is no `Int32` type to carry the guarantee — the same
loud-never-silent rule `Byte.from_int64` keeps.

The rules the table sits on:

- **The width rides the payload type.** A `Byte` *is* eight bits and an
  `Int64` *is* sixty-four: there is no extension question to answer and
  no truncation to perform — the value that crosses is the value that
  fits. The byte lane reads unsigned, the MMIO-natural reading; a
  register's high bit survives as 128–255, not a negative number.
  Conversions are the existing, explicit ones: `Byte.from_int64` (0–255
  checked, out of range is a loud error), `Int64.to_byte` (the low
  eight bits), `Byte.to_int64` (widening, always safe).
- **`poke` answers `Void`.** A raw-memory read-modify-write is not a
  construct — `peek`-then-`poke` cannot survive an interrupt between
  them, and no fence changes that (the atomics note says exactly this).
  Answering the previous value would invite the pattern; answering
  nothing keeps the refusal honest. The synchronized form of a
  read-modify-write is an `Atomic` cell.
- **The address is exactly what the hardware sees.** `Int64`, no
  validation, no provenance — a raw physical (later virtual) address.
  A bad address **traps**: before the kernel installs its trap vector
  the trap is the firmware's reset; after (EmoOS M2) it is the kernel's
  trap path. That is the machine's defined behavior, named, not waved
  off as undefined.
- **Alignment and endianness are the caller's discipline.** MMIO
  registers are naturally aligned by bus protocol; memory is
  little-endian on the machine. No checks, and no byteswap construct —
  bit masks are the programmer's job, the discipline the kernel's
  design already declares.
- **Byte arithmetic keeps the family rule.** `Byte` operands wrap
  modulo 256, unsigned, identically on every target — the rule the
  hosted targets already run. Bitwise work stays in-type
  (`peek8(lsr) & 32B`); mixing widths refuses, as it does everywhere
  else, and `.to_int64()` crosses when the arithmetic wants to be wide.

The width set is deliberately `{8, 64}`. The 32-bit lane waits for
`Int32` — its surface is already settled (`docs/numeric-width.md`), and
when it lands, `peek32 : Int32` / `poke32(addr, v : Int32)` is the
honest shape for the first consumer (virtio MMIO, EmoOS T7.1). A 16-bit
lane has no consumer on the roadmap and is not built speculatively.

## Volatile — what the rule means

- The six builtins are never elided and never reordered against each
  other; `fence()` widens that pairwise rule into a full barrier over
  ordinary and volatile accesses alike (the atomics note's contract).
  Nothing makes a `peek`-then-`poke` pair atomic.
- On `riscv64` each builtin is one load/store instruction (`lbu`, `ld`,
  `sb`, `sd`) — in a runtime helper for dynamic bodies, inline at the
  raw address in a typed body since EmoOS T2.3 — emitted in program
  order. A backend with no optimizer keeps the rule by construction.

## The per-target matrix

| Target | `peek8`/`poke8`/`peek32`/`poke32`/`peek64`/`poke64` |
| --- | --- |
| `riscv64` | admits — the volatile access helpers in the generated image |
| interpreter, `c`, `ocaml`, `ts`, `wasm`, `beam` | refuse by name at check time (E4028) |

The principle behind the rows: **a target admits `peek`/`poke` iff the
program owns the address space.** On a hosted target the runtime's heap
belongs to the host — tag bits, collectors, moving or not — so no
address the program could name is honest to read through, and a program
has no in-language way to obtain one in the first place. The atomics
no-op precedent does not carry over: an atomic no-op is exact because
nothing runs concurrently; a peek no-op would have to invent a value —
a silent fallback. Refusing is the honest row, and the rare hosted case
that truly needs raw C has `foreign def` already.

The names are the language's on every target, admitted or not: no def of
a program takes one — not a method, a `const`, or a `var` either. The
checker answers E4023 at the declaration (docs/reserved_words.md).

The dual-run harness (EmoOS T3.8) is unaffected by construction:
devices sit behind structural interfaces, the fake devices implement
those interfaces under the hosted interpreter, and interpreter-run code
never spells a `peek` — the named refusal enforces the seam instead of
trusting discipline.

## The Byte lane on riscv64 (what landed with this note)

The riscv64 value model gained the `Byte` immediate — immediate kind 3
in bits 3:1, the byte in bits 11:4 — completing what every hosted
target already carries: byte literals (`32B`), in-type arithmetic
wrapping modulo 256, comparisons, `to_string`, and the conversions.
Gaps that stay named rather than hidden:

- A `Byte` whose static type the IR lost — the result of a type-level
  method call, a module-level `const` read — reaches the dynamic
  dispatch, which answers only `to_string` on a Byte immediate and
  fails loudly. Parameters, locals, and ordinary expressions carry
  their types; bind before calling.
- `Bytes` buffers remain refused on riscv64: no consumer yet, separate
  work.

And the scheduled cost, paid off: in the dynamic value model each
`peek` allocated a boxed cell — the exact cost Stage B existed to
remove, and EmoOS T2.3 removed it. A fully typed body (the kernel's
shape) lowers each access to its one inline volatile instruction: an
MMIO read allocates nothing, and a polling loop burns registers, not
heap. Dynamic bodies keep the helpers and their per-read cell. The
goldens: `examples/peek_poke`'s `burn` def reads one byte four million
times — 128 MiB of cells if a read still boxed, past the 96 MiB heap —
and prints the checksum.

## What this closes

`xv6.md` named volatile access and barriers among the theoretical
blockers for an operating system in Emo; the atomics note answered the
barrier half, this note answers the volatile half. Landed 2026-10-26
with EmoOS T1.8. The goldens: the QEMU corpus `examples/peek_poke` (RAM
roundtrips on both widths, the little-endian byte picture, the Byte
arithmetic family, the 16550's line-status register read byte-wide —
0x60, the reset value) and a refusal golden per hosted target, each
naming E4028.
