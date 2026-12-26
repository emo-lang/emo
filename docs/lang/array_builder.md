# ArrayBuilder

`ArrayBuilder` grows an `Array` one element at a time. It is the one place an array is built without knowing its length up front: a loop that collects what it finds, a walk whose count is not settled until it ends.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `ArrayBuilder.new()` | `ArrayBuilder` | a builder born empty; it takes nothing |
| `b.push(v)` | `ArrayBuilder` | appends `v` at the end and answers the builder itself, so pushes chain |
| `b.length()` | `Int64` | the number of elements pushed so far |
| `b.get(i)` | the element | reads back the element at index `i`, counting from 0 |
| `b.to_array()` | `Array` | a **fresh** array holding the elements pushed so far |

The type is spelled `ArrayBuilder[T]`, where `T` is the element type. A builder only grows: there is no `pop`, no `set`, and no `clear` — everything besides pushing waits for the array `to_array()` answers.

## Growing an array

`push` answers the builder itself, so pushes chain on one line:

```emo run id=array-builder-grow
const b = ArrayBuilder.new()
println(b.length())
b.push("a")
b.push("b").push("c")
println(b.length())
println(b.get(0))
println(b.get(2))
println(b.to_array())
```

```output
0
3
"a"
"c"
["a", "b", "c"]
```

`println` renders a builder as `ArrayBuilder[...]`, its elements comma-separated, with every String element quoted and escaped:

```emo run id=array-builder-render
const b = ArrayBuilder.new()
println(b)
b.push("a")
b.push("b")
println(b)
```

```output
ArrayBuilder[]
ArrayBuilder["a", "b"]
```

## `to_array` hands out a copy

The builder keeps its own elements. Growing it after `to_array` leaves the array it already returned untouched — which is what makes a handed-out array safe to keep:

```emo run id=array-builder-copy
const b = ArrayBuilder.new()
b.push("a")
const first = b.to_array()
b.push("b")
println(first)
println(b.to_array())
```

```output
["a"]
["a", "b"]
```

This is the opposite of `List.new`, which copies on the way *in*.

## Collecting in a loop

A function that builds its answer returns the builder, or the array it answers:

```emo run id=array-builder-collect
def squares(n Int64) ArrayBuilder[Int64] {
  const out = ArrayBuilder.new()
  for var i = 1; i <= n; i = i + 1 {
    out.push(i * i)
  }
  return out
}

const b = squares(4)
println(b.to_array())
println(b.length())
```

```output
[1, 4, 9, 16]
4
```

## The element type

The element type is settled two ways, and once it is, every later `push` is checked against it.

**Declare it on the binding.** The type stands after the target, the way a parameter's does:

```emo run id=array-builder-declared
const b ArrayBuilder[String] = ArrayBuilder.new()
b.push("a")
b.push("b")
println(b.to_array())
```

```output
["a", "b"]
```

**Or let the first push pin it.** A binding with no declared type is pinned by the first statement-level `push` whose argument type is known — `const kids = ArrayBuilder.new()` followed by `kids.push("a")` makes `kids` an `ArrayBuilder[String]`:

```emo no-run id=array-builder-pin-refuses
const kids = ArrayBuilder.new()
kids.push("a")
kids.push(1)    // error[E4004]: `push` expects String, got Int64
```

The rules the pin follows:

- It lands on the `const` binding named at the base of the pushed chain — `kids.push("a").push("b")` pins `kids` just as plainly — and a push inside an `if` or a loop body pins the outer binding too.
- The two branches of an `if` settle the pin between them, for the code after it: a push in either branch pins the outer binding, the same element type from both is that type, and two different element types are one error at the `if` — `error[E4004]: the branches of this \`if\` pin \`b\` to two types: ArrayBuilder[String] in one, ArrayBuilder[Int64] in the other`. A branch that ends in `return`, `raise`, `break`, or `continue` is not counted: nothing after the `if` runs on its behalf.
- A `var` binding accepts any element type, unless it declares one: `var b ArrayBuilder[String]` is checked like the `const` above.
- A push written inside a larger expression pins nothing, since only a whole statement is a place a binding's type can be settled: `println(b.push("a"))` leaves `b` open.
- The pin is per binding. A push through a function's own parameter checks against that parameter's type; a bare `ArrayBuilder` parameter accepts any element.

