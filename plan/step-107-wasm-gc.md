# Step 107 — The wasm runtime speaks WasmGC

**Milestone:** M47 · **Prereq:** steps 21–22 (decoder, validator,
interpreter), step 75 (the package), step 88 (the WASI host) ·
**Status:** in progress (2026-12-07) — T107.1–T107.5 and T107.8
landed; T107.6 short of its proof — the compute-heavy examples too
slow under the runner, none crashing since its call stack became the
machine's own — and T107.7's GC text now dumps through the reference
parser (T-32), its lists waiting on the package's side.

`emo build --target wasm` emits a WasmGC core module that imports its
runtime doors from an `emo` host module; the Emo-written `wasm`
runtime decoded neither. `projects/emo-wasm` therefore failed on the
compiler's own artifact at the first typed reference type — reported
as `malformed type section at byte 31`, a verdict about a well-formed
module — and, past that, would have link-refused twenty `emo.*`
imports. This ring closes both: the runtime grows the garbage
collection and typed function reference proposals as merged into
Wasm 3.0, and the package carries the `emo` host. The documented exit
sign — "when it lands, the runtime runs the output of `emo build
--target wasm`" — is the acceptance.

## Decisions

- **The bar is the merged core spec.** The reference types, typed
  function references, WasmGC, and tail calls land as one: recursion
  groups and sub types, struct/array/func composite types, packed
  fields, the `0xFB` instruction family, `call_ref`,
  `br_on_null`/`br_on_non_null`, `ref.eq`, `ref.as_non_null`, the
  extended constant expressions, and the three `return_call` forms (the
  wasm emitter lowers every tail position to one of them, so they have
  a consumer). Exception handling (the `exn` heap types among them),
  SIMD execution, threads, memory64, and multiple memories stay out —
  no consumer names them; the GC corpus's vector-array modules do
  decode and validate the `v128` value type and `i32x4.extract_lane`.
- **A type is its closed recursion group.** Every defined type gets a
  canonical id from a process-wide registry: two defined types are the
  same type exactly when their recursion groups' closed forms are
  syntactically equal, and `dt1 <: dt2` holds by that identity or by a
  declared supertype chain. The declarative rule needs no "unmarked"
  relaxation — there is none in the spec — and it is what makes two
  same-shaped struct types one type, the iso-recursive equivalence the
  compiler's `$vchar` trick already leans on under V8.
- **The value model stays `(kind, bits)`.** A struct is `(0x6B,
  address)`, an array `(0x6A, address)`, an i31 `(0x6C, value)`, a
  null `(0x71, -1)`; funcref and externref keep their encodings. The
  kind byte is the abstract heap type's own byte, the convention the
  two MVP reference kinds already follow. An embedder's externref
  internalizes as the host reference `0x75`; `extern.convert_any`
  wraps an internal reference in a tagged extern payload so that the
  round trip is the identity.
- **The GC heap is one byte arena that only grows.** Structs and
  arrays are appended at the arena's top and never released — the
  module and instance handles' precedent ("nothing frees them").
  Packed fields pack; every other field or element is a 16-byte
  `(kind, bits)` slot, so a field read is one arena load.
- **Constant expressions evaluate through the machine.** Global
  initializers, element items, and segment offsets are instruction
  sequences; the interpreter walks them like any body, so
  `struct.new` and friends in a global initializer cost no second
  evaluator. The hand-coded `eval_const` retires with it.
- **The machine owns the call stack.** Frames and open blocks live in
  byte arenas the package grows, not on the host's stack: a wasm
  program's depth is bounded by the package — 262,144 frames, 524,288
  open blocks, 16,777,216 operand slots — and a call past a bound is
  the trap `call stack exhausted`, on every target alike.
- **Reference locals default to null.** The interpreter initialized
  every local to `(type code, 0)`, which reads a funcref local as
  instance 0's function 0 — latent in MVP, where no corpus case reads a
  default reference local. Non-defaultable locals carry no value until
  set, and the validator tracks their initialization.
- **The `emo` host is a built-in host of the package.** The twenty
  doors ride `internal/emo_host.emo` over the os, file, `rand`, and
  `time` doors, the `spectest` and `wasi_snapshot_preview1` precedent:
  the host needs the importing instance's memory and multi-result
  imports, both internal to the package, and the runner stays a thin
  CLI. The module is not `emo.emo` — `emo` is a reserved word. The
  explicit host table still resolves first, so an embedder may override
  any door. `wasm_host.mjs` is the reference implementation;
  `float_str` spells through `Float64.to_string()`, and since the
  host's `g6` walks the exact decimal expansion, the interpreter, the
  `c` and `ocaml` targets, the host, and `projects/emo-wasm` spell a
  float alike — a sixth-digit tie to even included.
- **Out of this ring:** collection (the arena grows for the life of the
  process), the WASI 0.3 component shape (`--wasi`), and the wasm
  target's emitter.

## Scope

### In

- `stdlib/registry/wasm/0.1.0/internal/types.emo` — new: the type
  codes, the canonical registry, recursion-group decoding, subtyping,
  composite-type matching, the per-module type context.
- `stdlib/registry/wasm/0.1.0/internal/heap.emo` — new: the GC arena.
- `stdlib/registry/wasm/0.1.0/internal/emo_host.emo` — new: the host.
- `stdlib/registry/wasm/0.1.0/internal/{reader,model,instance,store,value}.emo`
  — the general value types through every site, the new instructions
  in the shape decoder, the validator, and the interpreter; the
  constant-expression walker; linking by subtyping.
- `stdlib/registry/wasm/0.1.0/wasm.emo` — the new kinds in
  `kind_name`; the value codec's reference words.
- `projects/emo-wasm/` — nothing beyond docs: the host rides the
  package.
- Fixtures, the GC conformance corpus, the docs (EN + zh).

### Out

- Exception handling, SIMD execution, threads, memory64, multiple
  memories, custom page sizes. The GC corpus's vector-array modules
  still decode and validate `v128` and `i32x4.extract_lane`.
- A public surface for constructing GC values from the host (a struct
  accessor, an `as_i31`) — the corpus runner's codec is the only
  consumer; it grows words, not API.
- Re-vendoring the MVP corpus: its pin stays; the GC families are
  additive at a second pin.

## Tasks

- [x] **T107.1** — The type model: valtype/reftype/heaptype codes,
  the canonical registry, recursion groups, subtyping, composite-type
  matching, the per-module type context; every value-type site reads
  the general forms.
- [x] **T107.2** — The decoder's instruction shapes: `ref.null`,
  `ref.func`, `ref.is_null`, `ref.as_non_null`, `ref.eq`,
  `br_on_null`/`br_on_non_null`, `call_ref`, the `0xFB` family.
- [x] **T107.3** — The validator: the subtyping-aware operand stack,
  the new instructions, local initialization, constant expressions,
  the module-level rules (a function's type index expands to a
  function type, typed tables, elements, globals).
- [x] **T107.4** — The interpreter: the arena, the instructions and
  their traps, `call_ref`, constant expressions through the machine,
  linking by subtyping, reference locals default to null.
- [x] **T107.5** — The `emo` host: the twenty doors on the importing
  instance's memory, the multi-result ones included.
- [ ] **T107.6** — The proof: a hand-encoded GC fixture, and the
  compiler's own artifacts — hello world, then the wasm golden
  examples — byte-identical under `projects/emo-wasm` and the Node
  host.
- [ ] **T107.7** — The conformance corpus: the function-references and
  GC families vendored from the testsuite (a second pin beside the
  MVP's), nothing pending. The generator landed (T-32):
  `devtools/vendor-wasm-spec` reads the GC text through
  `devtools/wasm-spec-dump.ml`, built on the reference interpreter's
  own parser, and at the second pin the families dump to 327 cases and
  933 run commands. The function-references half passes on `c`; the
  GC half's 16 decoder/validator verdicts, the canonical registry's
  arena-boundary crash, and the run-list codec's GC reference words
  are fixed (`CHECK.done.md`); the second-pin families await vendoring.
- [x] **T107.8** — The docs: this plan, `plan/README.md`'s row,
  `docs/stdlib/wasm.md` + zh, TASKS.md + zh, CHECK's record,
  `projects/emo-wasm/README.md` + zh.

## Record (2026-12-06)

- **Held to V8 first.** Before any of T107.1–T107.4 landed, a
  hand-assembled probe of 330 modules and 727 commands — structs,
  arrays, every call form through a million-deep tail-call loop,
  linking by subtyping with 23 unlinkable variants, recursion-group
  identity at run time, a 284-module validation-agreement set —
  answered the same verdicts and the same bytes on V8 and on the
  package, and found fifteen bugs in the new code. The MVP corpora
  stayed green on `c` (3456 cases, 25135 commands, nothing pending),
  and eighteen package goldens are byte-identical on the interpreter
  and `ocaml` — `gc-fixture` and `emo-host-fixture` among them.
- **The host's expectations are the reference's.** `emo-host-fixture`
  ran its guests through `wasm_host.mjs` on V8 before the package ran
  them; the fixture walks every door, the refusals, an override, and a
  module without a memory, and found `os_getcwd` carrying two
  parameters in the host's table.
- **The proof.** The artifact that opened the step — a scaffolded
  project's `main.wasm` — prints `Hello, world!` under
  `projects/emo-wasm`, exit 0, the bytes the Node host prints. Over
  the examples: 95 of 132 build for `wasm` (the other 37 are the
  compiler's own refusals — packages without the target, `receive`,
  `printf`); of those, 72 print the same stdout, stderr, and exit
  status under `projects/emo-wasm` and the Node host and none differs
  — 70 inside 90 s, then `sql_demo` (406 s) and `typed_calls` (119 s)
  inside 600 s, all measured before the runner's call stack became
  the machine's own (the next entry); twenty compute-heavy examples
  did not finish in 600 s under the Emo interpreter — `json_demo`,
  `json_edge`, `toml_edge`, and `typed_methods`, retried under the
  machine, do not either — two died on the runner and do not any
  more, and one (`os_demo`) aborts on the process half identically on
  both hosts.
- **The runner's call stack is its own.** The 600 s pass had found
  `dom_relaxed` and `template_edge` dying rather than slow: both exit
  139 on their 512-deep nesting test, where the Node host prints the
  golden. A plain non-tail recursion ran 3328 wasm frames deep under
  the runner and died at 3584, with twelve nested blocks in every
  frame 272 and 288: the interpreter recursed once per wasm frame and
  once per structured block on the host stack, each level a
  2624-byte trampoline frame on `c`, and the c runtime gives a process
  8 MB. Settled 2026-12-07 on the user's word (`CHECK.done.md`):
  frames and open blocks live in arenas the machine owns, the walker
  is one loop that serves the calls, returns, branches, and block
  ends, and the depth past the arenas is the trap `call stack
  exhausted` — 262,144 frames, a plain recursion running 262,136 deep
  under the rebuilt runner where the Node host refuses at 16,384, and
  `depth-fixture.emo` pinning 4000 in the default test. Both examples
  print their goldens now: `template_edge` in 170 s and
  `dom_relaxed` in 1,277 s — the latter slow for its own reason, the
  `dom` parser's open-stack copy (`CHECK.md`).
- **The runner's pace is an interpreter's.** A compiler-built call
  costs 0.6–1.2 ms under `projects/emo-wasm` built on `c`, so the
  twenty above are a matter of time, not evidence either way —
  `CHECK.md` carries the finding and the fix's shape. The frame
  machine took a third of the first pass's time off — the seventy
  examples run in 186 s where they took 323 s, `sql_demo` in 128 s
  where it took 406, `typed_calls` in 106 s where it took 119 — and
  changed the finding's shape not at all.
- **The corpus, half way.** wabt 1.0.42 — installed through Homebrew
  on 2026-12-06, still the newest release — reads the typed function
  references and the tail calls with `--enable-function-references`:
  at the testsuite's `4be0857b` (2026-12-03) `call_ref`, `br_on_null`,
  `br_on_non_null`, `local_init`, `ref_as_non_null`, `ref`,
  `return_call`, and `return_call_ref` vendor to 74 cases and 143
  commands, and the `c` leg passes every one, none pending, none
  failed (a scratch measurement: the lists are not in the tree). It
  does not read the GC text at all — `anyref`, `struct.new`, `(rec
  …)`, and `(array i8)` are syntax errors to it, with `--enable-gc`
  as without, and its binaries hold none of those tokens — so
  sixteen of the seventeen `gc/` files and the three `type-*` files
  beside them have no corpus. The road from here — a dumper of our
  own on the spec's own parser, the half vendored now, or the step
  waiting for a wabt that grows the text — is the maintainer's call
  (`CHECK.md`).
- **The hosts spell ties like the interpreter.** Found at the host's
  door and settled the same day: `wasm_host.mjs`'s `g6` and the
  TypeScript runtime's twin walk the exact decimal expansion now, so
  the interpreter, `c`, `ocaml`, the Node host, and
  `projects/emo-wasm` spell a float alike (`CHECK.done.md`). The
  `beam`, wasi-mode, and `riscv64` spellers are recorded in
  `CHECK.md`.
- **The build writes the binary alone.** Settled 2026-12-07 on the
  corpus finding above — no tool here reads the text, wabt least of
  all: `emo build --target wasm` no longer writes the `.wat` beside
  the `.wasm`, plain and under `--wasi`, and the bytes are the ones
  the build wrote before (`CHECK.done.md`). The text printers went
  with it on the same word, no caller being left for them
  (`emo_wasm_module.ml` — `emo_wat.ml` until the same day's rename —
  and `emo_component.ml`).

## Record (2026-12-25)

- **The GC text has a generator (T-32).** `devtools/vendor-wasm-spec`
  falls back to `devtools/wasm-spec-dump.ml` where `wast2json` cannot
  parse a file: the dumper links the checkout's own reference
  interpreter's parser and encoder (`dune` and `menhir` from the opam
  switch, nothing installed) and writes the `wast2json` shape. All 260
  `test/core` `.wast` files at the testsuite's main (`7296ef2a`) read
  clean; the MVP pin's 3456 cases and 25135 commands regenerate
  token-for-token; the second pin (`4be0857b`) dumps the eight
  typed function-reference files plus the GC family's 20 files to 327
  cases and 933 run commands.
- **First run against the package: the generator exposed the
  package's side.** The 327 cases claim with 16 verdicts disagreeing
  with the reference interpreter and wasmtime (four `malformed`, twelve
  `invalid`, all `ok`), the full list in the generator's order crashes
  in the canonical type registry (`index 2056` of a 2048-byte arena,
  ordering-dependent), and the run-list codec rejects the new GC
  reference words (`expected-word`/`argument-word`). All three are
  new `CHECK.md` entries; the corpus stays unvendored until they
  close.
