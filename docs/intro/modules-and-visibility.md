# Modules and Visibility

Emo's module system is fully structural: no module `import`, no `export`, no visibility keywords, and no naming conventions carrying visibility. **The directory tree is the module tree:**

```
shop/
  order.emo           # module shop.order
  pricing.emo         # module shop.pricing
  internal/
    discounts.emo     # module shop.internal.discounts — subtree-private
  checkout.emo        # module shop.checkout
```

- **The tree is rooted where the manifest is, and the manifest is where you stand.** The working directory is the project root and must hold `package.emo`; nothing above it is ever searched (E5010), and an entry outside that package's tree is refused (E5011). So the tree above is read from `shop/`, and `emo run order.emo` from anywhere else does not mean the same thing — it either names no module of the package there or stops for want of a manifest.
- **The path is the module.** A file automatically becomes the module at its path — no registration, no declaration.
- **References are qualified paths.** Modules inside a package are never imported (`import` is only for external packages — see [package-management.md](package-management.md)); paths are used directly, like URLs. When a path is long, an ordinary module-level `const` binding aliases the **module** — no new syntax, since a module import was only ever an alias assignment. The alias stands in wherever that module path is written, in values and in types alike (`st.Set.new(...)` and `st.Set[Int64]` for `const st = src.set`), including type annotations in def and method signatures in the declaring module:

  ```emo
  const order = shop.order

  def checkout(cart Cart) Decimal {
    const total = order.total(cart)
    return total
  }
  ```

  The alias names a module's path (`src.set`), never a directory namespace (`src`) and never a single struct or class type. Binding a struct or class type itself — `const st = src.set.Set` or `var st = src.set.Set` — is refused at the check (E4004), with a hint to alias the module instead; writing `st[Int64]` after it is a syntax error (E2017), and there is no type-alias declaration. Write `src.set.Set[Int64]` directly, or alias the module (`const st = src.set` and `st.Set[Int64]`). (An enum type may still be bound to a `const` to read its members, as in `const sym = colors.Color` and `sym.green`.)

- **Visibility is structural.** Definitions inside functions and blocks are private by scoping; module-level definitions are public (addressable by their qualified paths); and an `internal/` directory is subtree-private, enforced by the compiler — everything under `shop/internal/` is usable within `shop` and its descendants, and a compile error anywhere else.
- **Type names are module-qualified paths, exactly like values.** A type reference is a path: `ui.VNode` names `ui.emo`'s `VNode` from another module, a bare `Order` names the current module's own type, and package-relative forms work as they do for values (`internal.svg.Renderer` inside a package). `is()` narrows across the boundary, and construction follows the same rule — `sync.WaitGroup.new(2)`, `ui.Point.new(...)` — the declaring module loading on first use. Two modules may therefore declare the same type name: they are two distinct types, each addressed by its module. The privacy rule reaches types as it reaches values: a type declared under `internal/` resolves only within its subtree.
- **The dependency graph is explicit.** Path references are the dependency declarations, giving automatic module discovery, incremental compilation, and compile-time cycle detection.
