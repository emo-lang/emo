# emo-wasm

A standalone WebAssembly runner written in Emo on top of the standard
library's [`wasm`](../../docs/stdlib/wasm.md) package. It runs the
WasmGC modules `emo build --target wasm` emits — the twenty `emo`
doors they import are built into the package — beside any core module
the package's dialect covers.

## Build and run

Compile to a native binary (the `c` target):

```bash
cd projects/emo-wasm
emo build -t c main.emo -o emo-wasm
./emo-wasm path/to/module.wasm
```

Or run directly through the interpreter during development:

```bash
cd projects/emo-wasm
emo run main.emo -- path/to/module.wasm
```

## Running what the compiler builds

```bash
cd examples/hello_world
emo build main.emo --target wasm -o hello-wasm.wasm
../../projects/emo-wasm/emo-wasm hello-wasm.wasm
Hello, world!
```

The bytes are the ones `emo run --target wasm` prints under the
compiler's Node host. The runner is an interpreter written in Emo: a
module that prints is done at once, and a compute-bound loop runs tens
of times slower than V8 rather than three orders of magnitude — the
module's code is decoded once when it loads into a flat instruction
stream, so a hand-written instruction costs about a quarter of a
microsecond and 100,000 boxed loop iterations take about 3.6 s. A wasm
call stack is the interpreter's own, not the process stack's: 262,144
frames fit — the blocks open in them and the operand slots have bounds
of their own — and a call past any of them is the trap `call stack
exhausted`, where the Node host refused long before.

## Usage

```text
emo-wasm [--dir HOST[::GUEST]]... <artifact.wasm> [ARG...]
```

- `--dir HOST[::GUEST]` (repeatable) grants a host directory to the
  module (the guest path defaults to `/`). The grant is the whole file
  system, and it rides both door families the same way: the WASI
  preview1 preopens and the `emo` host's own `file` and `os` doors —
  a path outside every grant refuses with `not granted`, and without
  a grant the module sees no file system at all (`os.getcwd` refuses
  with it). A grant covers the module's own absolute paths: the
  plot's `file.write("/Users/you/Desktop/a.svg", …)` wants
  `--dir /Users/you/Desktop`.
- Extra arguments after `<artifact.wasm>` are exposed through WASI's
  `args_sizes_get` / `args_get` (`argv[0]` is the artifact's basename).

The `--dir` value is `HOST[::GUEST]`: `HOST` is a directory on your
machine — absolute, or relative to where you run the runner — and
`GUEST` is the path the module sees it at. Both door families ride the
mapping — the WASI preview1 paths and the `emo` host's own `file` and
`os` paths alike. Without `::GUEST` the mount is same-place (the
directory appears at its own absolute path), so the module's absolute
paths mean exactly what they mean on `c`: the plot demo's
`file.write("/Users/you/Desktop/a.svg", …)` runs with
`--dir /Users/you/Desktop`. A `::GUEST` is the deliberate redirect —
the module's `/a.svg` lands in `./out` with `--dir ./out::/`.

```bash
emo-wasm --dir /Users/you/Desktop plot.wasm    # same-place: the Desktop write lands
emo-wasm --dir ./out::/ plot.wasm              # the module's /a.svg lands at ./out/a.svg
emo-wasm --dir ./out::/data plot.wasm          # the module sees ./out at /data
emo-wasm --dir=/Users/you/Desktop plot.wasm    # the same grant, the = spelling
emo-wasm --dir ./out --dir ./tmp plot.wasm     # grants accumulate, one per --dir
```

A path no mount covers refuses with the door family's own sentence and
the grants spelled back — `not granted (the grants cover ./out)`, or
`no grant was given` with none; the refusal never touches the host, so
it does not leak whether a path exists. `os.chdir` is confined to the
mounts, `os.getcwd` answers the module's own (guest) spelling, and an
os failure's reason is rewritten to the path the module asked for. The
compiler's Node host gates its doors behind the same-shaped grants and
answers the same sentences — and like `emo-wasm` without `--dir`,
`emo run --target wasm` also grants no directory by default: pass
`--dir` to `emo run` (for example `emo run --target wasm --dir . main.emo`)
to grant one explicitly.

The runner loads, validates, and instantiates the module (running its
`start` function if present), then walks the entry ladder:

1. `_start` export
2. `main` export
3. If neither exists, prints `wasm.describe(module)` (one-line summary)

Export results print one per line as `value : kind`. A WASI `proc_exit`
code becomes the process exit code, and so does the `emo` host's
`abort` (which prints `ABORT: <message>` to stderr and exits 1);
decode, validation, link, or trap errors print to stderr and exit with
status 1.
