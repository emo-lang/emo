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

def new(name String, min Level, format Format) Logger

class Logger {
  def child(name String) Logger
  def enabled(level Level) Bool
  def debug(msg String, attrs Map[String, String])
  def info(msg String, attrs Map[String, String])
  def warn(msg String, attrs Map[String, String])
  def error(msg String, attrs Map[String, String])
}
```

`new` takes the name, the minimum level, and the format, and
every method is called on the logger it concerns:

```emo
const log = slog.new("web", slog.Level.info, slog.Format.logfmt)
log.info("listening", { "addr": "127.0.0.1:8080" })
log.debug("starting up", Map.new())   // below the minimum: prints nothing

const db = log.child("db")
db.warn("slow query", { "ms": "412" })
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
{"level":"info","logger":"worker","msg":"job done","job":"resize","ms":"38"}
```

Both formats emit `level`, `logger`, `msg`, then the attrs in map
order. A value renders bare when every byte survives the line — no
spaces, control bytes, `"`, `=`, or `\` — and quoted with escapes
otherwise; UTF-8 text rides through. The json format escapes by
RFC 8259.

Attrs are a `Map[String, String]`: render numbers and booleans by
interpolation before the call ("${port}").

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
filtering, a child logger, quoting and escaping (quotes, `=`, empty
values, UTF-8), and `enabled` — byte-identical on the interpreter,
ocaml, c, and typescript.
