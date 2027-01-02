# Emo Syntax

Emo's syntax favors explicitness: everything is visibly what it is — a call looks like a call, a return is written out, a block has one shape. The rest of the design is indexed in [`README.md`](../../README.md) — the type system, modules and visibility, package management, concurrency, networking, native builds, testing, and configuration.

- **Calls always use explicit parentheses, juxtaposed to the callee.** No optional-parenthesis calls; every call is visibly a call, keeping code readable for beginners and the parser free of ambiguity resolution. The parentheses must touch the callee — `f (a)` with a space in between is an error, never silently a call.
- **A member or method chain may break before `.` and align its dots on following lines.** `client\n  .with_proxy("127.0.0.1", 7892)\n  .connect_url(url, 5.0)` is one expression, identical to writing it on one line — handy for `websocket` clients or long builder chains. Only `.` crosses the line this way: `(` and `[` after a newline start the next statement (never a call or index on the previous one), `->` still touches its call, a `const`/`var` initializer's first token still sits on the `=`'s line, and an `if` expression still fits on one line.
- **A call may take a trailing block as its final argument, and the arrow introduces it.** Right after the closing parenthesis, `->` hands the call its last argument: `page(title: "Home") -> { ... }` passes a zero-parameter block, and `list(users) -> (user User) { ... }` passes a parameterized one. The arrow must touch the call, exactly like the parentheses — this is the single notation behind UI trees and callbacks. A bare brace never attaches to a call: `page(title: "Home") { ... }` is a syntax error (E2040) pointing at the brace. Every anonymous function carries its arrow, attached to a call or standing alone, so a function value is always visibly one.
- **Blocks have a single form**: `{ ... }` is a statement block — a def's body, a loop's, a branch's — and an anonymous function is always `-> { ... }` or `-> (x Int64) { ... }`. The arrow introduces it, and with no parameters the list may be dropped or kept empty: `-> { ... }` and `-> () { ... }` say the same thing. A block that ends without `return` is a Void block; one that returns a value must return on every path.
- **A callback parameter is typed `Block` or `Block[(params...), return]`.** Bare `Block` accepts any callback; `Block[(param types...), return type]` pins the signature — as in `def fetch_prices(coins Array[Coin], fn Block[(Coin), Float64])` — with parameter types in a tuple (`()` for none, `(Coin)` for one) and `Void` allowed as the return type (`Block[Coin, Float64]` without the tuple is an error). Passing a callback in checks its parameter count, parameter types, and return type; inside the body, calling `fn` checks positional argument count and argument types and returns the declared return type, and typed `Block` values take positional arguments only. A matching arrow literal or `def` name passes — written `-> (c Coin) { ... }`, never `-> (c Coin) Float64 { ... }`, because arrow blocks infer their return types — and a typed `Block` value still conforms to a bare `Block` parameter (see [Type System](type-system.md)).
- **Functions and methods are defined with `def`**, uniformly at top level and inside structs. `def` is the named form of the arrow block: `def total(cart Cart) Decimal { ... }` pairs with `const total = -> (cart Cart) { ... }`.
- **Bindings are `const` (immutable) or `var` (mutable, block-scoped)** — constants versus variables, self-explanatory by wording. Both take a full pattern in place of the name: `const (R.ok, body) = file.read(path)` destructures a tuple, and a pattern that does not match is a runtime error — the same rule as a `case` scrutinee matching no branch. A lone `_` as the pattern is the discard: `const _ = os.mkdir(dir)` runs the initializer and binds nothing — the visible way to call for a side effect while deliberately ignoring the result — and since `_` binds no name, discards may repeat and nest without shadowing. `var` bindings cannot escape their block; capturing one in a closure that outlives the block is a compile error. And one name, one declaration per function: a binding inside a block may not shadow a name the same function already declares — the refusal names both spans (a def's locals shadowing the module's names is ordinary scoping, not a shadow).
- **Arguments can be passed by position or by name.** Given `def hello(name String, count Int64)`, `hello("world", 3)` and `hello(name: "world", count: 3)` are both valid calls, and both read in the parameter order: `hello(count: 3, name: "world")` is an error, and so is a positional argument after a named one, `hello(name: "world", 3)`. The block a call ends with is the one exception — it is the call's final argument by construction, and after the arrow it stands outside the argument list: `page(title: "Home") -> { ... }`. Builtin methods and functions take theirs the same way, `text.split(sep: ",")` and `println(value: total)`: the checker reads the name against the parameter, and the call binds by position. Named form is the natural shape for props and options.
- **Operands evaluate left to right.** A call's arguments, a tuple or array literal's elements, a binary operator's operands, an interpolation's parts, and named arguments all run in source order — on every target and in the interpreter — so a side effect in an operand position (handing out an id, bumping a counter) happens in the order the code reads.
- **Type declarations are postfix, separated by a space**: parameters as `name String`, return types as `def full_name() String`. **Parameter types are always explicit; the return type may be omitted, which declares the function Void** — an omitted return type is not an untyped one, it is the strongest statement a signature can make. `init` is exempt — it returns the struct it constructs, so it declares no return type. Arrow blocks (`-> (cart Cart) { ... }`) always declare their parameter types but infer their return types; when inference fails, the compiler reports an error asking for an explicit type declaration. An arrow parameter's bare type name may stay open when undeclared (a library callback's caller-side type), but a dotted `module.Type` parameter type must resolve to a type declared in that module (E4005, and no module dependency edge is recorded for a type that does not exist). Interface methods always declare their return types — a signature is a contract. Elsewhere, type declarations are optional, and a `const` or `var` binding may carry one after its target, the way a parameter does: `const b ArrayBuilder[String] = ArrayBuilder.new()`, `for var i Int64 = 0; ...`. The initializer must conform to it — `const n Int64 = "x"` is a compile error — and a binding without one takes its initializer's type (see [Type System](type-system.md)).
- **Predicate methods end in `?`**: `def is_older?() Bool` reads naturally at the call site.
- **`return` follows the signature, in both directions.** A function with a declared return type must end in `return` on every path — there is no implicit "last expression is the return value" rule, the compiler rejects any path that falls through, and a bare `return` carries no value where one is owed. A Void function is the exact mirror: a bare `return` ends it early, a `return` carrying a value is refused, and falling off the end is the ordinary exit. A bare `return` ends a module's top-level run the same way — directly, or inside a top-level `if`, `case`, `receive`, or loop — so the statements after it do not run; a `return` carrying a value is refused there, the top level returning nothing.
- **`if` has exactly one statement shape.** `if <cond> { ... }` with an optional `else { ... }` — there is no `else if`, `elif`, or any chaining form; a further test is an `if` visibly nested inside the `else` block. Like all control flow, this `if` is a statement.
- **The one-line `if` expression picks a value.** `const label = if n >= 90 { "high" } else { "low" }` — both branches hold exactly one expression, the branch types must agree (`Unknown` joins silently), the condition is a Bool, and the `else` branch is required. The whole construct must stay on one line: a line break anywhere inside it is a syntax error pointing at the breaking token. Values that need more than a line are computed by an `if` statement and bound explicitly.
- **`case` matches a value against patterns.** Branches are `pattern then { ... }`, first match wins, and a branch may carry a guard: `Color.red when signal.is_bright?()`. Patterns are enum members by qualified name (`Color.red`) or, when the scrutinee's type is a known enum, by the leading-dot shorthand (`.red`), and literals match by value. The fallback branch is the reserved keyword **`default`** (`default then { ... }`, no `when` guard): an unguarded `_ then` is rejected in `case` (write `default`, or `_ when ...` for a guarded test), while `_` still discards a slot inside a pattern like `(R.ok, _)`. Because bare names and enum members share the lowercase space, an enum-typed `case` rejects a top-level bare name pattern — `btc` would bind a variable and match everything rather than match member `btc` — so write `.btc` (or `Symbol.btc`) for a member and `default` for the fallback. A bare lowercase name stays a binding pattern on non-enum scrutinees and inside tuple patterns (`text then`, `(R.error, why)`). On a decidable enum scrutinee, unguarded branches must cover every member unless a `default` branch is present. Where the same enum member heads more than one arm with tuple payloads, the arms agree on the payload types they claim — `(R.ok, 1)` beside `(R.ok, "x")` is a compile error naming the member and both payload types; a binding or `_` claims nothing and agrees with anything. Like all control flow, `case` is a statement: results leave a branch through explicit `return` or binding. A scrutinee that matches no branch is a runtime error — never a silent skip.
- **`:` introduces a sugar form — a compiler-held rewrite into existing syntax.** Sugar is syntax that could not earn construct-hood: it only shortens what plain code already writes, so it ships marked — the colon is on the surface, and the compiler holds the expansion. The word after the colon is looked up in the compiler's sugar table, an unknown `:name` is a compile error, and the words sugar forms use (`chain`, `from`, `foreach`, `in`) stay ordinary identifiers — neither is reserved. A sugar whose name is already a keyword borrows the word (`:raise`, `:when`), it does not keep it identifier-only. (`:chain`'s success body borrows `then`, the reserved word that introduces every `case` and `receive` branch body.)
- **`:chain` is the success-chain sugar.** A run of steps that must each succeed, one exit for the first failure — the shape behind every `(R.ok, ...)` ladder, rewritten into nested `case`:

  ```emo
  :chain {
    step_initialize(conn)
    (R.ok, page) from step_new_page(conn)
  } then {
    return (R.ok, page.length())
  } else {
    (R.error, why) then { return (R.error, why) }
  }
  ```

  A bare line expects `(R.ok, _)` and discards the payload; a `pattern from expr` line states the expected shape, and its bindings stay visible to the lines and the `then` body after it. The lines run in order; the first value that misses its shape falls to the `else` arms carrying its actual value, and the rest of the chain is skipped. `then` runs when every line matched, and may be omitted where the chain's value is unused; `else` is required exactly when a line can miss — the compiler proves the arms cover every miss a step's known type can produce, and refuses an `else` that no line can reach as dead code; a miss no arm matches (a step the checker cannot type) is the `case` no-match death — loud, never a silent skip. Like all control flow, a chain ends its paths in explicit `return`.
