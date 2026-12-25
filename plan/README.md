# Implementation Plan

The reference implementation of Emo is written in OCaml 5 (self-hosting is
explicitly not a goal). This directory breaks the work into MVP-first,
incrementally shippable steps — one file per step, executed in order.

## Milestones

- **M1 — MVP interpreter (steps 01–08):** single-file Emo programs run through
  `emo run` / `emo repl` with a hand-written pipeline: lexer → recursive-descent
  parser → tree-walking evaluator.
- **M2 — Compile-time experience (steps 09–11):** the built-in gradual type
  checker, the structural module system (directory tree = module tree), and
  packages with MVS resolution.
- **M3 — Concurrency & networking (steps 12–13):** processes and message
  passing on an effects-based scheduler, plus the direct-style networking API.
- **M4 — Compilation targets (steps 14–19):** native code generation, then
  wasm / TypeScript / BEAM / riscv64.
- **M11 — The standard library (steps 31–38):** the bundled stdlib
  packages — `json`, `yaml`, `xml`, `os`, `base64`, `slog`, `bufio`, and the
  native-binding `sqlite3` — each with a full API reference and a runnable
  golden, on every target it declares. (The full milestone list is in
  `docs/TASKS.md`.)
- **M15 — EmoUI (step 48):** one declarative EmoUI tree renders on a
  terminal, a server-rendered page, a macOS/AppKit window, and a GTK 4
  window behind thin per-platform entries, with the browser DOM following
  its own runtime path; the portable core and the pure-Emo backends answer
  byte-for-byte, the composition syntax is identical everywhere, and
  per-platform component libraries share convergent names. The design is
  `docs/emo-ui.md`.
- **M16 — Value-family reclamation (step 49):** landed 2026-10-17 —
  the `c` target reclaims
  the value-semantic kinds as well as the identity cells, so a
  long-running program's arena bytes and identity liveness stay flat
  across renders; array growth becomes linear. Scheduled when the
  2026-10-14 arena-scope spike ruled region reclamation out
  (`spike/arena-scope`, `CHECK.md`). Not a prerequisite for step 48 —
  the native UI backends are built at demo scale with the limit
  documented.
- **M18 — TLS on the `c` target (step 51):** the three existing `net`
  TLS builtins — implemented on the interpreter, the standalone OCaml
  runtime and `typescript` since step 13 — land on the default target,
  the C runtime binding the system OpenSSL/LibreSSL behind
  hand-declared prototypes and IR-keyed conditional linkage, so
  `http`'s `https://` works end-to-end on `c` while a non-TLS build
  never links OpenSSL. Conformance, not surface: the ocaml scheduler
  is the semantic reference. Decisions settled 2026-10-17
  (`CHECK.md`, `plan/step-51-tls-c-target.md`).
- **M21 — The crypto package (step 55):** the portable primitives
  layer beneath every protocol — the SHA-2 and SHA-3 families with
  SHAKE, HMAC, HKDF and PBKDF2, the constant-time compares,
  ChaCha20-Poly1305, AES with GCM and the block modes, and
  Ed25519/X25519 — pure Emo and byte-identical on the five hosted
  targets, the RFC/NIST vectors plus Go-generated companions frozen
  into the goldens so the interop claim is a diff. Its own `rand`
  package carries the OS entropy the pure core cannot conjure. TLS
  stays on the system library (step 51); the broken legacy set
  (DES/RC4/DSA/MD4) is declined outright, with MD5 and SHA-1 behind
  `crypto.legacy` for existing data only; RSA waits on a bignum
  foundation. The plan is `plan/step-55-stdlib-crypto.md`.
- **M22 — File IO on `wasm` (step 56):** the wasm target's host
  boundary grows the file-system syscalls — a syscall stashes its
  answer and the guest copies it out with `fetch` — and the canonical
  host rides the compiler as generated data, so `emo run --target
  wasm` runs an artifact under Node with the bundled host. `file`,
  `os` (the fd/directory half; the process half raises at the call
  naming the capability), and `bufio` resolve and answer byte-for-byte
  alongside the pure packages; the sockets' refusal stands. The plan
  is `plan/step-56-wasm-file-io.md`.
- **M28 — EmoDB (steps 65–74):** the database arc, from the storage
  half to the wire: the project-local `emo/rocksdb` binding over the
  official C API with `Bytes` crossing the C ABI's borrowed view; the
  record layer's catalog, v0 row encoding, rowids, and per-index column
  families; the `sql` package's DDL and DML beside SELECT; the
  `emo/engine` planner and executor with three-valued NULL logic and
  the PG-shaped errors; BEGIN/COMMIT/ROLLBACK with the session's
  snapshots, overlay, and the lock-manager process's deadlock abort;
  PostgreSQL protocol v3 in `emo/wire`; the SQL corpus and the bench's
  measured record; the column format and its batch executor with global
  aggregates; and the two-engine proof. Every golden runs byte-identical
  on `c` through `projects/emo-db/check.sh`. The design record is
  `docs/emo-db.md`; the plans are `plan/step-65-emo-db-rocksdb.md`
  through `plan/step-74-two-engines.md`.

- **M30 — Text templates (step 78):** the `template` package — text
  with holes rendered from a `json` context, Go `text/template`'s
  mechanism with Emo's own surface, pure Emo over the shared runtimes
  and byte-identical on all five targets. One-shot `render` and the
  parse-once-render-many `Set` (new/with/render); `{{ }}` holes over
  bare dotted paths with bracket accessors; seven ASCII-safe filter
  pipelines (upper/lower/trim/length/join/default/escape_html);
  `{{ if }}`/`{{ else if }}`/`{{ else }}`/`{{ end }}` on "not the zero
  value" truthiness; `{{ for x in e }}` over arrays and objects (one
  name the element, two the index and element — or key and value) with
  `{{ else }}`; `{{ template "name" e? }}` includes with bindings never
  crossing the edge and the depth cap naming the chain; `{{- ` / ` -}}`
  trim markers and `{{! ... }}` comments; strict parse and strict
  render, every failure a `(R.error, reason)` with the byte position.
  No arithmetic, no comparison — the template renders, the program
  computes. The plan is `plan/step-78-stdlib-template.md`.

- **M32 — The standard library: `uuid` (step 80):** the `uuid`
  package — the RFC 9562 identifier as one immutable 16-byte value,
  scoped to Go's standard `uuid` spine and filled in where the RFC
  pins the shape, pure Emo over `crypto` and `rand`, byte-identical
  on all five targets. The value renders itself through the
  `to_string` protocol, answers `to_bytes`/`version`/`variant`/
  `is_nil?`/`is_max?`, and sorts through the RFC 6.11 big-endian
  `compare`; `v4` draws 122 random bits from the OS entropy,
  `v7(now_ms)` takes the Unix time in milliseconds from the caller's
  own clock (`time.now()`) over 74 random bits — raising on
  a negative or 48-bit-overflowing timestamp — and `v3`/`v5` are the
  deterministic name-based doors over `crypto.legacy` with the four
  IANA namespace IDs beside them. `parse` takes exactly the canonical
  36-character form, hex case-insensitive, every rejection naming the
  first offending byte; the braced, urn, and undashed forms are the
  caller's trim, visibly. v1/v2/v6 and a v8 constructor are out,
  named. The plan is `plan/step-80-stdlib-uuid.md`.

- **M33 — The clock and the heartbeat (step 81):** the `time`
  package — the wall clock and the monotonic clock over three runtime
  doors, the calendar, the formatting, and the timing family pure Emo
  over them, byte-identical wherever a golden can pin. A `Time` of UTC
  epoch milliseconds with pure-Emo calendar fields, `mono()` the
  explicit monotonic instrument, durations plain Int64 milliseconds,
  the strict nine-token layout (UTC always), and the seconds-speaking
  family: `sleep` the park, `after` the one-shot, `tick` the calling
  process's never-returning heartbeat. The plan is
  `plan/step-81-stdlib-time.md`.

- **M36 — The configuration format (step 84):** the `toml`
  package — TOML 1.1.0 decoded into a `Toml` value tree mirroring the
  json and yaml design (seven kinds, no null, the four date-time
  forms one `TomlDateTime` class with `datetime_kind()` naming the
  form and `to_text()` rendering it back), pure Emo over the shared
  runtimes with the float package carrying every number. Decode
  covers the full 1.1 surface — the `\e`/`\xHH` escapes, seconds
  omittable, lowercase `t`/`z`, multi-line inline tables, trailing
  commas — and the strict redefinition rules, assembling while it
  parses: dotted keys close their tables to headers, inline tables
  close at the brace, `[[x]]` appends only to arrays, implicit
  supertables declare at most once. `inf`/`nan` and out-of-range
  integers refuse, like every malformed input, as `(R.error, reason)`
  with the byte offset. Encode is the document form, scalars first,
  `decode(encode(v)) == v`. The plan is `plan/step-84-stdlib-toml.md`.

