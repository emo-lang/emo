# String

`String` is UTF-8 text: a sequence of bytes, read as characters; `Char` is one character of it — a Unicode code point, not a byte.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `"text"` | `String` | a literal; `\"`, `\\`, `\n`, `\t` are the escapes |
| `` `"text"` `` | `String` | a backtick literal: `"` needs no escape, `${}` interpolates |
| `"${expr}"` | `String` | interpolation: the value spliced into the text |
| `'a'`, `'世'` | `Char` | one character — a Unicode code point |
| `s.length()` | `Int64` | the number of bytes |
| `s.chars()` | `Array[Char]` | the characters, one code point each |
| `s.substring(start, length)` | `String` | the bytes from `start`, `length` of them |
| `s.split(sep)` | `Array[String]` | the pieces between separators |
| `s.trim()` | `String` | ASCII whitespace gone from both ends |
| `s.lower()`, `s.upper()` | `String` | ASCII letters folded; everything else rides untouched |
| `s.index_of(needle)` | `Int64` | the first byte index of `needle`, `-1` when absent |
| `s.starts_with?(prefix)` | `Bool` | whether the text opens with `prefix` |
| `s.ends_with?(suffix)` | `Bool` | whether the text closes with `suffix` |
| `s.contains?(str)` | `Bool` | whether `str` occurs in the text |
| `s.replace(needle, replacement)` | `String` | every occurrence swapped, left to right |
| `s.to_int64()` | `Int64` | the text parsed, the whole of it |
| `s.to_float64()` | `Float64` | the text parsed as a decimal float literal |
| `s.to_bytes()` | `Bytes` | the UTF-8 bytes, as a buffer to edit |
| `c.to_int64()` | `Int64` | the character's code point |
| `c.to_string()` | `String` | the character as text |
| `s + t` | `String` | two strings joined |
| `s == t`, `s < t` | `Bool` | equal by content; ordered byte by byte |

There is no indexing — `s[0]` does not compile — because bytes are the door `to_bytes()` opens, and characters the door `chars()` opens.

## A literal

```emo run id=string-literal
const greeting = "hello, world"
println(greeting)
println("")
println("quote\"inside\"")
println("back\\slash")
println("a\nb")
```

```output
hello, world

quote"inside"
back\slash
a
b
```

## Interpolation

`"${}"` splices a value's text into the string, and an expression rides inside it:

```emo run id=string-interpolation
const name = "ada"
const n = 2
println("hello, ${name}")
println("${n} + ${n} = ${n + n}")
```

```output
hello, ada
2 + 2 = 4
```

## A backtick literal

A backtick string keeps double quotes literal and adds `` \` `` to the escapes; its `${}` interpolation is the same:

```emo run id=string-backtick-literal
const bar = 2
println(`"foo": ${bar}`)
println(`say "hi"`)
println(`tick \` and more`)
```

```output
"foo": 2
say "hi"
tick ` and more
```

## The length counts bytes

A String's `length()` is its byte count, and `chars()` walks code points — so a multi-byte character is one character and several bytes:

```emo run id=string-bytes-vs-chars
const word = "héllo"
println(word.length())
println(word.chars().length())
const letters = "你好".chars()
println(letters[0])
println(letters[1])
```

```output
6
5
你
好
```

## substring cuts bytes

`substring` answers the bytes between `start` and `start + length`; a zero length answers the empty string:

```emo run id=string-substring
const word = "héllo"
println(word.substring(0, 1))
println(word.substring(1, 2))
println(word.substring(3, 2))
```

```output
h
é
ll
```

The cut is by bytes, so a slice through the middle of a multi-byte character answers that character's raw bytes — half a character, ill-formed UTF-8, no error. When the cut should follow characters, walk `chars()` and take what the code points say. Out of bounds refuses at the run.

## Finding and swapping

`index_of` answers the first byte index of its needle, `-1` when absent; `split` answers the pieces between separators; `replace` swaps every occurrence, scanning left to right — the scan never re-enters what it has already replaced, so the pieces it lays down do not overlap. `starts_with?`, `ends_with?`, and `contains?` are byte predicates: a prefix, a suffix, and a substring anywhere in the text. An empty prefix, suffix, or `str` always matches:

```emo run id=string-find
const csv = "name,city"
println(csv.split(",").length())
println(csv.index_of("city"))
println(csv.index_of("nope"))
println(csv.starts_with?("name"))
println(csv.ends_with?("city"))
println(csv.contains?("city"))
println(csv.contains?("nope"))
println(csv.replace(",", ";"))
println("aaa".replace("aa", "x"))
```

```output
2
5
-1
true
true
true
false
name;city
xa
```

A string the separator never appears in is one piece.

## Shaping text

`trim` takes ASCII whitespace off both ends; `lower` and `upper` fold ASCII letters — everything else rides untouched:

```emo run id=string-shape
println("  hi  ".trim())
println("Hello".lower())
println("Hello".upper())
println("ÉCLAIR".lower())
```

```output
hi
hello
HELLO
Éclair
```

## Numbers and bytes

`to_int64` parses the text, the whole of it — an optional sign and decimal digits, nothing else around them — and refuses the rest at the run:

```emo run id=string-convert
const n = "42".to_int64()
println(n + 1)
println("-42".to_int64())
println("007".to_int64())
println("世".to_bytes().length())
println("世".to_string())
```

```output
43
-42
7
3
世
```

`to_float64` parses a decimal float literal, the whole of it: an optional leading `-`, one or more integer digits, an optional `.` with fraction digits, and an optional `e` or `E` exponent with an optional sign. It refuses an infinity or NaN result — a float overflow is an error, not a value:

```emo run id=string-float
println("3.14".to_float64())
println("-0.5".to_float64())
println("1.25e2".to_float64())
println("42".to_float64())
```

```output
3.14
-0.5
125.0
42.0
```

`to_bytes` hands the UTF-8 bytes to a `Bytes` buffer, editable in place — the buffer `hex.encode` feeds on, and the way to read a string one byte at a time.

## One character

A Char literal is one code point. `to_int64` answers it as a number, `to_string` hands it back as text, `==` compares two characters, and `case` matches against a character literal:

```emo run id=char-code-point
const c = '世'
println(c)
println(c.to_int64())
println(c.to_string())
println(c == '世')
println(c == '字')
const grade = 'b'
case grade {
  'a' then { println("got a") }
  'b' then { println("got b") }
}
```

```output
世
19990
世
true
false
got b
```

`+` refuses a bare Char — the numbers and the strings are the two it accepts — so a character enters text through `to_string()` or interpolation:

```emo run id=char-into-text
const c = 'a'
println(c.to_string() + "bc")
println("${c}bc")
```

```output
abc
abc
```

## Equality and order

`==` compares the bytes, and the ordering (`<` and its kin) compares byte by byte — the ASCII letters sit below every byte above them:

```emo run id=string-equal
println("abc" == "abc")
println("abc" == "abd")
println("Z" < "a")
println("abc" < "abd")
```

```output
true
false
true
true
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `s[0]` | `` String does not support indexing `` (E4004) | at the check |
| `s + 1` | `` operator expects two values of the same fixed-width type, got String and Int64 `` (E4004) | at the check |
| `"a" + 'b'` | `` operator expects two numbers or two strings, got String and Char `` (E4004) | at the check |
| `'a' < 'b'` | `` operator expects two strings or two numbers, got Char and Char `` (E4004) | at the check |
| `"abc".substring(1, 3)` | `` substring (1, 3) is out of bounds for a length-3 String `` (E3004) | at the run |
| `"x".to_int64()` | `` cannot parse `x` as an Int64 `` (E3007) | at the run |
| `"x".to_float64()` | `` cannot parse `x` as a Float64 `` (E3007) | at the run |
| `s.split("")` | `` the separator must not be empty `` (E3007) | at the run |
| `s.replace("", "x")` | `` the needle must not be empty `` (E3007) | at the run |

## See also

- `emo man Bytes` — the buffer `to_bytes()` hands over
- `emo man Array` — what `chars()` and `split()` answer
- `emo man Map` — a map whose keys are strings or characters