- **`:foreach` is the element-loop sugar.** `:foreach item in items { ... }` walks an Array element by element, rewriting to a `for` over its indices:

  ```emo
  :foreach name in names {
    println(name)
  }
  ```

  The iterable is bound once ahead of the loop as an `Array`, so the expression is evaluated once — never per iteration — and a non-Array value such as a tuple is a compile error (the interpreter refuses one at the run too). The loop variable is the element, not the index, and is a fresh read-only `const` on every pass, so assigning to it is a compile error; write an explicit `for` when the index itself is wanted. `break` and `continue` behave as in a `for`, with `continue` running the update step. The compiler's generated index and array bindings are chosen past every name the iterable and body mention, so they never shadow a name the reader wrote.
- **`:raise` is the raise sugar.** The two fixed shapes of raising the built-in exception, without the constructor ceremony — the sugar borrows the `raise` keyword as its name:

  ```emo
  :raise "queue drained below zero"
  :raise "connect timed out", { "op": "connect", "peer": host }
  ```

  The one-expression form rewrites to `raise Exception.new(message: ...)`, the two-expression form to `raise Exception.with_data(message: ..., data: ...)`. The message, and the data map after the comma, stay on the `:raise`'s line, and the checker reads the rewritten call like a hand-written one — a non-String message or a non-Map data is the constructor's type error.