- **M37 — The wasm target speaks WASI 0.3 (step 85):** `emo build
  --target wasm --wasi` wraps the WasmGC module in a WASI 0.3 command
  component (`wasi:cli/run@0.3.0`) wasmtime 46+ (`-S cli`) executes —
  stdout/stderr through the standard stream cycles, the exit code
  through `wasi:cli/exit`, the import table remapped from the twenty
  `emo.*` doors to thirty standard ones: `wasi:filesystem`
  (descriptor as a `(sub resource)` export, open-at, the
  directory-entry stream, the one-string mutations),
  `wasi:filesystem/preopens`, `wasi:random/random`,
  `wasi:cli/environment`, and the clocks (T85.9: `wasi:clocks`
  system/monotonic `now` — the time package's clock half reads off
  the `instant` record and the flat mark). The host-written lists ride
  a provider realloc sharing the bump cursor cell with the guest; the
  file chain's last mile landed with five guest-side bugs each pinned
  by a probe, and the guest-side `%g` renders every float.
  `wasi_examples` — 67 demos byte-identical with the Node list,
  skipping without wasmtime — and wasmtime-smoke's execution rung
  runs the same list. The plan is `plan/step-85-wasi03.md`.

- **M38 — The library's manual (step 86):** `emo man` — the standard
  library's reference pages read from inside the binary. The docs
  stay the source of truth: `docs/stdlib.md` and `docs/stdlib/*.md`
  are generated into the CLI's page data at build time, the route the
  stdlib sources themselves take, so an installed binary answers with
  nothing beside it. `emo man` lists the packages (the overview's own
  table, summary and targets); `emo man <package>` renders a man
  page — NAME from the table, SYNOPSIS from the embedded manifest's
  pin, DESCRIPTION carrying the doc's own sections and examples, SEE
  ALSO — through a renderer for the docs' Markdown subset: body text
  reflowed to `COLUMNS`, code never reflowed, wide tables wrapped cell
  by cell. `MANPAGER`/`PAGER` is used only when it can run; an
  unknown name refuses on 65. Widened 2026-12-06: `emo man` is the
  manual's one door — the introduction pages and the core structures
  ride it the same way, and a piped run prints a page as the markdown
  it is written in; `emo docs` and `emo lang` are gone. The plan is
  `plan/step-86-emo-man.md`.

- **M45 — EmoUI v2: the interactive surface (steps 96–103):** the
  widget tree grows the capabilities a complex, long-running GUI needs
  and never had — a drawing surface, a pointer, focus, effects and
  subscriptions for live data, and colour and typography.
  Step 96 lands `scene` and `ui.canvas`: a canvas node carries a data
  display list (`rect`, `line`, `text`) that every backend paints
  through its own primitives, so one scene renders on AppKit, GTK 4 the
  DOM, the framebuffer, the terminal and server-rendered SVG — the
  shared vector-canvas contract `docs/visualization.md` already named.
  Step 97 adds the pointer: a second single-method sink
  `point(tag, kind, x, y, dx, dy, mods)` and `mount`'s third
  parameter, with local coordinates, hover, drag and wheel on every
  backend that owns a device. Step 98 settles focus: the application
  owns which field is focused (a value on the node), Tab and Shift-Tab
  are keys the core consumes and moves by, the focus order is the
  application's list, and a field's caret is steering a backend applies
  on change. Step 99 gives the loop effects and subscriptions: a
  subscription is a value (timer, one-shot, frame, channel), a backend's
  `Clock` schedules the current set and delivers its tags into the same
  sink, `run_subs` re-schedules after every delivery, and a manual clock
  steps a test or a corpus without wall time. The live channel's
  transport stays the backend's, so the browser's network calls can land
  later without touching the loop. Step 100 puts colour, type,
  borders and text measurement into style. Step 101 adds overlay
  layout, scroll viewports and split panes. Step 102 lands the widget
  vocabulary (tabs, dropdowns, virtualized tables, dialogs, menus,
  tooltips). Step 103 is the proof application: a candlestick chart
  with pan, zoom, crosshair and a live feed, on every backend. The
  design is `docs/emo-ui-missing.md` measured against one question:
  what does complex, robust GUI software need?

- **M46 — EmoUI v3: the production surface (steps 104–106):** M45
  proved one application renders on every backend; M46 makes that
  surface usable for the work it is meant for, in three pure-Emo and
  backend steps with no language change. Step 104 turns the window into
  a readable `ui.Window` (width, height, scale) a backend supplies
  through `Screen`, makes resize an `Effects` subscription delivered
  into the same sink (`Clock` renamed, `on_resize` added), and gives a
  viewport's offset one owner — the model — with a `Scroll` event tag
  and a wheel delivered on it while the Web backends stop scrolling
  themselves. Step 105 makes text layout a backend's job declared by a
  `Style` `Wrap` value (`no_wrap`/`words`/`ellipsis`), so paragraphs and
  ellipsized captions render everywhere; `ui.text_width` stays the
  documented estimate because a pure `view` has no backend to ask.
  Step 106 adds a `Theme` value merged once in `view` (no cascade, no
  selector), `radius`/`opacity`/`visible`/`float` as `Style` properties,
  and explicit placement as a style rather than a node. Deliberately not
  here: multi-line editing, selection, the clipboard and input methods;
  context menus, accessibility, packaging, Windows and mobile; and the
  language-level items (checked `Block`, event-level error isolation,
  the two-event-loop question, targeted refresh, virtualized lists). The
  plans are `plan/step-104-window-and-viewport.md` through
  `plan/step-106-theme-and-placement.md`.

- **M47 — The wasm runtime speaks WasmGC (step 107):** `emo build
  --target wasm` emits a WasmGC core module importing twenty `emo.*`
  doors, and the Emo-written `wasm` package decoded neither, so
  `projects/emo-wasm` failed on the compiler's own artifact. Step 107
  grows the package by the garbage-collection and typed
  function-reference proposals as merged into Wasm 3.0 — recursion
  groups interned in a canonical registry (a type is its closed
  recursion group), subtyping by identity or a declared supertype
  chain, structs, arrays and `i31` in one byte arena that only grows,
  `call_ref` and the three `return_call` forms — and carries the `emo`
  host built in, with `wasm_host.mjs` as its reference. The documented
  exit sign is the acceptance: the runtime runs the output of `emo
  build --target wasm` and prints what the Node host prints. Out:
  collection, exception handling, SIMD, threads, memory64, multiple
  memories. The plan is `plan/step-107-wasm-gc.md`.

- **M48 — EmoUI: the rich style (step 108):** `ui.style()` says the
  furniture a visual identity is drawn with: per-edge `Insets` that
  replace the uniform padding where set, the four size bounds (a
  crossing pair refuses at the copy, naming both numbers), the aspect
  ratio that derives the axis the style leaves unfixed, the
  container's overflow clip, the run's seat (`TextAlign`), and on the
  look the two-stop linear gradient that replaces the flat fill where
  set, the italic face and the shadow. The mechanism is step 100's —
  a factory, `with_*` copies, "unset is explicit" — informed by
  SwiftUI's value-typed modifiers; the mechanism is Emo's, the spell
  is Emo's, and no node is new. The Web backend maps every field, the
  native box models measure the layout facts, the framebuffer,
  Harmony and terminal paint none yet (`CHECK.md`), and no z-order —
  a child paints where it stands in the array. The plan is
  `plan/step-108-rich-style.md`.

## Ground rules

- Every step ends with the repo building, `dune test` green, and the step's
  acceptance examples passing. Do not start the next step on a red build.
- `README.md` (repo root) is the design source of truth. Where the README is
  silent on an implementation detail, the step file names a **provisional
  decision**, marked as such; once settled, language-surface decisions move
  into the README and library-level ones into `docs/`. Never silently.
- Pending design decisions live in `CHECK.md`. Steps that depend on an open
  decision list it under "Open design items" — settle it in `CHECK.md` /
  `README.md` *before* implementing that task.
- Strictness first: when in doubt, reject early with a clear diagnostic. No
  auto-fixing, no implicit additions, no silent fallbacks.
- Loop forms landed: C-style `for`/`while` run on the interpreter and every
  target (steps 26–27), keeping guaranteed tail calls (README, Syntax and
  `CHECK.md`). The Go pre-1.22 loop-capture trap is prevented — a `var`
  cannot escape its block, and capturing one in a closure that outlives the
  block is a compile error (README, Syntax).
- Compiler sources live under `src/` as dune libraries; `website/` is the
  docs site and unrelated to the compiler. Acceptance example programs live
  under `examples/` once step 07 creates it.

## Status

