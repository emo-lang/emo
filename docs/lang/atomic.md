# Atomic

`Atomic` is `Box`'s synchronized sibling: one cell whose every operation is individually atomic. A plain `Box` reached from two contexts that can run at the same time is undefined; an `Atomic` cell is the declared way to share one value that way, and the only type that pays for synchronization.

## The surface

Three payloads are the whole scope — `Atomic[Int64]`, `Atomic[Bool]`, and `Atomic[Bytes]`. `Atomic.new(v)` constructs, and the argument's type is the payload.

`Atomic[Int64]`:

| Form | Answers | What it does |
| --- | --- | --- |
| `c.load()` | `Int64` | reads the value the cell holds |
| `c.store(v)` | `Void` | replaces the value |
| `c.exchange(v)` | `Int64` | replaces the value and answers the previous one |
| `c.compare_exchange(expected, new)` | `(Bool, Int64)` | swaps in `new` when the cell holds `expected`; answers whether it swapped, and the value held before the call either way |
| `c.fetch_add(v)`, `c.fetch_sub(v)` | `Int64` | adds, subtracts; answers the previous value |
| `c.fetch_and(v)`, `c.fetch_or(v)`, `c.fetch_xor(v)` | `Int64` | the bitwise family; answers the previous value |

`Atomic[Bool]` carries `load`, `store`, `exchange`, and `compare_exchange` in the same shapes, and the logical `fetch_and`, `fetch_or`, `fetch_xor`. Arithmetic is not Bool's vocabulary, so `fetch_add` and `fetch_sub` refuse on it.

`Atomic[Bytes]` carries the value-generic four — `load`, `store`, `exchange`, and `compare_exchange` — over buffers. A read-modify-write is a scalar word's operation, so the `fetch_` family refuses on it.

The rules the tables sit on:

- **Every read-modify-write answers the value the cell held before** — that is what the `fetch_` in the names says.
- **A `compare_exchange` mismatch is not an error.** `(false, actual)` is the answer; nothing raises.
- **Arithmetic wraps by the `Int64` rule**, 64-bit two's complement, on every target.
- **`==` compares by the values the cells hold now.**
- **`fence()` is a free function, not a method** — a full barrier over the program's memory accesses, ordinary and volatile alike.

## The Int64 cell

```emo run id=atomic-int
const served Atomic[Int64] = Atomic.new(0)
served.store(5)
println(served.exchange(7))
println(served.fetch_add(3))
const swapped = served.compare_exchange(10, 100)
println(swapped[0])
println(swapped[1])
println(served.load())
```

```output
5
7
true
10
100
```

Every answer is the value held *before* the operation: `exchange(7)` answers 5, `fetch_add(3)` answers 7, and the `compare_exchange` that swapped still answers the 10 it replaced.

A miss is a value, not a crash:

```emo run id=atomic-miss
const served Atomic[Int64] = Atomic.new(10)
const missed = served.compare_exchange(999, 0)
println(missed[0])
println(missed[1])
println(served.load())
```

```output
false
10
10
```

## The Bool cell

```emo run id=atomic-bool
const flag Atomic[Bool] = Atomic.new(true)
println(flag.fetch_and(false))
println(flag.load())
println(flag.fetch_or(true))
println(flag.fetch_xor(true))
println(flag.load())
```

```output
true
false
false
true
false
```

## The Bytes cell

The cell holds the buffer as a value: `store` and `exchange` replace it whole, and a `compare_exchange` matches the bytes.

```emo run id=atomic-bytes
const buf Atomic[Bytes] = Atomic.new("seed".to_bytes())
println(buf.load().length())
const previous = buf.exchange("swap".to_bytes())
println(previous.length())
const hit = buf.compare_exchange("swap".to_bytes(), "hit".to_bytes())
println(hit[0])
println(buf.load().length())
```

```output
4
4
true
3
```

## Arithmetic wraps

```emo run id=atomic-wrap
const edge Atomic[Int64] = Atomic.new(9223372036854775807)
println(edge.fetch_add(1))
println(edge.load())
```

```output
9223372036854775807
-9223372036854775808
```

## A cell handed on is the same cell

A `Box` sent to another process arrives as a snapshot. An `Atomic` is the declared exception on every target: copying the value copies the *handle*, and both sides hold the same cell.

```emo run id=atomic-shared
def worker(boss Pid, served Atomic) {
  served.fetch_add(10)
  boss <- "done"
}

def take() {
  receive {
    msg then { println(msg) }
  }
}

const me = self_pid()
const served Atomic[Int64] = Atomic.new(0)
do worker(me, served)
take()
println(served.load())
```

```output
done
10
```

The entry process reads 10 — the worker's add landed in the same cell. A bare `Atomic` parameter takes a cell of any payload.

## Equality and rendering

```emo run id=atomic-equal
const a Atomic[Int64] = Atomic.new(1)
const b Atomic[Int64] = Atomic.new(1)
println(a == b)
b.store(2)
println(a == b)
println(a)
println(a.load())
```

```output
true
false
<atomic>
1
```

`println` renders a cell as `<atomic>`; print `load()` for the value.

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `Atomic.new(1.5)` | `` `Atomic` covers `Int64`, `Bool`, and `Bytes` only, got `Float64` `` (E4027) | at the check |
| `def f(c Atomic[String])` | the same sentence, naming `String` (E4027) | at the check |
| `fetch_add` on an `Atomic[Bool]` | `` `fetch_add` expects an `Atomic[Int64]`, got `Atomic[Bool]` `` (E4004) | at the check |
| `fetch_add` on an `Atomic[Bytes]` | `` `fetch_add` expects an Int64 or Bool cell, got Bytes `` (E3001) | at the run |

The last row is the one refusal the check leaves to the run; the other three are compile errors.

## Per-target behavior

The surface is one contract, and each target lowers it its own way: `__atomic` builtins on `c`, AMOs and LR/SC on `riscv64`, the runtime's atomic array on the beam, and an exact no-op on the hosted targets whose processes share one thread. `docs/atomics.md` carries the matrix and the memory model.

## See also

- `emo lang box` — the unsynchronized cell, and when it is the right one
- `emo lang bytes` — the buffer a `Atomic[Bytes]` holds