- **`:when` is the single-step success sugar.** One `(R.ok, ...)` step whose body runs only on success, the failure handed on rather than dropped — the sugar borrows the branch-guard keyword `when` as its name:

  ```emo
  :when load_config(path) {
    config then {
      return (R.ok, config.port())
    }
  }
  ```

  It rewrites to `case load_config(path) { (R.ok, config) then { ... } (R.error, why) then { return (R.error, why) } }`, the error binding compiler-chosen past every name the scrutinee, the pattern, and the body mention. The arm's pattern is a full pattern — a binding, a tuple, `_` — and its bindings reach the body exactly as they would in a `case`.

  The generated error arm hands the failure on by where the `:when` stands. Inside a function whose `return` carries a value — a def that declares a return type, an arrow block — it returns `(R.error, why)` to the caller. Anywhere else, a module's top level or a Void def, it raises the reason, the `:raise` rewrite: a failure is never dropped, and the run ends at the `:when`:

  ```emo
  :when socket.recv_message() {
    text then {
      println(text)
    }
  }
  ```

  One arm only — a second arm belongs in a `case`.
- **`:field` is the field sugar.** A struct or class body declares its stored fields — each field's constructor parameter, its `self.name = name` assignment, and its getter — as one `:field` line; the sugar's name is the ordinary identifier `field`. The line carries a comma-separated list of `name Type` pairs, and it is the body's `init`: a struct carries exactly one, so a second `:field` line is an error (E2014):

  ```emo
  struct User {
    :field name String, age Int64
  }
  ```

  The pairs rewrite to the members the body would otherwise write out: one `init` that takes every field in declaration order and assigns each, plus one getter per field — `def name() String { return self.name }`. Because the sugar builds the constructor, a body carrying a `:field` line declares no `init` of its own: a hand-written `init` beside it is an error (E2044), as are a repeated field name (E2043), a def sharing a field's name (E2045), and a field named `init` (E2045). The type is required on every pair — it is the `init` parameter's type and the getter's return — and the list takes no trailing comma.
