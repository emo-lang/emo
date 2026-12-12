# The `os` Package

The standard library's process-level surface: process ids, `fork`,
`execv`, `execvp`, `waitpid`, pipes, descriptor plumbing, the
environment, the signals, the working directory, directory listing,
open files, and raw (unbuffered, fd-based) IO — the machinery a
systems program needs before it can build anything else (a shell, for
one). Unlike the format packages, `os` is not pure Emo: its calls
dispatch to the runtime's implementations, backed by POSIX, and it
declares only the targets whose host carries the surface — `ocaml`,
`c`, and `wasm` (the fd, directory, and working-directory half; the
process half raises at the call there, naming the capability).
Declaring it for the browser or bytecode targets is a package error
before any code runs.

## Using the package

```emo
import "os"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "os"` needs `"os" = "0.1.0"` in the
manifest's `deps` block. The package declares the `ocaml`, `c`, and
`wasm` targets, so a build for another target refuses it.

## Errors

Following the standard library's convention, a call whose failure the
data can trigger answers `(R.ok, value)` or `(R.error, reason)` — the
reason a String stating exactly which system call failed and why —
`os: open_write notes.txt: Permission denied` — no error codes, no
nil. The calls that never fail (`getpid`, `getppid`, `getcwd`,
`isatty`, `argv`, the `wait_*` status decoders) are plain functions,
and so is `waitpid`'s raw status word; `execv` returns on failure
instead of raising, the fork child's cue to `_exit`, and `execvp`
answers its failure as the value `(R.error, reason)` — the same
errno reason the other calls carry.

The descriptor surface has two layers, and the split is deliberate.
`File` is the stream layer: `read`, `write`, and `close` raise on
failure, because the `io` shapes they satisfy have no second answer.
The raw calls — `read`, `write`, `close`, and the `open_*` doors —
keep the `(R.ok, value)` split, for code that decides what a failure
means. A program that wants recoverable file errors stays on the raw
layer; a program that treats a file like any other stream takes the
`File`, where a failure arrives as a raise.

## Processes

```emo
def getpid() Int64
def getppid() Int64
def fork() (R, Int64)
def waitpid(pid Int64) (Int64, Int64)
def waitpid_nohang(pid Int64) (R, (Int64, Int64))
def kill(pid Int64, sig Int64) (R, Int64)
def setpgid(pid Int64, pgid Int64) (R, Int64)
def execv(path String, argv Array[String]) Void
def _exit(status Int64) Void
```

`fork()` answers the child's pid in `(R.ok, pid)` — `0` in the child,
the child's pid in the parent. `waitpid(pid)` blocks until that child
changes state and answers `(pid, status)`; `status` is the kernel's
raw 16-bit word, decoded by the `wait_*` helpers — the same encoding
every Unix kernel uses, so the numbers mean the same thing on both
targets:

```emo
const w = os.waitpid(pid)
if os.wait_exited(w[1]) {
  println(os.wait_exit_code(w[1]))
}
```

- `wait_exited` / `wait_exit_code` — exited normally, and its status.
- `wait_signaled` / `wait_signal` — killed by a signal, and which.
- `wait_stopped` / `wait_stop_signal` — stopped, and which signal.

`waitpid_nohang(pid)` is the polling half: the caller keeps going
when no child has exited yet. A child that has exited answers
`(R.ok, (pid, status))` — the same raw word `waitpid` carries;
children but none exited yet answers `(R.ok, (0, 0))`, the kernel's
own zero; a pid that is nobody's child refuses with the errno reason
(`os: waitpid_nohang: No child processes`), the same text on both
targets. The way a shell polls its background jobs without parking on
them.

`execv(path, argv)` replaces the calling process; on success it never
returns, and on failure it returns — the fork child follows it with
`_exit`, since a raise there would run the parent's cleanup a second
time. `_exit(status)` ends the calling process immediately, without
unwinding — the fork child's way out, so a child cannot run its
parent's cleanup a second time. `execvp(file, argv)` is the same
replacement with a lookup: `file` is searched through the `PATH`
environment variable the way the shell's own lookup is (a name with a
slash in it is used as-is). On success it never returns; on failure
it answers `(R.error, "os: execvp: …")` — `No such file or directory`
for a name the `PATH` does not carry, `Permission denied` for one it
cannot run — the same text on both targets, the fork child's cue to
`_exit`.

