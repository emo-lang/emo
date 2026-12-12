# The `rand` Package

Entropy, a uniform integer under a bound, and a reproducible stream:
the target's own source of random bytes for keys, nonces, and seeds;
an integer uniformly drawn in `[0, n)` from the same source; and a
deterministic generator for everything that must answer the same bytes
every time — fixtures, goldens, test keys. The byte answers are
`Bytes`, because bytes are what entropy is and a String cannot carry
them on every target. The package depends on `crypto`, whose HMAC the
deterministic stream rides.

## Using the package

```emo
import "rand"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "rand"` needs `"rand" = "0.1.0"` in
the manifest's `deps` block (and `crypto` comes through `rand`'s own
manifest).

## The surface

```emo
def bytes(n Int64) (R, Bytes)
def intn(n Int64) (R, Int64)
def drbg_sha256(seed Bytes, length Int64) Bytes
```

## The source: `bytes`

`bytes(n)` answers `n` bytes from the operating system's entropy
source as `(R.ok, bytes)`, or `(R.error, reason)` when the source
refuses — the reason begins `rand:` and names the source's own error
(`rand: getentropy: …`, `rand: randomBytes: …`). A negative `n` is the
caller's mistake and raises. Every call is a fresh draw: two draws
differ, and nothing is cached.

The source is bound per target through one runtime implementation,
and the package's `targets` list names exactly the targets that can
honestly serve it:

| Target | Source |
|---|---|
| interpreter (`emo run`), `ocaml` | `/dev/urandom`, read to the count |
| `c` | `getentropy`, in 256-byte calls |
| `typescript` | Node's `crypto.randomBytes` |
| `beam` | `crypto:strong_rand_bytes` |
| `wasm` | Node's `crypto.randomBytes` through the canonical host's `rand_bytes` import (step 56's syscalls) — a hand-rolled host that does not implement the import cannot run a program that draws, the way one that skips `file_read` cannot read a file |

A key is the draw, and nothing more is needed:

```emo
case rand.bytes(32) {
  (R.ok, seed) then {
    const public = crypto.sign.ed25519_public(seed)
    // …
  }
  (R.error, why) then { println(why) }
}
```

## The uniform integer: `intn`

`intn(n)` answers an integer uniformly distributed in `[0, n)` from the
same operating system source `bytes` reads, with Go's `rand.Intn`
semantics: every value in the range is equally likely, and `n <= 0` is
the caller's mistake and raises. `n = 1` answers `0` without a draw.

Uniformity is by rejection, not by narrowing a wider value: a draw is
63 random bits (`bytes(8)` with the sign bit cleared), and of the 2⁶³
possible draws, the top `2⁶³ mod n` would give the first residues one
extra count — so a draw above the last whole multiple of `n` is
discarded and drawn again. The rest divides evenly by `n`, and the
ordinary case rejects nothing.

```emo
case rand.intn(6) {
  (R.ok, roll) then { println("a die: " + roll.to_string()) }
  (R.error, why) then { println(why) }
}
```

A refused source is the value `(R.error, reason)` under the `rand:`
prefix — the same reason `bytes` answers. There is no seed and no
state: each call is a fresh draw.

## The stream: `drbg_sha256`

`drbg_sha256(seed, length)` answers `length` bytes that depend on
`seed` alone: the same seed answers the same bytes on every target,
forever. It is SP 800-90A's HMAC-DRBG with HMAC-SHA-256, in its
one-shot shape — instantiate over the seed, then one Generate of
`length` bytes; no reseed, no additional input, no counter carried
between calls. The caller concatenates whatever the construction
would call entropy, nonce, and personalization into the one `seed`.
The stream is one stream: the first 32 bytes of a 64-byte request are
the 32-byte request's answer. An empty seed is a valid seed (and
answers the same bytes every time, like any other). A negative
`length` raises.

This is the generator for test keys and reproducible fixtures — the
goldens' own shape — and not a source of secrets: a secret seed makes
the output unpredictable to anyone without it, but the seed has to
come from `bytes` first.

```emo
const key = rand.drbg_sha256("fixture: tcp echo".to_bytes(), 32)
```

## The error split

| Call | Raises | Answers a value |
|---|---|---|
| `bytes(n)` | `n < 0` | `(R.error, "rand: …")` when the source refuses |
| `intn(n)` | `n <= 0` | `(R.error, "rand: …")` when the source refuses |
| `drbg_sha256(seed, length)` | `length < 0` | — |

## The vectors

`examples/rand_demo` pins the stream — the empty seed, a seed at 32,
33, and 64 bytes (the prefix property), a different seed, a zero
length — each line verified against the formula written out
independently in Python before freezing, and smoke-tests the source:
32 bytes answered, two draws differing, a zero count answering zero
bytes, every draw of `intn(6)` inside the range, `intn(1)` the
constant zero, and the largest `n` answered non-negative.
Byte-identical on the interpreter, `ocaml`, `c`, `typescript`,
`beam`, and `wasm`.

## Targets

`ocaml`, `c`, `typescript`, `beam`, `wasm`, and the interpreter. On
`wasm` the source is the canonical host's `rand_bytes` import (Node's
CSPRNG behind it); a hand-rolled host that does not implement the
import cannot run a program that draws, the way one that skips
`file_read` cannot read a file.
