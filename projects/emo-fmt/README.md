# emo-fmt

A formatter for Emo source, in the gofmt tradition: one style, no
configuration, and a file that does not parse is never rewritten.

`emo-fmt` reads Emo source and prints it with the indentation, the
spacing, and the blank lines settled — while leaving every line break
the author made exactly where it was put. In Emo a line break is
syntax (`} else {` must stay together, an initializer must stay on its
`=`'s line), so the formatter never moves a token across one; it only
settles what the line breaks leave open. The output holds the input's
tokens in the input's order, word for word — literals, strings,
escapes, and comments alike — which is what makes formatting
idempotent and leaves the program's meaning untouched.

## The style

- **Two spaces per block level.** A def's body, a branch's body, a
  struct's members, a `case`'s arms — each level is two spaces.
- **A line broken inside brackets sits one level in from the line that
  opened the innermost open bracket**, and a closing bracket on its own
  line returns to that line's indent:

  ```emo
  raise Exception.new(
    message: "ui.insets: the top inset cannot be negative")
  ```

- **A line that continues a run of operators or a `.` chain sits one
  level in from where the run began:**

  ```emo
  const query = base
    + "&limit=" + limit.to_string()
    + "&order=" + order
  ```

- **The spaces between tokens are settled**: one around every operator
  and after every keyword; none around `.`, a call's parentheses, an
  index's brackets; one after `,` and `;`; none after a unary operator;
  one inside a map's braces and a one-line block's braces
  (`{ "a": 1 }`, `if a { b() }`); two before a comment that trails code
  on its line.
- **Blank lines collapse to one**, and none stands directly inside an
  open bracket or above the first token. The file ends with exactly one
  newline.
- **Comments keep their words and their lines.** A comment above code
  stays above it; a comment trailing code stays trailing, two spaces
  behind.
- **A file the compiler refuses is refused here too**, with a
  diagnostic in the compiler's own words and the file's line and
  column — and nothing is written for it.

## Build and run

```bash
cd projects/emo-fmt
emo build -t c main.emo -o emo-fmt
```

Or run directly through the interpreter during development:

```bash
emo run main.emo -- --help
```

## Usage

```text
emo-fmt [OPTIONS] [PATH ...]
```

Without a `PATH`, standard input is read and the formatted source is
printed. With one or more paths, each file is walked (a directory is
walked for `.emo` files, hidden entries skipped) and handled per the
options:

| Option | What it does |
| --- | --- |
| `-w` | rewrite the files in place |
| `-l` | list the files whose formatting differs |
| `-d` | print a unified diff instead of the formatted source |
| `--manifest` | read every file in the manifest profile |
| `--name NAME` | the name diagnostics use over standard input |
| `-h`, `--help` | show the help |
| `--version` | show the version |

The exit status is 0 when every file was handled, 2 when a file could
not be read or does not parse — a failed file is reported on standard
error and left untouched, and the rest are still formatted.

A file named `package.emo` is read in the manifest profile, the one
the compiler reads manifests in (a `deps` entry's name is a string
literal, and a bare `{ ... }` after a name opens a configuration
block); `--manifest` asks for that profile whatever the file is
named. Standard input is read in the module profile — name the file on
the command line when formatting a manifest, and give diagnostics the
document's own name with `--name` (what an editor piping a buffer in
wants).

## Development

The lexer comes from the standard library's `lexer` package (pinned
in `package.emo`): the compiler's tokens plus what the compiler throws
away — every comment, the line breaks before each token, and where each
token sits.

The source itself is three modules, one pass each:

- `fmt.emo` — the formatter: a recursive-descent reader of the token
  stream that prints as it reads, walking the grammar the way the
  compiler walks it.
- `diff.emo` — the unified diff `-d` prints (Hirschberg's linear-space
  LCS, three lines of context).
- `cli.emo` — the command line: the options, the walk, the rewrite.

The tests live in `test/` (`emo test`): the lexer's tokens and
refusals, the formatter's spacing and indentation, the diff's hunks,
and idempotency over a rich sample.

## See also

- The language's syntax rules: `docs/intro/syntax.md` in the compiler's
  repository.
- gofmt, whose shape this tool follows: one canonical style, diffs and
  rewrites on the same output.