The underscore is the name POSIX gave it: plain `exit` was taken in
C long ago by the exit that flushes buffers and runs cleanup
handlers, so the raw one — the system call and nothing else — has
been `_exit(2)` from the start. The package keeps the OS's names as
they are, and the man page a reader reaches for spells the word the
call does. The mark is earned, too: the everyday exit is the plain
return from `main`, cleanup and all; `_exit` runs none of that on
the way out — no flush, no handler — and an unmarked `exit` would
invite ordinary code to end a process with its cleanup skipped. So
the escape hatch wears the mark, and plain code keeps to the return.

`kill(pid, sig)` sends `sig` to `pid` — a process id, or its negative
for the whole process group with that id, the discipline a supervisor
lives by: one call ends a group. The `sig_*` constants are the
numbers. An out-of-range signal refuses ahead of the call —
`os: kill 99: invalid signal` — the same fixed reason on every target;
a kernel refusal is the data-driven value
(`os: kill: No such process`). `setpgid(pid, pgid)` moves `pid` into
the process group `pgid` (`pgid 0` means `pid`'s own) — the fork
child's first call, its own new group made before the exec, is the
discipline a shell lives by: the parent can then end the whole group
with one kill of the negative pid.

## Descriptor plumbing and the terminal

```emo
def dup2(old_fd Int64, new_fd Int64) (R, Int64)
def isatty(fd Int64) Bool
def tty_raw(fd Int64) (R, Array[Int64])
def tty_restore(fd Int64, saved Array[Int64]) (R, Int64)
```

`dup2` copies `old_fd` onto `new_fd`, closing `new_fd` first if it was
open — the plumbing a shell uses to point a child's stdin or stdout at
a pipe end or a file before the exec. `isatty` answers whether `fd` is
attached to a terminal — how a program tells an interactive session
from a pipe or a script on stdin. Both are plain POSIX with no
buffering and no surprises.

`tty_raw(fd)` puts the terminal into raw mode — one read one byte as
typed: no echo, no line discipline, no signal generation — and answers
the state that was there as opaque words, the blob `tty_restore(fd,
saved)` hands back. Raw is the line editor's own reading, and the
policy is the os's: `cfmakeraw` is the portable door (the flag bits
themselves differ between macOS and Linux), the saved words answer to
the same runtime that made them and are read nowhere outside the pair.
A foreign descriptor — a pipe, a regular file — refuses with the errno
text as a value: `os: tty_raw: Inappropriate ioctl for device`, the
same bytes on every target. The caller restores before any command
runs, so children keep the classic cooked terminal.

## The environment and the arguments

```emo
def argv() Array[String]
def getenv(name String) (R, String)
def setenv(name String, value String) (R, Int64)
def unsetenv(name String) (R, Int64)
```

`argv()` answers the process's own argument vector, `argv[0]` the name
the process was started with — it never fails. `getenv` answers the
variable's value, and unset is a value like every other data-driven
failure in the package: `(R.error, "os: getenv HOME: is not set")`.
`setenv` sets or replaces (the POSIX overwrite-always form); the fork
child inherits the environment across the exec, which is how a shell's
`export` reaches the commands it runs.

## Signals

```emo
const sig_hup = 1
const sig_int = 2
const sig_quit = 3
const sig_kill = 9
const sig_pipe = 13
const sig_term = 15

def signal_ignore(sig Int64) (R, Int64)
def signal_default(sig Int64) (R, Int64)
```

The classic Unix set — the numbers the `wait_*` decoders answer, the
numbers the dispositions take. `signal_ignore` sets a signal to be
ignored in this process; `signal_default` restores the default. An
out-of-range number answers `(R.error, "os: signal_ignore 99: invalid
signal")` — the same text on both targets, by construction.

The discipline a shell lives by: ignore `sig_int` (and `sig_quit`) in
the shell's own process, and have the fork child call
`signal_default` before the exec. A disposition of *ignored* survives
the exec — that is why the child must undo it — a handler's does not;
this pair is the whole trick, and `sig_pipe` ignored in the shell keeps
a write into a dead pipe from killing the interpreter while the
external commands keep their own default death.

## Pipes

```emo
def pipe() (R, (File, File))
```

