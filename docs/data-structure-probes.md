# Data structures and the class mechanism — a capability assessment

Written 2026-12-05. An assessment of what the language as it stands can
express for a data-structure standard library. It is not decided design.
Every claim marked *probed* was run with the `emo` binary built from the
develop tree of `8cedb768` (`emo --version` answers v0.26.1127) on the
`c` target, the native build; the one probe carried to another target
says so beside its numbers. A claim marked *documented* rests on the page
or the source named beside it and was not re-run.

Chinese translation:
[`zh-CN/data-structure-probes.md`](zh-CN/data-structure-probes.md).

## The question

Emo has one notation for user-defined types — `class` — beside
`interface` and `enum`. Is that enough for the standard library to offer
the usual structures: stacks and queues, heaps, trees, sets, maps,
graphs?

The probes answer: each structure probed could be written and ran, but
none could be written once for every element type. `class` is sufficient
as a record mechanism; the limits sit in the mechanisms around it. One
of them decides the shape of the whole library. There is no generic
definition and no name for "a value of any type", so a container has to
choose between one copy per element type and elements the checker never
examines.

## How the probes were run

Each probe is a one-module package — a `package.emo` declaring
`targets = ["c"]` and a `main.emo` — checked with `emo check main.emo`,
built with `emo build -t c -o bin/main main.emo`, and run as `bin/main`. One
probe is one package because `check` and `build` load every `.emo` file
in the directory that holds the manifest.

Diagnostics are quoted by their message line; the location, and the
errors that cascade from the first, are left out. Timings are
`time.mono()` readings on one arm64 Mac, to be read as orders of
magnitude, and each range spans every run made. Code excerpts are the
probes' own, with the members a finding does not depend on left out.

Not probed: the `typescript`, `wasm`, `beam`, and `riscv64`
targets, and the interpreter. The `ocaml` target (since removed) appears
once, in the cycle probe. The probe index at the end lists every probe with its
result.

## What works

### Recursive types

*Probed.* A class and an interface may name themselves and one another.
A persistent list — the sum type "empty, or a head and a tail" — is an
interface behind two immutable value classes:

```emo
interface IntList {
  def length() Int64
  def sum() Int64
  def head() Int64
  def tail() IntList
  def is_empty?() Bool
}

class Cons {
  def init(head Int64, tail IntList) {
    self.head_v = head
    self.tail_v = tail
  }

  def length() Int64 {
    return 1 + self.tail_v.length()
  }

  def sum() Int64 {
    return self.head_v + self.tail_v.sum()
  }

  // head, tail, and is_empty? answer one line each.
}

class Nil {
  def init() {}

  // every member answers a constant; tail answers this Nil itself.
}
```

A list holding the values 0 to 9 answers 10 and 45. `Cons.new(99, xs)`
answers 11 while `xs` still answers 10: a new cell goes in front of the
old list and leaves the old one as it was.

### State, identity, and a cycle through `Box`

*Probed.* A class instance is an immutable value, but a `Box` it holds is
one cell that every copy of the instance shares. That cell is how a node
keeps an identity and how two nodes reach each other. A binary search
tree whose every field is a cell:

```emo
class BstNode {
  def init(key Int64) {
    self.key_c = Box.new(key)
    self.left_c = Box.new([])
    self.right_c = Box.new([])
    self.parent_c = Box.new([])
  }

  def left() BstNode {
    const l = self.left_c.read()
    return l[0]
  }

  def attach_left(k Int64) {
    const fresh = BstNode.new(k)
    fresh.set_parent(self)
    self.left_c.replace([fresh])
  }

  def set_key(k Int64) {
    self.key_c.replace(k)
  }

  // key answers key_c's value; parent reads parent_c the way left reads
  // left_c, and set_parent writes it; insert and inorder descend
  // through l[0] and r[0] once a child cell's array has an element.
}
```

With 30, 70, 20, 40, 60, and 80 inserted under a root of 50, the in-order
walk answers:

```
[20, 30, 40, 50, 60, 70, 80]
```

The rest of the probe, each line with what it printed:

```emo
const n30 = root.left()
println(n30.key())                            // 30
println(n30.parent().key())                   // 50
n30.set_key(31)
println(root.left().key())                    // 31
println(root.left().left().parent().key())    // 31
const a = BstNode.new(7)
const b = BstNode.new(7)
println(a == b)                               // true
```

- `30` and `50`: the child reached from the root, and its parent reached
  back through the back edge.
