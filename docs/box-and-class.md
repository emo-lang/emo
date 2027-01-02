# Box and class: where mutable state belongs

Emo separates immutable values from mutable objects by type: `struct` is
an immutable value type, `class` is a mutable reference object with
identity, and `Box` is a single mutable cell shared by reference. This
guide answers one question in practice: **when does a `Box` help, and
when should state be a `class` instead?**

The short answer:

- Use `var` for scratch state that stays inside one block and is never
  captured by a closure that outlives it.
- Use `Box` for **one shared mutable slot** that closures or callbacks
  read and replace without a named type of their own — a closure
  counter, a `const` slot two callbacks share, a single module-level
  value top-level functions bump.
- Use `class` for **mutable state with several fields, a lifecycle, an
  identity, or links to other objects** — a parser cursor, a server
  session, a resource handle with `close()`, a tree node. Write plain
  fields (`self.pos`), not a `Box` per field.
- Keep `struct` for immutable values — records, syntax trees, messages,
  configuration, model-view-update models — and for structs that only
  mutate their contents *through* an already-mutable collection.

| Need | Choose | Why |
| --- | --- | --- |
| Local loop counter, temporary accumulator in one block | `var` | Stack-local rebinding, no heap cell, no aliasing |
| Pure data created once and never reassigned in place | `struct` | Value semantics, structural `==`, fields frozen after `init` |
| One slot shared and replaced from several closures | `Box` | A `const` binding holding a mutable cell; always safe to capture |
| Several related mutable fields, lifecycle methods, or `==` by identity | `class` | Plain writable fields (`self.x = ...`) and shared object identity |
| Optional link to another object (`T` or absent) | `class` field typed `T?` | `P.none` for absence; replaces the `Box[Array[T]]` workaround |
| Counter, queue, or lookup table as a field | `Map`, `List`, `Bytes`, `ArrayBuilder`, `Array` methods | These already mutate in place; no `Box` wrapper needed for `set`/`push`/slot writes |
| Cell touched from contexts that run simultaneously (e.g. an interrupt body) | `Atomic` | Per-operation atomicity; sharing a plain `Box` there is undefined |

## Equality and sharing differ by type

`struct` and `Box` use structural equality; `class` uses identity.
Aliases of a `class` instance share one object, while `Box` values
compare by the values inside them. Rendering differs too: a struct
prints with a `#` prefix, a class prints a structure dump without an
address, and a `Box` prints `<box>` — call `box.read()` to see its
contents.

```emo run id=box-class-eq-and-alias
class Node {
  def init(v Int64) {
    self.v = v
  }
}

const a = Node.new(1)
const alias = a
alias.v = 2
println(a.v)
println(a == alias)
println(Node.new(1) == Node.new(1))

const b1 = Box.new(1)
const b2 = Box.new(1)
println(b1 == b2)
println(b1)
```

```output
2
true
false
true
<box>
```

In every row above, `const` freezes the *binding*, never the *object*:
`const a` and `const hits = Box.new(0)` prevent `a = ...` or
`hits = ...`, not `a.v = ...` or `hits.replace(...)`.

## When to use Box

`Box` is deliberately tiny: `Box.new(v)`, `box.read()`, and
`box.replace(v)`. There is no `set`, `swap`, or `update` method.
`replace(v)` stores `v` and **answers the new value** (`v` itself), so a
read-modify-write fits on one line; when you need the value that was
there before, `const old = cell.read()` first. The element type comes
from `new` (`Box[T]`); a parameter can be annotated with bare `Box` when
a function only reads or bumps a cell and does not care about naming a
class for it.

### 1. A closure keeps its own state

A `var` is block-scoped and cannot be captured by an arrow block whose
block provably encloses the `var` — the checker rejects the capture with
`E4012` (see `docs/var-escape.md` for the exact boundary). A `Box` bound
to `const` has no such problem: the binding never changes, so capturing
it in any closure is sound, and every call reaches the same cell.

