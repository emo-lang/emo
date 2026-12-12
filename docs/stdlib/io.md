# The `io` Package

The standard library's stream vocabulary: two one-method interfaces
that name what a byte source and a byte sink look like. The package
has no implementation and no dependency — it is the shared shape
every package that moves bytes answers to.

## Using the package

```emo
import "io"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "io"` needs `"io" = "0.1.0"` in the
manifest's `deps` block.

## The shapes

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
`os.read`. `write(data)` takes every byte or raises; the return is
the number of bytes taken.

Satisfaction is structural: a class with a matching method is a
stream without naming the interface. That is what lets one vocabulary
cover the whole library — and a caller's own class — with no
declarations:

- `os.File` — a descriptor stream
- `bytes.Reader` — an in-memory source
- `bytes.Sink` — an in-memory sink
- `bufio.Reader` — a buffered source, itself an `io.Reader`, so
  readers stack

```emo
import "os"
import "io"
import "bufio"

def first_line(src io.Reader) String {
  return src.read(64)
}

const (R.ok, file) = os.open_read("notes.txt")
println(first_line(bufio.reader(file)))
file.close()
```

`io` never opens, closes, or owns a stream, and it names no
buffering: it states the two shapes and nothing else. Opening is
`os`'s business (`os.open_read`, `os.stdin`, …) or `bytes`'s for
memory; buffering is `bufio`'s.

## Targets

All five hosted targets — `ocaml`, `c`, `typescript`, `wasm`, and
`beam`. The package is pure Emo with no runtime call, so every target
answers the same.
