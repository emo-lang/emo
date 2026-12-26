# Bytes

`Bytes` is a fixed-length buffer of bytes: allocated at one length, read and written one byte at a time or as little-endian integers.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `Bytes.new(n)` | `Bytes` | `n` bytes, all zero |
| `buf.length()` | `Int64` | the number of bytes |
| `buf.get(i)` | `Int64` | the byte at `i`, 0 to 255 |
| `buf.set(i, v)` | `Int64` | writes `v` (0 to 255) into byte `i` and answers `v` |
| `buf.get_u16_le(i)`, `buf.get_u32_le(i)`, `buf.get_u64_le(i)` | `Int64` | the unsigned little-endian integer starting at byte `i` |
| `buf.set_u16_le(i, v)`, `buf.set_u32_le(i, v)`, `buf.set_u64_le(i, v)` | `Int64` | writes `v` little-endian and answers the value written |
| `buf.to_string()` | `String` | the bytes as a `String`, unchanged |
| `buf.to_hex()` | `String` | the bytes as lowercase hex, two characters per byte |
| `"text".to_bytes()` | `Bytes` | the string's UTF-8 bytes, as a buffer to edit |

The length never changes: `set` replaces bytes, it never grows the buffer. `==` compares by content, and an alias shares the buffer.

## Writing bytes

```emo run id=bytes-write
const buf = Bytes.new(2)
println(buf.length())
println(buf.get(0))
println(buf.set(0, 72))
buf.set(1, 105)
println(buf.get(0) + buf.get(1))
println(buf.to_string())
```

```output
2
0
72
177
"Hi"
```

`Bytes.new` fills with zero, so a fresh byte reads 0 — and a buffer longer than its content carries those zeros into `to_string`, so size it to what it holds. 72 and 105 are the code units of `H` and `i`, which `to_string` answers as text.

## Little-endian integers

The multi-byte accessors read and write an unsigned integer starting at a byte offset, least-significant byte first:

```emo run id=bytes-little-endian
const num = Bytes.new(4)
println(num.set_u32_le(0, 1094861636))
println(num.get_u16_le(0))
println(num.get_u16_le(2))
println(num.get_u32_le(0))
```

```output
1094861636
17220
16706
1094861636
```

One 32-bit write is two 16-bit reads: 1094861636 is 0x41424344, read back as 0x4244 and 0x4142.

## From a string

`to_bytes` hands the string's own UTF-8 bytes to a buffer — the raw bytes, which is why a String's `length()` counts bytes:

```emo run id=bytes-from-string
const raw = "emo".to_bytes()
println(raw.length())
raw.set(0, 69)
println(raw.to_string())
println("世".length())
println("世".to_bytes().length())
```

```output
3
"Emo"
3
3
```

## Hex

`to_hex` renders the buffer as lowercase hexadecimal, two characters per byte and no `0x` prefix — the same form `hex.encode` answers:

```emo run id=bytes-hex
const buf = "Hi".to_bytes()
println(buf.to_hex())

const raw = Bytes.new(3)
raw.set(0, 0)
raw.set(1, 10)
raw.set(2, 255)
println(raw.to_hex())
```

```output
"4869"
"000aff"
```

An empty buffer answers an empty String.

## Equality and aliases

```emo run id=bytes-equal
println("ab".to_bytes() == "ab".to_bytes())
const a = Bytes.new(1)
const b = Bytes.new(1)
b.set(0, 7)
println(a == b)
const same = a
same.set(0, 7)
println(a.get(0))
println(a == b)
```

```output
true
false
7
true
```

`println` renders a buffer as `Bytes[n]`, its length alone; `to_string()` is the way to see its content.

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `buf.get("0")` | `` `get` expects an Int64 index `` (E4004) | at the check |
| `buf.append(1)` | `` NoMethodError: `Bytes` has no method `append` `` (E4001) | at the check |
| `Bytes.new(-1)` | `` `Bytes.new` needs a non-negative length, got -1 `` (E3004) | at the run |
| `buf.get(2)` on two bytes | `` index 2 is out of bounds for a length-2 Bytes `` (E3004) | at the run |
| `buf.set(0, 256)` | `` byte value 256 is out of range for a byte (0-255) `` (E3004) | at the run |
| `buf.get_u32_le(0)` on three bytes | `` index 0 is out of bounds for a get_u32_le read on a length-3 Bytes `` (E3004) | at the run |

The range checks are runtime errors: a value read from elsewhere is only known at the run.

## See also

- `emo man Atomic` — `Atomic[Bytes]`, the cell that holds a buffer
- `docs/intro/syntax.md`, the Mutability section
