# Value types and mutable classes — a direction record

Written 2026-12-29. A temporary working record of a design discussion, not
settled reference documentation: the settled direction is followed by the
questions still open. No Chinese translation; like
[`temp-check-bugs.md`](temp-check-bugs.md), it is a working document.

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

## Settled direction

**`struct` is Emo's immutable value type, and it reuses the old `class`
mechanism unchanged:**

- fields are created through `self.x = ...` inside `init` and freeze
  afterwards;
- immutable value semantics: no identity, assignment copies (copy-on-write
  under the hood), structural `==`;
- methods, `init`, type parameters, structural interface satisfaction, and
  `is` type tests all stay as they are.

Implementation-wise, the existing value-type declaration was renamed from
`class` to `struct` across the compiler, standard library, projects, examples,
tests, and documentation; the old declarations were migrated in one pass.

**`class` is reserved for Emo's future mutable reference object.** It takes
the mainstream meaning when implemented: instances have identity; assignment
and argument passing share the object; fields can be assigned after `init`.
Inheritance stays out (Emo has no inheritance), and structural interfaces
stay. Until that semantics is designed and implemented, a `class` declaration
is refused with a clear migration diagnostic; it does not silently mean
`struct`.

Sketch of the intended split:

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
  }

  def insert(k Int64) {
    self.left = Node.new(k)   // fields mutable after init
  }
}
```

`struct` is the common word for value types in the C-family languages and
Go/Rust, and it directly says what the declaration is; pairing it with
`class` keeps the value/reference split visible. `emo` was considered for
the value type but rejected: it says "Emo's", not "value".

## Function groups and the `emo.` runtime namespace stay

The old `emo Name { ... }` function groups are untouched: they do not
conflict with `struct`, and the directory-tree module system is unchanged.

`emo` followed by a dot keeps reaching the compiler's runtime doors:
`emo.file_read(path)`, `emo.os_open_write(...)`, `emo.net_connect(...)`, and
the rest. `emo Point { ... }` is no longer a declaration — value types are
`struct Point { ... }`.

## Alternatives considered and rejected

- **`var` fields on the old class.** Value-record semantics with mutable
  field slots; the syntax required class-body field declarations with
  defaults such as `var left Node? = null` — Java's object model on a value
  class, and rejected as un-Emo.
- **`struct` + raw pointers.** The mutable-object side is `class` itself;
  raw typed pointers would reintroduce validity/provenance questions and
  cannot exist on hosted targets.
- **Keyword candidates.** `emo` (brand name; not descriptive — rejected after
  reconsideration), `val` (Kotlin/Scala flavour; conflicts with `const`;
  already an identifier in `dom`/`http`/`wasm` sources), `value` (too
  ordinary; common identifier, 1705 occurrences in 214 files), `immutable`
  (too long to type), `frozen`/`vinyl`/`const` (short or culturally
  attractive but less precise), `atom` (collides with the existing `Atomic`
  cell type and with Clojure's mutable `atom`), `record` (conflicts with the
  `emo/record` package and Java/C# record reference identity),
  `data`/`datum`/`form`/`shape`/`plain`/`pure`/`solid` (ordinary, ambiguous,
  or already used by Emo concepts such as structural interface shape and FFI
  struct shape), `final`/`static`/`sealed`/`readonly` (wrong established
  meanings). `struct` wins: it directly names a value type, has no real
  identifier collisions in Emo sources, and pairs naturally with `class`.

## Open questions

1. **Mutable `class` fields and declarations.** Keep fields created in
   `init` as today (no Java field lists, no default `null`), with assignment
   allowed after `init`? Only existing fields writable, or can new names be
   introduced outside `init`? Are there per-field immutable/const fields?
   How are field types declared/inferred, especially for nullable initial
   values? Are fields writable from outside the class as well as in methods?
   `const` bindings should freeze the binding, not the object's fields.
2. **Equality.** Does `==` on a `class` compare identity (Java/Python/Ruby
   default, avoids cycles) or content (Emo's "structural everywhere")? The
   current docs say mutation is alias-visible while `==` stays structural for
   all mutable containers (`Box`, `List`, `Map`, `ArrayBuilder`, `Bytes`);
   identity equality for classes would be a new rule and needs a deliberate
   decision.
3. **Absence / nullable references.** Trees need "no child". Options include
   a strict optional type (`Node?` plus `null`/`none`, narrowed before use)
   or an `Empty` variant behind an interface; Java-style default `null`
   fields are not acceptable. Does `T?` apply only to reference types, or
   also value types and container elements (`Array[Node?]`)?
4. **Cycles and reclamation.** Mutable reference objects make cycles
   (parent pointers, mutual links) ordinary. The `c` target's reference
   counting does not reclaim cycles (documented), while Java/Python/Ruby
   rely on tracing GC; Rust's ownership/borrowing is excluded. Emo's
   no-GC positioning (latency, stable addresses, bare metal) and
   `industrial-software.md`'s note that immutable-value semantics make
   cycles rare both push against mutable reference graphs. Options: accept
   and document the leaks, add a cycle collector/tracing GC (conflicts with
   the no-GC positioning), or provide weak references/ownership (Swift ARC
   model). The separate `gc` package exists but is not transparent to
   class allocation.
5. **Cross-process send.** Messages copy on every target. Sending a mutable
   class object should be a snapshot copy; preserving sharing and cycles
   within the graph, or refusing cyclic graphs, has to be defined for every
   target.
6. **Rendering and debugging.** A class instance's `println` form cannot
   print an address (Emo's rendering is byte-identical across targets).
   Structural rendering needs a cycle guard and a deterministic repeated-node
   marker, or another explicit identity rendering.
7. **Target implementations.** The surviving compilation targets are `c`,
   `wasm`, and `riscv64`; the interpreter runs alongside them. Mutable
   class objects need identity and field-write lowering on each, plus
   equality, writing rules, rendering, sending, and specialization changes.
   Both object models (`struct` values and mutable `class` objects) must work
   on every target.
8. **C FFI.** The by-value "struct shape" carrier is now spelled with a
   `struct`; it belongs to the value type. Reference `class` objects cannot
   cross the C ABI by value; handle/callback rules need restating in
   [`c-backend.md`](c-backend.md).
9. **Generic type parameters.** `T` inside a struct cannot be ordered (`<`,
   arithmetic), so a generic BST still needs a concrete key type or a
   comparator `Block`; unchanged by this discussion but relevant to the
   tree authoring experience.
10. **Future migration.** All existing value-type declarations now use
    `struct`. When mutable `class` semantics land, new reference objects will
    use `class`; nothing in the current tree should be migrated back.