| Step | Focus | Status |
|------|-------|--------|
| 01 | Project scaffold & CLI skeleton | done |
| 02 | Lexer | done |
| 03 | Parser — expressions | done |
| 04 | Parser — declarations | done |
| 05 | Interpreter — core values & evaluation | done |
| 06 | Interpreter — classes, enums, interfaces | done |
| 07 | Function groups (`emo` keyword) | done |
| 08 | CLI & diagnostics (`run`, `repl`, `check`) | done |
| 09 | Gradual type checker | done |
| 10 | Structural module system | done |
| 11 | Packages & version resolution | done |
| 12 | Processes & message passing | done |
| 13 | Networking library | done |
| 14 | Native backend | done |
| 15 | Other targets (wasm / TS / BEAM / riscv64) | done — all four targets promoted to their own steps (16–19); the decision trail is recorded in `plan/step-15-other-targets.md` |
| 16 | Wasm target (WasmGC) | done — T16.5's WASI/IO audit closed in favor of refusing `net`/`http`; the socket API is preview2/component-shaped and no reference host supplies it |
| 17 | TypeScript target | done |
| 18 | BEAM target (Core Erlang) | done |
| 19 | RISC-V target (freestanding RV64) | done (T19.1–T19.4; the `%g` float to-string follow-up landed 2026-10-17) |
| 20 | The systems layer (wasm runtime) | done |
| 21 | Wasm runtime: decoder & validator | done |
| 22 | Wasm runtime: interpreter core & spec goldens | done — 25135 runs claimed, 0 pending, 0 failed; a smoke slice rides `dune test` |
| 23 | C target (emit C) | done (close-out recorded; the native → ocaml rename landed; aligned 2026-10-10 — Void foreign returns, `emo_defs.h`, content-keyed caches, cross-module calls and types) |
| 24 | Toolchain distribution & release | done (M7 complete) |
| 25 | Target independence (runtimes decoupled from the host) | done (M8 complete; every runtime embedded, the ocaml target installation-independent) |
| 26 | Loop surface: lexer, parser, checker, interpreter | done |
| 27 | Loops on every target: IR and the six backends | done |
| 28 | Error-handling surface: `R`, binding patterns, raise discipline | done |
| 29 | The stdlib migration: tuples replace raises, package by package | done |
| 30 | Checker strictness: Box typing and cross-module value signatures | done |
| 31 | The standard library: `json` | done on interpreter/ocaml/typescript/c (2026-10-10 on c — the landing flushed the c Bytes-arm guess on gradual receivers and the vtable's `_q`/`?` spelling); wasm, beam wait on their own capability walls |
| 32 | The standard library: `yaml` | done on interpreter/ocaml/typescript/c (2026-10-10 on c — flushed the trampoline's cluster-scope collision); wasm, beam wait on their own capability walls |
| 33 | The standard library: `xml` | done on interpreter/ocaml/typescript/c; the cross-module-types gate resolved (2026-10-10); wasm, beam wait on their own capability walls |
| 34 | The standard library: `os` | done on interpreter/ocaml/c; the browser and bytecode targets refuse the package (no process to fork) |
| 35 | The standard library: `base64` | done on every target — the first package on all five goldens; flushed out the wasm `&&` cast, the wasm zero-length copies, and the beam logical-op/tuple-index/Exception gaps |
| 36 | The standard library: `slog` | done on interpreter/ocaml/c/typescript; wasm, beam waited on `Map` support (attrs are a Map) — the wall fell in step 52 (2026-10-19) and the manifest widened to all five; loggers are values, no state, no clock — the first package whose golden needed zero compiler changes |
| 37 | The standard library: `bufio` | done on interpreter/ocaml/c; the package rides `os`, so wasm/beam/typescript refuse it at resolution like `os` does |
| 38 | The standard library: `sqlite3` | done on c — the first native-binding package: the manifest's `link` field and package-carried C sources land with it; every other target refuses at resolution, the interpreter at run time (E3009) |
| 39 | Compiler and language enablers for plotting | planned |
| 40 | T0 completion: continuous axes and the remaining marks | planned |
| 41 | Figure fidelity: scales, domains, legend, grid, themes, color | planned |
| 42 | Table and channels | planned |
| 43 | T1 dataset charts | planned |
| 44 | Terminal renderer | done — `internal.term.TermRenderer` is the second `Renderer` behind the internal interface (braille cells, ink levels from luminance contrast against the figure background, halftoned fills); `svg` and the new `plot.terminal` walk one figure through one `render`, and `plot_demo` prints four of its figure values both ways, byte-identical on all six paths |
| 45 | PNG renderer | done — `internal.png.PngRenderer` is the third `Renderer` (2 × supersampled scanline rasterizer, the Hershey Simplex stroke font, the package's own DEFLATE, CRC-32, and Adler-32, no host image library); `plot.png(fig)` answers `Bytes` — a `String` cannot carry a PNG on typescript — and `png_demo` pins the file on all six paths |
| 46 | Unit test framework: `emo test` and the `expect_*` builtins | done |
| 47 | The standard library: `csv` | done |
| 48 | EmoUI | done — T48.1–T48.13 landed (portable core, Elm loop, debug, TUI, SSR, macOS and GTK 4 backends, the `term` stdlib package, the native packaging fields, the browser runtime path, its DOM backend, the convergence corpus, and the documentation pass); the settled design is in `README.md`, the evidence in `docs/emo-ui.md`, and the package references under `projects/emo-ui/docs/` |
| 49 | Value-family reclamation | in progress — T49.3 landed (`ArrayBuilder`); T49.1, T49.2, T49.4, and T49.5 open (`spike/arena-scope`, `CHECK.md`) |
| 50 | Cross-target conformance | done — `foreign def` refusal, snapshot `send`, and the raising child process settled (`CHECK.md`) |
| 51 | TLS on the `c` target | done — the three `net` TLS builtins run on the C runtime against the machine's OpenSSL/LibreSSL behind `EMO_HAS_TLS` conditional linkage; `https_roundtrip` byte-identical interp-to-c; the macOS-linkage premise the settle predates corrected in `CHECK.md` |
| 52 | `Map` on `wasm` and `beam` (M19) | done — the wasm `$vmap` and the beam pdict-backed map helpers land with their lowerings and the send snapshot; `examples/map` and `slog_demo` ride the goldens on all five targets, and `slog`'s manifest widens to all five; `riscv64` stays the one target that refuses `Map` |
| 53 | The `math` package: the transcendental surface, complex arithmetic, the FFT, BLAS1, the dense solver, and the special functions | done — the pure functions are fixed-order series with their coefficients written into the source, byte-identical on all five targets (`erf`/`erfc`/`tgamma`/`lgamma` included); the ELEFUNT-derived battery in `examples/math_elefunt` prints each function's max and rms bit loss and its `expected.txt` is the accuracy record; the native fast lane is step 54 |
| 54 | The native fast lane: the `fastmath` and `quad` packages | done — `fastmath` carries `math`'s whole scalar surface as host-libm bindings on `c`/`ocaml` (the four unreleased twins moved out of `math` unsuffixed, so `math` stays pure and byte-identical), pinned by its target list (E5007 at load elsewhere, E3009 under the interpreter), with the natives' ELEFUNT battery in `examples/fastmath_elefunt` printing verdicts against stated loss budgets; `quad` vendors f2c-translated QUADPACK (`dqags`/`dqagi` chains, `d1mach` as literals) behind the C shim's workspace and the one FFI shape — a single-method-interface integrand — mapping the ier codes onto the `(R.ok, …)`/`(R.error, …)` split; `examples/quad_demo` pins the c golden |
| 55 | The standard library: `crypto` and `rand` | done — T55.1 landed (the word layer and the package skeleton; `>>` measured arithmetic and `<<` wrapping, 29 probe vectors byte-identical interpreter-to-c, and the c-target corner found: a module-const wiring answers dynamic, and the dynamic world refuses bitwise — internal calls go through the direct qualified path); T55.2 landed (the SHA-2 family over `crypto.sha2` and `internal/sha256.emo`, the hasher's state in one `Bytes` box, `crypto.hex_encode`/`hex_decode`, the RFC 6234 suite with Go-generated companions frozen as the golden, the million-`a` vector c-only); T55.3 landed (the 64-bit family in `internal/sha512.emo` with spec-derived constants, the `Wide` class, SHA-1/MD5 behind `crypto.legacy` one-shot only, the golden at 98 Go-agreed vectors, and the OCaml emitter's unparenthesized negative-Int64-literal bug flushed and fixed); T55.4 landed (the `Hash` interface in `crypto.hash` that `Digest` and `Wide` answer by shape, HMAC over the SHA-2 family one-shot in `internal/hmac.emo` with the RFC's key preparation, the golden at 134 Go-agreed vectors riding RFC 4231); T55.5 landed (HKDF and PBKDF2 in `crypto.kdf` over `internal/kdf.emo` — extract documented as the HMAC call it is, the 255-hash-length cap and the iteration floor raising, the count a plain argument, the golden at 145 Go-agreed lines with RFC 5869's and RFC 7914's vectors, and `examples/crypto_kdf` c-only pinning the 4096-iteration classic); T55.6 landed (SHA-3 and SHAKE in `crypto.sha3` over `internal/keccak.emo` — the sponge after the Keccak team's compact reference, no tables, one-shot; the golden at 175 Go-agreed lines; two language walls flushed: the gradual-type constructor rule behind six parameterized door helpers, and E3005's shift-count proof behind the word layer's narrowing guards); T55.7 landed (the `rand` package — `rand_bytes` through the runtime-impl table on the interpreter, ocaml, `c`, typescript, and beam, wasm refused by the target list; `rand.bytes` answering `(R, Bytes)` and the one-shot HMAC-DRBG `rand.drbg_sha256` answering `Bytes` over crypto's first byte doors, `examples/rand_demo` byte-identical on all five lists; found, not fixed in `CHECK.md`: the crypto String surface is unsound on typescript, the Bytes doors its migration's proven shape); T55.8 landed (the decision did: every door of `crypto` now takes and answers `Bytes`, the String plumbing removed not doubled, every golden byte-identical before and after, and `crypto_hash` joined the typescript golden list passing where it had crashed); T55.9 landed (ChaCha20-Poly1305 in `crypto.cipher` — the stream, the Poly1305 MAC in Donna's 26-bit limbs, and the AEAD pair over Bytes; `examples/crypto_aead` pins the RFC vectors, the forgeries, and the boundary sizes against a self-checked Python reference on all five lists; the typescript `get_u32_le` signed-read bug flushed and fixed in `CHECK.md`); T55.10 landed (AES and GCM in `crypto.cipher` — the block cipher S-box byte-oriented with its tables derived and proven through the FIPS 197 KATs, CBC/CTR/GCM over Bytes, `examples/crypto_aead` growing the AES panel with all fifty Go lines agreeing on five lists); T55.11 landed (Ed25519 and X25519 — the limb width measured, no 128-bit product, so ten signed `Int64` limbs in radix 2^26/2^25 in `internal/fe25519.emo`, the limb layer mirrored and fuzzed in Python first; the curve, the scalars modulo L, and the scheme in `internal/ed25519.emo`, the ladder in `internal/x25519.emo`; `crypto.sign` and `crypto.ecdh` over Bytes; `examples/crypto_sign` and `examples/crypto_ecdh` pin the RFC vectors, the rejections, and the low-order refusal against Go's `ed25519`/`ecdh` on five lists, the sweep and the thousand iterations c-only; the typescript emitter's reserved-word gap flushed and fixed in `CHECK.md`); T55.12 landed (`docs/stdlib/crypto.md` and `docs/stdlib/rand.md`, EN and zh-CN — the full surface, the error split per function, the constant-time discipline with each target's honest status, the legacy warning — the `docs/stdlib.md` rows and sections, `crypto_hash` onto the beam list and the four crypto goldens onto the wasm list so every declared target is golden-exercised, SHAKE's negative length raising with the package's message, the interpreter costs measured); M21 complete (`plan/step-55-stdlib-crypto.md`) |
| 56 | File IO on the wasm target (and the canonical host) | done — the import table grows the file-system syscalls (`file_read`/`file_write` plus the eleven `os_*` calls, each answering `(tag, …)` with the payload waiting for the guest's `fetch`, the reasons byte-identical with the c runtime's), the canonical host rides the compiler as generated data and `emo run --target wasm` runs under it; `file`, `os` (the fd/directory half), and `bufio` declare `wasm` with `os_fs_demo` byte-identical on interpreter/c/wasm while the process half raises at the call naming the capability (`os_demo`, which forks, stays a c golden); two wasm runtime bugs found and fixed — the bump cursor never moved (the copy loop's exit branch jumped past the advance) and the grow delta paged the length alone (out of bounds past the first page boundary, `plot_demo`'s second SVG caught it) — and the bump base moved to 65536 so page 0 stays the host's; M22 complete (`plan/step-56-wasm-file-io.md`) |
| 57 | The `httpd` package — the server half of HTTP | done — the pure parser (`parse_head`: token header names canonicalized, the Host rule, first-occurrence-wins queries, percent-decoding honest about the String boundary) and the connection half (keep-alive one process per connection, Content-Length and chunked bodies under the 413 limit, `100-continue`, responses always carrying `Content-Length` with HEAD/204/304 stripped, the `Server` handle's stop/wait draining through a counter process, `server_options` with the with_* builders plus the injected `with_date` clock); the Router (patterns parse once at registration and conflict-raise, `{name}`/`{path...}` feeding `req.params`, literal-over-wildcard-over-rest precedence, 405 with `Allow`, 301 cleanup and slash redirects, GET answering HEAD) through `serve_routes`; the goldens flushed three compiler bugs — the IR dropped arguments on calls naming a top-level const holding a callable, the c target's `-O2` strict aliasing crashed the value world's word views (now built `-fno-strict-aliasing`), and two ts gaps (a parked accept surviving its listener's close; a receive's value return escaping `E.receive` to the process wrapper) — with the harness flake on the wire example's c binary named, not rooted; `http` slimmed back to client-only with the bench and roundtrip examples migrated, docs EN+zh for both packages; M23 complete (`plan/step-57-httpd.md`) |
| 62 | The standard library: `postgres` | landed — the standard library's second native-binding package and its first wire-protocol database client: `foreign def`s against a package-carried shim over libpq, resolved through the manifest's `pkg_config` field; `$1`-style `Param` parameters (text/i64/f64/bool/none) through `PQexecParams`, `Rows` with typed checked accessors and a by-name lookup, the `net` error split (a down server and a broken constraint answer `(R.error, reason)` with the server's message and SQLSTATE; contract violations raise); the FFI's no-array wall bridged by a shim-side staging with a bound-mask tripwire, the no-tuple-return wall by `_ok`/read pairs, every C status numeral normalized in the shim; `postgres_demo` rides a temp table against a live server, three runs byte-identical, joining `c_goldens` behind the `postgres_available` probe (pkg-config resolution with the Homebrew-keg fallback, a tiny `-lpq` link, one TCP connect); E3009 and E5007 verified live; docs EN+zh, with the found-and-fixed `sqlite3` table row (`plan/step-62-postgres.md`) |
| 63 | The Emo shell: `emosh` | landed — `projects/emo-shell`, the general-purpose command interpreter written in Emo over the grown `os` surface: `dup2`/`execvp`/`isatty`/`argv` and the environment and signal halves land in `os` in place at 0.1.0 (the net+TLS precedent; three example locks re-resolved), with reasons byte-identical across the interpreter and the c runtime by construction (the getenv miss hand-written, setenv named over the OCaml putenv, the signal range guard ahead of the call) and the generated c main capturing argc/argv through `emo_args_set`; the shell lexes words into literal and expandable parts (a bare run one part, so `$` reaches its name), expands `$var`/`${var}`/`$?`/`$0`/the leading tilde with no IFS re-splitting, parses lines into items (pipeline + connector) strict about empty stages and loose exactly where the classics are, walks `;`/`&&`/`||` with the carried status, forks pipelines per stage wired through pipes and `dup2`, opens `<`/`>`/`>>` onto the child, answers the eight builtins (`cd` `pwd` `echo` `exit` `export` `unset` `true` `false`), folds exit statuses into the kernel's low byte, and lives by the ignored-interrupt discipline — the shell ignores sig_pipe everywhere and sig_int/sig_quit interactively, the fork child resets all three before its exec; every byte through raw `os.write` (never a buffered stdout, so a fork child's output survives `_exit` and the two targets compare byte for byte), errors as `(R.error, reason)` values (the shell has no catch to survive), six fixture scripts with pinned merged output and exit statuses byte-identical on the ocaml and c targets in one Alcotest case (`emosh_golden`); docs EN+zh (`emosh-guide.md`, the grown `os.md`), TASKS M26/Step 63, CHECK.md's decision record; found-and-fixed: the byte-per-part lexer hiding `$names`, the line-start refusal eating `> log`, and the `pwd` golden pinning the sandbox's cwd (`plan/step-63-emosh.md`) |
| 64 | Browser automation: the `websocket` and `playwright` packages | landed — RFC 6455 as a stdlib package over `net` (client dial with accept verification reading the answer's headers to the blank line, server accept checking upgrade/version/key, one text message per exchange, masking by role, pings answered, closes answered with the socket taken down, fragmented receives joined past 4096 pieces), then the Playwright client speaking the driver's channel protocol to `playwright run-server` through those frames — the pre-launched-browser shape (`denyLaunch`), `?browser=` selection, the root-channel initialize handshake, and the core doors (goto answering a PageResponse tree, click/fill/press on the main frame, title/content, text_content's null `Text`, screenshot's base64 into `Bytes`), driver refusals as `(R.error, "playwright: " + text)` with the dispatcher's wrapping unwrapped; both demos carry their own counterparty so the goldens need no browser and no Node — byte-identical on the interpreter and the `c` target; found and fixed: the c backend's reserved-word method lookup (`Page.goto` the first carrier), the json package's per-character escape-length recursion riding past the c fiber stack (`plan/step-64-playwright.md`) — fixed 2026-11-16: the length walk is a loop, the demo's hand-assembled reply retired, the demo's golden unchanged |
| 65 | emo-db's RocksDB half | landed — `projects/emo-db/` with the project-local `emo/rocksdb` binding: a package-carried C shim over the official C API (`pkg_config = ["rocksdb"]`), open/close, column families (staged names at open, lookup, create, list), get/put/delete, WriteBatch, iterators, and snapshots bundling their read options; the C ABI's `Bytes` borrowed view (D10) carries arbitrary binary keys and values, with reads filling caller-owned out-parameters and `Bytes` returns refused; `(R, reason)` for storage failures, missing keys as an empty result, contract violations raising, and Db-level lifetime counters refusing a close under live batches/snapshots/iterators; the KV golden runs three times byte-identical through `projects/emo-db/check.sh` (text and embedded-NUL values, an atomic batch, a prefix scan, snapshot isolation, close/reopen), with E3009 and E5007 verified live; docs EN+zh (`plan/step-65-emo-db-rocksdb.md`) |
| 66 | emo-db's record layer | landed — the `emo/record` package over the binding: the catalog CF (tables/columns/types/indexes by oid), the v0 row encoding (null bitmap, 4-byte INTEGER, 8-byte BIGINT/REAL/DOUBLE, boolean, length-prefixed TEXT/VARCHAR/BYTEA), the rowid inside the insert's WriteBatch, and one CF per secondary index (`idx_<oid>`, value-marker + rowid keys, equality-prefix scans); `rocksdb.list_families` reopens a database with index families, the catalog verifies every index CF, and the record demo's golden covers every type, a duplicate unique key, three index scans, and a reopen (`plan/step-66-record-layer.md`) |
| 67 | The SQL front-end's DML and DDL | landed — the `sql` package grows `CREATE TABLE` (the v0 types, column-level `NOT NULL`/`PRIMARY KEY`), multi-row `INSERT ... VALUES` with an optional column list, `UPDATE ... SET ... [WHERE]`, and `DELETE FROM ... [WHERE]` beside `SELECT`: one class per statement behind `Stmt`, canonical `to_string()` renderings, the SELECT grammar untouched, and the parser validates the statement shape (duplicate columns/assignments, row widths, a positive `VARCHAR(n)`, the unsupported tails by name); `sql_demo` and `sql_edge` are byte-identical on the interpreter and all five hosted targets, with both locks re-resolved (`plan/step-67-sql-dml-ddl.md`) |
| 68 | The planner and executor | landed — the `emo/engine` package over `emo/sql` and `emo/record`: the analyzer (table/alias/column resolution, the v0 type mapping, numeric/text conformance, the PG-shaped `code: message` failures), typed expressions with SQL's three-valued NULL logic (comparisons, AND/OR, arithmetic, `||`, IS/IN/BETWEEN/LIKE/CASE), the scan/filter/project plan with an equality index scan, CREATE TABLE (the v0 types, the primary-key index), INSERT (column list, NULL fill, coercion, not-null/duplicate mapping), and UPDATE/DELETE (the record layer's new update/delete, index entries rewritten in one batch); the embedded engine demo pins SQL text in and rows out with the plan tree on `c` (`plan/step-68-planner-executor.md`) |
| 69 | Transactions and the session plane | landed — the `sql` package's `BEGIN`/`COMMIT`/`ROLLBACK`; the record layer's `Txn` (one WriteBatch, a per-statement snapshot, the pending overlay, the rowid counters, the `Table` tx methods, commit/rollback); the engine's transaction state, autocommit path, `LockClient`, and table-level locks; the lock-manager process (owners, FIFO waiters, the wait-for graph, the deadlock abort, the release grant); the two-session `txn_demo` (read committed, write-write block, deadlock) three runs byte-identical on `c` (`plan/step-69-transactions-session.md`) |
| 70 | The wire | landed — PostgreSQL protocol v3's simple query path in `emo/wire`: startup (SSLRequest/GSSENCRequest answered `N`, trust AuthenticationOk), the ParameterStatus set, BackendKeyData, ReadyForQuery, Query with multi-statement strings split by the new `sql.split` over the lexer's tokens, RowDescription with the v0 OIDs, text-format DataRow (booleans `t`/`f`, BYTEA `\x` hex, NULL -1), CommandComplete, EmptyQueryResponse, and ErrorResponse; one session actor per connection over the shared Store, the lock manager moved to `engine.locks` and attached through `RemoteLocks`, `Result.types` carrying the projection types; `wire_demo` (ephemeral port through a ready file, a max-connection stop) and `wire_client` (libpq's zero-parameter `PQexec` path through the standard `postgres` package) pin psql's multi-statement script, the error stop, the client's rows and error, byte-identical across three `check.sh` runs; also the BEAM emitter's `__inst_recv` temp fix, found by the new `sql_demo` loop (`plan/step-70-wire.md`) |
| 71 | Conformance and documentation | landed — the SQL corpus in the SQLLogicTest spirit: six files, 126 cases (`statement ok` with a pinned tag, `statement error` with a pinned `code: message` line, `query` with pinned rows rendered canonically) over one fresh database per run, executed by the data-only `corpus_runner` with per-file counts and collected failures, three runs byte-identical through `projects/emo-db/check.sh` (59 checks); the bench (`bench.emo` modes, `bench/run.sh` timing with one warmup and three timed runs) and `bench/results.md`'s measured table; the measurement found and fixed the read-only statement's WAL fsync (a write-less transaction closes without a batch write) and the corpus found and fixed the DDL-in-transaction refusal leaving the block open; the shipped-surface and measured sections, the corrected stale claims, and the arc-two review of the row store's actual plug points (`plan/step-71-conformance.md`) |
| 72 | The column format | landed — `sql`'s `StoreKind` and the `CREATE TABLE ... STORE = COLUMN` tail (row renders nothing, column renders verbatim, `STORE = TEXT` refuses by name), the catalog's version-2 table definition with the `store` field (a version-1 record decodes as row storage), the record layer's `Storage`/`TableMeta.store`, `create_table_store` refusing column indexes and a primary column, one column family per column (`col_<oid>`), the 1024-row block encoding (row count, null bitmap, the row encoding's widths), `insert_column_tx` rewriting the trailing block through the transaction, `scan_column_tx` walking blocks in rowid order, the reopen's column-family verification, the row path's named guards, the engine's DDL mapping and the `0A000` bridge, the `column_demo` golden (1030 rows across the block boundary, reopen, refusals) three runs byte-identical on `c` through the gate (66 checks), and the encoding-order bug the golden caught on its first run (`plan/step-72-column-format.md`) |
| 73 | The column executor | landed — the record layer's `scan_column_batches` (block id + per-column value arrays) and `column_block_counts` (row counts without decoding), `scan_column_tx` rebuilt on the batches; the engine's routing (SELECT branches to `select_column`, INSERT branches to `insert_column_tx`), the insert-only refusals, the `PColScan`/`PColAggregate` plan nodes, and the aggregate machinery (`classify_select` with the `42803` mixing error naming the column, `resolve_aggregate` with the alias/name rule and the type mapping — COUNT bigint, SUM bigint/double by the argument, AVG double, MIN/MAX the argument's type, `DISTINCT` aggregates refused, zero-row sums NULL — and `AggState` stepping per row and answering); the `count(*)`-only no-WHERE fast path; the engine demo's column section grew to the executor's cases (scan, filter, the five aggregates, the mixing and type errors, the insert-only refusals, the reopen) three runs byte-identical on `c` through the gate (66 checks) (`plan/step-73-column-executor.md`) |
| 74 | The two-engine proof | landed — `htap_demo` (the seeding server: `items` a row table, `cold_items` a column table with 1100 rows across the block boundary, both seeded through the engine, then the wire served exactly as wire_demo) and `htap_client` (the standard `postgres` package reading both engines, then one BEGIN/COMMIT carrying the row UPDATE and the column INSERT, then the post-commit reads); the gate's two-engine phases pinned byte-for-byte behind the psql/libpq probes (psql: the seeded aggregates `1100|605550|1.0|row-999`, the cross-engine transaction `BEGIN/UPDATE 1/INSERT 0 1/COMMIT`, and the post-commit `1101|606651`); the corpus's `column.test` (15 cases: the DDL, the projection and filtered projection, the five aggregates, the zero-row rule `0|NULL`, the mixing/type/DISTINCT/star/insert-only/primary-key refusals) lifting the corpus to 141 cases; the bench's column modes (`column-seed`, `column-scan`, `column-agg`) and the measured rows (the block scan 304 ms / 32895 rows per second, the aggregate 142 ms / 70423 rows per second) (`plan/step-74-two-engines.md`) |
| 77 | WASI preview1 | landed — the built-in host answers `wasi_snapshot_preview1`'s twelve-function subset (args/environ/proc_exit/fd_write/fd_close/fd_seek/fd_fdstat_get/random_get/clock_time_get ENOSYS/sched_yield), everything else link-refusing by name, signatures checked (clock_time_get's i64 precision the one non-i32); resolution explicit table → wasi → register → spectest; the CLI's extra arguments ride the wasi argv and proc_exit's code maps to the exit code, with a module's stdout surviving its own exit (the embedded runner split into `run_embedded_deps_out`, verdict and partial stdout); random_get honest through the `rand` package (the package's first dep); fixtures pin errno numbering, the iovec walk, the argv encoding, and the refusals; the live check runs real `rustc --target wasm32-wasip1` modules — hello world, HashMap seeding, `process::exit(7)` — through `emo wasm run`; found-and-fixed: dune's parallel fixture rules raced the shared package cache (materialize now writes through a per-process temp with an atomic rename and one self-healing retry, and each fixture action pins EMO_CACHE_DIR to a sandbox-local directory); the `emo` host module deferred with the earned-place argument (`plan/step-77-wasi.md`) |
| 78 | The standard library: `template` | landed — text with holes rendered from a `json` context: Go `text/template`'s mechanism, Emo's own surface, pure Emo over the shared runtimes; one-shot `render` and the parse-once-render-many `Set` (new/with/render, redefinition refusing), bare dotted paths with bracket accessors over nearest-binding-then-root resolution, seven ASCII-safe filters in pipelines (upper/lower/trim/length/join/default/escape_html), if/else-if/else chains on "not the zero value" truthiness, `for` over arrays and objects (one name the element, two the index and element — or key and value) with `else`, `template` includes with bindings never crossing the edge and the depth cap naming the chain, `{{- ` / ` -}}` trim markers and `{{! }}` comments; parse and render both strict, every failure an `(R.error, reason)` with the byte position, and the value split refusing what has no text (a null hole, a container hole); `template_demo` and `template_edge` byte-identical on all five targets; the goldens flushed two compiler bugs — the IR's module-level def mangle skipped `sanitize_ident` (a def name's `?` lowered raw into TypeScript/OCaml identifiers), and the BEAM emitter's threaded-chain case registered a branch's pattern bindings before the per-branch save (a sibling arm's bindings leaked into a later continuation's live set, dying as erlc `unbound variable`) — and settled the bare-`}}` question: outside an action it is text, not an error (`plan/step-78-stdlib-template.md`) |
| 79 | The repl's line editor | landed — the interactive session edits its input with the vendored upstream linenoise (BSD-2, pinned at `a473823d`, two marked patches: the edit session's temporary history entry pops on Ctrl-C and end-of-input as ENTER pops it — upstream leaks one empty entry per Ctrl-C into the history file — and the blocking read's verdict errno is captured before the stop's cleanup and restored after, that cleanup's `isatty`/`tcsetattr` probe clobbering the verdict otherwise), compiled into the CLI through dune's `foreign_stubs` behind the `emo_linenoise` binding module whose stubs follow OCaml's mixed-variant encoding (constants and payload constructors numbered independently — the first global numbering read `Interrupted` as `End_of_input` and made `Ok ()` a read through address −7); the input seam carries the prompt text and answers `Line`/`Aborted`/`Eof`, `unbalanced` shares its bracket count with the continuation prompt (two spaces per open `{`/`(`/`[`, plain dots for an unlexable pending source), and the editor takes the seat only when stdin and stdout are both terminals — pipes, redirects, and the tests keep the plain path byte for byte; the history rides per line (1000 entries), loaded and saved at the session's edges to `EMO_STATE_DIR/repl-history` else `XDG_STATE_HOME/emo/repl-history` else `$HOME/.local/state/emo/repl-history` (unreadable/unwritable warns on stderr, missing says nothing, no home means no file), every non-empty line added as typed; Ctrl-C abandons the pending input and the session survives; the tests drive the real C editor over a pipe through upstream's `LINENOISE_ASSUME_TTY` hook — the typed line, the up-arrow recall, the leak-free interrupt, the input's end, and a two-session persistence round-trip; the live pty run on a real terminal pinned the indented continuation prompts, the Ctrl-C abandon, and the cross-process recall; TAB completion deliberately out (the callback rides the binding; what completes is a design of its own) (`plan/step-79-repl-linenoise.md`) |
| 81 | The standard library: `time` | landed — the language's clock arrives as the standard library's `time` package over three runtime doors (`time_now_ms`, `time_mono_ns`, `time_sleep_ms`), the timing family pure Emo over them: a `Time` of UTC epoch milliseconds whose calendar fields compute in pure Emo (Hinnant's civil arithmetic, floor division everywhere, byte-identical on every target), `mono()` the explicit monotonic instrument, the strict nine-token layout formatting (UTC always, a token letter that opens no complete token raising naming the byte, `format_iso`/`format_http` the presets), durations as plain Int64 milliseconds with the conversion family playing the constants' role, and the seconds-speaking timing family (`sleep` the exact-ish park, `after` the scheduled one-shot in its own process, `tick` the calling process's never-returning heartbeat whose block's `halt()` is the stop); the doors ride the interpreter and both OCaml schedulers (a `Sleep` effect on the IO deadlines' timer lists), the C runtime (a sleeper field beside the fd park, send never waking it), the wasm host (the clock half as two imports, the timing half raising at the call), the TypeScript hosts (Node and browser), and BEAM (`os:system_time`, `erlang:monotonic_time`, `timer:sleep`); the goldens flushed a compiler-structure gap and four emitter bugs — the IR's Void-body exit positions lowered a bare trailing call as an Effect, invisible to every backend's tail machinery (the lowering now turns it into the Return it is, with the C emitter's Void return path emitting its expression without re-pooling the answer's own claim, and the interpreter's frame threading tailness through the statement walk), the c backend's Void-return discard pooling the claim twice (emosh segfaulted on a doubly-released builder cell), the c backend's closure capture never walking a `Send` statement's operands (the heartbeat's `owner <- ...` capture now lands), the TS emitter's `receive` statement carrying no trailing `;` (a following `(`-opening statement parsed as a call), and the BEAM emitter learned that Core Erlang has no wildcard (two `_` in one pattern now lower as distinct fresh variables); stale "the language has no clock" stances updated to name the owner (`plan/step-81-stdlib-time.md`) |
| 76 | `emo wasm run`: the CLI rung | landed — the CLI executes a `.wasm` artifact through the embedded driver (the compiler never linking the runtime): the artifact's absolute path rides in as a host-injected binding, the driver reads it through `file` and loads it through `wasm` both shipped in the binary, instantiates (the start function runs), and walks the entry ladder (`_start`, then `main`, then the one-line summary for a module naming neither); results in the runtime's `value : kind` format, every failure the reason on stderr with exit 1; `run_embedded` generalized to `run_embedded_deps` (the publish/login paths delegating unchanged), the embedded scratch projects' lockfile notice quieted; six tests in `test/emo_cli`'s `wasm_run` group, artifacts as hex decoded in-test (no blob in the repository); docs EN+zh (`plan/step-76-wasm-cli.md`) |
| 75 | The wasm package: the execution surface and the host interface | landed — the Emo-written runtime moves into the bundled registry as the `wasm` stdlib package with its execution layer on the root (`load`/`instantiate`/`call`/`get_global`/`read_memory`/`write_memory`/`register_instance`/`describe`, the value constructors and `as_*` accessors over the `(kind, bits)` model) over the R error split; the host-import table of `(module, name, fn)` triples with the uniform closure signature resolves ahead of the register namespace and the built-in `spectest` host and refuses an entry naming no import; the c backend grows module-level `var` (static cells, pooled-claim reads, the write-barrier assign, declaration-order init at the root entry) because the interpreter's dep-check universe resolves against `c` — all five fixtures and the demo golden byte-identical on the interpreter and the c target, the whole repo's runtest green, the manifest honestly claiming `ocaml` and `c`; the package reference at `docs/stdlib/wasm.md` EN+zh, the temp notes retired, and `examples/wasm_demo` riding the committed-lockfile suite; rung one of the wasm ladder (73 the CLI's `emo wasm run`, 74 the `emo` host module / WASI) (`plan/step-75-wasm-package.md`) |
| 80 | The standard library: `uuid` | landed — the `uuid` package: the RFC 9562 identifier as one immutable 16-byte `Uuid` value rendering itself through the `to_string` protocol, answering `to_bytes`/`version`/`variant`/`is_nil?`/`is_max?` and sorting through the RFC 6.11 big-endian `compare`; `v4` drawing 122 random bits over `rand.bytes`, `v7(now_ms)` taking the Unix time in milliseconds from the caller's own clock (`time.now()`) over 74 random bits with a negative or 48-bit-overflowing timestamp raising, and `v3`/`v5` the deterministic name-based doors over `crypto.legacy` with the four IANA namespace IDs of Table 3 beside them; `parse` taking exactly the canonical 36-character hex-and-dash form, case-insensitive on the digits, every rejection naming the first offending byte, and `from_bytes` refusing a length other than 16; scoped to Go's standard `uuid` spine with the name-based versions and the introspection pair filled in where the RFC pins the shape; v1/v2/v6 and a v8 constructor out, named; `uuid_demo` riding the RFC's Figure 1 and Appendix A vectors (verified against Python's standard implementation) structure-only on the random doors, byte-identical on the interpreter, c, typescript, wasm, and beam lists (`plan/step-80-stdlib-uuid.md`) |
| 84 | The standard library: `toml` | landed — TOML 1.1.0 as the standard library's `toml` package: a `Toml` value tree mirroring the json and yaml design (seven kinds, no null — TOML has none), the four date-time forms one `TomlDateTime` class whose `datetime_kind()` names the form and whose `to_text()` renders the canonical text back, pure Emo over the shared runtimes with the float package's exact-decimal constructor under every number; decode covers the full 1.1 surface (the `\e` and `\xHH` escapes, seconds omittable, lowercase `t`/`z`, the space delimiter try-and-see so a plain date followed by other text still reads as the date, multi-line inline tables and trailing commas, arrays with comments) and the strict redefinition rules, assembling while it parses over origin-tagged nodes — dotted keys close their tables to headers, inline tables close at the brace, `[[x]]` appends only to arrays and a deeper header descends into the latest element, implicit supertables declare at most once (`[x]` after `[x.y.z.w]` the spec's own exception); `inf`/`nan` refuse (BEAM carries no non-finite values, the yaml stance) and integers overflow-check per spelling down to the exact minimum; encode is the document form, each table's scalars first then its `[a.b]` and `[[a.b]]` sections, `decode(encode(v)) == v` at the value level; `toml_demo` and `toml_edge` (ninety refusals each printing its reason) byte-identical through the five compiled lists; the edge battery flushed seven package bugs — the basic string's fill answering the write length where the next index belongs, hex escape digits read with the wrong weights (`\u4e16` decoded as U+0136 and the surrogate checks sat inert), the float buffer counting the underscores (`1_000.000_1` as 9952.0001), the exponent value eating the underscores as digits (`1e1_0` an exponent of 570), `doc_inline?` answering true for all-table arrays (the same value emitted inline and as sections), section lines rendering the full dotted path, and the date-time class missing the interface — and the compiled goldens flushed three backend bugs, each pre-existing on the tree and each invisible until a package leaned on the shape it breaks: the TypeScript Void tail-call driver had no exit (every Void tail recursion spun forever on TS — json's `fill_spaces` included — the whole ts_golden suite burning CPU), the BEAM runtime dispatch bound its builtin arm through a clobberable map (chains two interfaces deep refused by erlc on an unbound variable — json_demo's single-level chains never hit it), and the wasm `deep_eq` had no tuple arm (any class field of `Array[(A, B)]` compared unequal to its own twin — the toml root table, json's `JsonObject`, latent until a golden compared a decoded tree) (`plan/step-84-stdlib-toml.md) |
| 85 | WASI 0.3: Emo programs as standard command components | landed — `emo build --target wasm --wasi` wraps the WasmGC module in a WASI 0.3 command component (`wasi:cli/run@0.3.0`) wasmtime 46+ (`-S cli`) executes: stdout/stderr ride the native stream cycles through `wasi:cli/stdout`+`stderr`, the exit code through `wasi:cli/exit`, the import table remapped from the eighteen `emo.*` doors to twenty-seven standard ones — `wasi:filesystem` (descriptor as a `(sub resource)` export, open-at, the directory-entry stream, the one-string mutations), `wasi:filesystem/preopens` (the table the path resolution anchors on), `wasi:random/random`, `wasi:cli/environment`; the provider module grew the canonical realloc the host-written lists allocate through, sharing the bump cursor cell with the guest; the store operand order (value before address) fixed at five sites; the file chain's last mile fixed at T85.7 (five guest-side bugs each pinned by a probe, then the directory door's `read-dir-entries`, the scan's batch shape, and the harness's guest-root mapping); the guest-side `%g` renders every float (T85.8, seven wat-level bugs found and fixed on the way); `wasi_examples` — 66 demos byte-identical with the Node list, skipping without wasmtime — and wasmtime-smoke's execution rung (62/62) pin the doors; found, not fixed: the more-async-builtins gate pressure (`plan/step-85-wasi03.md`) |
| 86 | The standard library's manual pages: `emo man` | landed — `emo man` lists the pages the bundled standard library carries and `emo man <package>` renders one as a man page (NAME from the overview's table, SYNOPSIS from the embedded manifest's pin and `require`, DESCRIPTION carrying the doc's own sections and examples, SEE ALSO); the pages ride the binary as generated data — `devtools/gen-man-data.sh` reads `docs/stdlib.md` and `docs/stdlib/*.md` at build time, the stdlib-source route — so an installed binary answers with nothing beside it, and the renderer reads the docs' Markdown subset (body reflowed to `COLUMNS`, code never reflowed, wide tables wrapped cell by cell); `emo man stdlib` renders the overview, `MANPAGER`/`PAGER` is used only when it can run, an unknown name refuses on 65, and `test/emo_cli`'s `man` group pins the list, a page, and the refusal (`plan/step-86-emo-man.md`); widened 2026-12-06 to the manual's one door — the introduction pages and the core structures answer under `emo man` as well, `emo docs` and `emo lang` are gone, and a piped run prints a page's markdown |
| 87 | WASI's file half: preopens and path_open | landed — the preview1 host reads and writes files inside a granted directory: the preopen table is the grant (`wasm.set_wasi_preopens`, the CLI's `--dir HOST[::GUEST]`), empty by default — no grant, no file system — `fd_prestat_get`/`fd_prestat_dir_name` walk the discovery, `path_open` resolves lexically inside a preopen's root (a climb past it ENOTCAPABLE, an absolute path under no preopen the same refusal), and every open rides one os door — read, write (create + truncate, the stdio "w" shape, the CREAT/TRUNC oflags), append (the APPEND fdflag) — with `fd_read` (one os read at the iovecs' total length, the bytes scattered back in order), `fd_write`, `fd_seek` (the new `os_lseek` door), `fd_close`, and `fd_fdstat_get` grown to file fds; the foundation is the os package's own POSIX semantics, not a second file story, and the ring flushed three pre-existing drifts — the errno table's ENOSYS and ESPIPE off by one against wasip1.h (51/69 → 52/70), fd_seek's import shape pinning its i64 offset as an i32, and the fixture's link-refusal probe now naming `fd_readdir`; the fixture builds its own sandbox through the os doors and pins every verdict byte for byte (`plan/step-87-wasi-files.md`) |
| 88 | WASI's file half, rung two: listing, stats, mutations | landed — directories open (the DIRECTORY oflag, a stat before the open answering ENOTDIR for a file), the fd table carries the host path and the grant root so every resolution stays confined, `fd_readdir` lists statelessly (the caller's cookie the position, entries whole-only into the buffer, d_type UNKNOWN with `path_filestat_get` the type channel), `fd_filestat_get`/`path_filestat_get` stat through the new path-shaped `os_stat` door (the times at the wall door's millisecond resolution scaled to nanoseconds; stdio answering character device; an unlinked-open's stat answering the miss, named), and the four path mutations (create/remove directory, unlink file, rename — both sides resolving under their own dirfds) ride the os doors that already exist, the errno text channel grown to EEXIST/ENOTEMPTY/EXDEV/EPERM; the lookupflags' symlink-follow bit is required (no lstat — a no-follow lookup refuses EINVAL rather than follow silently); the fixture lists the root by cookie, opens and lists a made directory, pins the stats' filetype and size, and walks the rename/unlink/rmdir chain, the link-refusal probe now naming `fd_pread` (`plan/step-88-wasi-files2.md`) |
| 96 | The drawing surface: `scene` and `ui.canvas` | landed 2026-11-28 — the shared vector-canvas contract becomes data: a `scene.Op` interface with `rect`, `line` and `text`, a `scene.Painter` interface with `paint` walking one scene, and `ui.canvas(ops, event, style)` as the core's ninth node. Every backend supplies a painter — SVG and terminal in pure Emo, AppKit over Core Graphics, GTK over cairo, the DOM over Canvas 2D, the framebuffer over its existing surface — so one scene value renders a candlestick chart everywhere. The text legs (debug, SSR, terminal) are byte-identical on all five hosted targets; the raster legs pin their own digests, because antialiasing is not portable. The scene is plain coordinates, three ops and an alpha channel; circle/polygon, transforms and dashes wait for named triggers. No new syntax and no new marshaling tier (`plan/step-96-scene-canvas.md`) |
| 97 | The pointer: a second sink, local coordinates, hover, drag, wheel | landed 2026-11-28 — `Pointer.point(tag, code, x, y, dx, dy)` as the seam's second single-method interface (kind and mods packed into `code`), `Backend.mount`'s third parameter, and `Registry.on_pointer`'s name-keyed factory. Kinds and modifier bits are the core's vocabulary (the keys' shape); the canvas node's `event` is the target and coordinates are local to its frame. AppKit, GTK and the DOM take the point from the widget under the pointer, the framebuffer scans its frames, and the debug and terminal backends step one by hand or from a script. A pointer tag and a click tag refuse each other's sink. Focus is step 98, deliberately not folded in (`plan/step-97-pointer.md`) |
| 98 | Focus: application-owned identity, Tab traversal, the caret | landed 2026-11-28 — focus is application state, not a toolkit fact: the model names the focused field, `ui.focused_input(value, event, caret, style)` marks it, and a backend mirrors the decision to its toolkit (`makeFirstResponder`, `grab_focus`, `focus()`). `key_shift_tab` joins `key_tab`, a backend forwards both on the focused field's tag and consumes the toolkit's own traversal, and `ui.next_focus`/`prev_focus` move through the application's list with wrapping. A caret is steering applied only when the value changed, so typing is not reset; reading the native caret back waits for an editor that needs it. The terminal and framebuffer have no first responder and say so; SSR renders `autofocus` (`plan/step-98-focus.md`) |
| 99 | Effects and subscriptions: a clock, timers, frames, a channel | landed 2026-11-29 — a subscription is a value (`timer`, `once`, `frame`, `channel`) carrying a registry tag and a period; `Clock.schedule(subs, events)` is the backend's one method (browser timers and `requestAnimationFrame`, `NSTimer`, `g_timeout`), and a `ManualClock` records the set and fires a tag on demand. `ui.run_subs`/`run_subs_raw` add the `subs` function and the clock without changing `run`, the loop re-schedules after every delivery so a model that drops a sub stops it, and a timer tick is the application's own message. The channel's transport is the backend's, named as a later rung (`plan/step-99-effects.md`) |
| 100 | Style: colour, type, borders and text measurement | landed 2026-11-29 — `Style` carries a `Look` value: an ink and a fill (packed RGBA words in `(R, Int64)`), a font family, an optional size, a `regular`/`bold` weight, and a border width and colour, each a `with_*` copy. Every backend paints what its platform honors — the Web backends emit the same CSS, the terminal emits truecolor SGR (an unstyled run writes no escape), AppKit sets colour/font/background/border on the native control, GTK sets a per-widget CSS provider — and `ui.text_width` measures a run at `0.6 × size` per byte, so a `size`d label widens its box. The style corpus is byte-identical on the interpreter and all five compiled targets; existing goldens unchanged (`plan/step-100-style.md`) |
| 101 | Overlay layout, scroll viewports and split panes | landed 2026-11-29 — three nodes extend the two-axis layout: `overlay(children, style)` stacks its children in one frame in draw order, `split(first, second, ratio, axis, event, style)` divides one axis at a ratio with a divider a drag resizes, and `Scroll` carries an `(R, (Float64, Float64))` offset (`scrolled`) so it is a real viewport, its content placed at the offset and clipped to the frame. The diff continues all three by class, the debug form prints only the set offset, and the terminal clips a scrolled viewport to its rows. The layout corpus is byte-identical on the interpreter and all five compiled targets, the terminal's `layout/` golden pins the three placements, and existing goldens are unchanged (`plan/step-101-layout.md`) |
| 102 | The widget vocabulary | landed 2026-11-29 — the controls a screen is made of are composable functions in the core's `widgets` module, not new node classes: `checkbox`, `tabs`/`tab`, `slider`, `separator`/`vseparator`, `dropdown`, `menu`, `tooltip`, `table` and `dialog`, each built from the primitives the tree already has (a row of a box and a label, a track and a thumb, an overlay). Because none is a new node, every control runs on every backend at once and no backend learns anything; the state is the model's, as focus and a scroll offset are, and the events are the registry tags `view` already takes, so no sink or payload is added. The widget corpus renders every control through the debug backend and is byte-identical on the interpreter and all five compiled targets (`plan/step-102-widgets.md`) |
| 103 | The proof application: a live candlestick chart | landed 2026-11-29 — the milestone's acceptance: `apps/chart/` is a portable model, `update`, `view` and `subs` that pans by drag, zooms by wheel, reads a crosshair from the pointer and advances a live candle on the clock. The data-to-pixel mapping stays in the application, the crosshair is a pointer read, and the live feed is a `timer` subscription stepped by a `ManualClock`. The chart corpus steps a drag, a wheel, a crosshair and a tick and pins the debug form and the SVG on the interpreter and all five compiled targets; `apps/chart/check.sh` builds the server-rendered, terminal and browser entries and pins their bytes to the interpreter's. M45's proof — one application every backend renders — is this chart (`plan/step-103-chart.md`) |
| 104 | Window facts and viewport scrolling | landed 2026-11-29 — the window becomes a readable `ui.Window` (width, height, scale) a backend supplies through `Screen`; resize is an `Effects` subscription (`Clock` renamed, `on_resize` added) delivered into the same sink; a `Scroll`'s offset is the model's, with an event tag and a wheel delivered on it while the Web backends stop scrolling themselves; a stepped `ManualScreen` reflows and scrolls a corpus byte-identically on the interpreter and all five compiled targets (`plan/step-104-window-and-viewport.md`) |
| 105 | Text layout: wrapping, ellipsis and multi-line display | landed 2026-11-29 — `Wrap` (`no_wrap`/`words`/`ellipsis`) is a `Style` value each backend performs with its own layout; `ui.paragraph` is sugar over the one text node; `ui.text_width` stays the documented estimate because a pure `view` has no backend to ask; multi-line editing, selection, the clipboard and input methods are explicitly out of scope; a text corpus is byte-identical on the interpreter and all five compiled targets, and `no_wrap` leaves every existing golden unchanged (`plan/step-105-text-layout.md`) |
| 106 | Theme and placed style | landed 2026-11-29 — a `Theme` value is resolved once in `view` with no cascade, selector or backend change; `radius`/`opacity`/`visible`/`float` are `Style` properties each backend paints or places, and explicit placement is a style rather than a node; a hidden node keeps its identity across a patch; the theme and placement corpora are pinned on the interpreter and all five compiled targets (`plan/step-106-theme-and-placement.md`) |
| 107 | The wasm runtime speaks WasmGC | in progress 2026-12-07 — T107.1–T107.5 and T107.8 landed: the type model, the instruction shapes, the validator, the interpreter, and the `emo` host, pinned by `gc-fixture.emo` and `emo-host-fixture.emo` on the interpreter, `c`, and `ocaml`; `projects/emo-wasm` runs `emo build --target wasm` output — hello world and 74 of the 95 examples that build for `wasm` byte-identical to the Node host, none differing, the runner's call stack its own since the frame machine (262,144 frames, then the trap `call stack exhausted`). T107.6's compute-heavy examples — twenty did not finish in 600 s before the machine, and the four retried under it do not either — and T107.7 (the GC conformance corpus: its generator landed through the reference parser (T-32: 327 cases and 933 run commands at the second pin), its function-references half passes on `c`, and the GC half waits on the package's 16 verdicts, registry crash and missing run-list words — `CHECK.md`) are open (`plan/step-107-wasm-gc.md`) |
| 108 | The rich style | landed 2026-12-10 — `Style` grows the per-edge `Insets`, the four size bounds (the pair refusing to cross at the copy), the aspect ratio (deriving the unfixed axis, refusing `r <= 0`), the overflow clip and the run's seat; `Look` grows the gradient ground (a two-stop ramp along one axis, replacing the flat fill where set), the italic face and the shadow; the Web backend maps every new field, the native box models measure the layout facts, and the rich-style corpus and four refusal goldens are pinned on the interpreter and all five compiled targets (`plan/step-108-rich-style.md`) |

The deep-C-FFI assessment (`plan/hosted-native-ffi.md`) precedes step 23; it is a design record, not a numbered step.
