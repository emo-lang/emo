# Array

An `Array` is a fixed-length sequence whose element slots mutate in place. Its length never changes: the operations that transform an array answer a new one.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `[a, b, c]` | `Array` | a literal; `[]` is the empty array |
| `a[i]` | the element | reads slot `i`, counting from 0 |
| `a[i] = v` | — | writes `v` into slot `i`; every holder of the array sees the write |
| `a.length()` | `Int64` | the number of slots |
| `a.append(v)` | `Array` | a **new** array with `v` at the end; the receiver is untouched |
| `a.sort()` | `Array` | a **new** array in ascending order; the receiver is untouched |
| `a.map(f)` | `Array` | a **new** array of the block's return values; the receiver is untouched |
| `a.select(f)` | `Array` | a **new** array of the elements where `f` answers `true`; the receiver is untouched |
| `a.reduce(initial, f)` | the initial value's type | folds left to right from `initial` with `f(acc, element)`; an empty array answers `initial` |
| `a.join(sep)` | `String` | the elements joined with `sep` between them; `Array[String]` only |

The type is spelled `Array[T]`, where `T` is the element type. `Array` has no bare spelling: an array always holds values of one known element type, so a bare `Array` is refused at the check. `Array[Block]` holds callbacks. `Array[Any]` names the top type as its element type, so a literal written under that declaration may mix element types: `const a Array[Any] = [1, "two"]`. A read of an element is then `Any`, usable only after an `is` test narrows it.

## Reading and writing slots

```emo run id=array-read-write
const xs = [3, 1, 4]
println(xs.length())
println(xs[0])
xs[1] = 10
println(xs)
```

```output
3
3
[3, 10, 4]
```

`const` fixes the binding, not the slots: the array bound with `const` is still written through `a[i] = v`. Indexing is an Array-only form — on a tuple or anything else it is a compile error.

## Transforming answers a new array

`append`, `sort`, `map`, and `select` never touch the receiver:

```emo run id=array-transform
const xs = [3, 1, 4]
println(xs.append(5))
println(xs.sort())
println(xs)
```

```output
[3, 1, 4, 5]
[1, 3, 4]
[3, 1, 4]
```

`sort` orders the comparable scalars — `Int64`, `Float64`, `String`, `Byte`, `Char`, `Bool` — and needs to know which one it is sorting. An empty literal has no element type to read, so the binding declares it:

```emo run id=array-sort-empty
const a Array[Int64] = []
println(a.sort())
println(["pear", "fig", "apple"].sort())
```

```output
[]
[apple, fig, pear]
```

An array of anything else — an instance, an empty literal with no declared type — is refused at the check.

## Mapping, selecting, and reducing

The three functional forms walk an array in order and never mutate it. `map` calls its block once per element with that element as the one parameter, and collects the return values into a new array: the result's element type is the block's return type, so `map` can change `Array[Int64]` into `Array[String]`. `select` takes a block returning `Bool` and collects the elements it answers `true` for, keeping their order and element type:

```emo run id=array-map-select
const xs = [1, 2, 3, 4]
const doubled = xs.map() -> (n Int64) { return n * 2 }
println(doubled)
println(xs.map() -> (n Int64) { return "item ${n}" })
println(xs.select() -> (n Int64) { return n % 2 == 0 })
println(xs.map(-> (n Int64) { return n + 1 }).select() -> (n Int64) { return n > 2 })
println(xs)
```

```output
[2, 4, 6, 8]
[item 1, item 2, item 3, item 4]
[2, 4]
[3, 4, 5]
[1, 2, 3, 4]
```

`reduce(initial, f)` folds from an explicit initial value: `f` takes two parameters, the accumulator and the next element, and returns the next accumulator, whose type must conform to `initial`'s type. An empty array answers `initial` without calling `f`. `f` can be a trailing block, an inline arrow block, a named function, or a `const` block:

```emo run id=array-reduce
def add(acc Int64, n Int64) Int64 {
  return acc + n
}

const xs = [1, 2, 3, 4]
println(xs.reduce(0) -> (acc Int64, n Int64) { return acc + n })
println(xs.reduce(10, add))
println(xs.reduce("", -> (acc String, n Int64) { return "${acc}${n}" }))
const empty Array[Int64] = []
println(empty.reduce(7, add))
```

```output
10
20
1234
7
```

The checker reads the callback's parameter and return types directly: a parameter type that cannot take the array's elements, a non-`Bool` `select` block, a valueless `map` block, or a `reduce` return type that disagrees with `initial` are refused at the check (E4004), and a callback with the wrong parameter count or a method given the wrong argument count is refused with E4009.

## Joining strings

`a.join(sep)` joins an `Array[String]` with `sep` between elements and answers a `String`: an empty array answers `""`, a one-element array answers that element unchanged, and an empty separator concatenates the elements directly. Unlike `split("")`, `join("")` is legal:

```emo run id=array-join
println(["pear", "fig", "apple"].join(", "))
println(["a", "b", "c"].join(""))
println(["a", "b", "c"].join(sep: " / "))
const empty Array[String] = []
println("<" + empty.join(",") + ">")
```

```output
pear, fig, apple
abc
a / b / c
<>
```

Joining is an instance method on the array for the same reason `append`, `sort`, and `reduce` are: the array is what is being operated on, and the separator is an argument. Type names are not namespaces in Emo — `String.join(...)` is refused at the check with `` `String` is not defined `` (E4003) — and `emo Name { ... }` declares a function group rather than attaching methods to a type. Only `Array[String]` joins: another element type, or an unpinned empty array, is refused at the check (E4004).

## Aliases share the slots

An array is one object with many names; a write through one is seen through them all:

