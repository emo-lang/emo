# The `hex` Package

The standard library's hex codec: bytes in, two lowercase characters
per byte out, and back. The encoding rides the language's own
`Bytes.to_hex()` builtin; the decoding is pure Emo over the shared
runtimes — every target answers with the same bytes.

## Using the package

```emo
import "hex"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "hex"` needs `"hex" = "0.1.0"` in
the manifest's `deps` block.

## The surface

```emo
def encode(data Bytes) String
def decode(text String) (R, Bytes)
```

`encode` answers two lowercase characters per byte, no prefix and no
separator — one call to the language's own `Bytes.to_hex()` builtin,
under the package's name. `decode` answers the exact bytes the text
names, or the failure as a value; it is the half the language does
not carry, and the reason the package exists.

## Strictness

The decoder accepts exactly what the encoder produces and their
uppercase kin — an even number of characters, every one a hex digit,
either case accepted. Anything else comes back as
`(R.error, reason)`:

- an odd character count is `(R.error, "hex: odd length 3")`;
- a character outside the digits is
  `(R.error, "hex: expects a hex digit at byte 1")`, the offset naming
  the first offending character.

There is no whitespace tolerance, no `0x` prefix acceptance, and no
separator acceptance: a decorated string is cleaned by the caller
before it is decoded. Every rejection is an ordinary value, never a
crash; no error codes, no nil.

## Beside the others

The rendering is the language's own: `Bytes.to_hex()` is the builtin
every target carries, and `encode` is its package-qualified name —
one call through, so there is one implementation and one answer.
`decode` is the other half: `to_hex` renders, and `hex.decode` reads
back.

## The vectors

The golden (`examples/hex_demo`) rides the RFC 4648 section 10
strings hexed and decoded back, a little-endian word's bytes, both
cases of the digits, and a multi-byte UTF-8 payload, byte-identical
on the interpreter, ocaml, c, typescript, wasm, and beam.