## Passing builders around

A builder is one object with many names: what a function pushes through its parameter is in the caller's builder.

```emo run id=array-builder-param
def fill(b ArrayBuilder[Int64], n Int64) {
  for var i = 0; i < n; i = i + 1 {
    b.push(i)
  }
}

const out = ArrayBuilder.new()
fill(out, 3)
out.push(7)
println(out.to_array())
```

```output
[0, 1, 2, 7]
```

A parameter's element type is part of its contract — a builder of another element type is refused at the call:

```emo no-run id=array-builder-argument-refuses
def total(b ArrayBuilder[Int64]) Int64 {
  return b.length()
}

println(total(ArrayBuilder.new().push("x")))
// error[E4004]: argument `b` expects ArrayBuilder[Int64], got ArrayBuilder[String]
```

## Equality and aliases

`==` compares element by element, never by identity; an alias is the same builder, so it sees every push:

```emo run id=array-builder-equal
const a = ArrayBuilder.new()
a.push(1)
a.push(2)
const b = ArrayBuilder.new()
b.push(1)
b.push(2)
println(a == b)
b.push(3)
println(a == b)
const same = a
same.push(3)
println(a == b)
```

```output
true
false
true
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `ArrayBuilder.new(1)` | `` `ArrayBuilder.new` expects no arguments, got 1 `` (E4009) | at the check |
| `b.push()` or `b.push(1, 2)` | `` `push` expects 1 argument, got 0 `` (E4009) | at the check |
| `b.get("0")` | `` `get` expects Int64, got String `` (E4004) | at the check |
| `b.length(1)` | `` `length` expects no arguments, got 1 `` (E4009) | at the check |
| `b.pop()` | `` NoMethodError: `ArrayBuilder[Unknown]` has no method `pop` `` (E4001) | at the check |
| `b.get(2)` on two elements | `` index 2 is out of bounds for a length-2 ArrayBuilder `` (E3004) | at the run |

Reading outside the pushed prefix — a negative index alike — is a runtime error, the way an out-of-bounds array index is.

## Across processes

Sending a builder to another process delivers a snapshot copy: a message holds what the builder held when it was sent, and the sender keeps growing its own:

```emo run id=array-builder-send
def sender(boss Pid, b ArrayBuilder) {
  b.push(1)
  boss <- b
  b.push(2)
  boss <- b
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, ArrayBuilder.new())
take()
take()
```

```output
ArrayBuilder[1]
ArrayBuilder[1, 2]
```

The first message is the builder as it stood at the first send; the push that followed stayed with the sender, and the second message carries the grown builder as its own snapshot. Mutability never crosses a process boundary.

A value taken from a mailbox has no static type. On the `wasm` target, `to_array` and `push` have no dispatch on such a value — `get`, `length`, and printing it do — so hand it to a function whose parameter declares the type, where every method is available:

```emo run id=array-builder-send-typed
def sender(boss Pid, b ArrayBuilder) {
  b.push("a")
  boss <- b
}

def show(b ArrayBuilder) {
  println(b.to_array())
}

def take() {
  receive {
    got then { show(got) }
  }
}

const me = self_pid()
do sender(me, ArrayBuilder.new())
take()
```

```output
["a"]
```

## Cost

`push` appends at the end — the backing buffer doubles when it fills — so building an array of n elements costs O(n), and `get` reads one slot. `to_array` copies, once per call.

That is the spelling for a loop that grows an array: `Array`'s `append` answers a new array and copies the receiver's slots on every call, so accumulating with `acc = acc.append(v)` is quadratic — worst on the `beam` target, whose value-semantics rows copy per slot through ETS (its self-assignment form reuses an unshared array in place, but any alias copies again).

## See also

- `emo man Array` — the fixed-length array `to_array` answers
- `emo man List` — the double-ended queue that mutates in place
- `docs/intro/syntax.md`, the Mutability section, for the closed set of mutable values
