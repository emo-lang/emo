# Configuration

Emo is its own configuration language: a config file is an Emo
expression — literals, arrays, maps, calls with named arguments, string
interpolation, operators, and method calls — and loading it means
evaluating that expression under the restricted profile. No separate
format or schema language to learn; JSON, YAML, and TOML remain
exchange formats the standard library reads and writes.

## The profile contract

- **Termination is guaranteed.** Evaluation runs under a step budget —
  `config.eval_source` takes it — and every expression, element, call,
  and operator counts. A file that crosses the budget answers
  `config: step budget exceeded (N)`.
- **Evaluation is hermetic.** The profile opens no files, reads no
  environment, and touches no network: the host reads the file text and
  builds a `config.Env` of explicitly declared inputs. The result
  depends only on the text and that environment.
- **Side-effect free.** Evaluating a config produces data — a
  `config.Value` tree — and nothing else. There are no loops, function
  definitions, imports, or effects in the profile; a config file is
  data.
- **Strict.** Unknown names, constructors, and arguments, duplicate
  keys, trailing commas, and malformed values are errors carrying the
  line and column of the source — never a guess or a silent repair.

## The architecture: how a program evaluates a config

The profile is a standard-library capability, not a toolchain secret:
the [`config`](../stdlib/config.md) package is pure Emo over the shared
runtimes, so `import "config"` compiles the same evaluator into every
target — the interpreter, `c`, `ocaml`, `typescript`, `wasm`, and
`beam` — with no per-target parser and no oracle outside the binary.

The host supplies two things:

1. **The source text** — read explicitly, e.g. with `file.read`.
2. **The schema** — ordinary Emo code: one `config.Ctor` class per
   callable config name, plus the constants and symbols of a
   `config.Env`. Each constructor validates its `config.Args` through
   the package's `(R, ...)` helpers and returns the typed value it
   builds. Because the schema is ordinary Emo, the type checker checks
   it with the rest of the program; there is no second schema language.
   The config file is validated against those constructors when it is
   loaded, and every constructor error gains the call's line and
   column.

A config file then reads like what it means:

```emo
// service.emo
const base = "web"
server(
  host: "127.0.0.1",
  port: 8000 + 80,
  name: "${base}-api",
  labels: { "tier": "edge" }
)
```

and the host evaluates it with its schema (`ServerCtor` is a
`config.Ctor` and `VServer` is the host's `config.Value` wrapper around
its own `Server` class; the wrapper shape is in
[`docs/stdlib/config.md`](../stdlib/config.md)):

```emo
import "config"
import "file"

def load(path String) (R, Server) {
  const env = config.env().with_ctor("server", ServerCtor.new())
  case file.read(path) {
    (R.error, why) then { return (R.error, why) }
    (R.ok, text) then {
      case config.eval_source(text, env, config.default_budget) {
        (R.error, why) then { return (R.error, why) }
        (R.ok, v) then {
          if v.is(VServer) {
            return (R.ok, v.server())
          }
          return (R.error, "config: the file must evaluate to server(...)")
        }
      }
    }
  }
  return (R.error, "unreachable")
}
```

The values the profile carries are `Bool`, `Int64`, `Float64`,
`String`, `Symbol` (a bare identifier the host bound), `Array`, and
`Map`; host values are ordinary classes implementing `config.Value`,
with their typed accessors on the class. The full surface — the
literal and operator forms, the method set, the `Args` helpers, the
position format, and the budget — is in
[`docs/stdlib/config.md`](../stdlib/config.md).

## The profile and the toolchain

The compiler's own restricted runner (`src/emo_eval`) evaluates
`package.emo` manifests and compile-time macro bodies. Those run inside
the toolchain before any program exists, so they stay toolchain
internal; the `config` package brings the same contract — hermetic,
budgeted, data-only evaluation — to running programs, and carries it in
the binary. Both answer the same rules; a value the profile yields is
ordinary Emo data, so exchange formats remain export products.
