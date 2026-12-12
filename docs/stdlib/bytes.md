# The `bytes` Package

The standard library's in-memory streams: a `Reader` over a string's
bytes and a `Sink` that accumulates what is written to it. The pair
makes buffered IO usable with nothing behind it — and turns a
`bufio.Writer` into a string builder.

## Using the package

```emo
import "bytes"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "bytes"` needs `"bytes" = "0.1.0"`
in the manifest's `deps` block.

## The surface

```emo
def reader(data String) Reader
def sink() Sink
```

`reader` serves a string's bytes through the `io.Reader` shape; the
empty string ends the stream. The concrete type keeps its full
surface, so it hands to `bufio.reader` unchanged:

```emo
const r = bufio.reader_size(bytes.reader("one\ntwo\n"), 4)
println(r.read_line())   // one
println(r.read_line())   // two
println(r.read_line())   // "" — end of stream
```

`Sink` accumulates what a writer hands it. `to_string` answers the
accumulation without draining it — it can be called repeatedly, and a
later write extends the same accumulation:

```emo
const sink = bytes.sink()
const w = bufio.writer_size(sink, 4)
w.write("memory")
w.write_byte("!")
w.flush()
println(sink.to_string())   // memory!
```

`Sink` accumulates in chunks: a write costs the bytes written, and
`to_string` joins them once, so building a large document through it
is linear rather than quadratic. A `Sink` satisfies `io.Writer` by
shape.

## Targets

All five hosted targets — `ocaml`, `c`, `typescript`, `wasm`, and
`beam`. The package is pure Emo with no runtime call, so every target
answers the same.