```emo run id=box-closure-counter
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

The same pattern covers one closure keeping a memo flag, a parser's
lookahead slot, or a generator block remembering its position between
calls. Reach for `Box` here instead of declaring a one-field `class`.

### 2. Several callbacks share one slot, without a named type

When two closures (an event producer and a reader, a setter and a
getter) share a single value and nothing else belongs to it, a `Box` is
lighter than a one-field wrapper class:

```emo run id=box-two-closures-one-slot
const latest = Box.new("")
const write = -> (s String) {
  latest.replace(s)
}
const read_back = -> () {
  return latest.read()
}

write("first")
write("second")
println(read_back())
```

```output
second
```

The same applies to a `Box` parameter passed into a callback API:
`def each_hit(acc Box, ...)` lets an anonymous caller's block accumulate
into a cell the caller owns, without coupling the callback's signature
to the caller's session type.

### 3. One module-level value shared by top-level functions

A file that wants a single per-process counter or slot shared by its
top-level functions can bind a `const` at module scope and call
`replace` on it inside `def`s:

```emo no-run id=box-module-level-slot
const started_at = Box.new(0 - 1)

def mark_start(ms Int64) Void {
  started_at.replace(ms)
}

def started() Bool {
  return started_at.read() >= 0
}
```

Keep it to **one** cell. The moment "one module-level value" turns into
three fields that must update together (a status, a timestamp, and a
count), two separate `Box` cells can be left half-updated by an early
return; group them in a `class` and update plain fields on one object.

### 4. Rebinding a whole value versus mutating in place

Whether an `Array` needs a `Box` depends on *how* you change it:

- `xs[i] = v` writes into an existing slot. Every holder of the array
  sees that write — **no `Box` is needed just for slot assignment**.
- `xs.append(v)` leaves `xs` untouched and answers a **new** array.
  Code that repeatedly rebinds a shared name to the result of
  `.append` needs somewhere to store the new array reference: a `Box`
  (`box.replace(box.read().append(x))`) for a single shared buffer in
  closures, or a plain `Array` field on a `class` (`self.items =
  self.items.append(x)`) when the buffer belongs to an object.

Do not put `Box.new(classInstance)` around a `class` value to share it.
A `class` value is already a reference; the extra `Box` only adds a
`.read()` call every time you want to reach the object.

## When class earns its keep

### 1. Several fields change together

The classic pre-`class` workaround was a `struct` whose fields were all
`Box` cells named `pos_v`, `len_v`, `dirty_v` and updated with
`.replace(...)`. It worked, but it read like an assembly listing and
hid the fact that the *whole object* is one shared state machine.

`class` removes all of that: fields are born in `init` and stay writable
both inside methods and through an external receiver. The only naming
rules to keep are: `init` is the only place a field name is *created*,
and `self.x = ...` is spelled explicitly inside methods.

```emo run id=class-cursor-fields
class Cursor {
  def init(text String) {
    self.text = text
    self.pos = 0
    self.lines = 1
  }

  def advance() Int64 {
    const ch = self.text.substring(self.pos, 1)
    self.pos = self.pos + 1
    if ch == "\n" {
      self.lines = self.lines + 1
    }
    return self.pos
  }

  def at_end?() Bool {
    return self.pos >= self.text.length()
  }
}

const c = Cursor.new("a\nb")
c.advance()
c.advance()
println(c.pos)
println(c.lines)
println(c.at_end?())
```

```output
2
2
false
```

The same shape fits objects with a lifecycle: a database batch or file
handle whose `close()` sets `self.closed = true` and refuses further
work, a daemon holding `states`, `last_reload`, and `stop_requested`, or
a UI session owning its sinks and hit tables. Because every holder sees
the same object, a handle returned by a `find` or `list` method updates
the one instance on the next method call.

A `class` has no inheritance and no `implements` clause: it satisfies an
interface by method shape, and `const handle` on a `class` binding still
lets you call methods and write fields on the object.

### 2. Objects that link to other objects

Trees, linked lists, and graphs need links that can be absent or point
elsewhere. Before optional class references existed, people wrote
`Box[Array[Node]]` ("three layers for one nullable pointer") and indexed
`[0]`. On a `class` field, write the link directly as `T?` and initialize
it with `P.none`:

- `T?` means "`T` or `P.none`" for a **concrete class type** (`Node?`,
  `Array[Node?]`, field, parameter, or return type). `T?` does not apply
  to `struct`, `Box`, `Int64`, or a type parameter `T` — scalar
  "optional" values still use `R` results or an explicit sentinel, as
  usual.
- `P` is a built-in enum with one member, `P.none`; a bare `none` is
  just an ordinary identifier. `P.none` needs an expected optional type
  from its context (`self.left Node? = P.none`, a parameter, a return,
  or an assignment to an already-typed field).
- Test absence with `child == P.none` and narrow presence with
  `if child.is(Node) { ... }` on a local binding. `case` patterns do
  not match optional types yet.

```emo run id=class-optional-links
class Node {
  def init(key Int64) {
    self.key = key
    self.left Node? = P.none
    self.right Node? = P.none
  }
}

