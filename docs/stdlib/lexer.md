# The `lexer` Package

The standard library's lexer for Emo source: the tokens the compiler's
own lexer finds, with the same boundaries and the same spellings, plus
what that lexer discards — every comment, the line breaks before each
token, and each token's line and column. A token's text is copied as
written: a number keeps its `_` separators, a string chunk keeps its
escapes, a comment keeps its words.

Pure Emo with no dependencies, so `c` and `wasm` answer byte-for-byte
alike. It is the lexer behind `emo-fmt` and suits any tool that needs a
lossless view of Emo source.

## Using the package

```emo
import "lexer"
```

`import "lexer"` needs `"lexer" = "0.1.0"` in the manifest's `deps`
block.

## The surface

```emo
struct Cmt { text String, nl Int64 }
struct Tok { kind String, text String, line Int64, col Int64, nl Int64, pre Array[Cmt] }

def tokenize(source String) (R, Array[Tok])
def describe(t Tok) String
def is_keyword(word String) Bool
```

`Cmt` is one prose comment: `text` is the full `// ...` text with
trailing spaces and tabs dropped, and `nl` is the number of line breaks
between the previous token or comment and this comment.

`Tok` fields:

- `kind` — the token kind (table below).
- `text` — the exact source slice for the token; `""` for `eof`.
- `line`, `col` — the 1-based line and byte column where the token starts.
- `nl` — the number of line breaks between the previous piece (token or
  comment) and this token.
- `pre` — the prose comments standing between the previous token and
  this token, in order.

A directive (`// #name` or `// @name`, including dotted names such as
`@mod.macro`) is emitted as a `directive` token rather than a comment;
its optional `(arguments)` lex as ordinary tokens immediately after it,
and a directive with no `(arguments)` leaves no following tokens before
the next line.

## Token kinds

| `kind` | What it is |
|---|---|
| `ident` | a name starting with a lowercase letter or `_` — `true` and `false` are `ident`s — including predicate names ending in `?` |
| `upper` | a type name starting with an uppercase letter |
| `kw` | a reserved word (`def`, `const`, `var`, `class`, `struct`, `if`, `for`, `receive`, `import`, …) |
| `num` | a number literal: decimal, `0x`/`0X` hex, `0b` binary, `0o`/`0O` octal, `_` separators, floats with a decimal fraction or exponent, `B` byte literals |
| `char` | a character literal `'x'` (one Unicode scalar or a supported escape) |
| `op` | an operator or bracket; `text` is the operator itself |
| `str_open`, `str_end` | the opening and closing quote of a `"..."` or `` `...` `` string; `text` is the quote character |
| `chunk` | literal text inside a string between quotes or interpolations, escapes as written |
| `interp_open`, `interp_close` | the `${` and matching `}` around an interpolation; interpolation holes nest braces and strings |
| `directive` | a `// #name` or `// @name` line, up to and including its name (without its arguments) |
| `eof` | the last token on success; `pre` carries any trailing comments |

The `describe` helper names a token in the compiler's diagnostic style
(`` `const` ``, `` identifier `x` ``, `end of input`), and `is_keyword`
reports whether a word is one of the reserved words.

## Example

```emo
import "lexer"

case lexer.tokenize("// sum\nconst n = 1_000") {
  (R.ok, toks) then {
    println(toks[0].kind)                 // kw
    println(toks[0].line)                 // 2
    println(toks[0].pre[0].text)          // // sum
    println(toks[3].text)                 // 1_000
    println(toks[toks.length() - 1].kind) // eof
  }
  (R.error, why) then { println(why) }
}
```

## Errors

`tokenize` refuses the shapes the compiler's lexer refuses, returning
`(R.error, reason)` with `reason` in the form
`lexer: <line>:<col>: <message>`, where `<line>:<col>` is the
offending token's position or the position where a string opened:

- unterminated strings, unclosed interpolations, newlines inside
  strings, and unsupported escape sequences (the supported escapes are
  `\n`, `\r`, `\t`, `\\`, `\'`, and `\"`, plus `` \` `` inside backtick
  strings);
- `_` not sitting between two digits of the literal's radix, a radix
  prefix with no digits, or an `L` suffix on a plain Int64 literal;
- `<-` without whitespace on both sides;
- a predicate `?` followed by another identifier character;
- character literals holding more than one character, invalid escapes,
  or invalid UTF-8;
- `$` outside an interpolation, or a bare `@` or `#` outside a comment;
- a malformed directive: no name after `#`/`@`, not on its own line,
  whitespace between the name and its `(arguments)`, or trailing prose
  after the arguments.

Lexical failure is a value, never a raise.
