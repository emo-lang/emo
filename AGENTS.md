# AGENTS.md

## Design Philosophy

- **Zero Rust associations.** Rust is considered an ugly language, and Emo's design philosophy is deliberately the opposite of Rust's. Never propose or accept syntax, keywords, or terminology that resembles Rust — e.g. `mut`, `impl`, `trait`, positional variant payloads like `Rect(String, i32)`, `=>` match arms, lifetimes. Rust's mechanisms are not borrowed either; when surveying prior art, prefer the Ruby / Swift / Kotlin / Elixir lineage.
- **Go: mechanisms may be borrowed, the look never.** Go's good ideas can be absorbed (structural interfaces, the `internal/` directory, Minimal Version Selection, build-as-install), but its known failures are off the table (iota-style enums, receiver syntax), and no naming or surface form may suggest that Emo copied Go — never `go.mod`-style file names or Go-shaped tooling. For a new language, looking like a clone is serious positioning damage.
- **No single language's look is copied.** Mechanisms and philosophy may be borrowed from many languages, but the surface syntax must stay Emo's own. Never reproduce one language's *signature* forms as a set — Java's `try`/`catch`/`finally`, Ruby's `begin`/`rescue`/`ensure`, Rust's `Result`/`?`, Go's `iota`/receivers. The test is whether a form points at a single language: shared conventions (a C-style `for`, `const`/`var`) are fine; a recognizable single-source fingerprint is not. A combination with no owner — `begin`/`catch`/`ensure` — is Emo's own and is the goal.
- **A construct must earn its place.** Add syntax, keywords, or mechanisms only when ordinary code cannot express the thing, or when the construct removes a whole class of mistakes; if plain code already says it, there is no construct. Delegation is the worked example — forwarding to a contained object is ordinary method code, so it gets no keyword and no auto-forwarding. `for`/`while` and `begin`/`catch`/`ensure` earn theirs by removing a class of mistakes: recursion's stack overflow, and a resource left unreleased on an exit path. Sugar may shorten what is already visible (interpolation's `${}`, a call's attached block, named arguments); it may not fabricate structure the reader cannot see (auto-forwarded or inherited members). Brevity alone never earns a construct.
- **Sugar wears the colon.** The line between construct and sugar is operational: a form the compiler lowers with its own IR machinery is a construct and keeps its bare keyword (`if`, `while`, `receive`); a pure source-to-source rewrite into existing forms is sugar and ships visibly marked — `:name` pairs the colon with a name in the compiler's sugar table (`:chain` is the first member; it expands to nested `case`). An unknown `:name` is a compile error, and the words sugar forms use stay ordinary identifiers — a new keyword-headed form either earns its own lowering or lands as `:sugar`. A word a construct owns (`then`, the branch-body introducer shared by `case` and `receive`) is reserved through that construct; sugar reusing the word borrows the keyword, it does not keep the word identifier-only. The arrow (`->`) names one thing only: the anonymous function — `-> { ... }` with no parameters, `-> (x Int64) { ... }` with them, standing alone or attached to a call after its closing parenthesis — never a branch body. An anonymous function always carries its arrow: a bare `{` never attaches to a call, so `call() { ... }` is a syntax error and `call() -> { ... }` the spelling.
- Emo's identity is **clean, explicit, and intuitive** — everything is visibly what it is, and every rule follows the principle of least surprise.
- **Strictness first.** Compiler checking defaults to the strict side: surface human mistakes as early as possible. Never trade strictness for convenience — no auto-fixing, no implicit additions, no silent fallbacks.
- **The README contains decided design only.** Never write "not decided yet" placeholders or undecided plans into the README; undecided topics stay out of the document until they are settled.

## Language Policy

This project uses **English only** as its working language:

- All code, identifiers, comments, commit messages, PR descriptions, and documentation must be written in English.
- English is the source of truth for all documentation. Do not mix other languages into English documents.
- Chinese translations of documentation live in `docs/zh-CN/` and nowhere else. When a document is translated, keep the file structure under `docs/zh-CN/` mirroring the English docs.
- When updating an English document, update or flag the corresponding Chinese translation under `docs/zh-CN/` so translations do not silently drift out of date.

## Commit Conventions

- **Subject line:** a concise one-sentence summary of the change.
- **Body (optional):** separated from the subject by a blank line, at most 2 lines, saying what the commit does and why — never a roster of the files and functions it touched.
- **No AI attribution, ever.** No `Co-Authored-By`, no `Generated with` / `Assisted by` lines, no AI tool names or links — in commit messages, tag messages, and PR descriptions alike.
- **Version files ride with the change.** When a commit touches the version (the root `VERSION` file and friends), the version file lands in the same commit as the code change, never in a separate commit, so a tag sits on a commit that shows both the code and the version it names.
- **Tags are always annotated** (`git tag -a <tag> -m "<message>"`), never lightweight; a tag's message follows the commit-subject rules above.
- **Commit on `develop`, never directly on `main`;** merge into `main` afterwards. Do not commit or push unless explicitly asked — finished work stays in the working tree.
