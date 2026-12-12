# The `bufio` Package

The standard library's buffered IO: a fixed-size memory buffer in
front of any byte stream, so readers issue few large reads instead of
many small ones, writers coalesce small writes into few large ones,
and both sides gain whole-line and up-to-a-delimiter reads on top of
raw chunks. The shape follows Go's `bufio`: a `Reader` and a `Writer`
over the `io` shapes, and buffers the caller sizes explicitly.

`bufio` wraps streams; it never makes one. A descriptor stream is
`os.File`, an in-memory stream is `bytes.Reader` or `bytes.Sink`, and
a caller's own class needs only a matching `read` or `write`. Nothing
here opens, closes, or owns what it wraps.

The package is pure Emo, so it runs on the targets `os` runs on
(`ocaml`, `c`, and `wasm`).

## Using the package

```emo
import "bufio"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "bufio"` needs `"bufio" = "0.1.0"`
in the manifest's `deps` block; the `io` package it builds on comes
through `bufio`'s own manifest.

## The stream shapes

The two interfaces live in `io`, the library's stream vocabulary:

```emo
interface Reader {
  def read(n Int64) String
}

interface Writer {
  def write(data String) Int64
}
```

`read(n)` returns up to `n` bytes — fewer only at end of stream — and
the empty string once the stream is exhausted, exactly like
`os.read`. `write(data)` takes every byte or raises. Any class with a
matching method satisfies the interface by shape — the buffered
`Reader` itself is an `io.Reader`, so readers stack.

The stdlib's streams, all satisfied by structure:

- `os.File` — a descriptor stream, from `os.open_read`,
  `os.open_write`, `os.stdin`, or either end of `os.pipe`
- `bytes.Reader` — an in-memory source, from `bytes.reader`
- `bytes.Sink` — an in-memory sink, from `bytes.sink`
- `bufio.Reader` — a buffered source

## Opening a stream

`bufio` opens nothing. A stream arrives already open, and the package
never closes it: a `Reader` and a `Writer` wrap, they do not own.
`os` is where a descriptor stream comes from — `open_read`,
`open_write`, and `open_append` for files, `pipe` for an in-process
pair, and `stdin` / `stdout` / `stderr` for the process's own three,
open before the program starts on the Unix-shaped hosts (the wasm
guest writes `stdout` and `stderr`, and refuses a read of `stdin`):

```emo
import "os"
import "bufio"

const (R.ok, file) = os.open_read("notes.txt")
const r = bufio.reader(file)
const line = r.read_line()
file.close()
```

A failed open is a value — `(R.error, reason)` with the errno text —
so what a missing file means is the caller's decision. The example
imports `os` beside `bufio`, and its manifest pins `"os" = "0.1.0"`
too: `bufio`'s own manifest covers `bufio`'s source, not its callers'.

Closing is the caller's as well: the stream outlives the buffered
one, so a `Writer` is `flush`-ed before the stream closes, and a
`Reader` is simply done when it stops being used.

The in-memory pair is the wider rule made concrete: a stream is
anything that answers `read(n) String` or `write(data) Int64`, so a
caller's own class joins without a descriptor and without an adapter.

## End of stream is a value

Emo has no error channel, so end of stream is never an exception: the
empty string ends the stream, the same rule `os.read` set. A raise is
reserved for the caller's own mistakes — a negative count, a peek
wider than the buffer, a delimiter that is not one byte — and for
failures the underlying stream raises through unchanged.

`read_line` keeps the terminator on purpose: a line's terminator is
data, an empty line must stay distinguishable from the end of the
stream, and the last line of a file may be unterminated. Strip it
only when it is there:

```emo
const line = r.read_line()
if line != "" {
  var text = line
  if bufio.window(line, line.length() - 1, 1) == "\n" {
    text = bufio.window(line, 0, line.length() - 1)
  }
  // ...
}
```

## The Reader

```emo
def default_size() Int64
def reader(src io.Reader) Reader
def reader_size(src io.Reader, size Int64) Reader
```

`default_size` is 4096. The size must be positive — a zero or
negative buffer raises at construction.

```emo
def read(n Int64) String
def read_byte() String
def read_string(delim String) String
def read_line() String
def peek(n Int64) String
def discard(n Int64) Int64
def unread_byte() Void
def buffered() Int64
def reset(src io.Reader) Void
def fill_once() Bool
def fill_until(need Int64) Void
def consume_through(delim String, acc String) String
```

- `read(n)` — up to `n` bytes: the buffer first, then the stream once
  if the buffer is empty. Fewer than `n` means the stream gave all it
  had; the empty string means end of stream.
- `read_byte()` — one byte as a one-byte string; the empty string at
  end of stream.
- `read_string(delim)` — reads through the next occurrence of the
  one-byte delimiter, terminator included, accumulating across
  refills: a delimiter beyond one buffer's worth still arrives whole.
  The empty string means the stream ended before any byte arrived; an
  unterminated final tail is returned as is.
- `read_line()` — `read_string("\n")` by another name: the next line,
  terminator included, the empty string at end of stream.
- `peek(n)` — fills until at least `n` bytes are buffered, then hands
  back exactly those `n` bytes without consuming them. A peek wider
  than the buffer can never be satisfied and raises.
- `discard(n)` — skips up to `n` bytes, returning how many were
  actually skipped.
- `unread_byte()` — pushes the byte read most recently back, once:
  the next read hands it back. A refill between the read and the
  un-read loses the byte and makes the call raise.
- `buffered()` — the bytes ready in the buffer, unread.
- `reset(src)` — starts over: the buffer is emptied and reading
  continues from `src`.

`fill_once`, `fill_until`, and `consume_through` are the refill and
scan machinery the methods above share; they are part of the surface
because everything in the package is, and the doc comments in the
source state their contracts.

## The Writer

```emo
def writer(sink io.Writer) Writer
def writer_size(sink io.Writer, size Int64) Writer
```

```emo
def write(data String) Int64
def write_byte(b String) Void
def flush() Void
def buffered() Int64
def available() Int64
def reset(sink io.Writer) Void
def push(data String) Int64
def write_rest(data String) Void
```

- `write(data)` — buffers the bytes, flushing as the buffer fills. A
  write at least as large as the whole empty buffer passes straight
  through to the sink instead of taking a detour through it. Returns
  the number of bytes taken — always all of them, or the failure
  raises.
- `write_byte(b)` — buffers one byte, given as a one-byte string.
- `flush()` — hands every buffered byte to the sink. The sink's own
  failure raises through unchanged.
- `buffered()` — the bytes waiting for the next flush;
  `available()` — the room left before the buffer flushes on its own.
- `reset(sink)` — flushes what is pending, then starts over on
  `sink`. Unlike Go's `Reset`, nothing is discarded: a package that
  loses data silently is not strict.

A `Writer` must be `flush`-ed before the stream ends — there are no
destructors, so the tail in the buffer belongs to the caller.

## The demo

`examples/bufio_demo` exercises the whole surface end to end —
in-memory streams through `bytes`, a file written through an 8-byte
buffer that really flushes, read back through two stacked readers,
then drained through an `io.Reader` — and its golden output is
checked byte-for-byte on every target the package declares — the
interpreter, `c`, and `wasm`.
