# Box

`Box` is the plain mutable cell: a reference holding a single element, read and replaced in place. A `const` never changes and a `var` cannot leave its block; a `Box` is a `const` binding whose *content* changes, which is how state lives longer than one block, and how a closure keeps a counter. Mutable state with several fields or an identity of its own belongs in a `class` with ordinary writable fields instead.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `Box.new(v)` | `Box` | the cell holding `v`; the argument's type is the cell's element type |
| `box.read()` | the element | the value held now |
| `box.replace(v)` | the element | stores `v` and answers it — the **new** value |

The type is spelled `Box[T]`. The set is deliberately three operations and nothing more: there is no `set`, no `swap`, and no `update`.

## A counter a closure can keep

A `Box` bound with `const` may be captured by any closure, and every call sees the same cell:

```emo run id=box-counter
const hits = Box.new(0)
const bump = -> () {
  return hits.replace(hits.read() + 1)
}

bump()
bump()
println(bump())
println(hits.read())
```

```output
3
3
```

A trailing block closes over one just the same:

```emo run id=box-block
const total = Box.new(0)

def repeat(n Int64, f Block) {
  for var i = 0; i < n; i = i + 1 {
    f(i)
  }
}

repeat(4) -> (i Int64) {
  total.replace(total.read() + i)
}
println(total.read())
```

```output
6
```

## `replace` answers the new value

`replace` is an expression: it stores and answers in one step, so a read-modify-write is one line.

```emo run id=box-replace
const cell = Box.new(1)
const answer = cell.replace(41)
println(answer)
println(cell.read())
```

```output
41
41
```

To keep the value that was *there*, read it before replacing: `const old = cell.read()`.

## Aliases share one cell

A `Box` is one cell with many names. A second binding, a function's parameter, a struct field — each sees the latest `replace`:

```emo run id=box-alias
const cell = Box.new(1)
const same = cell
same.replace(2)
println(cell.read())

def bump(c Box) Int64 {
  return c.replace(c.read() + 1)
}

println(bump(cell))
println(cell.read())
```

```output
2
3
3
```

## Reclamation

The cell a `Box` owns is reclaimed when nothing reaches it. A `replace` releases the value that just left the cell, so a loop that keeps replacing the payload runs in constant memory: at every instant exactly one payload is alive, and the array that left the cell is gone as soon as no binding holds it. When the last holder of the `Box` itself goes away, the cell and its current payload go with it.

## State behind a struct field

Struct fields are assigned inside `init` and freeze afterwards. A field that holds a `Box` keeps its cell for the instance's whole life, which is how an instance carries changing state:

```emo run id=box-field
struct Counter {
  def init() {
    self.hits = Box.new(0)
  }

  def hit() Int64 {
    return self.hits.replace(self.hits.read() + 1)
  }
}

const c = Counter.new()
c.hit()
println(c.hit())
```

```output
2
```

The struct stays a value type: assignment copies it and `==` compares fields structurally (`Box` compares by content), while the cell inside is shared. When the state itself should be a shared identity-bearing object, declare a `class` and write its mutable fields directly instead of boxing each field.

## What a box may hold

Any value — a scalar, a string, an array, a map, a tuple, another box. The box holds the value; what the value itself does stays its own rule, so a boxed array is still a fixed-length array whose slots mutate:

```emo run id=box-values
const xs = Box.new([1, 2, 3])
println(xs.read()[1])
xs.replace(xs.read().append(4))
println(xs.read())

const nested = Box.new(Box.new(7))
nested.read().replace(8)
println(nested.read().read())
```

```output
2
[1, 2, 3, 4]
8
```

## The element type

`Box.new(v)` takes its element type from `v`, and `read` and `replace` are checked against it:

```emo no-run id=box-replace-refuses
const cell = Box.new(0)
cell.replace("zero")    // error[E4004]: `replace` expects Int64, got String
```

The type may be declared on the binding instead — `const cell Box[Int64] = Box.new(0)` — and a bare `Box` means any element, the spelling a parameter uses when the cell's content is not the function's concern: `def bump(c Box) Int64`.

## Rendering and equality

`println` renders a box as `<box>` — the cell, never its content; print `box.read()` for the value. `==` compares by content:

```emo run id=box-equal
const a = Box.new(1)
const b = Box.new(1)
println(a == b)
b.replace(2)
println(a == b)
println(a)
println(a.read())
```

```output
true
false
<box>
1
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `Box.new()` | `` `Box.new` expects 1 argument, got 0 `` (E4009) | at the check |
| `Box.new(value: 1)` | `` `Box.new` takes a positional value, got `value` `` (E4009) | at the check |
| `cell.read(1)` | `` `read` expects no arguments, got 1 `` (E4009) | at the check |
| `cell.set(1)` | `` NoMethodError: `Box[Int64]` has no method `set` `` (E4001) | at the check |
| `cell = Box.new(1)` | `` cannot assign to `cell`; it is a const `` (E4007) | at the check |

A box does not change; its content does. To hold another cell, bind a new name.

## Across processes

Sending a box to another process delivers a snapshot copy: a message holds the value as it was at the send, and a `replace` on either side is never seen on the other. Mutability never crosses a process boundary:

```emo run id=box-send
def sender(boss Pid, cell Box) {
  boss <- cell
  cell.replace(99)
  boss <- cell
}

def take() {
  receive {
    box then { println(box.read()) }
  }
}

const me = self_pid()
do sender(me, Box.new(1))
take()
take()
```

```output
1
99
```

The first message is the value at the first send; the `replace` that followed stayed with the sender, and the second message carries the new value as its own snapshot.

## When a box is the right cell

- One value that several functions, branches, or closures must change, without declaring a named type: `Box` — a counter a closure keeps, or a single slot shared across helpers.
- Mutable state with several fields, object identity, or references between objects — tree or linked-list nodes, a stateful stream reader or writer: use a `class` and assign its fields directly (`self.field = value`), with `T?` and `P.none` for optional links. Boxing each field separately is unnecessary once fields are writable.
- A first-in-first-out run of values: `List`. Values by key: `Map`.
- A cell reached from contexts that can run *simultaneously* — an interrupt body against the code it interrupted: `Atomic`, whose operations are individually atomic. Sharing a plain `Box` that way is undefined.

## See also

- `emo man Atomic` — the synchronized sibling
- `emo man List` and `emo man Map` — the other mutable containers
- [`docs/box-and-class.md`](../box-and-class.md) — choosing between a `Box`, a `class`, and a `struct`
- `docs/intro/syntax.md`, the Classes and Mutability sections