```emo run id=array-alias
const xs = [1, 2]
const same = xs
same[0] = 9
println(xs[0])
```

```output
9
```

## Cost

`append` and `sort` copy the array's slots into a new array on every target: a loop that grows an array with `acc = acc.append(v)` copies `1 + 2 + … + n` slots over `n` turns — quadratic, and by far the most expensive on the `beam` target, where every slot copy is an ETS lookup and insert over the array's rows. The `beam` target reuses an array's rows in place for the self-assignment shape `x = x.append(v)` when the array is unshared (its reference count reads 1, so no alias or claim-less `case` pattern borrow can observe the old value); any alias brings the copy back. Build a growing array in a loop or pass it down a recursion through `ArrayBuilder` instead: its `push` is amortized constant time and its `to_array` copies once.

## Reclamation

The slots behind an array are reclaimed when nothing reaches the array. An array replaced inside a `Box`, a value overwritten by `a[i] = v`, or an array that no binding holds any more — its rows go back the moment the last claim drops, so an accumulate-and-drop loop runs in constant memory. A `Map`, a `List`, an `ArrayBuilder`, and `Bytes` behave the same way: the container's storage lives while some value names it.

Two shapes outlive this on the beam target: an array captured by a closure (or parked in a tuple or an instance field) pins its slots for as long as that term lives, and a frame that a `raise` unwinds through, or the frame around a `receive` branch or a loop body that a `return` leaves from the inside, keeps the claims it still holds. The interpreter and the native targets reclaim both; on the beam they stay until the process ends.

## Walking an array

```emo run id=array-loop
const xs = [10, 20, 30]
for var i = 0; i < xs.length(); i = i + 1 {
  println(xs[i])
}
```

```output
10
20
30
```

## Rows and nested arrays

An element assignment's base is a name or a field chain, so bind the row before writing into it — the bound row is the nested array itself, not a copy:

```emo run id=array-nested
const rows = [[1, 2], [3]]
const row = rows[1]
row[0] = 30
println(rows)
println(rows[0][1])
```

```output
[[1, 2], [30]]
2
```

Reading nests directly, `rows[0][1]`; writing asks for the name.

## The element type

A literal types its array from its elements — `[1, 2]` is an `Array[Int64]` — and writes and `append` are checked against it:

```emo no-run id=array-write-refuses
const xs = [1, 2]
xs[0] = "one"    // error[E4004]: cannot assign String into an Int64 element
```

An array holds values of exactly one element type, and that type is statically known. A literal's elements must share one: the element type is the first of their types that every element conforms to, so `[3, 1, 4]` is an `Array[Int64]`. Two scalars of different types, a scalar beside an instance, two classes with no interface in common, and two containers whose element types disagree are refused at the check:

```emo no-run id=array-mixed
const mixed = [1, "two"]    // error[E4004]: an array's elements must share one type: the 2nd is String, the 1st is Int64
const nested = [[1, 2], ["a"]]    // error[E4004]: an array's elements must share one type: the 2nd is Array[String], the 1st is Array[Int64]
```

Classes that conform to one interface share that interface type — `[Circle.new(), Square.new()]` is an `Array[Shape]` when every element conforms to `Shape`; where the elements share more than one interface, declare the element type. A value the checker cannot type is refused as an element too — narrow it with `is` before it joins an array. A fixed group of values of different kinds is a tuple.

An empty literal `[]` has no elements to type it from: a declared type settles it — on the binding (`const xs Array[Int64] = []`), on a parameter (`def total(xs Array[Int64]) Int64`), or on a return type — and a `const` binding born empty is pinned by its first `append`:

```emo run id=array-empty-pin
const xs = []
const ys = xs.append(1)
println(ys)
```

```output
[1]
```

Until a type is declared, the slots of an open array cannot be written and `sort` refuses it. Where a type is declared for a literal, every element is read against the declared element type as well.

## Equality

`==` compares slot by slot, length first:

```emo run id=array-equal
println([1, 2] == [1, 2])
println([1, 2] == [2, 1])
println([1, 2] == [1, 2, 3])
```

```output
true
false
false
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `xs[2]` on two slots | `` index 2 is out of bounds for a length-2 Array `` (E3004) | at the run |
| `xs[2] = 3` on two slots | the same sentence (E3004) | at the run |
| `pair[0] = 9` on a tuple | `` `a[i] = v` assigns into an Array, got (Int64, Int64) `` (E4004) | at the check |
| `const xs Array = []` | `` `Array` takes one type argument: Array[T] `` (E4005) | at the check |
| `rows[1][0] = 30` | `` invalid assignment target `` — the base is a name or a field chain (E2015) | at the check |
| `xs.push(2)` | `` NoMethodError: `Array[Int64]` has no method `push` `` (E4001) | at the check |
| `xs.select(-> (n Int64) { return n })` | `` `select` block must return Bool, got Int64 `` (E4004) | at the check |
| `[1, 2].join(",")` | `` `join` expects String elements, got Int64 `` (E4004) | at the check |

An out-of-bounds index is a runtime error on a read and a write alike.

## Across processes

Sending an array to another process delivers a snapshot copy; the sender's later writes stay its own.

```emo run id=array-send
def sender(boss Pid, xs Array[Int64]) {
  xs[0] = 9
  boss <- xs
  xs[1] = 8
  boss <- xs
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, [1, 2])
take()
take()
```

```output
[9, 2]
[9, 8]
```

## Growing an array

An array's length is fixed. To build one without knowing its length up front, grow an `ArrayBuilder` and call `to_array()`.

## See also

- `emo man ArrayBuilder` — the growing array
- `emo man Tuple` — the fixed group that does not mutate