- The first `31`: `set_key` wrote through one binding, and the root's own
  path read the new value — the cell is shared.
- The second `31`: a cycle walked. The child's parent is the node whose
  key was just changed.
- `true`: `==` compares structure, so two separately built nodes are
  equal (gap 2, below).

### Variants

*Probed.* A value that is one of a known set, each case carrying its own
data, takes one of two shapes.

The first is an interface with one class per case. A tree of `Leaf` and
`Branch` behind `interface Tree` builds, answers its depth (3, for a
root holding one leaf and an inner branch of two), and narrows: inside
`if t.is(Branch)` the interface-typed `t` answers `left()`, and the
binding of a `case` arm narrows the same way through `is()` inside the
arm. A narrowing the checker can prove impossible is refused. `is(Leaf)` on
a binding the checker already knows to be a `Branch` is:

```
error[E4011]: `main.Branch` can never narrow to main.Leaf
```

The second is the tagged tuple the [syntax page](intro/syntax.md)
describes for an enum member with data: a tag rides in a tuple with a
payload of one uniform shape, here an `Array` of the same tagged shape.

```emo
enum Shape { leaf, branch }

const leaf1 = (Shape.leaf, [1])
const leaf2 = (Shape.leaf, [2])
const leaf3 = (Shape.leaf, [3])
const inner = (Shape.branch, [leaf2, leaf3])
const whole = (Shape.branch, [leaf1, inner])

def sum_tagged(node (Shape, Array)) Int64 {
  case node {
    (Shape.leaf, payload) then {
      return payload[0]
    }
    (Shape.branch, payload) then {
      const b = ArrayBuilder.new()
      for var i = 0; i < payload.length(); i = i + 1 {
        b.push(sum_tagged(payload[i]))
      }
      return fold_sum(b.to_array(), 0, 0)
    }
  }
}

def fold_sum(xs Array, i Int64, acc Int64) Int64 {
  if i == xs.length() {
    return acc
  }
  return fold_sum(xs, i + 1, acc + xs[i])
}
```

`sum_tagged(whole)` answers 6.

### Comparators and callbacks

*Probed.* `Block` names a function value. A comparator goes into a
hand-written merge sort (`def merge_sort(items Array, less Block) Array`)
as the trailing block or as an ordinary positional argument, and it
orders class instances as readily as numbers:

```emo
const asc = merge_sort([5, 3, 9, 1, 7], -> (a Int64, b Int64) { return a < b })
const desc = merge_sort([5, 3, 9, 1, 7]) -> (a Int64, b Int64) {
  return a > b
}
const by_prio = merge_sort(ts, -> (x Task, y Task) { return x.prio() < y.prio() })
```

`ts` is four `Task` instances, of priorities 2, 1, 3, and 0. The three
answer `[1, 3, 5, 7, 9]`, `[9, 7, 5, 3, 1]`, and the names `d`, `a`, `b`,
`c`. Inside `merge_sort` the comparison is the call `less(right[j], left[i])`.

A class may keep a block in a field — `def init(less Block)` with
`self.less_fn = less` — and call it through a local binding,
`const f = self.less_fn` then `f(a, b)`. A picker built that way answered
9 from 3 and 9 under a greater-than comparator.

*Documented.* `Array.sort()` takes no comparator and sorts the comparable
scalars only ([syntax.md](intro/syntax.md), Mutability), so ordering
anything else is a hand-written sort.

### Array-backed structures

*Probed.* A fixed-length `Array`'s slots are written in place. That
carries a union-find — a parent array and a rank array — and a binary
heap once a growable vector exists. The vector is hand-written, capacity
doubling into a `Box`:

```emo
class Vec {
  def init() {
    self.len_c = Box.new(0)
    self.buf_c = Box.new(zeros(4))
  }

  def get(i Int64) Int64 {
    return self.buf_c.read()[i]
  }

  def set(i Int64, v Int64) {
    const buf = self.buf_c.read()
    buf[i] = v
  }

  def push(v Int64) {
    const n = self.len_c.read()
    const buf = self.buf_c.read()
    if n == buf.length() {
      const big = zeros(buf.length() * 2)
      for var i = 0; i < n; i = i + 1 {
        big[i] = buf[i]
      }
      self.buf_c.replace(big)
    }
    const cur = self.buf_c.read()
    cur[n] = v
    self.len_c.replace(n + 1)
  }

  def pop() Int64 {
    const n = self.len_c.read()
    const v = self.buf_c.read()[n - 1]
    self.len_c.replace(n - 1)
    return v
  }
}
```

