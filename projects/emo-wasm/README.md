# emo-wasm

A standalone WebAssembly runner written in Emo on top of the standard
library's [`wasm`](../../docs/stdlib/wasm.md) package.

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
code becomes the process exit code; decode, validation, link, or trap
errors print to stderr and exit with status 1.
