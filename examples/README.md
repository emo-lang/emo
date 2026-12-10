# Examples

Each directory is a runnable demo project. Every program's compiled
binary matches the interpreter byte-for-byte (asserted by the
`bootstrap` test suite); the demos here are chosen to show the
language's design, not just its features.

## The guided tour

- **[`language_tour/`](language_tour/)** — the core ideas in one
  narrated program: classes as immutable value types, structural
  interfaces, enums with the tuple-tag idiom, the mutability layers,
  and trailing blocks. Start here.
- **[`pipeline/`](pipeline/)** — concurrency as an assembly line:
  `do` / `<-` / `receive` with deterministic output from concurrent
  processes.
- **[`tcp_echo/`](tcp_echo/)** — direct-style networking: a server and
  a client in one program, with the standard library resolved through
  the registry.
- **[`time_demo/`](time_demo/)** — the clock and the heartbeat: a
  fixed moment built from parts and formatted through the strict token
  layouts, the calendar fields, the between family, the conversions,
  the monotonic clock around a sleep, three ticks ending in the block's
  own `halt()`, and one scheduled `after`.
- **[`numerics/`](numerics/)** — the compiled backends: `foreign def` C
  bindings and a specialized numeric kernel, compiled to one binary.

## Acceptance examples

- **[`fib/`](fib/)** — recursion, tail calls, and an arrow function.
- **[`hello_world/`](hello_world/)** — the smallest program.
- **[`if_expr/`](if_expr/)** — the one-line `if` expression picking
  values, nested and as an operand.
- **[`loops/`](loops/)** — the three-clause `for` and `while`, with
  `break`, `continue`, and nested loops.
- **[`objects/`](objects/)** — classes, enums, interfaces, equality.
- **[`atomic_cell/`](atomic_cell/)** — `Atomic`, Box's synchronized
  sibling: the Int64 cell's nine operations and the Bool cell's logical
  family, `compare_exchange` answering its pair on a hit and a miss, a
  cell behind a class field reached where its type is open, equality
  by the values held, and `fetch_add`/`fetch_sub` wrapping at Int64's
  ends — byte-identical on all seven paths, QEMU included.
- **[`builtin_names/`](builtin_names/)** — a class whose methods carry
  names the builtins also use (`length`, `get`, `set`, `push`,
  `to_string`), called on a statically-classed receiver and on one a
  `Box` read leaves open: the instance answers first on every target,
  whatever the name.
- **[`to_string_render/`](to_string_render/)** — the `to_string`
  protocol: a class supplying its own rendering through `println`,
  interpolation, and containers, a class rendering as its structure
  dump — the defined default, byte-identical on every target — and
  both across a module boundary.
- **[`shop/`](shop/)** — the module system: the directory tree is the
  module tree, with an `internal/` private subtree.
- **[`http_roundtrip/`](http_roundtrip/)** — an HTTP server and client
  round-trip on localhost in one direct-style program.
- **[`error_matching/`](error_matching/)** — the built-in `R` pair
  matched in `case`, the errors example's matching half, golden
  byte-for-byte on all six targets.
- **[`specialize_shapes/`](specialize_shapes/)** — the shapes Stage B's
  native body lowers unchanged: an enum `case`, a type value, and a def
  taken as a value. A container literal stays dynamic instead.
- **[`errors/`](errors/)** — the README's error-handling snippets run
  verbatim: ok/error matching, the assert-match binding, and a
  violation raising (one program each; the raise ends the process with
  the crash report).

Each demo that produces deterministic output carries an
`expected.txt`; run the program and compare.

## Project examples

- **[`tui_menu/`](tui_menu/)** — a terminal menu built on the EmoUI
  project's portable `ui` core and its `ui_tui` backend: a model, a
  pure `update`, a pure `view`, and `ui.run` with a scripted input. It
  is the one example that depends on a **project package**
  (`projects/emo-ui/`) rather than the standard library, so the
  compiler's suites skip it; `projects/emo-ui/tui/check.sh` stages the
  registry it needs and checks it on every target it declares.
- **[`counter/`](counter/)** — the click loop's smallest TUI program on
  the same core and backend: two buttons, the count they move, and the
  four clicks the script delivers. Like `tui_menu/` it depends on a
  project package, so the compiler's suites skip it;
  `projects/emo-ui/tui/check.sh` checks it on every target it declares.
- **[`ssr_page/`](ssr_page/)** — a server-rendered page built on the
  same core and the EmoUI project's `ui_ssr` backend: one model, one
  pure `view`, a full document for the first request, and the fragment
  the browser swaps in after a form submits. Like `tui_menu/` it needs
  the project's registry, and `projects/emo-ui/ssr/check.sh` checks it
  on all five hosted targets.
