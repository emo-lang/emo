# The `config` Package

The configuration profile: a config file is one Emo-shaped expression,
evaluated hermetically and under a step budget into data. The engine
is pure Emo over the shared runtimes, so every hosted target carries
the same implementation and answers byte-for-byte identically.

## Using the package

```emo
import "config"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "config"` needs `"config" = "0.1.0"`
in the manifest's `deps` block.

## The profile

A config source is one expression, optionally preceded by `const name =
value` bindings, ending with the result expression. Its surface is a
strict subset of Emo:

- literals: `Int64`, `Float64`, `Bool`, `String` (the Emo escapes and
  `${}` interpolation), arrays `[a, b]`, and string-keyed maps
  `{ "key": value }`;
- identifiers resolved from the host's `Env`: constants and symbols;
- constructor calls `name(positional, key: value)` whose names resolve
  to host `Ctor` implementations (named arguments are keyed data and
  may be written in any order; positional arguments come first);
- operators `+ - * / % < <= > >= == != && || !` and `(` `)`;
- method calls on `String` (`length`, `upper`, `lower`, `trim`,
  `split`, `starts_with`, `index_of`, `replace`), `Array` (`length`,
  `append`, `join`), and `Map` (`length`, `has`, `get`, `keys`,
  `values`);
- `//` comments.

There are no loops, no function definitions, no imports, and no
effects: a config file is data. `eval_source` takes a budget, counted
on every expression, element, call, and operator; crossing it answers
`(R.error, "config: step budget exceeded (N)")`. Unknown names,
constructors, arguments, duplicate keys, trailing commas, malformed
numbers and strings are errors carrying the line and column — nothing
is guessed or repaired.

The profile opens no files and reads no environment: the host reads
the text explicitly (`file.read`), hands it to `eval_source`, and
supplies every input through the `Env`. Evaluation is therefore
hermetic — the result depends only on the source text and the host's
explicit bindings.

## Values

`config.Value` is an interface over the value kinds:

```emo
enum Kind { k_bool, k_int, k_float, k_string, k_symbol, k_array, k_map, k_host }

interface Value {
  def kind() Kind
  def show() String
}
```

`VBool`, `VInt`, `VFloat`, `VString`, `VSymbol`, `VArray`, and `VMap`
carry the profile's own data; `VArray.items()` is `Array[Value]`,
`VMap.entries()` is `Array[(String, Value)]` in source order. The
constructor helpers build them: `config.bool`, `config.int`,
`config.float64`, `config.string`, `config.symbol`, `config.array`,
`config.map`.

A host value is an ordinary class implementing `Value`: `kind()` answers
`config.Kind.k_host` and `show()` renders the value for diagnostics;
typed accessors live on the class itself. Bind a value to a name
before narrowing with `is`:

```emo
class VService {
  def init(s Service) { self.s = s }
  def kind() config.Kind { return config.Kind.k_host }
  def show() String { return "service(${self.s.name()})" }
  def service() Service { return self.s }
}

const item = items[i]
if item.is(VService) {
  println(item.service().name())
}
```

## Schemas

A schema is ordinary Emo code: one class per callable config name,
implementing

```emo
interface Ctor {
  def call(args Args) (R, Value)
}
```

and an `Env` binding names to constructors and constants:

```emo
def env() config.Env
def Env.with_ctor(name String, c Ctor) Env
def Env.with_const(name String, v Value) Env
def Env.with_symbol(name String) Env
def Env.with_symbols(names Array[String]) Env
```

Bare identifiers in a config source resolve to `Env` constants or
symbols (`skip`, `monday`, …); calling a name resolves to its `Ctor`.
An unknown name is an error, so the host decides exactly which symbols
a file may use. `with_const`/`with_ctor` refuse a duplicate name.

`Args` gives the constructor typed, error-returning accessors, so
validation stays a sequence of ordinary `(R, ...)` checks:

```emo
def has(name String) Bool
def find_named(name String) (R, Arg)      // Arg carries name, value, position
def value(name String) (R, Value)
def string(name String) (R, String)       // also int64, float64, bool, symbol, array
def string_or(name String, fallback String) (R, String)
def int64_or(name String, fallback Int64) (R, Int64)
def bool_or(name String, fallback Bool) (R, Bool)
def symbol_or(name String, fallback String) (R, String)
def at_value(index Int64) (R, Value)      // positional; also at_string, at_int64, at_symbol
def positional_count() Int64
def named_count() Int64
def only_named(allowed Array[String]) (R, Int64)    // reject positional and unknown names
def only_positional(expected Int64) (R, Int64)
```

A constructor's `(R.error, reason)` is prefixed with the call's line
and column by the evaluator:
`config: line 3, column 5: job: missing argument name`.

Because the schema is ordinary Emo, the compiler's type checker checks
it like the rest of the program — there is no second schema language.
The config file is validated against those constructors when it is
loaded.

## Evaluation

```emo
def parse(source String) (R, Program)
def eval(program Program, environment Env, budget Int64) (R, Value)
def eval_source(source String, environment Env, budget Int64) (R, Value)
const default_budget = 100000
```

`parse` answers the reusable tree, `eval` runs one against an `Env`,
and `eval_source` parses and evaluates in one call. A negative budget
raises `Exception` (a contract violation).

```emo
import "config"
import "file"

const (R.ok, source) = file.read("service.emo")
case config.eval_source(source, env(), config.default_budget) {
  (R.ok, v) then {
    if v.is(VService) {
      println(v.service().name())
    }
  }
  (R.error, why) then { println(why) }
}
```

## Targets

`["ocaml", "c", "typescript", "wasm", "beam"]` — pure Emo, so every
hosted target answers identically. Guide:
[`docs/intro/configuration.md`](../intro/configuration.md) · Demo:
`examples/config_demo`. The compiler's own restricted runner
(`src/emo_eval`, used for `package.emo` manifests and compile-time
macros) follows the same principles, but runs inside the toolchain
before any program exists.
