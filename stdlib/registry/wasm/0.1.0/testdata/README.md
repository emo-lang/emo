# The vendored WebAssembly spec corpus

`cases.all.txt` holds the binary-form module cases of the official spec
suite; `cases.smoke.txt` is the representative subset the default
`dune test` runs. A case line is:

```
<file>.wast:<line> <ok|malformed|invalid|pending> <hex module bytes>
```

- **Upstream:** github.com/WebAssembly/spec, pinned at
  `3cbf75868f7ce301da14a1d2f643d1e8f34cdf00` (2023-06-01) — the
  revision the lists here were vendored from. Newer revisions carry
  the GC text, which wabt 1.0.42 — still the newest release — does
  not parse at all; the vendoring tool's own dumper (below) reads it.
  The target of the MVP lists is the core spec's MVP instruction set,
  so the older pin is the honest bar.
- **Licence:** the upstream test suite is Apache License 2.0; these
  derived case lists carry the same licence.
- **Regeneration:** fetch the pinned revision, then, from the
  repository root:

  ```
  devtools/vendor-wasm-spec /path/to/spec stdlib/registry/wasm/0.1.0/testdata/cases.all.txt
  ```

  The tool runs `wast2json` from wabt where it parses the text and
  otherwise falls back to `devtools/wasm-spec-dump.ml`, a dumper built
  on the checkout's own reference interpreter whose `dune` and
  `menhir` dependencies live in the opam switch, so nothing is
  installed. It reads every `test/core` family, the GC text included.
  A name that is a directory under `test/core` expands to the `.wast`
  files beneath it (the GC family is `gc`); the newer families sit at
  the testsuite's second pin,
  `4be0857b2e017869ed4c1e7e834a08bdada5caf8` (2026-12-03). The
  checkout itself is fetched by hand, once, and never committed.
- **Pending cases:** every case is vendored `pending`; the decoder and
  validator tasks flip cases to their claimed verdict as the runtime
  grows the matching capability. The runner skips pending cases and
  prints their count, so the gap is visible on every run. Step 21 is
  done when nothing is pending.

## The run list (step 22)

`runs.all.txt` vendors the spec suite's *commands* — the interpreter's
corpus; `runs.smoke.txt` is the representative subset the default
`dune test` runs. A run line is

```
<file>.wast:<line> <verdict> <command> <payload...>
```

`<verdict>` is `pending` until a sweep claims it, then the expected
outcome: `ok`, `return`, `trap`, `uninstantiable`, or `unlinkable`.
`<command>` is one of:

```
module <hex> <name-hex>            instantiate a binary module (its wast name, or `.`)
register <name-hex> <as-hex>       register a named instance under an import name
invoke <ref> <export-hex> [args]   call an exported function
get <ref> <export-hex>             read an exported global
```

Names are UTF-8 hex (export names in the suite contain spaces and
control bytes). `<ref>` is `.` for the last instantiated module or
`@<name-hex>` for a named one. An `invoke`/`get` carries its expected
values after `=`; a bare action or a trap has none. Value words are
`i:<u32>`, `I:<i64>`, `f:<u32 bits>`, `F:<i64 bits>` (all decimal, the
64-bit ones two's complement), `ref.null` (any null), `ref.extern:<n>`,
`ref.func:<n>`, the GC reference patterns the dumper introduces —
`ref.host:<n>`, `ref.extern` (any non-null externref), `ref.any`,
`ref.eq`, `ref.i31`, `ref.struct`, `ref.array`, `ref.exn` (a non-null
reference of that heap type) — and the NaN classes `nan:canonical` /
`nan:arithmetic`.

The `assert_malformed` / `assert_invalid` commands belong to the case
list, not this one; `assert_exhaustion` is out of scope (no host stack
limit is modelled).

- **Regeneration:** the same pinned checkout, then

  ```
  devtools/vendor-wasm-spec runs /path/to/spec stdlib/registry/wasm/0.1.0/testdata/runs.all.txt
  ```

- **Pending commands:** as with the case list, everything lands
  `pending`; the sweeps flip families to their verdicts
  (`devtools/vendor-wasm-spec runs-flip`). The runner skips pending
  commands and prints their count. Step 22 is done when nothing is
  pending and nothing fails.
