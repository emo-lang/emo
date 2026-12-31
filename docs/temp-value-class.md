# Value types and mutable classes

Written 2026-12-29; settled 2026-12-30. A working record of the design
direction that split Emo's user-defined types into immutable value types
(`struct`) and mutable reference objects (`class`). No Chinese translation;
like [`temp-check-bugs.md`](temp-check-bugs.md), it is a working document.

## The problem

Emo's old `class` was an immutable value type: fields come into existence
through `self.x = ...` inside `init` and freeze afterwards, instances carry no
identity, assignment copies, and `==` is structural. To most programmers
coming from Java, Ruby, or Python, `class` instead means a mutable,
identity-bearing reference object: assignment shares the object, fields can
be assigned after construction, and `==` is identity by default. Calling
Emo's value type `class` breaks the principle of least surprise.

The tree data-structure probes show the cost of the missing mutable-object
side: mutable links are `Box` cells per field, a nullable link is a
`Box[Array[Node]]` ("three layers for one nullable pointer"), instances have
no identity, and cycles leak under the `c` target's reference counting. This
is recorded in [`data-structure-probes.md`](data-structure-probes.md).

Adding `var` fields to the old `class` was considered and rejected: the
resulting syntax read as Java (field lists in the class body, defaults of
`null`, mutable slots on a value record).

## Settled split

**`struct` is Emo's immutable value type**, reusing the old class mechanism
unchanged:

- fields are created through `self.x = ...` inside `init` and freeze
  afterwards;
- immutable value semantics: no identity, assignment copies, structural `==`;
- methods, `init`, type parameters, structural interface satisfaction, and
  `is` type tests stay as they are.

**`class` is Emo's mutable reference object** — the mainstream meaning:

- **Identity and sharing.** A class instance has identity. Assignment and
  argument passing share the object; `a == b` compares identity for class
  values. A class and a struct with equal fields are still distinct types.
- **Fields.** Fields are born in `init` through `self.x = ...`, exactly as in
  a struct: there is no class-body field list and no implicit default `null`.
  After construction every existing field is writable, both inside methods
  and through an external receiver (`node.left = next`). No new field name
  can be introduced outside `init`. There are no visibility keywords and no
  per-field `const`; `const node` freezes the binding, not the object. A
  field's type is inferred from its first assignment, or declared explicitly
  there (`self.left Node? = P.none`) when the initializer needs context.
- **No inheritance.** Classes use composition, interfaces, and structural
  method shapes exactly like structs.
- **Optional references.** `T?` means "a `T` or `P.none`", where `T` is a
  concrete class type (`Node?`, `Array[Node?]`, parameters and returns). `P`
  is the built-in presence enum with the single member `P.none`; a bare
  `none` remains an ordinary identifier. A class value conforms to its
  optional type without wrapping, and `P.none` conforms to any optional class
  type but needs type context (`const x Node? = P.none`,
  `self.left Node? = P.none`, a typed parameter, return, or element type).
  Test absence with `child == P.none`; narrow presence with
  `if child.is(Node) { ... }`. `case` patterns do not yet match optional
  types.
- **Cycles and reclamation.** Classes are reference-counted identities in the
  existing object model. Cycles do not reclaim automatically; there is no
  tracing GC and no Rust-style ownership. The `gc` package does not take over
  class allocation. Programs that create cycles accept that they live for the
  process lifetime.
- **Cross-process send.** A message carries a snapshot deep copy with a memo
  table preserving aliases and cycles within the message graph; sender and
  receiver never share class objects.
- **Rendering.** `println(node)` uses the structure dump `Node(value: 1,
  next: ...)` without an address or `#` prefix (structs keep `#Point(...)`).
  On the current path a repeated class prints `<cycle>`, deterministic and
  byte-identical across targets. A user `to_string` method answers only an
  explicit call.
- **Interfaces and generics.** A class satisfies an interface by its method
  shape; `is(Interface)` and `is(Node)` narrow as for structs. Type parameters
  work the same way as on structs.
- **C FFI.** `foreign def` still accepts only struct shapes and marshaling
  scalars. A class reference cannot cross the C ABI as a parameter or return
  (refused at check time); cross FFI with explicit handles, ids, or `Bytes`.

## Sketch

```emo
struct Point {
  def init(x Int64, y Int64) {
    self.x = x
    self.y = y
  }
}

class Node {
  def init(key Int64) {
    self.key = key
    self.left Node? = P.none
    self.right Node? = P.none
  }

  def insert(k Int64) {
    self.left = Node.new(k)
  }
}

const a = Node.new(1)
const b = Node.new(1)
println(a == b)              // false: identity
println(a == a)              // true
const alias = a
println(alias.key == 1)      // true: the same object
if a.left == P.none {
  println("no left child")
}
```

## Alternatives considered and rejected

- **`var` fields on the old class.** Value-record semantics with mutable
  field slots; Java's object model on a value class, and rejected as un-Emo.
- **`struct` + raw pointers.** The mutable-object side is `class` itself;
  raw typed pointers would reintroduce validity/provenance questions and
  cannot exist on hosted targets.
- **Keyword candidates.** `emo` (brand name), `val` (Kotlin/Scala flavour;
  conflicts with `const`), `value` (too ordinary), `immutable`, `frozen`,
  `atom` (collides with `Atomic`), `record`, `data`/`shape`/`plain`,
  `final`/`static`/`sealed`/`readonly` (wrong established meanings).
  `struct` wins: it directly names a value type and pairs naturally with
  `class`.
- **Nullable spellings.** `none` alone (collides with ordinary identifiers),
  `O.absent` (looks like `0`), `T.none` (`T` is the generic type-parameter
  name), `Opt`/`N` (Rust associations or opaque meaning), `None` (breaks the
  lowercase-value convention), `P.true`/`P.false` (`true`/`false` are keyword
  tokens and mislead as Bool). `P` (Presence) with `P.none` matches the
  single-letter `R` result enum and keeps `none` lowercase.
