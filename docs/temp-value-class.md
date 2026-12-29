# Value types and mutable classes — a direction record

Written 2026-12-29. A temporary working record of a design discussion, not
settled reference documentation: the settled direction is followed by the
questions still open. No Chinese translation; like
[`temp-check-bugs.md`](temp-check-bugs.md), it is a working document.

## The problem

Emo's `class` is an immutable value type: fields come into existence through
`self.x = ...` inside `init` and freeze afterwards, instances carry no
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

Adding `var` fields to the existing `class` was considered and rejected: the
resulting syntax read as Java (field lists in the class body, defaults of
`null`, mutable slots on a value record).

## Settled direction

**`emo` becomes the immutable value type.** It reuses the current `class`
mechanism unchanged — no semantic change at all:

- fields are created through `self.x = ...` inside `init` and freeze
  afterwards;
- immutable value semantics: no identity, assignment copies (copy-on-write
  under the hood), structural `==`;
- methods, `init`, type parameters, structural interface satisfaction, and
  `is` type tests all stay as they are.

Implementation-wise this is primarily a keyword rename along the existing
class path.

**`class` takes its mainstream meaning: a mutable reference object.**
Instances have identity; assignment and argument passing share the object;
fields can be assigned after `init`. Inheritance stays out (Emo has no
inheritance), and structural interfaces stay. The exact rules for mutable
classes — fields, equality, absence, memory — are still open (below).

Sketch of the intended split:

