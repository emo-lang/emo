# Running Every Target

This guide walks one scaffolded project, `demo`, through every compilation target and shows how each artifact is run. The interpreter is not a target: `emo run` evaluates the module tree directly, while `emo build` produces an artifact for a named target — `c`, `wasm`, or `riscv64`. Every build names its target: `-t`/`--target` is required.

Every command below was run end to end on the reference host (Node 26, QEMU 11.1, clang 21).

## The scaffold

```console
$ emo new demo
created demo — next: cd demo && emo run main.emo, or emo test
```

The scaffold writes:

```
demo/
├── package.emo        # name, version, targets, deps
├── main.emo           # the entry: prints src.lib.greet("world")
├── src/lib.emo        # greet — the module `src.lib`
├── test/greet.emo
└── .gitignore         # .emo-build/
```

Every `.emo` file under the package root is a module at its path, so
`src/lib.emo` is the module `src.lib` and `main.emo` reaches it as
`src.lib.greet`.

`package.emo` starts with `targets = ["c"]`. That field has two jobs. When the package is consumed as a **dependency**, a build whose target is not in the list is refused by the resolution gate before any emission. `emo emoji build` also builds exactly the declared list. A direct `emo build --target X <entry>` on the project's own entry file is not blocked by it — all three targets below build from the default scaffold. A package meant to build everywhere declares all of them:

```emo
targets = ["c", "wasm", "riscv64"]
```

Check the environment per target before building:

```console
$ emo doctor
emo v0.26.1018-alpha
stdlib: embedded in the binary
c:          ok (Apple clang version 21.0.0) — compiles and runs
wasm:       ok v26.12.0 — `emo run --target wasm` runs it
riscv64:    ok (QEMU emulator version 11.1.2)
```

## The three targets at a glance

| Target | Build | Artifact | Run |
| --- | --- | --- | --- |
| interpreter (not a target) | none | — | `emo run main.emo` |
| `c` | `emo build --target c main.emo` | native executable `main` | `./main` |
| `wasm` | `emo build --target wasm main.emo -o demo-wasm.wasm` | `demo-wasm.wasm` | a JS host providing the `emo` imports (`emo run --target wasm` runs one under Node with the bundled host) |
| `riscv64` | `emo build --target riscv64 main.emo -o demo-riscv.elf` | `demo-riscv.elf` | `qemu-system-riscv64 ... -kernel` or `emo run --target riscv64` |

`-o` names the exact output file and nothing is appended to it; without `-o`, the output defaults to the entry's stem in the current directory (`main`, `main.wasm`, or `main.elf` by target).

## Interpreter

```console
$ emo run main.emo
Hello, world!
$ emo test
ok test.greet.test_greet
1 test, 1 passed
```

`emo run` evaluates the module tree directly and produces no artifact. The words after the file are the program's own `os.argv` — `emo run main.emo x y` answers `["main.emo"; "x"; "y"]`, argv[0] the file's name the way a compiled binary's is the path it was invoked by (a leading `--` is the option marker, dropped); a `--target` artifact gets none. `emo build` does not accept `--target` as a way to run; `emo run --target` supports `riscv64` and `wasm`.

One flag belongs to the interpreter's own run: `emo run --curfew SECONDS` hands the evaluation a wall-clock deadline. A program reads the clock through the standard library's `time` package, but a runaway program need not cooperate — so the deadline that ends it lives here, in the toolchain: the evaluator checks the deadline every 65,536 steps, and past it the run ends with exit 124 (the number `timeout(1)` answers) and the verdict on stderr. A `--target` artifact does not consult the curfew, and `--curfew` together with `--target` is refused. The flag exists for the playground ([`projects/emo-playground`](../projects/emo-playground)), whose server gives every submission one; nothing else is asked to use it.

## `c`

```console
$ emo build --target c main.emo  # the output stem defaults to the entry's stem: main
built main
$ ./main
Hello, world!

$ emo build --target c main.emo -o demo-c
$ ./demo-c
```

The artifact is a standalone native binary that needs no OCaml runtime; the only requirement is the system `cc`. The emitted `main.c`, `emo_c_runtime.c/.h`, and content-hashed cache binaries live under `.emo-build/`; an unchanged program reuses `cache-*` and reports `(cached)`.

