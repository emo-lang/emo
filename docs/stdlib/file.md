# The `file` Package

The standard library's direct-style file IO: read a whole file in one
call, write one in another. The calls run on the scheduler, so a slow
disk parks the calling process instead of the whole program — the
same direct style the `net` package uses for sockets.

## Using the package

```emo
import "file"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "file"` needs `"file" = "0.1.0"` in
the manifest's `deps` block. The package declares the `ocaml`, `c`,
and `wasm` targets, so a build for another target refuses it.

## The surface

```emo
def read(path String) (R, String)
def write(path String, contents String) (R, Int64)
```

`read` answers the file's bytes, or `(R.error, reason)` — the reason a
String naming the path and what the kernel said:
`file: cannot read notes.txt: No such file or directory`.

`write` creates or truncates the path, writes every byte of
`contents`, and answers how many were written — always all of them,
or the failure as the error tuple. Unwritable paths fail the same way.

Both are one-line wrappers over the compiler's runtime doors:
`read` is `return emo.file_read(path)`, `write` is
`return emo.file_write(path, contents)`.

## Paths

Paths are taken as given: a relative path resolves against the
process's working directory, which `os.getcwd` reads and `os.chdir`
moves. `file` does no path normalization and no permission checks of
its own — what the kernel says, the reason says.

## When to reach lower

`file` is the one-shot shape: whole file in, whole file out. Anything
streamed, appended, or buffered goes through `os`'s raw descriptors
(`open_read`, `open_write`, `open_append`, `read`, `write`, `close`)
with `bufio` in front when buffering helps.

## Targets

`["ocaml", "c", "wasm"]` — the targets whose host reaches a file
system: the Unix-shaped ones and the wasm host's syscalls. On wasm the
syscalls ride the host's mounts: the module's path is a guest path,
mapped onto a granted directory by the longest guest-name prefix (a
same-place mount unless the runner's `::GUEST` redirects), and a path
no mount covers refuses `(R.error, "file: cannot … <path>: not
granted")` — with no grant at all every call refuses: the `--dir`
grants are the file system. The demo
(`examples/file_read`) writes a file, reads it back, overwrites it,
and checks the round-trip; its golden output is checked byte-for-byte
on every declared target.