```emo
emo Point {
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

`emo` is also the language's name; the keyword names Emo's own value kind,
as `go` names the goroutine in Go. The word itself is not descriptive, so
the documentation must define it explicitly as Emo's immutable value type
with value semantics, not merely as "frozen fields".

## The `emo` function groups are retired

`emo Math { const tau = 6; def abs(x Int64) Int64 { ... } }` was a stateless
function group — a namespace of functions and constants. The directory-tree
module system already supplies namespaces (qualified paths, `const` aliases,
module-level defs and constants), and the feature is almost unused:

- 3 `emo Name { ... }` declarations in the whole real `.emo` source tree
  (excluding build output and scratch copies): `examples/function_group` and
  `examples/showcase`;
- zero in `stdlib/registry`.

The keyword is repurposed for the value type and the function-group feature
is removed (or its few examples migrated to module files or top-level
definitions). Cleanup reaches the AST/parser/checker/IR/evaluator/codegen/LSP,
docs (`intro/syntax.md` Function Groups, `main.md`, README, the tour, the
zh-CN mirrors, the embedded man pages), examples, and tests/goldens.

The declaration vocabulary becomes: `def` for functions, `emo` for immutable
value types, `class` for mutable reference objects, `interface` for
contracts, `enum` for closed sets; files and directories provide namespaces.

## The `emo.` runtime namespace stays

`emo` followed by a dot keeps reaching the compiler's runtime doors:
`emo.file_read(path)`, `emo.os_open_write(...)`, `emo.net_connect(...)`, and
the rest. The parser already separates the two roles by the dot:
`emo Point { ... }` (no dot) is a type declaration, `emo.file_read(...)` is
the runtime namespace. No lexical or parsing conflict is introduced.

Use of the namespace is rare in application code, but it is not zero: about
153 `emo.*` calls (excluding the editor registry copy), 121 in
`stdlib/registry` wrappers, 23 in examples, 8 in projects; 67 distinct door
names. The standard library's `file`, `os`, `net`, `time`, and `wasm`
packages wrap these doors, so the namespace is the implementation seam of
the standard library.

**Decision: leave `emo.` unchanged.** Both `emo Point` and `emo.` are
Emo-owned language surface and the dot already distinguishes them; moving
~67 doors and ~153 call sites buys only a cosmetic separation. Alternatives
considered and rejected:

- `global.xxx`: the doors are compiler/runtime intrinsics, not global
  variables or global scope (Emo's globals are module-level defs/consts;
  bare builtins such as `println` and `peek8` are not under `global.`
  either). `global` also collides with real domain vocabulary in the repo:
  the Wayland `wl_registry` global, WASM's `global.get`/`global.set`,
  EmoOS's global tables and global shortcuts, and a real
  `const global = wayland.Message.new(...)` binding in
  `examples/wayland_input/main.emo`.
- `door.xxx`: the most Emo-specific replacement (the docs already call them
  "the compiler's own doors"), `runtime.xxx` the clearest, `rt.xxx` too
  cryptic, `sys.xxx` too OS-flavoured (and redundant with door names such as
  `os_open_write`). None is taken while `emo.` works.

Deleting the namespace entirely is a larger runtime/stdlib layering project:
67 doors would otherwise become bare builtins (polluting the global name
space) or require a compiler-private intrinsic declaration mechanism for the
standard library.

## Alternatives considered and rejected

- **`var` fields on the old class.** Value-record semantics with mutable
  field slots; the syntax required class-body field declarations with
  defaults such as `var left Node? = null` — Java's object model on a value
  class, and rejected as un-Emo.
- **`struct` + pointers.** In Go, Rust, and Swift `struct` is the value
  type; Emo's class already occupies that role. Having both `struct` and
  `class` recreates Swift's "which one when" confusion (Go and Rust have
  only `struct`; Java, Ruby, and Python have only `class`). The systems
  argument is weak too: Emo's raw memory is `Int64` addresses with
  `peek`/`poke`, admitted only where the program owns the address space
  (`riscv64`), deliberately without provenance; raw typed pointers would
  reintroduce validity/provenance questions and still cannot exist on hosted
  targets. Managed pointers are heap references and bring GC, cycles,
  identity equality, and lifetimes (ownership/borrowing is a Rust mechanism
  Emo excludes). With `class` itself a reference object, trees do not need a
  pointer type; the systems pointer question stays separate.
- **Keyword candidates.** `struct` (dual-model confusion; conflation with
  the C FFI's "struct shapes", which map more naturally to the value type),
  `val` (Kotlin/Scala flavour; conflicts with `const`; already an
  identifier in `dom`/`http`/`wasm` sources), `value` (too ordinary; common
  identifier), `immutable` (too long to type), `frozen`/`vinyl`/`const`
  (short or culturally attractive but finally superseded by `emo`),
  `atom` (collides with the existing `Atomic` cell type and with Clojure's
  `atom`, which is a *mutable* reference — the opposite semantics; in
  Erlang/F# it is a literal, not a value record), `record` (conflicts with
  the `emo/record` standard-library package and Java/C# record reference
  identity), `data`/`datum`/`form`/`shape`/`plain`/`pure`/`solid` (ordinary,
  ambiguous, or already used by Emo concepts such as structural interface
  shape and FFI struct shape), `final`/`static`/`sealed`/`readonly` (wrong
  established meanings). `emo` wins: 3 letters, already reserved, no
  identifier collisions, no single-language fingerprint, and it names Emo's
  own value kind.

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
   target. On BEAM, Erlang terms are immutable, so mutable instances need an
   ETS row/cell representation; snapshotting cyclic graphs is nontrivial.
6. **Rendering and debugging.** A class instance's `println` form cannot
   print an address (Emo's rendering is byte-identical across targets).
   Structural rendering needs a cycle guard and a deterministic repeated-node
   marker, or another explicit identity rendering.
7. **Target implementations.** `c`, TypeScript, and wasm instances are
   already heap cells/objects, so reference identity and field writes are
   closer; equality, writing rules, rendering, sending, and specialization
   still change. BEAM currently stores class instances as immutable tagged
   maps and needs a mutable representation. `riscv64` has arena blocks.
   Both record models (`emo` values and mutable `class` objects) must work on
   every target.
8. **C FFI.** The by-value "struct shape" carrier is currently spelled with
   a `class`; it belongs to the new `emo` value type. Reference `class`
   objects cannot cross the C ABI by value; handle/callback rules need
   restating in [`c-backend.md`](c-backend.md).
9. **Generic type parameters.** `T` inside a class cannot be ordered (`<`,
   arithmetic), so a generic BST still needs a concrete key type or a
   comparator `Block`; unchanged by this discussion but relevant to the
   tree authoring experience.
10. **Migration.** About 584 real `.emo` source class declarations outside
    the editor registry copy (812 including it) must switch `class` → `emo`;
    plus docs, examples, tests, goldens, zh-CN mirrors, the embedded man
    pages, EmoUI, the standard library, and EmoOS projects. A missed
    declaration would silently change equality and aliasing semantics, so
    the sweep must be complete and in one pass. The `emo` function groups
    (3 declarations) and their compiler/docs support are removed in the same
    change. Pre-1.0 is the time to do this; every existing value type moves
    to `emo`, and new mutable classes use `class`.
