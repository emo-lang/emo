# Reserved words

Emo reserves a small, fixed set of words. The lexer recognizes them before
identifiers, so none of them can name a variable, parameter, field, function,
class, struct, interface, enum, or function group. Wherever a name is
expected, a reserved word is a compile error that says so:

```text
expected a def name, found `if` (a reserved word)
```

Reserved words are lowercase and case-sensitive. Their capitalized spellings
(`Def`, `Class`, `Struct`, `Self`) are ordinary type names.

## The complete list

| Word | Role |
| --- | --- |
| `break` | Leaves the nearest enclosing loop. |
| `case` | Pattern-matching statement. |
| `class` | Mutable reference-object declaration. |
| `struct` | Immutable value type declaration. |
| `const` | Immutable binding. |
| `continue` | Skips to the next loop iteration. |
| `def` | Function or method definition. |
| `default` | The unconditional fallback branch of a `case` (or `receive`). |
| `do` | Starts a process from a call and yields its pid. |
| `else` | The alternative branch of an `if`. |
| `emo` | Function group declaration; `emo.` heads the runtime namespace. |
| `enum` | Enum declaration. |
| `for` | Three-clause loop. |
| `if` | Conditional statement, or the one-line conditional expression. |
| `import` | Brings a package's short name into scope. |
| `interface` | Interface declaration. |
| `raise` | Raises an `Exception`. |
| `receive` | Selective receive from the process mailbox. |
| `return` | Returns from a function. |
| `self` | The current instance inside a struct or class method. |
| `then` | Introduces the body of a `case` or `receive` branch. |
| `var` | Mutable block-scoped binding. |
| `when` | Guard on a `case` or `receive` branch. |
| `while` | Condition loop. |

## Declarations

- **`def`** defines a function or a method, with the same form at top level and
  inside a struct: `def total(cart Cart) Decimal { ... }`. A `def` name may end
  in `?` for a predicate; no other name may (see below).
- **`struct`** declares an immutable value type. All fields come into existence
  through `self.x = ...` inside `init`, and structs have no inheritance.
- **`class`** declares a mutable reference object: identity, shared aliases,
  writable fields after `init`, identity `==`, and optional references via
  `Node?` / `P.none`. Classes have no inheritance either.
- **`emo`** declares a function group — a named, stateless set of functions and
  constants: no instances, no fields, no `init`. Followed by a dot, `emo` heads
  the compiler's runtime namespace instead: `emo.file_read(path)` reaches the
  runtime door the standard library's `file.read` wraps.
- **`interface`** declares a set of method signatures. Satisfaction is
  structural, with no `implements` declaration.
- **`enum`** declares a closed set of named values: `enum Color { red, green, blue }`.

```emo
struct User {
  def init(name String) {
    self.name = name
  }

  def display_name() String {
    return self.name
  }
}

interface Greeter {
  def greet() String
}

emo Math {
  const tau = 6

  def abs(x Int64) Int64 {
    if x < 0 {
      return 0 - x
    }
    return x
  }
}
```

## Bindings

- **`const`** introduces an immutable binding.
- **`var`** introduces a mutable binding, scoped to its block. A `var` cannot
  escape its block; capturing one in a closure that outlives the block is a
  compile error.

Both take a full pattern in place of a plain name. A pattern that does not
match is a runtime error.

```emo
const (R.ok, body) = file.read(path)
var count = 0
```

## Control flow

- **`if`** / **`else`** — one statement shape, `if cond { ... }` with an
  optional `else { ... }`. There is no `else if`; a further test is an `if`
  nested inside the `else` block. The one-line form is an expression and
  requires both branches: `const label = if n >= 90 { "high" } else { "low" }`.
- **`for`** — a three-clause loop: `for var i = 0; i < 100; i = i + 1 { ... }`.
  All three clauses are required, and `;` is legal only in the `for` header.
- **`while`** — a condition loop: `while running { ... }`.
- **`break`** leaves the nearest enclosing loop, and **`continue`** skips to the
  next iteration, running a `for`'s post clause first. Both are errors outside
  a loop.
- **`case`** matches a value against patterns. Branches are
  `pattern then { ... }`, the first match wins, and a scrutinee that matches no
  branch is a runtime error. Enum matching must cover every member wherever the
  type is decidable, unless a `default` branch is present. On an enum-typed
  `case`, write members as `.red` or `Color.red` — a bare lowercase branch name
  is refused because it would bind a variable matching everything.
- **`default`** is the unconditional fallback branch of a `case`:
  `default then { ... }`. It is a reserved word and cannot carry a `when`
  guard. `receive` and `:chain` `else` blocks also accept it, alongside `_ then`.
- **`when`** adds a guard to a branch: `Color.red when signal.is_bright?() then { ... }`.
- **`then`** introduces a branch's body: every `case` and `receive` branch reads
  `pattern then { ... }` (the guard, when present, sits between the pattern and
  `then`). The arrow stays out of branch position — `->` belongs to the
  parameterized block, the anonymous function, and nothing else.

```emo
if n >= 90 {
  println("high")
} else {
  println("low")
}

for var i = 0; i < 100; i = i + 1 {
  if i == 10 {
    break
  }
  if i % 2 == 0 {
    continue
  }
}

case color {
  Color.red when signal.is_bright?() then {
    println("bright red")
  }
  Color.red then {
    println("dark red")
  }
  Color.green then {
    println("green")
  }
}
```

## Functions and errors

- **`return`** returns from a function. A function with a declared return type
  must end in `return` on every path; there is no implicit "last expression is
  the return value" rule, so a bare `return` carries no value where one is
  owed. A Void function takes no value in `return` — a bare one ends it early —
  and a bare `return` ends a module's top-level run the same way.