const root = Node.new(10)
root.left = Node.new(5)
root.right = Node.new(15)

if root.left == P.none {
  println("missing")
} else {
  const l = root.left
  if l.is(Node) {
    println(l.key)
  }
}
println(root.right.is(Node))
```

```output
5
true
```

Two things to know about linking objects:

- **Identity is equality.** `child == root.left` asks whether two
  expressions refer to the same node; use an explicit `eq?` method if
  you define one when you want value comparison instead.
- **Cycles are not reclaimed.** `class` instances are reference-counted.
  A `next` link is fine, and a tree where only parent points down is
  fine, but a `parent` link pointing back up from a child creates a
  cycle that lives for the rest of the process. The same applies to a
  `Box` and a `class` that reference each other.

### 3. Calling a `Block` held in a field

A `Block` value stored in a field cannot be called by writing
`self.step(...)` — that syntax means "call the method named `step`" and
fails the check. Call it through the field's `.call(...)` method, or bind
the field to a local `const` first (`const f = self.step`) and call `f(...)`; both check the
arguments the same way as any `Block` call:

```emo run id=class-block-field-local-alias
class Runner {
  def init(step Block) {
    self.step = step
  }

  def run(n Int64) Int64 {
    var acc = 0
    for var i = 0; i < n; i = i + 1 {
      acc = self.step.call(acc + i)
    }
    return acc
  }
}

def add_one(x Int64) Int64 {
  return x + 1
}

const r = Runner.new(add_one)
println(r.run(3))
```

```output
6
```

Written without `.call` as `self.step(1)`, the compiler still refuses it
as a missing method on `Runner`:

```emo no-run id=no-run-call-block-field-directly
class Runner {
  def init(step Block) {
    self.step = step
  }

  def run() Int64 {
    return self.step(1)
  }
}
```

```text
error[E4001]: NoMethodError: `Runner` has no method `step`
```

## When struct stays struct

### Pure values should stay values

Records, AST nodes, commands, messages, configuration, and the model in
an Elm-style loop are data you construct once and pass around. Keep
them `struct`: assignment and parameter passing copy the value, `==`
compares fields, and no caller can reach in and mutate your copy behind
your back. Writing to a field after `init` is a compile error even on a
`const` binding's target:

```emo no-run id=no-run-struct-field-after-init
struct Point {
  def init(x Int64) {
    self.x = x
  }
}

const p = Point.new(1)
p.x = 2
```

```text
error[E2016]: struct fields are assigned only inside `init`
```

For immutable updates without a `Box`, build the next value (an `init`
with the changed field, or an explicit helper returning a new `struct`)
rather than hiding mutation inside shared cells. This is also why MVU
`Model` types belong in `struct` even when the program changes model on
every tick: each `update` returns the next value.

### Mutating a container's contents needs no Box

`Map.set`, `Bytes.set`, `ArrayBuilder.push`, `List` operations, and
`Array` slot writes all mutate their receiver in place. A field holding
one of them can call those methods directly — even inside a `struct`
method — because no field is being *reassigned*. Reaching for `Box`
around a `Map` or `Bytes` just to call `set` adds a `.read()` on every
line for nothing.

```emo run id=struct-in-place-containers
struct Tally {
  def init() {
    self.counts = Map.new(("a", 1))
    self.buf = Bytes.new(4)
    self.slots = [10, 20]
  }