`(R.ok, (read_end, write_end))` — unidirectional, byte-oriented,
in-process, each end a `File`. The classic shape, one write per read:

```emo
const (R.ok, p) = os.pipe()
const (R.ok, pid) = os.fork()
if pid == 0 {
  p[0].close()
  p[1].write("from the child")
  p[1].close()
  os._exit(0)
}
p[1].close()
println(p[0].read(64))
p[0].close()
```

`p[0].fd()` and `p[1].fd()` answer the numbers for `dup2` and the
other descriptor plumbing; `pipe` itself hands the stream layer.

## File handles and raw file IO

Unbuffered: every `read` and `write` crosses to the kernel.

```emo
class File {
  def fd() Int64
  def read(n Int64) String
  def write(data String) Int64
  def close() Void
}

def file(fd Int64) File
def stdin() File
def stdout() File
def stderr() File

def open_read(path String) (R, File)
def open_write(path String) (R, File)
def open_append(path String) (R, File)

def read(fd Int64, n Int64) (R, String)
def write(fd Int64, data String) (R, Int64)
def close(fd Int64) (R, Int64)
```

`open_read`, `open_write`, and `open_append` answer a `File` — the
stream layer, and the shape `io.Reader` and `io.Writer` describe, so
`bufio.reader(file)` and `bufio.writer(file)` take it unchanged.
`open_write` creates or truncates; `open_append` creates or appends;
both open for writing only. `stdin()`, `stdout()`, and `stderr()` are
the process's own three descriptors; `file(fd)` wraps a number the
program already holds (an inherited descriptor, or one a raw call
answered).

`File.read(n)` answers up to `n` bytes — fewer when fewer are
available, and the empty string at end of file. `File.write(data)`
takes every byte or raises, looping over a short kernel write, and
answers `data.length()`. `File.close()` closes the descriptor. All
three raise the errno reason on failure; `File.fd()` answers the
number for `dup2`, `isatty`, `tty_raw`, and the raw calls below.

The raw calls are the recoverable layer — same syscalls, failures as
values: `read` returns up to `n` bytes, `write` returns how many bytes
the kernel took, and `close` answers `(R.ok, 0)`. A program that needs
to decide what a failure means stays here; a program that treats the
descriptor as a stream takes the `File`.

```emo
import "os"

const (R.ok, file) = os.open_write("notes.txt")
file.write("hello\n")
file.close()

const (R.ok, text) = os.read(0, 64)  // the raw layer, failure as a value
```

## Directories and the working directory

```emo
def list_dir(path String) (R, Array[String])
def mkdir(path String) (R, Int64)
def rmdir(path String) (R, Int64)
def unlink(path String) (R, Int64)
def rename(old_path String, new_path String) (R, Int64)
def getcwd() String
def chdir(path String) (R, Int64)
```

`list_dir` answers the entry names of a directory, byte-order sorted,
excluding `.` and `..` — the same order on both targets, so a
directory listing is reproducible. Everything here takes or returns
plain paths: no file-type inquiry yet, no stat.

## The fork discipline

A forked child shares every open descriptor with its parent; the
convention (used by the pipe shape above) is that each side closes the
end it does not use, and the child leaves through `_exit` — ordinary
`return` from main would run the parent's cleanup twice.

## Targets

`["ocaml", "c", "wasm"]`. The ocaml target builds its os calls on the
host's Unix module; the c target emits direct POSIX calls; the wasm
target lowers the fd, directory, and working-directory half to the
module's syscalls and lowers the process half to a run-time raise —
`fork`, `execv`, `execvp`, `waitpid`, `waitpid_nohang`, `pipe`,
`dup2`, `getpid`, `getppid`, `_exit`, `isatty`, `argv`, the
environment, and the signal dispositions each name the capability
when called (`os_fs_demo` walks the fd and directory half; `os_demo`,
which forks, stays a c golden). On wasm the path-taking calls ride the
host's mounts: the module's path is a guest path, mapped onto a
granted directory by the longest guest-name prefix — a same-place
mount unless the runner's `::GUEST` redirects — and a path no mount
covers refuses `(R.error, "os: … <path>: not granted")`. `chdir` is
confined to the mounts, `getcwd` answers the module's own (guest)
spelling, and with no grant at all the module sees no file system.
The typescript and beam targets refuse the package.
