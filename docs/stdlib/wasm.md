# The `wasm` package

A WebAssembly runtime written in Emo — the way wazero is a runtime
written in Go. It decodes and validates a binary module, then executes
it: an interpreter over the core spec's MVP plus the sign-extension,
saturating-conversion, bulk-memory, reference-type, and multi-value
extensions, and over the garbage-collection and typed
function-reference proposals as merged into Wasm 3.0 — recursion
groups and subtyping, structs, arrays, `i31`, `call_ref`, and tail
calls. That is the dialect `emo build --target wasm` emits, so the
runtime runs the compiler's own artifacts, doors included (the `emo`
host below). The bar for the MVP dialect is the official spec suite,
and the bar is met: every `assert_malformed` and `assert_invalid`
binary case is rejected in the right phase, and every `assert_return`
and `assert_trap` in the vendored run corpus answers bit-exactly
(25135 commands, zero pending, zero failed).

The package is the boundary: its guts live under `internal/`, and the
only thing another package sees is this root. Handles cross the edge —
a module handle names a loaded module, an instance handle a live
instantiation — and every failure answers `(R.error, reason)`, never a
raise.

Targets: `["c"]`. Reference:
[`docs/stdlib/wasm.md`](wasm.md) · Demo: `examples/wasm_demo`.

## Using the package

`import "wasm"`, with the package pinned in your manifest:

```emo
deps {
  "wasm" = "0.1.0"
}
```

## The ladder, in one program

```emo
case wasm.load(module_bytes(hex)) {
  (R.error, why) then { println("load " + why) }
  (R.ok, module) then {
    case wasm.instantiate(module, [("env", "log", -> (args Array[(Int64, Int64)]) {
      println("env log " + args[0][1].to_string())
      return wasm.i64(0)
    })]) {
      (R.error, why) then { println("inst " + why) }
      (R.ok, inst) then {
        case wasm.call(inst, "fac", [wasm.i64(10)]) {
          (R.error, trap) then { println("trap " + trap) }
          (R.ok, results) then {
            case wasm.as_i64(results[0]) {
              (R.ok, v) then { println("fac(10) = " + v.to_string()) }
              (R.error, why) then { println(why) }
            }
          }
        }
      }
    }
  }
}
```

## The surface

```emo
wasm.decode(data Bytes)                       // (Bool, String, Int64, String) — the diagnostic verdict
wasm.load(data Bytes)                         // (R, Int64) — validate + materialize; the module handle
wasm.instantiate(module Int64, imports Array[(String, String, Block)])  // (R, Int64) — the instance handle
wasm.call(inst Int64, name String, args Array[(Int64, Int64)])          // (R, Array[(Int64, Int64)])
wasm.get_global(inst Int64, name String)      // (R, (Int64, Int64))
wasm.register_instance(inst Int64, name String)  // Int64 — bind into the import namespace
wasm.describe(module Int64)                   // String — a one-line count summary
wasm.read_memory(inst Int64, ptr Int64, len Int64)   // (R, Bytes)
wasm.write_memory(inst Int64, ptr Int64, data Bytes) // (R, Int64) — the bytes written
```

`decode` is the verdict reporter — `(ok, phase, offset, message)`, the
phase `"malformed"` or `"invalid"` — for tooling that wants the byte
offset spelled out. `load` is the entry the execution surface rides.

## The value model

A wasm value is a `(kind, bits)` pair of `Int64`s — the runtime's own
bit-pattern model, documented once here:

| kind | meaning | `bits` carries |
| --- | --- | --- |
| 127 | `i32` | the unsigned 32-bit pattern |
| 126 | `i64` | the full 64-bit pattern |
| 125 | `f32` | the unsigned 32-bit pattern |
| 124 | `f64` | the full 64-bit pattern |
| 112 | `funcref` | the function index, `-1` for null |
| 111 | `externref` | the host value, `-1` for null |
| 107 | `structref` | the struct's address in the GC arena |
| 106 | `arrayref` | the array's address in the GC arena |
| 108 | `i31ref` | the 31-bit value |
| 113 | `nullref` | `-1` |

A reference value arrives under its concrete kind — a null of the any
hierarchy is the `nullref` row whatever nullable type it was typed
with, and an `extern.convert_any` wrap rides the kind as an offset
(`externref` names it in `kind_name`) so that the round trip through
`any.convert_extern` is the identity. The arena only grows for the
life of the program: nothing is collected, the module and instance
handles' own precedent.

Bit patterns, not numbers: this is the only way NaN payloads survive
loads, stores, and `reinterpret` exactly. The constructors build one,
the accessors read one back:

```emo
wasm.i32(v Int64)          wasm.i64(v Int64)
wasm.f32(v Float64)        wasm.f64(v Float64)
wasm.i32_from_bits(bits Int64)   // the exact-pattern constructors,
wasm.f32_from_bits(bits Int64)   // for NaN payloads and bit-exact work
wasm.f64_from_bits(bits Int64)

wasm.as_i32(v) (R, Int64)  // the signed readings — an i32 through its
wasm.as_i64(v) (R, Int64)  // 32-bit two's complement, the floats through
wasm.as_f32(v) (R, Float64) // their patterns; a kind mismatch is an error
wasm.as_f64(v) (R, Float64)
```

## The host interface

`instantiate`'s second argument is the host table — `(module, name, fn)`
triples whose closures serve the module's function imports. The
signature is uniform: the closure takes the argument array
(`Array[(Int64, Int64)]`) and answers one value; an import whose
signature has no result sees the return dropped, and an import wanting
more than one result cannot be served by the table (the link refuses).

Resolution order: the explicit table first, then the built-in hosts
(`wasi_snapshot_preview1`, `spectest`, and `emo`, in that order), then
the register namespace (`register_instance`) — so an entry naming
`("spectest", "print_i32")` overrides the built-in host for that
import.

The table is strict about itself: every entry must name an import of
the module being instantiated — an entry that names nothing is the
caller's typo, and the link refuses it (`host function `env.log`
matches no import of this module`) instead of carrying it silently.

Re-entrancy is part of the contract: a host closure may call back into
the package while an outer call is live. Every surface entry that
drives the machine — `call`, and `instantiate`'s start run — saves the
operand stack top and the current instance before the run and hands
them back after, so a re-entrant call builds its frame at the caller's
operand top and the outer call's frames survive untouched. The store
rides the instance's record, never a copy: a record is current
whenever its instance is not the one running — leaving writes it,
entering loads it — so a call re-entered on the instance below sees
what the outer run has already dropped or grown, and its own changes
stay seen. Same-instance recursion
through a host closure is the deep shape, and it works (`host-reentry-fixture.emo`).

One entry point stays closed: during `instantiate`'s import-resolution
walk no code runs, so a host closure supplied there is never called —
there is nothing to re-enter through.

## Memory

`read_memory` and `write_memory` are the host's door into the
instance's linear memory 0, bounds-checked like the store's own
accessors — an out-of-bounds range answers `(R.error, "out of bounds
memory access")`. They are how data crosses in both directions without
resorting to exported functions: the demo writes `"EMO"` and the
module's `i32.load8_u` reads `'E'` back; the module stores at 16 and
`read_memory(inst, 16, 4)` reads it back.

## Handles and lifetime

Module and instance handles are indexes into the package's own tables;
nothing frees them, and a program's wasm state lives as long as the
program does. A module loads once and instantiates many times;
`register_instance` publishes an instance's exports to modules loaded
later, which is how two modules link (the corpus's `linking.wast`
family exercises it).

## The standalone runner: `projects/emo-wasm`

Direct execution of `.wasm` artifacts lives in the standalone project
[`projects/emo-wasm`](../../projects/emo-wasm/README.md) rather than as
an `emo` toolchain subcommand:

```bash
cd projects/emo-wasm
emo build -t c main.emo -o emo-wasm
./emo-wasm demo.wasm
```

The runner loads, validates, and instantiates the module — its start
function runs, as the spec says it does — and then walks the entry
ladder: the `_start` export, then `main`, then the one-line `describe`
summary for a module that names neither (initialization is running it).
Results print one per line in the runtime's `value : kind` format.
Failures — a bad artifact, a failed link (the import's name in the
reason), a trap — print to stderr and exit with status 1. It runs what
`emo build --target wasm` builds: the `main.wasm` of
`examples/hello_world` prints `Hello, world!` under it, byte for byte
what the compiler's Node host prints.

## WASI: the rung other toolchains' modules run on

The built-in host grew `wasi_snapshot_preview1` — the surface real
toolchains emit (clang/wasi-sdk, `rustc --target wasm32-wasip1`).
Twenty-three functions are implemented; everything else in the
namespace link-refuses with the function's name — no silent stubs:

| function | answers |
| --- | --- |
| `args_sizes_get`, `args_get` | the argv (`wasm.set_wasi_args`, populated by `emo-wasm` from its extra arguments with `argv[0]` as the artifact's basename) |
| `environ_sizes_get`, `environ_get` | an empty environment |
| `proc_exit(code)` | unwinds; `emo-wasm` maps the code to its exit status |
| `fd_write` | fds 1 and 2 write through the process output channel, iovec bytes raw; opened files write through the os door; a directory EISDIR, fd 0 EBADF |
| `fd_read` | one os read at the iovecs' total length, the bytes scattered back in order; a directory EISDIR, fds 1/2 EBADF, fd 0 the process's stdin |
| `fd_close` | stdio success; a preopen's slot holes out (the grant is a name mapping); an opened file closes through the os door |
| `fd_seek` | stdio ESPIPE; an opened file seeks through the `os_lseek` door (whence 0/1/2) |
| `fd_fdstat_get` | fds 0/1/2 answer character device with full rights; directories answer filetype 3, files filetype 4 with their append flag |
| `random_get` | OS entropy through the `rand` package (Rust's `RandomState` seeds through it even in a hello world) |
| `clock_time_get` | realtime answers epoch nanoseconds — the wall door's millisecond resolution, the last six digits zero — and monotonic the nanosecond reading as it stands; an unknown clock id (the cpu clocks among them) and a result pointer out of bounds answer EINVAL |
| `sched_yield` | success |
| `fd_prestat_get`, `fd_prestat_dir_name` | the preopen table's discovery: `{pr_type, pr_name_len}`, then the grant's guest name; a valid fd that is not a preopen ENOTDIR |
| `path_open` | the open inside a directory fd's tree — read-only, write (create + truncate, the stdio "w" shape), append, or the DIRECTORY oflag opening the directory itself (a stat before the open answers ENOTDIR for a file); the walk is lexical, a climb past the grant root ENOTCAPABLE; a two-direction open, EXCL, and any fdflags bit past APPEND answer EINVAL |
| `fd_readdir` | the directory's entries, sorted, as 24-byte dirents plus names, whole entries only into the buffer; the caller's cookie (the d_next it saw last, 0 to start) resumes the walk; d_ino 0, d_type UNKNOWN — `path_filestat_get` is the type channel |
| `fd_filestat_get` | the fd's 64-byte filestat: filetype, the append flag, the size, and the three times at the wall door's millisecond resolution scaled to nanoseconds; stdio answers character device, size 0, times 0 |
| `path_filestat_get` | the stat by path, resolved under the dirfd; the lookupflags' symlink-follow bit is required (the doors carry no lstat) |
| `path_create_directory`, `path_remove_directory`, `path_unlink_file` | the mutations through the os doors, resolved under the dirfd like every path call |
| `path_rename` | both sides resolve under their own dirfds, one os rename between them; a file-system crossing answers EXDEV |

The file system is the preopen grant, and the grant is explicit:
`emo-wasm --dir HOST[::GUEST] app.wasm` (repeatable, the guest
name defaulting to `/`), or `wasm.set_wasi_preopens` from an embedder
— empty by default, so no grant means no file system. Resolution is
lexical inside the grant: ".." cannot climb past the preopen root an
fd came from (the escape answers ENOTCAPABLE), and an absolute path
under no preopen is the same refusal. Every call rides one os door —
open, read, write, seek, close, list, stat, mkdir, rmdir, unlink,
rename — so the foundation is the os package's own POSIX semantics,
not a second file story; the same semantics the compiled-to-wasm
direction speaks through `wasi:filesystem` (`emo build --target wasm
--wasi`).

Resolution order: the explicit host table first (a caller may override
any `wasi_snapshot_preview1` import), then the wasi host, then
`spectest`, then `emo`, then the register namespace. Import signatures
are checked
against the table's shape — a mistyped import binds to nothing. The
errno values are preview1's numbering as `wasi/wasip1.h` spells it
(EBADF 8, EINVAL 28, EEXIST 20, EISDIR 31, ENAMETOOLONG 37, ENOENT 44,
ENOSYS 52, ENOTDIR 54, ENOTEMPTY 55, EPERM 63, ESPIPE 70, XDEV 75,
ENOTCAPABLE 76), pinned by the package's fixture — the ring that
landed the file half also corrected ENOSYS and ESPIPE, which had
drifted one off the real table.

## The `emo` host: the compiler's own doors

A module built by `emo build --target wasm` imports its runtime from
the module named `emo` — the twenty doors tabled under `wasm` in
[`demo-targets.md`](demo-targets.md). The package carries that host
built in, the `spectest` and wasi precedent: `src/emo_codegen/wasm/
wasm_host.mjs` is the reference implementation and
`internal/emo_host.emo` is its Emo twin, riding the os, file, `rand`,
and `time` doors. The explicit host table still resolves first, so an
embedder may override any door there — save the multi-result ones,
which the table's one-value closures cannot serve (the link refuses
the override).

Both hosts gate the file doors behind the same grant table —
`wasm_host.mjs` takes `--dir HOST[::GUEST]` flags (the runner's own
spelling), the twin `wasm.set_wasi_preopens`; no grant, no file
system, the path doors answering `not granted (no grant was given)`
— or `not granted (the grants cover …)` naming what was given —
before the host is touched. `emo run --target wasm` hands it only the
`--dir HOST[::GUEST]` flags the caller passes on the command line — by
default none, so `emo run` has the same no-grant refusal as `emo-wasm`
and a bare `node wasm_host.mjs` run. Pass `--dir .` to `emo run` to
grant the working directory explicitly, or `HOST::GUEST` to mount a
host directory at a chosen guest path; `--dir` also works with
`--target wasm --wasi`, where it goes to `wasmtime run`.

A module declares each door exactly as the compiler does. An unknown
name fails the link with ``unknown import `name` ``; another arity,
another kind, a single result where the door answers a pair, or a door
imported as a global answers `incompatible import type`.

The exchange protocol is the compiler's, unchanged: a string argument
crosses as `(ptr, len)` into the importing instance's memory, a
syscall answers `(tag, size)` — tag 0 ok, tag 1 error — and its
payload (the contents, or the whole reason text) waits for the guest's
`fetch(buf, cap)`, which copies as much as the buffer takes. `fetch`
with nothing waiting is the trap `fetch without a pending answer`; a
string range outside the memory is `out of bounds memory access`.
Descriptors are the host's own seen through a table: 0, 1, and 2 are
the process's stdio, a file counts from 3 and its number is never
reused, and an unknown one answers `os: read: Bad file descriptor` and
the like — the os and file doors' own reasons, the texts the reference
host formats. `float_str` writes its answer at the fixed scratch 60000
(the guest's bump allocator starts at 65536) and spells the number as
the interpreter, the `c` target, and the reference host
do. `abort` prints `ABORT: <message>` to stderr and
answers with the exit signal `emo-wasm` turns into status 1.

`emo-host-fixture.emo` pins the host: hand-encoded guests walk every
door, the refusals, and an override.

The live check: `rustc --target wasm32-wasip1` hello world — real
wasi-libc — prints through the runtime with argv counting and
`process::exit`'s code riding through; a HashMap-seeding module
answers through `random_get`. WASI's stdout is the process output
channel: a module that prints and then exits (or traps) still has its
bytes delivered.

## Conformance

The vendored spec suite rides with the package:

```bash
cd stdlib/registry/wasm/0.1.0
dune test          # the smoke slices of both corpora
dune build @wasm_spec   # all 3456 binary module cases (decoder/validator)
dune build @wasm_runs   # all 25135 run commands (interpreter, ~1 minute)
```

`devtools/vendor-wasm-spec` regenerates the case lists from a pinned
spec checkout; the pinned revision and the licence live in the
package's `testdata/README.md`. That pin predates the garbage
collection and function-reference proposals, so those two are pinned
by the package's own fixtures — `gc-fixture.emo` for the type model
and `emo-host-fixture.emo` for the host — beside the proof that
matters: `projects/emo-wasm` runs what `emo build --target wasm`
builds and prints what the Node host prints.

## What it is not

- **No collection.** Structs and arrays live in one arena that only
  grows, for the life of the program — the module and instance
  handles' own rule. A long-running program that allocates without
  bound grows with it.
- **No exception handling, SIMD execution, threads, memory64, or
  multiple memories.** Exception handling, threads, memory64, and
  multiple memories keep refusing at decode, the `exn` heap types
  among them. The `v128` value type and `i32x4.extract_lane` decode
  and validate for the GC corpus's vector-array modules; vector
  execution itself stays out.
- **No host-side view of a GC object.** A struct or an array result
  crosses the boundary as its `(kind, bits)` pair; there is no
  accessor to read a field from the host.
- **An interpreter, at an interpreter's pace.** A module's code is
  decoded once when the module loads into one flat instruction stream —
  no rescans, no per-step reader — so a hand-written instruction costs
  about a quarter of a microsecond and a compiler-built program's boxed
  loop iteration about 0.04 ms (100,000 such iterations take some 3.6 s
  on a laptop).
- **A call stack with a ceiling.** The interpreter keeps wasm's call
  stack — the frames, the blocks open in them, the operand slots — in
  arenas of its own, so a wasm program's depth is not the host's: a
  plain recursion 262,136 frames deep runs to the end under
  `projects/emo-wasm`, where the Node host refused long before. The
  arenas are bounded — 262,144 frames, 524,288 open blocks, and
  16,777,216 operand slots — and the call past any of them is the trap
  `call stack exhausted`, never a fault.
- **`["c"]` only, honestly.** The interpreter consumes the
  package wherever it runs; the compiled target is the one
  verified byte-for-byte (the demo's golden is identical on both).