  def step() Void {
    self.counts.set("b", 2)
    self.buf.set(0, 65)
    self.slots[0] = self.slots[0] + 5
  }
}

const t = Tally.new()
t.step()
println(t.counts.get("b"))
println(t.buf.get(0))
println(t.slots[0])
```

```output
2
65
15
```

### Be careful with Box inside a struct

A `struct` field that holds a `Box` is legal, and copies of the struct
share that one cell while `==` still compares the boxes by content.
That gives you a value type that *looks* copied yet mutates another
copy's cell from a distance. It is occasionally useful for a tiny shared
memo cell behind a value-shaped handle, but for general object state it
is the source of surprising aliasing bugs. If sharing mutations between
holders is the point, declare `class` so sharing is visible in the
type's name and `==` reports identity. If independent values are the
point, keep `struct` free of `Box` fields.

On bare-metal `riscv64` targets there is one more reason to keep hot
data in `struct`: value structs with simple fields and pixel loops in
fully typed top-level `def`s avoid heap traffic that method-heavy
mutable objects can introduce. Put raw loops in typed top-level defs
and keep the surrounding handle `struct` small and immutable.

## Boundaries that apply to both Box and class

### Across processes: snapshots, never shared mutation

Sending a `Box` or a `class` instance in a `<-` message sends a
**snapshot copy**. A `replace` on the sender after the send is not seen
by the receiver, and a `replace` on the receiver never writes back to
the sender. `class` snapshots deep-copy with a memo table so aliases
and cycles *inside the message graph* are preserved, but sender and
receiver never share objects. For a cross-process cache or counter,
pass messages or store state in the process that owns it.

### Across the C ABI: neither crosses `foreign def`

`foreign def` marshals scalars, `Bytes`, `String`, single-method
interfaces, and struct shapes. A `Box` parameter is refused at check
time with `E4200`, and a `class` reference cannot cross the C ABI as a
parameter or return type either.

```emo no-run id=no-run-foreign-box-param
foreign def box_abs(b Box) Int64 = "abs"
```

```text
error[E4200]: foreign parameter `b` must be Float64, String, Bool, Int64, Bytes, a single-method interface, or a struct shape (a tuple of marshaling types, or a carrier struct) on this target
```

When wrapping a C resource (a database handle, a batch, a window), keep
the C pointer or id in an `Int64` field on a `class` owner object and
pass `self.handle` to `foreign def`s. The `class` gives you safe sharing
and a `closed` flag in Emo while only plain scalars cross into C.

### Reclamation and loops

`Box` and `class` are reference-counted. Replacing a `Box`'s payload
releases the old payload when nothing else holds it, so a tight loop of
`box.replace(...)` runs in constant memory. Likewise, a `class` whose
fields reference other acyclic objects releases them when the last
reference goes away; only cycles keep each other alive.

## A five-question checklist

1. **Does the value live entirely inside one function or block?** Use
   `var` (or `const` when it never changes). No `Box` needed.
2. **Is it data constructed once and read afterwards?** Use `struct` —
   and let its `Map`/`Bytes`/`ArrayBuilder` fields mutate through their
   own methods if in-place edits are wanted.
3. **Is it one slot that closures or callbacks must rebind through a
   `const` name?** Use `Box[T]`. This is `Box`'s home ground.
4. **Are there several fields to update together, a `close()`-style
   lifecycle, identity-based sharing, or `T?` object links?** Use
   `class` with plain writable fields and `T?` / `P.none` links.
5. **Can the cell be touched from a context running simultaneously
   with yours (such as an interrupt)?** Use `Atomic` instead of `Box`.

## See also

- [`docs/lang/box.md`](lang/box.md) — the `Box` reference: surface,
  diagnostics, rendering, and message-passing examples.
- [`docs/intro/syntax.md`](intro/syntax.md) — the `struct`, `Classes`,
  and `Mutability` sections.
- [`docs/var-escape.md`](var-escape.md) — why `var` captures are refused
  and how `Box` and `class` avoid the problem.
- [`docs/atomics.md`](atomics.md) — `Atomic`, for cells reached from
  contexts that can run simultaneously.
