# The `slog` Package

The standard library's structured logger: one line per record, either
logfmt or JSON, filtered by a minimum level. Pure Emo over the shared
runtimes, so every target the package declares answers with the same
bytes.

A logger is a `Logger` value — `new` builds one, `child`
derives one under a longer name — carrying the name, the minimum
level, and the format. A logger is an ordinary value: nothing to
configure behind the scenes, nothing to tear down, and no global state
anywhere in the package. The levels and the formats are enums, so a
logger is built from a `Level` member and a `Format` member and the
checker reads the rest — there is no handle to mistype and no level
number to put out of range.

## Using the package

```emo
import "slog"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "slog"` needs `"slog" = "0.1.0"` in
the manifest's `deps` block. The package declares all five hosted
targets: `ocaml`, `c`, `typescript`, `wasm`, and `beam`.

The close-out's rule was to declare the targets that work today and
widen when a gap closes. `Map` — attrs' type — reached the `wasm` and
`beam` runtimes in step 52 (2026-10-19), and the manifest widened with
it; the demo's golden rides the wasm and beam lists byte-for-byte.

## The surface

```emo
enum Level { debug, info, warn, error }
enum Format { logfmt, json }
enum AttrKind { text, i64, f64, bool }

def new(name String, min Level, format Format) Logger

class Logger {
  def child(name String) Logger
  def enabled(level Level) Bool
  def debug(msg String)
  def info(msg String)
  def warn(msg String)
  def error(msg String)
  def debug_with(msg String, attrs Map[String, Attr])
  def info_with(msg String, attrs Map[String, Attr])
  def warn_with(msg String, attrs Map[String, Attr])
  def error_with(msg String, attrs Map[String, Attr])
}

def text(v String) Attr
def i64(v Int64) Attr
def f64(v Float64) Attr
def bool(v Bool) Attr
```

`new` takes the name, the minimum level, and the format, and every
method is called on the logger it concerns. A level method with the
message alone writes a record with no attributes; the `_with` form is
everything that call does plus `attrs` (the `http.request` /
`request_with` pairing — a class holds one def per name, so the two
forms carry two names):

```emo
const log = slog.new("web", slog.Level.info, slog.Format.logfmt)
log.info_with("listening", { "addr": slog.text("127.0.0.1:8080"), "port": slog.i64(8080) })
log.debug("starting up")   // below the minimum: prints nothing

const db = log.child("db")
db.warn_with("slow query", { "ms": slog.i64(412) })
```

Levels are ordered, `debug < info < warn < error`: a record below the
logger's minimum prints nothing, and `enabled` answers the same
question before the caller builds the record. A child nests its name
under the parent's (`web` + `db` is `web.db`) and inherits the level
and the format.

## The records

Records go to stdout, one `println` per record, and carry no
timestamp: a stamp the record format does not own would make the same
record print differently on different targets and in the tests, and
deterministic output is worth more. A caller with a time in hand —
`time.now()` answers — passes it as an ordinary attribute.

The logfmt format:

```emo
level=info logger=web msg=listening addr=127.0.0.1:8080
level=warn logger=web msg="slow query" ms=412 table=users
```

The json format renders the same record as one object per line:

```emo
{"level":"info","logger":"worker","msg":"job done","job":"resize","ms":38,"ok":true}
```

Both formats emit `level`, `logger`, `msg`, then the attrs in map
order. Each attr renders by its kind: JSON quotes a `text` value (RFC
8259 escapes) and writes an `i64`, `f64`, or `bool` bare; logfmt
renders a `text` value bare when every byte survives the line — no
spaces, control bytes, `"`, `=`, or `\` — and quoted with escapes
otherwise, UTF-8 text riding through, while numbers and booleans are
bare. A `Float64` renders as the `float` package's shortest decimal
text (`float.to_text`), so the same bits print the same on every
target.

Attrs are a `Map[String, Attr]`, and the constructors are the only
spellings: `slog.text(v String)`, `slog.i64(v Int64)`,
`slog.f64(v Float64)`, `slog.bool(v Bool)`. There is no untyped value
to guess at, so a consumer filtering on a number reads a number in the
JSON record.

## Strictness

Every call validates its keys, then filters — a bad key is a mistake
even when the record would not have printed. Attribute keys are ASCII
letters, digits, `_`, `.`, `-` only, so a key reads the same in both
formats. Every rejection raises an ordinary Emo exception saying
exactly what failed; filtering is the only silence. The logger itself
needs no such check: a logger is a `Logger` value and a level a
`Level` member, so a mistyped handle or an out-of-range level cannot be
written at all.

## Errors

- `slog: logger name must not be empty` — an empty name at `new` or
  `child`;
- `slog: invalid attribute key "has space"` — keys are ASCII letters,
  digits, `_`, `.`, `-`.

## The golden

The golden (`examples/slog_demo`) exercises both formats, level
filtering, typed attrs (`text`, `i64`, `f64`, `bool`), attrs-free
records, a child logger, quoting and escaping (quotes, `=`, empty
values, UTF-8), and `enabled` — byte-identical on the interpreter,
ocaml, c, typescript, wasm, and beam.
