# The `dotenv` Package

The standard library's `.env` reader and process-environment loader:
strict parsing of `KEY=VALUE` files, layered loading of several files,
and writes into the calling process's environment. Data failures are
values — malformed text, unreadable files, and missing environment
chains answer `(R.error, reason)` naming the line and column or the
file — never a guessed value.

Loading keeps the process environment in charge: a variable the process
already carries is left alone unless the caller asks for `overload`.
Values are literal; there is no `${VAR}` expansion.

## Using the package

```emo
import "dotenv"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "dotenv"` needs
`"dotenv" = "0.1.0"` in the manifest's `deps` block. The package
declares the `ocaml` and `c` targets — the hosts whose process
environment can be written. The interpreter runs it too; a build for
any other target refuses the package before any code runs.

## The surface

```emo
def parse(text String) (R, Map[String, String])
def read(path String) (R, Map[String, String])

def load(path String) (R, Int64)
def overload(path String) (R, Int64)
def load_files(paths Array[String]) (R, Int64)
def overload_files(paths Array[String]) (R, Int64)
def load_env(environment String) (R, Int64)
```

`parse` turns one text into an insertion-ordered `Map[String, String]`
without touching the process environment. `read` reads a file and
parses it, also without touching the process environment; a parse
error names the file before the line and column.

The four file loaders write variables with the runtime's `setenv`:

- `load(path)` and `load_files(paths)` leave every variable the process
  already carries untouched; a later file overrides an earlier one.
- `overload(path)` and `overload_files(paths)` write every parsed
  variable, replacing both an earlier file and the process environment;
  a later file still wins over an earlier one.
- `load_env(environment)` loads `.env.<environment>` alone (see below);
  the process environment still wins.

Each loader answers the number of variables it actually wrote into the
process environment: `load` counts newly set variables, `overload`
counts every variable in the merged file set. Every loader reads and
parses all files before setting any variable, so a malformed later file
leaves the process environment unchanged.

```emo
const (R.ok, loaded) = dotenv.load_env("staging")
println("loaded ${loaded} variables")
```

## The file format

One assignment per line, with an optional lowercase `export ` prefix:

```text
# service settings

export LISTEN="localhost:1988"
MODE=staging            # trailing comment
EMPTY=
```

- A key is a POSIX shell name: an ASCII letter or `_` first, then ASCII
  letters, digits, or `_`. Anything else — `1BAD`, `FOO-BAR`,
  `FOO.BAR` — is an error at the offending byte.
- Horizontal whitespace (spaces and tabs) around the key, the `=`, and
  an unquoted value's edges is ignored; whitespace inside a value is
  kept.
- Blank lines and lines whose first non-space byte is `#` are ignored.
  CRLF, LF, and lone CR all end a line; an optional leading UTF-8 BOM is
  skipped.
- `export` followed by horizontal whitespace is a prefix;
  `export=1` is the key `export`, and `exportx=1` is the key `exportx`.
- Duplicate keys keep the first key's position and the last value.
- An environment variable that is not named by a file is never touched.

### Values

- **Unquoted** — everything to the line ending, with trailing horizontal
  whitespace trimmed. A `#` opens a comment when it is the first
  non-space byte of the value (`KEY= # note` and `KEY=#ff0000` are empty
  values with a comment) or when it follows horizontal whitespace
  (`KEY=value # note`); otherwise it is literal (`URL=http://x/#frag`
  and `HASH=a#b` keep their `#`). Quote a value that must start with
  `#`: `COLOR="#ff0000"`.
- **Single-quoted** `'...'` — literal text. Backslashes and `#` stay as
  typed; a newline inside the quotes is kept as `\n`. A single quote
  cannot appear inside a single-quoted value.
- **Double-quoted** `"..."` — escape sequences `\n`, `\r`, `\t`, `\"`,
  and `\\`; any other escape is an error. A newline inside the quotes is
  kept as `\n`.
- A quoted value may span lines. Every line ending inside it normalizes
  to `\n`, whatever the file used. After a closing quote only horizontal
  whitespace, an optional `#` comment, and the line ending may follow.
- Values are literal bytes: there is no `${VAR}` or `$VAR` expansion.
  An embedded NUL byte in a value is an error.

## Named environments

```emo
dotenv.load_env("staging")     // loads .env.staging alone
dotenv.load_env("production")  // loads .env.production alone
dotenv.load_env("local")       // loads .env.local alone
```

`load_env(environment)` is the explicit single-file door:
`load_env("staging")` reads `.env.staging` and nothing else — no
implicit `.env`, `.env.local`, or `.env.staging.local`. The process
environment wins over the file, as with `load`, and a missing file is
an error. The environment name is non-empty and may carry ASCII
letters, digits, `_`, and `-`; anything else (`../x`, `a.b`, the empty
name) is refused before any file is read.

Layer several files by naming them explicitly; later paths override
earlier ones:

```emo
dotenv.load_files([".env", ".env.local", ".env.staging"])
```

## Errors

- ``dotenv: line 2, column 5: expected '=' after `bad` `` — malformed
  text from `parse`, with the one-based line and byte column.
- ``dotenv: bad.env: line 2, column 5: expected '=' after `bad` `` — the
  same error from `read` or a loading call, naming the file.
- `dotenv: line 1, column 3: unterminated double-quoted value` — a
  quoted value that never closes (the opening quote's position).
- ``dotenv: line 1, column 7: unknown escape sequence `\q` `` — a
  backslash escape outside the supported set.
- `dotenv: file: cannot read notes.env: No such file or directory` —
  the file could not be read; for `load_env("production")` the path is
  `.env.production`.
- ``dotenv: invalid environment name `../x` `` — a name outside the
  accepted alphabet.

## Targets

`["ocaml", "c"]` — the targets whose host carries a writable process
environment. The interpreter runs the package as well. A build for
`typescript`, `wasm`, `beam`, or `browser` refuses the dependency at
resolution time.

## The golden

The golden (`examples/dotenv_demo`) parses one `.env` text covering
comments, `export`, quotes, escapes, multiline values, empty values, and
duplicate keys; checks the parse refusals; builds `.env`, `.env.local`,
and `.env.staging` in a private directory and checks that `load_env`
reads only `.env.staging`, `load_files` reads an explicit list with the
process environment still winning, and `overload` replaces it; checks
file errors; and cleans up — byte-identical on the interpreter, `ocaml`,
and `c`.