`zeros(n)` fills an `ArrayBuilder[Int64]` with `n` zeros and answers
`to_array()`.

On top of `Vec` a min-heap pushed 5, 1, 9, 3, 7, 2 and drained
`[1, 2, 3, 5, 7, 9]`. A union-find over six elements answered `true`,
`false`, then `true` for "0 with 2", "0 with 4", and — after joining 4 to
0 — "4 with 3". The same heap over a `Map` as its index-addressed store,
the length in a `Box` and no capacity to keep, drained the same. Every
one of these is written for `Int64`; gap 1 is why.

## What the language refuses

### 1. No generic definition, and no name for "any type"

*Probed.* A class cannot take a type parameter. The parser has no such
syntax — on

```emo
class Stack[T] {
```

it answers:

```
error[E2001]: expected `{`, found `[`
```

In a type annotation, `Unknown` and `Any` are both unknown types:

```emo
def pass_unknown(v Unknown) Unknown {
  return v
}

def pass_any(v Any) Any {
  return v
}
```

```
error[E4005]: unknown type `Unknown`
error[E4005]: unknown type `Any`
```

Two of each, one per annotation.

The one name that resolves to the checker's open type is `Block`
(`decl_to_type` in `src/emo_check/emo_check.ml`:
`Ast.Named_type "Block" -> Unknown`), and a `Block`-typed parameter takes
any value:

```emo
def pass_block(v Block) Block {
  return v
}

println(pass_block(7))
println(pass_block("seven"))
```

```
7
seven
```

So an element-agnostic container is writable. A stack over a `List`,
with `def push(v Block) List` and `def pop() Block`, took `1`, `"two"`,
and `true` and gave them back. The price is the element type: a value
read from the container has none, and a wrong use of it is caught at run
time only. With `"two"` on the top of that stack:

```emo
const n = s.pop()
println(n.length())
println(n + 1)
println(n.substring(0, 1))
```

`emo check` exits 0. The program prints `3` and stops:

```
runtime error: operator `+` expects two numbers or two strings, got String and Int64
```

*Documented, not probed.* A macro does not close this. The `Syntax` API
builds a def — `Syntax.new_def`, with `Syntax.new_param` and
`Syntax.named_type` for its signature — and appends methods to a class
with `Syntax.with_methods`. It has no constructor for a class
([macro-guide.md](macro-guide.md)).

### 2. No nullable reference, and no identity but an explicit one

*Probed.* `BstNode.new(7) == BstNode.new(7)` answers `true`: `==` on
instances is structural, so equality cannot say whether two bindings
reach the same node. And a missing child has no direct spelling. The
tree above says "no left child" with a cell holding an empty
`Array[BstNode]` — a `Box`, an `Array`, and the element: three layers for
one nullable pointer.

*Documented.* The `dom` package uses the same shape. An element's parent
is `parent_e Array[Node]` held in a `Box`, and `parent()` answers
`(R.error, reason)` when the array is empty; a node's `nid` is "the
identity two nodes compare by" (`stdlib/registry/dom/0.1.0/dom.emo`).
And the type resolver has no name for an absent value: `decl_to_type`
resolves none.

### 3. No growable sequence with random access

*Probed.* The two growable sequences each stop one operation short.
`ArrayBuilder` grows and reads by index, but does not write:

```emo
const b ArrayBuilder[Int64] = ArrayBuilder.new()
b.push(3)
b.set(0, 9)
b[0] = 9
```

```
error[E4001]: NoMethodError: `ArrayBuilder[Int64]` has no method `set`
error[E4004]: `a[i] = v` assigns into an Array, got ArrayBuilder[Int64]
```

`List` grows at both ends and pops, but does not read by index:

```emo
const q = List.new([1, 2, 3])
println(q.get(1))
```

```
error[E4001]: NoMethodError: `List[Int64]` has no method `get`
```

A dynamic array, a heap over a growing domain, an in-place sort — each
needs a sequence that grows *and* addresses its elements, and none
exists. `Vec` above stands in for one; what it costs is measured below.

### 4. Map keys are the six scalars

*Probed.* An instance is refused as a key. At compile time, when the
key's type is provable:

```emo
const m = {Point.new(1, 2): "a"}
```

```
error[E4020]: map keys must be String, Int64, Byte, Bool, Char, or Float64; got main.Point
```

At run time, when the map is gradual — `Map.new()`, then `set`. There
`emo check` exits 0, and the program stops with:

```
runtime error: a map key must be a String, Int64, Byte, Bool, Char, or Float64
```

The documented rule is the same six types for every map
([syntax.md](intro/syntax.md), Maps); the instance is the case probed. A
hash map or a set keyed by anything else has no direct spelling.

### 5. `case` does not take a class apart

*Probed.* Patterns match enum members, literals, tuples, and `_`. A
class shape is not among them:

```emo
case t {
  Branch(l, r) then {
    println(l + r)
  }
}
```

```
error[E2007]: enum members are matched by qualified name
```

The label under the pattern reads "write `Color.red`, not a bare type
name". An instance is taken apart through its methods, after an `is()`
narrowing.

## The `c` target at run time

### Cycles are not reclaimed — as the runtime's model says

*Probed, on `c` and `ocaml`.* Each iteration of the probe builds two
nodes, links `a` to `b`, and — in the cyclic form — links `b` back to
`a`. Nothing is kept past the iteration:

```emo
def churn(n Int64, cyclic Bool) Int64 {
  var last = 0
  for var i = 0; i < n; i = i + 1 {
    const a = Node.new(i)
    const b = Node.new(i)
    a.set_peer(b)
    if cyclic {
      b.set_peer(a)
    }
    last = a.key()
  }
  return last
}
```

`Node.set_peer` writes `[p]` into a `Box` created in `init` — the
nullable-link shape of gap 2. Peak resident memory, from
`/usr/bin/time -l`:

| Discarded pairs | `c`, one-way | `c`, cyclic | `ocaml`, one-way | `ocaml`, cyclic |
| --- | --- | --- | --- | --- |
| 200 000 | 10.3 MB | 68.1 MB | — | — |
| 2 000 000 | 10.3 MB | 588.7 MB | 6.5 MB | 6.6 MB |

On `c` the one-way form stays flat while the cyclic form grows by about
290 bytes per discarded pair. On `ocaml` both stay flat. One reading
moved: the `c` cyclic cell at two million pairs was 588.7 MB in five runs
of six and 436.0 MB in the sixth, and the probe did not look into the
difference.

This is the recorded model, not a defect. The `c` runtime carries "the
reference-counting discipline over the identity-bearing objects"
([c-backend.md](c-backend.md), The runtime), and
[gc-heap.md](gc-heap.md) states the consequence outright: "reference
counting never reclaims them". The `gc` package exists for that demand —
a mark-sweep heap written in Emo whose collector walks cycles — and only
the interpreter run, `c`, and `riscv64` admit its doors; every other
target refuses them at check time (E4032). The probe adds the
measurement, and one difference between targets: of the two probed, `c`
keeps the cycles and `ocaml` does not.

So a structure whose whole point is a back edge — a doubly linked list, a
tree with parent links, a graph — has three ways forward on `c`: let its
discarded parts stay, at the cost measured above; live in the `gc` heap,
which walks cycles but has three seats; or be laid out as parallel arrays
addressed by index, where no reference closes a loop. The probe linked
one shape only. By the same model a parsed `dom` document is a cycle too
— its parent cells point back at the element that holds the child — and
that case was not measured.

### The recursion ceiling

*Probed, on `c`.* A list of `n` cells built by a loop, then summed by the
non-tail recursion of the first excerpt — `self.head_v +
self.tail_v.sum()`, one frame per cell. `n` = 350 000 runs to the end;
`n` = 400 000 exits with status 139 (`SIGSEGV`) and prints nothing, on
standard output or standard error.

The probe did not inspect the crash. The boundary tracks the recursion
depth, which points at the native stack; the ceiling would sit elsewhere
on another machine or target. What does not change is the silence. A
traversal whose depth the library cannot bound — the height of a user's
tree, the length of a user's list — has to be iterative, and the failure
of a recursive one leaves the user no diagnosis to read.

### The cost of nodes, and of the hand-written vector

*Probed, on `c`.* A 300 000-cell list built by a loop and summed by
recursion, against an `Array` built with `ArrayBuilder` and summed by a
loop. Seven runs:

| | Cells | `Array` |
| --- | --- | --- |
| build | 20–23 ms | 7–10 ms |
| traverse | 25–29 ms | 1 ms |

The hand-written `Vec` against the builtins, one million elements. Eight
runs:

| | `Vec` | Builtin |
| --- | --- | --- |
| append | 218–238 ms | `ArrayBuilder.push`: 23–27 ms |
| read by index | 41–45 ms | `a[i]`: 3–4 ms |

A binary heap of 300 000 pseudo-random pushes followed by 300 000 pops:
3.3–3.5 s over `Vec`, 5.3–5.6 s over the `Map`-backed store.

These numbers are not an argument against writing structures in Emo —
three seconds for 300 000 heap operations serves many uses. But on this
path the builtin sequence is worth about ten of the hand-written one,
and that is what gap 3 costs. The probes did not profile where the time
goes.

## Found, not fixed

One finding of these probes is not explained by a recorded decision:

| Finding | Evidence |
| --- | --- |
| The `c` target's stack overflow is silent | exit 139 with empty output at about 350 000 non-tail frames |

No row of `CHECK.md` or `CHECK.done.md` names it — both were searched
for "stack overflow", "recursion depth", "recursion ceiling",
"recursion limit", and "deep recursion". The cycle behaviour is not on
this list: it is the recorded model above. Neither is the gradual map's
run-time key error, which follows the checker's rule that a diagnostic
is reported only where it is provable
([type-system.md](intro/type-system.md)).

## What this suggests for the standard library

An assessment, not a decision.

- **Structures over a fixed-length `Array` fit the language as it is.**
  A union-find and a binary heap are probed. A Fenwick tree or a segment
  tree would rest on the same two things — an array sized at
  construction, and in-place slot writes. A set of the six scalar keys
  is a `Map` with a placeholder value (not probed).
- **A structure that wants a node with a back edge needs a layout
  decision first.** An ordered map or set, a skip list, a doubly linked
  list, an LRU cache, a graph: each meets gap 2, and on `c` the cycle
  model. The layout that avoids both is the index-addressed arena —
  nodes as rows of parallel arrays, a link an `Int64`, a missing link a
  sentinel — which in turn leans on the sequence gap 3 finds missing.
- **A structure keyed by anything but the scalars has no direct
  spelling** (gap 4). A string encoding of the key, or an id-to-row
  table, stands in.
- **A container whose element type the checker checks, for every element
  type alike, cannot be written** (gap 1). The choice today is one copy
  per element type, or `Block`-typed elements with the checking given up.

## Decisions this leaves open

1. **Which comes first: structures written inside the limits, or a
   mechanism added to the language.** The limits allow a first batch of
   array-backed structures today. A generic container does not exist
   until gap 1 closes.
2. **Whether `ArrayBuilder` grows `set` and `pop`**, which would close
   gap 3 and give heaps, dynamic arrays, and in-place sorts a builtin
   sequence.
3. **Whether "a value of any type" gets a name of its own**, so that a
   container stops borrowing `Block` for it.
4. **Where the silent stack overflow is recorded**: a row in `CHECK.md`,
   a diagnostic at the limit, or both.

## Probe index

| Probe | Shows | Result |
| --- | --- | --- |
| `class Stack[T]` | a type parameter on a class | E2001 |
| `Unknown`, `Any` annotations | a declared open type | E4005 |
| `Block`-typed parameter | a parameter that takes any value | runs; a value read back is unchecked, and its misuse is a run-time error |
| Cons list | a recursive interface behind two value classes | runs; a new cell leaves the old list as it was |
| `Box`-cell search tree | identity and a cycle through `Box`; structural `==` | runs, in order; two nodes are `==` |
| `ArrayBuilder.set`, `b[0] = 9` | writing a builder's slot | E4001, E4004 |
| `List.get` | reading a list by index | E4001 |
| A class as a `Map` key | the key rule | E4020 when provable; a run-time error under a gradual map |
| Merge sort with a `Block` | comparators, a block in a field, sorting instances | runs |
| `Leaf`/`Branch`, tagged tuples | the two variant shapes; `is()` narrowing | runs; E4011 on an impossible narrowing |
| `Branch(l, r)` pattern | taking a class apart in `case` | E2007 |
| `Vec`, heap, union-find | array-backed structures | runs, correct |
| `Map`-backed heap | a `Map` as an index-addressed store | runs, correct |
| Recursion depth | the non-tail ceiling on `c` | 350 000 runs; 400 000 exits 139, silent |
| Node churn | cycle reclamation on `c` and `ocaml` | `c` grows with cycles, `ocaml` stays flat |
| Vector throughput | `Vec` against `ArrayBuilder` and `Array` | about 9× slower to append, 12× slower to read |