- **Loops are `for` and `while`.** `for var i = 0; i < 100; i = i + 50 { ... }` binds its index in the header — scoped to the loop — and takes three `;`-separated clauses: init, condition, and post. The clauses are all required; the init is a `var` declaration and the post an assignment written out in full (`i = i + 1` — there is no `+=` or `++`). `while cond { ... }` takes a condition and no binding, so its variable is declared before the loop. Both are statements with the same paren-less shape as `if`, and `;` is legal only in a `for` header. `break` leaves the nearest enclosing loop and `continue` skips to the next iteration, running a `for`'s post clause first; both refuse outside a loop, and a loop never satisfies a declared return — the function still has to end in `return`. The element loop over an Array is the `:foreach` sugar above.
- **Tuples are `(a, b, c)`.** Fixed-length, heterogeneous, immutable values that compare element-wise; the type-declaration form mirrors the literal — `(Int64, String)`. The paren rule resolves by content, with no trailing-comma forms: a comma makes a tuple (`()`, `(a, b)`); a single operator-free value in parentheses is a one-element tuple (`(a)` — grouping a lone value is meaningless); an expression containing operators is a group (`(sum * 3)`, `x && (y || z)`). `(a,)` is a syntax error — the one-element tuple is written `(a)` — and so is a `(` directly opening onto a `(`: `((x))` never parses; bind the inner value to a name first. The pair tuples of `Map.new(("a", 1), ("b", 2))` are the exception — each argument's parentheses are the pair itself, not a nesting. Nesting after a comma is legal and never adjacent: `(a, (b, c))`. In `case` patterns, parentheses are always tuple patterns, destructuring by position: `(Color.red, count) then { ... }`.
- **Maps are `{ "key": value }`** — the mutable, insertion-ordered hash table. `{}` is the empty map, keys and values are arbitrary expressions whose types unify across the entries exactly like array elements, and keys must be hashable primitives — `String`, `Int64`, `Byte`, `Bool`, `Char`, `Float64` — with a provably unhashable key a compile error. `Map.new(("a", 1), ("b", 2))` builds from `(key, value)` pairs; a later pair overwrites an earlier one. The method surface: `get` (a missing key is a runtime error), `set` (inserts or replaces and returns the map, so `m.set("a", 1).set("b", 2)` chains; a replacement keeps the key's position), `has`, `remove` (a no-op when absent, returns the map), `length`, `keys`, and `values` — the last two as arrays in insertion order. `==` compares entries regardless of order, a map sent to another process arrives as a snapshot copy, and `m[k]` indexing is a compile error — `get` is the reading form.
- **Indexing reads `x[k]`.** Arrays take an `Int64` index, tuples take an `Int64` (a literal index is bounds-checked at compile time), and a struct or interface declaring a one-parameter `at(key)` method indexes through `x.at(k)` with `at`'s parameter and return types checked — `json.Json` uses this for `doc["key"]` and `doc[i]`. `Map` never indexes (`get` is its reading form), and index assignment `x[k] = v` remains Array-only.
- **Naming follows a strict case convention, enforced by the compiler.** All types start with an uppercase letter — built-in ones (`String`, `Int64`, `Bool`, `Float64`, `Char`) and user-defined ones alike (`struct Foo`, `interface Bar`). Everything else — variables, keywords, function names — is lowercase, and function names use snake_case only; camelCase is not allowed.
- **Strings are double-quoted or backtick-quoted, with a single interpolation form.** `"hello, ${name}"` — the braces hold any expression in either form. A backtick string keeps double quotes literal — `` `"foo": ${bar}` `` — with the same `${}` interpolation. Escapes are the minimal set `\n \r \t \\ \' \"`, plus `` \` `` inside a backtick string. Single quotes denote the `Char` type, and a `Char` is one Unicode scalar value — a code point, never a byte — so `'a'`, `'世'`, and `'😀'` are each one `Char`, while `"a"` is a String of length one; `Char.to_int64()` answers the code point as an `Int64`. A String is a UTF-8 byte sequence: `length()` counts bytes and `substring(start, length)` cuts at byte offsets, while `chars()` answers an `Array[Char]` holding one element per code point in order — the way to walk characters rather than bytes. `chars()` refuses malformed UTF-8 with the byte offset; nothing is silently repaired. The ordering operators (`<`, `<=`, `>`, `>=`) compare two strings byte-wise — code point order, the compare `sort` answers, uppercase before lowercase, a shorter string that is a prefix first — and a string against a number is a compile error; `==` and `!=` compare content on both.
- **`println(value)` writes one line of output** — the value's ordinary rendering plus a newline: a String prints bare, with no surrounding quotes or escaping, matching C's `printf` on stdout. Every primitive implements `.to_string()`; a struct instance renders as its structure dump (`#Point(x: 1, y: 2)`, strings quoted inside), a class instance as bare `Node(value: 1, next: ...)` with `<cycle>` on a repeated path object, byte-identical on every target. Interpolation and container elements use the same rendering; the REPL's own `= value` echo is the debug form, where strings are quoted and escaped. `to_string` is an ordinary method — a struct's or class's own definition answers only an explicit call, never a rendered value.
- **`printf(format, data)` renders C-style formatting.** `printf("hello: %s\n", ("world"))` — the format is a `String` and the arguments ride in one tuple, consumed left to right; `printf("100%% done\n", ())` renders no data, and `printf("%s has %d items", ("cart", 3))` reads the tuple's elements in order. The conversions are C's: `%d %i %u %o %x %X` over `Int64` (the unsigned and base-16 forms read the 64-bit pattern), `%c` over `Char` (its UTF-8 bytes — one code point), `Byte`, or `Int64` (one byte, C's unsigned-char conversion), `%s` over `String`, `%f %F %e %E %g %G` over `Float64`, and `%%` for a literal percent. Flags (`-`, `+`, space, `#`, `0`), width, and precision follow C17 §7.21.6.1 — `%*d` takes the width from the tuple, and a negative `*` width left-aligns. Rendering is byte-identical on every target: halfway float cases round to even, and `%g` switches style on the rounded exponent. What has no Emo reading is an error, not a guess — `%n`, `%p`, hex-float `%a`, and the length modifiers (`ll`, `h`, `z`, …) are all rejected. The data argument must be a tuple: an array or scalar is refused at the check. When the format and the data are literals (or the tuple's element types are known), the checker reads them statically: wrong conversion types, wrong counts, and malformed conversions are compile errors; a dynamic format or tuple is checked at runtime, where a mismatch is a runtime error.
- **Comments are `//` to end of line; there are no block comments.** One exception carries meaning: a comment whose first token is `#` or `@` is a directive, not a comment — `// #macro` declares the def below a compile-time macro and `// @name` applies one, each on its own line directly above the declaration (see [Macros](macros.md)).

## Structs

`struct` is the notation for immutable value types: methods live inside the struct body, next to the type they belong to.

```emo
struct User {
  def init(name String, age Int64) {
    self.name = name
    self.age = age
  }

  def full_name() String {
    return self.name + " " + self.age.to_string()
  }

  def is_older?() Bool {
    return self.age > 35
  }
}
```

- **`init` is the only window where fields are assigned.** Fields come into existence through `self.x = ...` inside `init`; assigning to `self.x` anywhere else is a compile error. Structs are therefore immutable value types: instances are copied on assignment (copy-on-write under the hood), and two instances with equal content are `==`. A `return` never ends an `init` — the construction is the answer, so a bare `return` is refused (E4018) and one carrying a value has nowhere to carry it (E4038).
- **`init` is optional when there is nothing to initialize.** A struct with no fields to assign — whether an empty `struct Foo {}` or a struct that only carries methods — may omit `def init() {}`; the omission is identical to an empty `init`. `Foo.new()` then takes no arguments and constructs the instance.
- **Plain storage can be spelled `:field`.** A struct whose construction is nothing but field storage writes its fields as one `:field name Type, ...` line — the line is the `init` — and lets the compiler hold the rest: the assignments and one getter per field, exactly the members the body would otherwise declare (see the `:field` sugar above). Construction beyond plain assignment writes its own `init`, and a hand-written `init` and a `:field` line never mix (E2044).
- **`self` is passed implicitly and used explicitly** — no `self` in signatures, but always spelled out in bodies (`self.name`), so fields never blur with local variables. Sibling methods are called through `self` too (`self.other(...)`); a bare sibling method name (`other(...)`) fails at the check with E4003 and a `self.other` hint, since only top-level and `emo` group functions are called bare.
- **A method runs on an instance.** `p.to_string()` and `Point.new(1, 2).norm()` call a method; `Point.norm(...)` calls one on the struct's own name, with no instance under it, and is a compile error (E4036) — the same on an interface's name. A def that needs no state is declared in a [function group](#function-groups). Two calls stay on the type's name: the constructor, `Point.new(...)`, and the type test, `Point.is(p)`.
- **A struct holds one def per name.** There is no overloading: a def is keyed by its name alone, so a second def of a name the body already carries is refused where it stands (E4039) — signatures are not consulted. The same rule holds on interfaces, where a second sig of a declared name is refused (E4039), and at a module's top level, where a second `def` (or `foreign def`) of a name the module already defines is refused (E4039). The refusal keeps the engines from disagreeing about which def answers a call, and the `c` target from compiling two defs into one C function.
- **No inheritance — neither single nor multiple.** Reuse is served by duck-typed functions, composition, and interfaces instead of struct hierarchies. There is no mixin or `include` either: splicing another type's methods into a struct is inheritance under another spelling, with the same method-resolution and collision problems. Nor is there method promotion: a struct's methods are exactly the ones its body defines, so its shape never grows from another type — which is also why a type cannot accidentally come to satisfy an interface.
- **A struct may declare type parameters**, a bracketed list after its name, each an uppercase name of its own:

  ```emo
  struct Pair[K, V] {
    def init(key K, value V) {
      self.key = key
      self.value = value
    }

    def first() K {
      return self.key
    }

    def swap() Pair[V, K] {
      return Pair.new(self.value, self.key)
    }
  }
  ```

  They are in scope inside that struct alone — its signatures, and the local annotations of its bodies — and name the types an instance gets, the way `Array[T]` names an array's element. They are declaration vocabulary, not a generics machinery: there are no constraints, and no `def`, `interface`, `enum`, or `emo` group declares them (E2042). A duplicate name in one list is an error (E2041), and so is a built-in type's name (E4035).

  A use of the struct may spell the arguments, one per parameter and no more — `Pair[Int64, String]` in an annotation (E4034 otherwise) — or leave them to the checker: a constructor's arguments settle them, so `Pair.new(1, "a")` is a `Pair[Int64, String]`, and the bare name leaves them open (see [Type System](type-system.md)).

  A `class` may declare type parameters the same way (`class Holder[T] { ... }`), with the same scope and checking rules; `?` is reserved for concrete class references and does not apply to a bare parameter `T`.

## Classes

`class` declares a mutable reference object: a value with identity. Assigning it
or passing it as an argument shares the same object; fields are writable after
`init`, both in methods and through an external receiver (`node.left = next`).

```emo
class Node {
  def init(key Int64) {
    self.key = key
    self.left Node? = P.none
    self.right Node? = P.none
  }

  def insert(k Int64) {
    if self.left == P.none {
      self.left = Node.new(k)
    }
  }
}
```

- **Fields are born in `init`.** `self.x = ...` inside `init` creates a field;
  after construction existing fields stay writable, and no new field name can
  be introduced outside `init`. `const node` freezes the binding, not the
  object. Without a later assignment declaration, a field's type comes from
  its first assignment; an optional or otherwise contextual initializer can
  declare it there: `self.left Node? = P.none`. The `:field` sugar writes a
  class's plain storage fields the same way (see the sugar list above).
- **Identity equality.** `==` and `!=` compare class references by identity;
  two different instances holding equal fields are not `==`. A user `eq?`
  method (for example generated by `@eq`) answers only an explicit call.
  `Box`, `List`, and `Array` keep structural equality; a class element inside
  them compares by identity.
- **Optional references.** `T?` is "`T` or `P.none`" for a concrete class type
  — in fields, parameters, returns, and containers such as `Array[Node?]`.
  `P` is the built-in presence enum with the single member `P.none`; a bare
  `none` stays an ordinary identifier. A class value conforms to its optional
  type without wrapping; `P.none` needs an optional type context. Test absence
  with `child == P.none`, and narrow presence with
  `if child.is(Node) { ... }` or `child != P.none`; `==`/`!=` against
  `P.none` narrow `child` in the branch, and a `P.none` guard branch that
  returns early (`if child == P.none { return ... }`) narrows `child` to
  non-optional for non-`var` bindings after the `if`. `case` patterns do
  not yet match optional types.
- **Cycles are not reclaimed.** Class instances live in the existing
  reference-counted object model; a cycle lives for the process lifetime.
  There is no tracing GC and no ownership/borrowing. Sending a class to another
  process delivers a snapshot deep copy that preserves aliases and cycles
  inside the message; the processes never share the object.
- **Rendering.** A class prints as its structure dump without an address or
  `#` prefix (`Node(key: 1, left: <cycle>)`); a repeated object on the current
  path prints `<cycle>`, deterministically on every target. Structs keep
  `#Point(...)`; a class's own `to_string` method answers only an explicit
  call.
- **Interfaces and generics.** A class satisfies an interface by method shape
  exactly like a struct; `is(Interface)` and `is(Node)` narrow it; type
  parameters work as on structs. There is no inheritance.

## Interfaces

Polymorphism is structural: an `interface` declares a set of method signatures, and any struct or class whose shape matches satisfies it — with no `implements` declaration.

```emo
interface Greeter {
  def greet() String
}

struct English {
  def greet() String {
    return "Hello"
  }
}

def welcome(g Greeter) String {
  return g.greet()
}
```

- Interfaces belong to the consumer: an implementation does not need to know the interface exists.
- Interfaces are compile-time contracts: the checker verifies shapes at type-declared positions, while runtime dispatch stays duck-typed with zero overhead.
- One sig per name: a duplicate sig on one interface is refused (E4039), the same rule a struct's defs follow.
- Narrowing goes to a struct target: `if g.is(English)` gives `g` the struct `English` inside the branch. An interface target (`g.is(Greeter)`) is a runtime shape test — it narrows an `Unknown` value to the interface, and leaves a value that already has a type unchanged, since Emo has no intersection types.
- A built-in kind name is an `is` target too: `v.is(String)`, `v.is(Int64)`, `v.is(Map)`, `v.is(Array)`, and the rest of the built-in types answer whether the value is that kind. This is how a value read out of a heterogeneous map — gradual, checked for nothing — gets asked what it is; the branch narrows it the same way (`if v.is(String)` gives `v` the type `String` inside). A check the checker can prove impossible refuses (E4011); at run time every value answers, and a value that is not the kind answers no.

## Function Groups

`emo` declares a **function group**: a named, stateless set of functions and constants. There are no instances, no `init`, and no fields — the members are the point, called through the group's name:

```emo
emo Math {
  const tau = 6

  def abs(x Int64) Int64 {
    if x < 0 {
      return 0 - x
    }
    return x
  }
}

Math.abs(0 - 7)   // 6
Math.tau          // 6
```

- **A group is not a struct.** There is nothing to instantiate and nothing to pass around — it is a namespace of functions. A group's own keyword appears only at the declaration and disappears at its use sites: `Math.abs(7)` never mentions it.
- **Members are referenced through the group** — `Math.abs(7)`, `Config.version` — and inside the group they are visible bare, the way static methods read in their own struct.
- **Groups are stateless by design**: no `var`, no fields, no `init`. State lives outside a group — in a `struct` or `class` instance, or in a `Box` for a single shared cell.
- **`emo.` is the runtime namespace, not a group.** Followed by a dot, the keyword heads the compiler's own doors — `emo.file_read(path)`, the implementation `file.read` wraps. It is built in: no `import`, no dependency entry.

## Enums

An enum is a closed, nominal set of named values — nothing more. Carrying data on members is deliberately excluded as an anti-pattern: when a value must be one of a known set with data attached, the idiomatic shape is an enum tag carried in a tuple — the built-in `R` exists for exactly the ok/error pair, `(R.ok, value)` beside `(R.error, reason)` — destructured directly in `case` and `receive`. Polymorphic data heavier than that is structs organized by an interface; failure paths are the error tuple, and only contract violations raise.

```emo
enum Color { red, green, blue }

enum Coin {
  btc
  eth
  sol
  ltc
}
```

- Members are separated by commas or by newlines: one member per line needs no commas. Trailing commas are rejected either way.
- Members are the only values of the type — there is no way to construct an enum value from outside the set.
- Members are immutable values: comparable with `==`, hashable, usable as map keys.
- Matching an enum in `case` must cover every member; the checker reports the missing members wherever the type is decidable.

## Exceptions

Errors split in two, and Emo keeps the split visible. An **expected failure** — a malformed document, a missing file, a refused connection — is an ordinary value: the call returns `(R.ok, value)` on success and `(R.error, reason)` on failure, the reason a string stating exactly what failed (`json: expected array element at byte 3`). `R` is a built-in enum, no import needed, and the pair is matched, not caught:

```emo
case file.read(path) {
  (R.ok, body)   then { println(body) }
  (R.error, why) then { println("read failed: ${why}") }
}
```

A ladder of such results — each step running only if the one before it succeeded, one shared exit for the first miss — is the `:chain` sugar: the same matching and the same exhaustive-`else` proof, one level of indentation instead of fifteen (see the `:chain` bullet above).

When a failure is not expected, a binding pattern says so — a pattern that does not match is a runtime error, ending the process loudly:

```emo
const (R.ok, body) = file.read(path)
```

A result is read where the call stands. One name bound to the whole tuple — `const result = file.read(path)`, then `case result { ... }` — is a warning (W4001): the status rides beside its payload under a name nothing has read. Write `case file.read(path) { ... }` instead, take the tuple apart with a binding pattern, or discard on purpose with `const _`. A warning refuses nothing — the program compiles and runs, and `emo check` passes — and, like an error, it is reported only where it is provable: the call's answer must be known to be a result tuple, so a tuple that is no result (`(Int64, String)`) stays an ordinary value under one name.

A **violation** — a broken contract, a bug — raises. `Exception` is the language's one exception struct. Its constructor takes the `message` String; when the crash should carry machine-readable context (a peer address, a file descriptor) that the crash report and supervision libraries read back, `Exception.with_data` takes the message and a `data` Map. Both are fixed-arity constructors — no argument is optional:

```emo
raise Exception.new(message: "queue drained below zero")
raise Exception.with_data("connect timed out", { "op": "connect", "peer": host })
```

The `:raise` sugar writes these two shapes without the constructor ceremony (see the sugar bullet above). A raise cannot be caught — Emo has no catch construct — and the `raise` operand must be an `Exception` instance. The constructors answer nowhere else: an `Exception.new` / `Exception.with_data` written outside a `raise` operand is a compile error (E4037), because a built exception has no other reader — there is nothing to catch it with, and `Exception` names no type an annotation could ask for. Both built-in names are reserved: no declaration, whatever its kind, can take `Exception`, and none can take the result enum `R`. Uncaught exceptions kill only the offending process, and supervision is library-level (see [Concurrency](concurrency.md)). There are no checked exceptions.

## Mutability

Mutability is layered, and every layer is explicit. The mutable surface is the
seven built-in forms — `var`, `Box`, `Bytes`, `List`, `Map`, `ArrayBuilder`,
and an Array's element slots — plus `class` reference objects, each an
independent value type of its own; none is built out of another, and nothing
else mutates in place. Mutation is alias-visible on all of them — a change
made through one binding is seen through every other — while `==` stays
structural for `Box`, `List`, `Array`, `ArrayBuilder`, `Map`, and `Bytes`
(content, element-wise, entries, or bytes), and compares `class` references
by identity instead. Structs remain immutable value types.

- `const` bindings never change; `var` bindings are mutable within their block and cannot escape it.
- Arrays are fixed-length values whose element slots mutate in place: `a[i] = v` writes the slot — every holder of the array sees the write — and an out-of-bounds index is a runtime error on a read and a write alike. The length never changes: operations that transform an array (`append`, `sort`, `map`, `select`) answer a new array, and index assignment is an Array-only form — `a[i] = v` on a tuple (or anything else) is a compile error. `==` compares element-wise, and sending an array to another process delivers a snapshot copy, so mutation never crosses a process boundary. `sort` answers a new array in ascending order, the receiver untouched: the element type must be one of the comparable scalars — `String`, `Int64`, `Float64`, `Byte`, `Char`, `Bool` — with anything else (or an unannotated empty array) a compile error. Strings compare byte-wise, which is code point order, and a `Float64` NaN sorts after every number, two NaNs equal. `map(f)` answers a new array of the block's return values (its element type is the block's return type), `select(f)` a new array of the elements whose block call answers `true`, and `reduce(initial, f)` folds left to right from `initial` with `f(acc, element)`, answering `initial` on an empty array.
- A `Bytes` is a fixed-length mutable byte buffer: `Bytes.new(n)` allocates `n` bytes, `get` and `set` address them one by one (little-endian multi-byte accessors sit beside them), `to_hex` renders them as lowercase hex, and `==` compares by content. The length never changes — `set` replaces bytes, it does not grow the buffer.
- Maps are the mutable keyed collection: `Map.new(("foo", "bar"), ("hello", 123))` takes each pair only as an initialization source — keys and values are read once into a fresh map and the returned value is that map itself; later pairs overwrite earlier values, and the key keeps its first-insertion position. `set` and `remove` change the map in place (each returns the map), keys keep their insertion position across updates, and `==` compares entries rather than order. Keys must be primitive types — a non-primitive key is an error. A map sent to another process arrives as a snapshot copy, so map mutation never crosses a process boundary either.
- Struct fields are assigned only inside `init` and freeze afterwards; class fields stay writable after `init` and are shared through the object's identity.
- A `Box` is a single mutable cell shared by reference: `Box.new(0)` constructs, `box.read()` reads, `box.replace(v)` replaces — deliberately nothing else. It suits long-lived per-process state held by a closure (such as a counter) or one value shared without declaring a class; mutable state with several fields, identity, or links to other objects belongs in a `class`. Sending a Box to another process delivers a snapshot copy, so mutability never crosses a process boundary.
- A `List` is the deque beside the Box: a double-ended queue that mutates in place where a Box holds one cell. `List.new([1, 2, 3])` takes the array only as an initialization source — the elements are copied into a fresh deque and the returned value is that deque itself; the array is not kept, so the two never see each other's changes. A list holds one known element type, like an array: a list born from an empty array declares its type or is pinned by its first push on a `const` binding, and a bare `List` is refused. `list.push_front(x)` and `list.push_back(x)` insert at either end and return the list; `list.to_array()` copies the elements front to back into a fresh array, leaving the list intact; `list.pop_front()` and `list.pop_back()` remove and yield the element; `list.length()` measures. Popping an empty List is a runtime error, like an out-of-bounds index, and `==` compares element-wise. Sending a List to another process delivers a snapshot copy — mutability never crosses a process boundary.
- An `ArrayBuilder` grows an array one element at a time. `ArrayBuilder.new()` takes nothing — a builder is born empty, and it is the one place an array is built without knowing its length up front. `b.push(v)` appends and answers the builder itself, so pushes chain; `b.length()` measures; `b.get(i)` reads back by index; `b.to_array()` returns a **fresh** `Array[T]` holding the elements pushed so far. The builder keeps its own elements, so growing it after `to_array` leaves the array it already returned untouched — the opposite of `List.new`, which copies on the way *in*. Reading outside the pushed prefix is a runtime error, and `==` compares element-wise. Sending an ArrayBuilder to another process delivers a snapshot copy.

  The element type is settled two ways. A binding may declare it: `const kids ArrayBuilder[String] = ArrayBuilder.new()`. One that does not is pinned by the first `push` whose argument type is known: `const kids = ArrayBuilder.new()` followed by `kids.push("a")` makes `kids` an `ArrayBuilder[String]`, so `kids.push(1)` is a type error. The pin lands on the **`const` binding named at the base of the pushed chain** — `kids.push("a").push("b")` pins `kids` just as plainly — while a `var` binding accepts any element type and a push written inside a larger expression pins nothing, since only a whole statement is a place a binding's type can be settled. `Array` and `List` follow the same pin rule for a `const` binding born empty.

  `push` appends in amortized constant time — the backing buffer doubles when it fills — and `get` reads one slot, on every target.