## `wasm`

```console
$ emo build --target wasm main.emo -o demo-wasm.wasm
built demo-wasm.wasm
$ ls demo-wasm.*
demo-wasm.wasm
```

The artifact is a **WasmGC** module (values are GC structs and arrays). It is not a WASI executable: printing, exceptions, float formatting, and the file system are host imports. The module has exactly these:

| Import | Signature | Purpose |
| --- | --- | --- |
| `emo.println` | `(i32 ptr, i32 len) -> ()` | print one line from linear memory |
| `emo.abort` | `(i32 ptr, i32 len) -> ()` | uncaught exception / abort |
| `emo.float_str` | `(f64) -> (i32 ptr, i32 len)` | format a float by the `%g` rule into memory (scratch at 60000) |
| `emo.file_read` | `(i32 ptr, i32 len) -> (i32 tag, i32 size)` | read a whole file; the answer waits for `fetch` |
| `emo.file_write` | `(i32 ptr, i32 len, i32 dptr, i32 dlen) -> (i32 tag, i64 count)` | write a file; the answer waits for `fetch` |
| `emo.fetch` | `(i32 buf, i32 cap) -> i32` | copy the stashed answer into the guest's buffer |
| `emo.os_open` | `(i32 ptr, i32 len, i32 mode) -> (i32 tag, i64 fd)` | open a descriptor (0 read, 1 write, 2 append) |
| `emo.os_read` | `(i64 fd, i64 n) -> (i32 tag, i32 size)` | read up to n bytes; empty string = end of file |
| `emo.os_write` | `(i64 fd, i32 dptr, i32 dlen) -> (i32 tag, i64 count)` | write to a descriptor |
| `emo.os_close` | `(i64 fd) -> (i32 tag, i64 zero)` | close a descriptor |
| `emo.os_list_dir` | `(i32 ptr, i32 len) -> (i32 tag, i32 size)` | list a directory; NUL-separated names, byte-order sorted |
| `emo.os_mkdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | create a directory |
| `emo.os_rmdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | remove a directory |
| `emo.os_unlink` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | remove a file |
| `emo.os_rename` | `(i32 optr, i32 olen, i32 nptr, i32 nlen) -> (i32 tag, i64 zero)` | rename |
| `emo.os_getcwd` | `() -> (i32 tag, i32 size)` | the working directory |
| `emo.os_chdir` | `(i32 ptr, i32 len) -> (i32 tag, i64 zero)` | change the working directory |
| `emo.rand_bytes` | `(i64 n) -> (i32 tag, i32 size)` | n bytes from the host's entropy source (Node's CSPRNG), through `fetch` |
| `emo.time_now_ms` | `() -> i64` | the wall clock, UTC epoch milliseconds (the `time` package's clock half) |
| `emo.time_mono_ns` | `() -> i64` | the monotonic clock, nanoseconds floor'd from `performance.now()` |
| `emo.canvas_clear` | `(i64 color) -> ()` | fill the frame with the packed RGBA word (`canvas` package) |
| `emo.canvas_rect` | `(f64 x, f64 y, f64 w, f64 h, f64 radius, i64 color) -> ()` | a filled rectangle, `radius` rounding the corners |
| `emo.canvas_line` | `(f64 x1, f64 y1, f64 x2, f64 y2, f64 width, i64 dash, i64 color) -> ()` | a stroked segment; `dash` 0 solid, 1 dotted, 2 dashed |
| `emo.canvas_text` | `(i32 ptr, i32 len, f64 x, f64 y, f64 size, i64 weight, i64 color) -> ()` | a run of text at a pen (`x` left edge, `y` baseline) |
| `emo.canvas_set_clip` | `(f64 x, f64 y, f64 w, f64 h) -> ()` | clip every later op to the rectangle |
| `emo.canvas_clear_clip` | `() -> ()` | lift the clip |
| `emo.canvas_set_font` | `(i32 ptr, i32 len) -> ()` | set the family the text door renders with |
| `emo.canvas_frame_request` | `(i64 tag) -> ()` | one animation frame; the host delivers the tag through `deliver` |
| `emo.canvas_timer_request` | `(i64 tag, i64 ms) -> ()` | start (or replace) the tag's periodic timer |
| `emo.canvas_timer_cancel` | `(i64 tag) -> ()` | stop the tag's timer |
| `emo.canvas_input_focus` | `() -> ()` | focus the host's text affordance (the hidden input) |
| `emo.canvas_input_caret` | `(f64 x, f64 y, f64 w, f64 h) -> ()` | anchor the IME candidate window at the painted caret |
| `emo.canvas_size` | `(f64 w, f64 h) -> ()` | name the canvas's size in CSS pixels; the host sizes its element to match |
| `emo.canvas_image` | `(i32 ptr, i32 len, f64 x, f64 y, f64 w, f64 h) -> ()` | draw the picture at the src into the rectangle, scaled to fit; a relative src resolves against the module's URL |
| `emo.canvas_stream_open` | `(i64 tag, i32 ptr, i32 len) -> ()` | open the WebSocket at the url; each text message arrives as a `deliver` on the tag |
| `emo.canvas_stream_close` | `(i64 tag) -> ()` | close the tag's stream |

The sixteen `canvas_*` doors are the `canvas` package's surface, and the package is `["wasm"]`-only: the browser host answers them with Canvas 2D calls and real scheduling, the bundled Node host accepts them as no-ops (a headless run of an artifact that draws stays a run), and the Emo twin (`projects/emo-wasm`) does not carry them — a module that draws wants a surface, and the twin's link error names the missing import honestly.

Beyond `main` and `mem`, a module that registers an event sink exports two entries the host calls events back through:

- `deliver(tag i64, text ptr i32, text len i32, key i64)` — clicks, typed text, keys, ticks; the text rides the same linear memory, the host's cell at 61000;
- `pointer(tag i64, code i64, x f64, y f64, dx f64, dy f64)` — the pointer, the code the ui core packs (the kind in the low byte, the modifier bits above it).

Each boxes its raw words and invokes the closure the module registered through `canvas.event_sink` / `canvas.pointer_sink`; a null sink answers nothing. The host delivers raw events under the host tag `-1` — no registration can hold it, so a raw event never collides with an application's own tag; the backend maps them.

Every syscall answers `(tag, …)` — tag 0 ok, tag 1 error — and stashes its payload (the file contents, or the whole reason text `file: cannot read …: …` / `os: …: …`, formatted by the host) for the guest's `fetch` call, which copies it into a buffer the guest bump-allocated. Descriptors live in the host; 0/1/2 are stdio, files count from 3. The `time` package's timing half has no import: the driver runs the whole program synchronously inside one call to `main`, so `time.sleep` raises at the call naming the capability.

It exports `main` (the entry, called after instantiation) and `mem` (the linear memory the host must use to decode strings; the guest's bump allocator starts at 65536, so page 0 stays the host's). Running it therefore means supplying an `emo` host — or just `emo run --target wasm main.emo`, which builds and runs the module under Node with the bundled host (`emo doctor` reports whether Node is present).

```console
$ emo run --target wasm main.emo
Hello, world!
```

The file-system doors are **gated behind grants** — the bundled host takes `--dir HOST[::GUEST]` flags (the runner's spelling: `HOST` a same-place mount, `HOST::GUEST` the redirect), and every path door refuses with `not granted (no grant was given)` — or `not granted (the grants cover …)` naming what was given — before Node is touched. Neither `emo run --target wasm` nor the bare host passes a grant of its own: **without `--dir` a module gets no filesystem grant**, the same default `emo-wasm` keeps. To opt in on `emo run`, pass repeatable `--dir HOST[::GUEST]` (forwarded unchanged to the host; only valid with `--target wasm`, and malformed specs refuse with exit 64 before building):

```console
$ emo run --target wasm main.emo                       # file doors refuse: no grant was given
$ emo run --target wasm --dir . main.emo               # grants the cwd: relative paths land in .
$ emo run --target wasm --dir ./out::/ main.emo        # maps ./out at guest / (/a.svg lands in ./out/a.svg)
```

`--dir .` mounts the current directory at its own absolute path, so both relative file names and absolute paths under it work. `--wasi` runs forward the same explicit `--dir` flags to `wasmtime run` (see the WASI section for why WASI 0.3 needs a mount for relative paths). The Emo twin in the `wasm` package rides the same table and answers the same sentences.

The Emo-written runtime runs the same artifact without Node: the
`wasm` package carries the `emo` host, and its standalone runner is
`projects/emo-wasm`.

```console
$ cd projects/emo-wasm && emo build --target c main.emo -o emo-wasm
$ ./emo-wasm /path/to/demo-wasm.wasm
Hello, world!
```

A hand-rolled host implements exactly the imports above; the smallest one covers the three every module needs (`run-wasm.mjs`):

```js
import { readFile } from "node:fs/promises";

const bytes = await readFile(process.argv[2]);
const module = await WebAssembly.compile(bytes);
let mem;
const dec = new TextDecoder();
const instance = await WebAssembly.instantiate(module, {
  emo: {
    println: (ptr, len) => {
      process.stdout.write(dec.decode(new Uint8Array(mem.buffer, ptr, len)) + "\n");
    },
    abort: (ptr, len) => {
      console.error("ABORT: " + dec.decode(new Uint8Array(mem.buffer, ptr, len)));
      process.exit(1);
    },
    float_str: (f) => {
      const encoded = new TextEncoder().encode(String(f));
      new Uint8Array(mem.buffer, 60000, encoded.length).set(encoded);
      return [60000, encoded.length];
    },
  },
});
mem = instance.exports.mem;
instance.exports.main();
```

```console
$ node run-wasm.mjs demo-wasm.wasm
Hello, world!
```

Points to keep in mind:

- The host must support **WasmGC** (Node 22+ enables it in V8 by default). An MVP-only runtime, or a WASI-only one, cannot run the module.
- `mem` exists only after instantiation, while the `start` section runs during instantiation. Keep host callbacks behind a closure variable assigned after `WebAssembly.instantiate` resolves.
- The **file system is the host's own**: `file`, `os`'s fd/directory half, `bufio`, and `rand` run through the syscalls, with reasons byte-identical with the `c` target — inside the grants; a path outside every grant refuses with `not granted` before the host is touched. There is no argv and no network — anything needing a socket (`net`, `http`) or FFI (`sqlite3`) is still refused by the resolution gate, and `os`'s process half (`fork`, `execv`, `waitpid`, `pipe`, `getpid`, `getppid`, `_exit`) raises at the call, naming the capability: a WasmGC module has no process to fork.
- **A second engine vouches for the shape**: every wasm golden is compile-validated by the wasmtime CLI (`devtools/wasmtime-smoke.sh` — cranelift's validator over the whole module: the GC type hierarchy, the multi-value signatures, the block nesting). Node stays the execution host; wasmtime's CLI cannot supply the custom `emo` imports a non-WASI module needs.
- The in-repo `wasm` package is the Emo-written twin of this Node host: an interpreter over the same WasmGC dialect with the twenty `emo` doors built in (the seven `canvas_*` drawing doors are the browser host's alone). `projects/emo-wasm` is its standalone runner, and it prints what this page's runs print.

## `wasm --wasi` (the standard-runtime door)

```console
$ emo build --target wasm --wasi main.emo -o demo-wasi.wasm
built demo-wasi.wasm
$ wasmtime run -S cli -W component-model-more-async-builtins=y --dir .::/ demo-wasi.wasm
Hello, world!
```

`--wasi` wraps the same WasmGC module in a **WASI 0.3 command component** — a real `wasi:cli/run@0.3.0` component any WASI 0.3 runtime executes (wasmtime 46+; the flag `-S cli` turns the CLI host on, `-W component-model-more-async-builtins=y` enables the sync stream builtins the stdio cycle rides). Node stays out of the picture: printing, aborts, and the exit code cross the standard `wasi:cli` stdio/exit doors through native streams.

The import table shrinks from the Node host's `emo.*` doors to **thirty standard ones** (a module that draws still needs the canvas host — the WASI surface carries no canvas doors):

| Import | Purpose |
| --- | --- |
| `wasi:cli/stdout` + `stderr` | `write-via-stream` — one full stream cycle per printed line |
| `wasi:cli/exit` | `exit-with-code` — the exit code propagates to the shell |
| `wasi:filesystem/types` | the descriptor resource, open-at, the directory-entry stream, and the one-string directory mutations |
| `wasi:filesystem/preopens` | `get-directories` — the preopen table the path resolution anchors on |
| `wasi:random/random` | `get-random-bytes` (short returns looped) |
| `wasi:cli/environment` | `get-environment`, `get-arguments`, `get-initial-cwd` |
| `wasi:clocks/system-clock` | `now` — the `instant` record (s64 seconds, u32 nanoseconds) the wall clock composes its milliseconds from |
| `wasi:clocks/monotonic-clock` | `now` — the mark, one flat u64 of nanoseconds |

Plus the guest-side builtins the canon ABI supplies: `stream.new`/`read`/`read-dir-entries`/`write`/`drop-*`, `future.read`/`drop-readable`, and `resource.drop` for descriptors.

Points to keep in mind:

- The host **must** be `wasmtime run -S cli` (or any runtime with the WASI 0.3 CLI host); `--dir` grants the filesystem. Without `-S cli` the doors link but the lists answer empty.
- The **guest-side `%g` float formatter renders every float**: the node host's `floatStr`/`g6` rule ported wat level — the integral `x.0` form, six significant digits fixed between 1e-4 and 1e6, exponent form outside with the signed two-digit exponent — byte-identical with the Node and c targets.
- The **file chain runs end to end**: path resolution through the preopen table onto `open-at`, the stream read/write cycles, and the directory-entry scan — `file`, `bufio`, and `os`'s fd/directory half behave byte-identically with the Node and c targets. Without a preopen mount the module gets no filesystem at all. WASI 0.3 also has no cwd concept (`get-initial-cwd` answers none under wasmtime), so relative paths need a root mount to anchor on: `emo run --target wasm --wasi --dir .::/ main.emo` (or `wasmtime run ... --dir .::/` by hand) maps the current directory onto guest `/` explicitly.
- `os`'s process half raises at the call exactly like the Node host.
- The goldens: `wasi_examples` in `test/emo_cli/emo_cli_test.ml` (67 demos byte-identical with the Node goldens), and `devtools/wasmtime-smoke.sh`'s second rung executes the same list.

## `riscv64`

```console
$ emo build --target riscv64 main.emo -o demo-riscv.elf
built demo-riscv.elf
$ qemu-system-riscv64 -machine virt -nographic -kernel demo-riscv.elf
... OpenSBI boot messages ...
Hello, world!
```

Or build and boot in one command:

```console
$ emo run --target riscv64 main.emo
```

It writes the ELF to `.emo-build/emo_run.elf` and runs the QEMU command above.

- The artifact is a freestanding ELF: no OS, no libc, no default runtime. `println` goes through the SBI console ecall.
- A runtime refusal prints `emo runtime: …` and fails the run: the image ends QEMU through the `virt` machine's test finisher, so `emo run --target riscv64` — and a hand-run `qemu-system-riscv64 … -kernel` — exits 70, the interpreter's own code for a failed program. On a board with no finisher the same refusal powers the machine off through SBI.
- Building needs the GNU cross binutils: `riscv64-unknown-elf-as`/`-ld` or `riscv64-elf-as`/`-ld`. The development loop needs `qemu-system-riscv64`.
- The same image boots on real RISC-V hardware, where the board supplies OpenSBI; QEMU is the default runner for the loop, not part of the target.
- A call to a `foreign def` is refused at the build with a clear diagnostic, and so is a standard-library `import` (E5014): the kernel profile builds on `core` alone. Processes and `Map` do lower — `do`, `<-`, and `receive` run on the image's green threads.

## Two things that trip people up

1. `.emo-build/` is the build cache. Every `-o` merely copies the cached artifact out; if a change does not appear, remove that directory first (the scaffold already ignores it in `.gitignore`).
2. `emo build --target wasm|riscv64` does not check the entry project's own `targets` list, but it does check every `import`ed **dependency** — a package that does not declare the target is refused before emission, as a resolution error.
