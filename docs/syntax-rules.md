# Syntax rules

## Declaration order

Type declarations and function signatures are order-independent; top-level
value bindings are order-dependent.

- **Types and function signatures are pre-registered.** `struct`, `interface`,
  `enum`, and `def` / `foreign` declarations are collected before member
  signatures and bodies are checked (`preregister_types`). A signature or body
  may therefore reference a type or function declared later in the module, and
  types may reference one another in any order — including parameterized
  positions such as `Array[Price]` or mutual struct references:

  ```emo
  struct Client {
    def init(api_key String) {
      self.api_key = api_key
    }

    def prices(coins Array[String], convert String) Array[Price] {
      return []
    }
  }

  struct Price {
    def init(symbol String, price Float64) {
      self.symbol = symbol
      self.price = price
    }
  }
  ```

- **Top-level `const` / `var` bindings enter scope only after their
  declaration.** A top-level value binding is bound sequentially as the
  module's items are checked, not pre-registered. Reading a top-level value
  name before its binding statement is refused with E4003 (`is not defined`),
  whether the read sits in a later binding's initializer, an earlier `def`'s
  body, or a top-level statement:

  ```emo
  def f() Int64 {
    return c   // E4003: `c` is not defined
  }

  const c Int64 = 1
  ```

  A `def` that *calls* a later `def` is fine, because the callee's function
  signature is already pre-registered; a `def` that reads a later top-level
  `const` or `var` is not.