- **`raise`** raises an exception. Its operand must be an `Exception` instance,
  and a raise cannot be caught. The `:raise` sugar borrows the word as its name
  and rewrites to the constructor calls written out below.

```emo
def discount(cart Cart) Int64 {
  if cart.total() < 0 {
    raise Exception.new(message: "negative total")
  }
  return cart.total() * 9 / 10
}
```

## Processes

- **`do`** starts a process from a call and yields the new process's pid; the
  call's own result is discarded. Its operand must be a call, to a def or to
  a method: `const worker = do work(item)`, `do conn.serve()`.
- **`receive`** uses the same branch shape `pattern then { ... }` as `case`
  and scans the mailbox for the first message matching any branch. Non-matching
  messages stay queued, and the process blocks while nothing matches. Unlike
  `case`, a `receive` needs no exhaustiveness proof and still accepts `_ then`
  and bare binding branches alongside `default then`.

```emo
receive {
  (from, request) then {
    from <- (self_pid(), handle(request))
  }
}
```

## Modules and packages

- **`import`** is a file-level statement that brings a package's short name
  into scope: `import "acme/json_tools"`. Every `import` pairs with a `deps`
  pin in the manifest, the standard library included. Modules inside the same
  package need no `import` — they are addressed directly by path.

## Reserved literals

**`true`** and **`false`** are the Bool literals. The lexer emits them as
literal tokens, so they are unavailable as names just like the keywords above.

## Names the compiler holds back

Three uppercase names are built into every program and cannot be declared:

- **`R`** — the built-in result enum, with members `ok` and `error`.
- **`P`** — the built-in presence enum, with the single member `none` (`P.none` is the absence value for optional class references `Node?`; a bare `none` is still an ordinary identifier).
- **`Exception`** — the built-in exception struct.

Unlike the words in the list above, these are not lexer keywords; the checker
refuses a struct, class, interface, enum, or function group declared with any of
these names.

The built-in functions hold their names the same way: `println`, `printf`,
`self_pid`, `halt`, `fence`, `expect_equal`, `expect_true`, `expect_false`,
and `expect_fail` are bound in every program, and no function of the program
takes one of their names — not a def at the top level, a method, a group
member, a `foreign def`, or an interface's method signature, and not a
`const` or a `var` either, which could hold a function just as well:

```text
error[E4023]: the def name `println` is reserved for the built-in `println` function; rename the def
```

The memory doors hold their names the same way: every door of raw memory
(`peek64`, `poke8`, `ecall`, … — docs/raw-memory.md) and of the GC heap
(`heap_new`, `heap_load`, `block_size`, … — docs/gc-heap.md). Only some
targets bind them, but the names are held back on every target, bound
there or not: a package names several targets, and a def is not legal on
one and refused on another.

A parameter may still take one of these names. It shadows the built-in
inside its own scope alone; a `printf` call behind it is an ordinary
`Block` call, and its data argument is a tuple like any other.

## Pattern wildcard

In a pattern — a tuple slot in a `case` branch, a `receive` branch, or a
binding's pattern — **`_`** matches anything and binds nothing:

```emo
case pair {
  (_, count) then {
    println(count)
  }
}
```

In a `case` branch, `_` is not the fallback spelling — write `default` for that
(`_ when ...` with a guard is still a guarded branch). `_` is not a keyword;
the wildcard meaning applies in pattern position only.

## Other reserved forms

- **A trailing `?`** is reserved for `def` names. It must be the last character
  of the name, and no other kind of declaration or binding may use it.
- **`@`, `$`, and `#`** have no meaning outside string and character literals;
  the lexer rejects them.

## Contextual words that are not reserved

Two words that look special are ordinary identifiers:

- **`foreign`** selects the C FFI form only at the start of a top-level item,
  where `foreign def` declares a binding to a C symbol. Elsewhere it is an
  ordinary name.
- **`init`** names the constructor only as a `def` inside a struct. Outside a
  struct, `def init` is an error; a binding named `init` is fine.
- **`quote`** opens the macro template only in an operand-start position
  with a brace following on the same line — after `=`, `(`, `,`, `[`,
  `return`, `do`, or `->`, as in `const t = quote { ... }`. Everywhere
  else it is an ordinary name: the standard library's JSON escaper is
  called as `quote(s)`, and sql's `data.get(i) == quote` ends an `if`
  condition whose `{` opens the body.

## `to_string` and `length`

`to_string` and `length` are ordinary identifiers everywhere: bindings,
fields, parameters, top-level functions, group members, and methods of a
struct or interface all carry either name without special rules. No
language construct dispatches on them — `to_string` answers only an
explicit call.

## The directive namespace

A comment whose first token is `#` or `@` is not a comment — it is a
directive, and the namespace is reserved: an unknown directive name is a
compile error, so prose starting with either sigil cannot appear. The role
side (`#`) is compiler-owned with `#macro` its only member; the application
side (`@`) resolves the macro name in scope. The rules live in
[macros.md](intro/macros.md).

## The sugar namespace

The colon-plus-name forms (`:chain`, `:foreach`, `:raise`, `:when`, and later
sugar) are not reserved words at all: the colon pairs with an ordinary
identifier — or with a keyword a sugar borrows, as `:raise` borrows `raise`
and `:when` borrows `when` — looked up in the compiler's sugar table. An unknown `:name` is a compile error, but the
words sugar forms use — `chain`, `from` — remain legal identifiers everywhere
else. (`:chain`'s success body is written with `then`, the same reserved word
that introduces every `case` and `receive` branch body.) See
[syntax.md](intro/syntax.md).
