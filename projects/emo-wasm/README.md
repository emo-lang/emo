# emo-wasm

A standalone WebAssembly runner written in Emo on top of the standard
library's [`wasm`](../../docs/stdlib/wasm.md) package. It runs the
WasmGC modules `emo build --target wasm` emits — the twenty `emo`
doors they import are built into the package — beside any core module
the package's dialect covers.

## Build and run

Compile to a native binary (the default `c` target):

```bash
cd projects/emo-wasm
emo build main.emo -o emo-wasm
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
emo build main.emo --target wasm -o hello-wasm
../../projects/emo-wasm/emo-wasm hello-wasm.wasm
Hello, world!
```

The bytes are the ones `emo run --target wasm` prints under the
compiler's Node host. The runner is an interpreter written in Emo: a
module that prints is done at once, while a compute-bound loop runs
about a thousandth of V8's pace. A wasm call stack is the interpreter's
own, not the process stack's: 262,144 frames fit — the blocks open in
them and the operand slots have bounds of their own — and a call past
any of them is the trap `call stack exhausted`, where the Node host
refused long before.

## Usage

```text
emo-wasm [--dir HOST[::GUEST]]... <artifact.wasm> [ARG...]
```

- `--dir HOST[::GUEST]` (repeatable) grants a host directory to the
  module through WASI preview1 preopens (the guest path defaults to
  `/`). Without a grant the module sees no file system.
- Extra arguments after `<artifact.wasm>` are exposed through WASI's
  `args_sizes_get` / `args_get` (`argv[0]` is the artifact's basename).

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
