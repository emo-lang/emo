# The emo toolchain: building and installing the CLI

Written 2026-10-07. The decided facts and the automation that ships
with the repository.

## The CLI is built by dune, not by the c target

`emo` — the command-line tool — is written in OCaml, and the `c`
target compiles *Emo* source to C. The compiler therefore cannot build
itself: the one step that needs an OCaml toolchain is building `emo`
itself, and self-hosting is explicitly not a goal
([`plan/README.md`](../plan/README.md)).

So "building the emo CLI on the c target" is not a thing, and the
phrase means its opposite — the division of labor is:

1. **Build `emo` once with dune** (release profile). The product is a
   single self-contained binary: every backend, the standard library
   embedded as generated data, and the C runtime inside.
2. **Everything after that needs no OCaml.** The installed binary's
   native build path is the `c` target: `emo build -t c` invokes the
   system `cc` and nothing else, so a machine with the installed
   binary builds Emo programs with no OCaml toolchain — verified by
   step 24's acceptance (a lone binary in an empty directory runs,
   checks, builds, installs dependencies, and publishes) and reported
   per target by `emo doctor`.

## The justfile automates exactly this chain

| Recipe | What it does |
| --- | --- |
| `just build` | Compile the release binaries — `emo` and `emo-lsp`, the artifacts every other recipe uses. |
| `just install [PREFIX]` | The dev install: symlinks in `~/.local/bin` (default) to this tree's build output — every `dune build` here refreshes `emo` and `emo-lsp` immediately. Re-runnable; verify with `emo doctor`. |
| `just install-dev` | The source install through the opam switch. |
| `just uninstall [PREFIX]` | Remove the installed `emo` and `emo-lsp` links. |
| `just package` | Assemble this platform's distributable archive into `dist/` — one platform, for quick checks; a release builds all three through `devtools/build-release.sh`. |
| `just release TAG` | The whole release on this machine: tag and push to the source host, build and test all three archives (macOS arm64 natively, both Linux architectures in Docker — `just release-image` builds their images once), notarize, and publish to the download site. |
| `just test` | The full test suite. |
| `just example [FILTER]` | Golden-test every example one program at a time: each example holding `main.emo` and `expected.txt` runs on the interpreter, and its stdout must match the golden byte for byte. `FILTER` keeps the names containing it; the run's stdout and stderr stay under `.emo-build/example-golden/`. |

## Every target runtime rides inside the binary

Since step 25 (target independence), every target runtime rides inside
the `emo` binary as generated data — the C runtime and the wasm host
alike — so nothing is looked up beside the binary or in the host
build tree. A target therefore works on any installation shape — a lone
release-layout binary included — wherever its own toolchain is on PATH:
`cc` for the `c` target, Node for the `wasm` run path, and
the GNU cross binutils and QEMU for `riscv64`. Without it, `emo build`
and `emo doctor` name the toolchain; there is no source-install
conditional and no version matching against shipped libraries, because
none ship.

Notes from the implementation: dune marks its outputs read-only, so
the install recipe copies to an incoming name, strips, and `mv`s into
place (an `mv` needs write permission on the directory only, which is
what makes re-installs work); `just package` requires
`devtools/package-release.sh`, which resolves its output directory to
an absolute path before staging — a relative `dist` argument would
otherwise resolve from inside the staging directory and fail.

## One `emo` on PATH, or the run stops

Two binaries named `emo` on PATH is a silent failure: a release copy
under `~/.emo` shadowing a dev install (or the reverse) answers with its
own version, its own pages, and its own stdlib, and the command looks
like it worked — the pair even prints the same version whenever
`VERSION` has not moved. So a run invoked by the name `emo` counts the
`emo` binaries PATH resolves and, on two or more, names every one of
them and leaves on exit 78 (EX_CONFIG) rather than guess:

```console
$ emo man tour
emo: PATH resolves `emo` to 2 binaries — refusing to guess which one you meant
  /home/me/.emo/bin/emo  (this one — it would run)
  /home/me/.local/bin/emo -> /home/me/src/emo/_build/default/src/emo_cli/emo.exe  (shadowed)
Remove one, or order PATH so the one you mean comes first.
```

On a terminal the first line and the binary that would run are red and
each shadowed one is yellow, so the wrong binary stands out before the
paths are read; a piped run writes the message plain, and `NO_COLOR`
turns the color off. (`--no-color` cannot ride here: the guard runs
before Cmdliner parses the flags.)

The guard is about PATH resolution, not about copies on disk: an
invocation by a path — `_build/default/src/emo_cli/emo.exe`, basename
`emo.exe` — is never checked, so the build's own rules and the tests go
on running the binary they built. Two PATH entries resolving to the
same file count as one binary, and an empty `PATH` entry is skipped;
a `emo` that is not a regular executable file is not a candidate.

## The repl's value echo

An expression line answers `= value` in the debug form — a `String` is
quoted and escaped (`= "33"`, `= "a\nb"`), and strings inside tuples,
arrays, maps, and instances stay quoted too. Outside that echo,
`println` and `printf` print strings bare, the way C's `printf` writes
to stdout; interpolation and `.to_string()` keep that ordinary rendering.

## The repl's line editor

`emo repl` edits its input with a vendored
[linenoise](https://github.com/antirez/linenoise) — the library
redis-cli reads with — compiled into the binary through dune's
`foreign_stubs`. What the editor adds to the session:

- **History recall across sessions.** Every non-empty line joins the
  history as typed (up to 1000 entries), and the session's end saves it
  to the state file: `$EMO_STATE_DIR/repl-history` when set, else
  `$XDG_STATE_HOME/emo/repl-history`, else
  `$HOME/.local/state/emo/repl-history`. Up and down walk the entries;
  a file the system will not carry is one warning on stderr and the
  session continues — a missing file is a first session's normal shape
  and says nothing.
- **Multi-line editing.** Long lines wrap across the terminal's rows
  and stay editable; pasted input lands whole (bracketed-paste aware,
  large pastes folded for display).
- **The continuation prompt indents by bracket depth.** While the
  session is collecting an unbalanced block, `... ` grows two spaces
  per still-open `{`/`(`/`[` — the prompt shows where the block stands.
  The indent is visual guidance; the editor places no cursor beyond it.
- **Ctrl-C abandons, it does not kill.** The editor consumes Ctrl-C;
  the repl discards the pending input and renders a fresh prompt. An
  empty line's Ctrl-D ends the session, as EOF always has.

The editor takes the seat only when stdin and stdout are both
terminals. Pipes, redirects, and scripts keep the plain line-reading
path byte for byte — `emo repl`'s piped behavior, and every test that
drives the session, never touch the terminal machinery. The
`repl-history` file is written 0600 by the library; a second
concurrent session's save wins the file, which is the one known
limitation. TAB completion is deliberately absent — the callback
rides the binding, but what completes (keywords, the session's names,
required packages) is a design of its own.

## The manual pages

`emo man` is the one door to the documentation the binary carries. The
pages ride the binary as generated data at build time, so an installed
compiler answers with nothing beside it. They sit on three shelves:

- **The standard library** — [`docs/stdlib.md`](stdlib.md) as the
  overview, named `stdlib`, and one reference page per package under
  [`docs/stdlib/`](stdlib/), named after the package.
- **The introduction** — the pages under [`docs/intro/`](intro/), named
  after their files: the syntax, the type system, modules, packages,
  concurrency, networking, configuration, testing, native builds,
  macros, and the tour.
- **The core structures** — the pages under [`docs/lang/`](lang/), one
  per structure, answering to the type's name alone (`ArrayBuilder`,
  `String`, `Bytes`) — never to the page's file name.

```console
$ emo man               # list the pages the binary carries
$ emo man json          # a package's reference page
$ emo man stdlib        # the standard library's overview
$ emo man syntax        # an introduction page
$ emo man ArrayBuilder  # a core structure's page
$ emo man json --cn     # a page's Chinese translation
$ emo man --cn          # list pages with Chinese summaries
```

What comes out follows the reader. On a terminal a page is laid out
like a man page: NAME, SYNOPSIS with the manifest's pin and the
`import` (a package's alone), DESCRIPTION holding the doc's own
sections, SEE ALSO — the standard library in section 3, the language in
section 7. The renderer reads the Markdown subset the pages are written
in — headings, paragraphs, fenced code, bullets, numbered lists,
tables, inline code, links, and emphasis — and lays it out for the
terminal: body text at the man indent, reflowed to `COLUMNS` (80 when
unset); code blocks indented and never reflowed; a table too wide for
the page shrunk and wrapped cell by cell. On a terminal the page goes
through a pager: `MANPAGER` when it names a command that can run, else
`PAGER`, else — with neither set — `less` if it is installed, and `more`
where it is not. The default quits at once when the page fits one
screen and leaves what was read in the scrollback; `PAGER=cat` asks for
no pager at all.

Piped or redirected, `emo man <page>` prints the page as the markdown
it is written in — the form a program reads, an AI harness or a script,
the same for every page on the three shelves:

```console
$ emo man concurrency | head -1
# Concurrency
$ emo man concurrency --cn | head -1
# 并发
```

`--cn` works the same way on every shelf. On a terminal it lays out the
Chinese mirror in the same man format (package pages keep their real
manifest `deps` pin and `import` in SYNOPSIS; `plot-guide` is a guide
page and has no pin). Piped or redirected it prints the Chinese mirror
file byte for byte. `emo man --cn` with no page name lists the same
page names with Chinese summaries. Page names are always the English
identifiers (`plot-guide`, `plot`, `Bytes` — never a Chinese heading).
When a page has no Chinese mirror, `--cn` does not silently fall back
to English: it explains on stderr that the translation is missing and
exits 65.

The pages are not copied by hand: `devtools/gen-man-data.sh`,
`devtools/gen-guide-data.sh`, `devtools/gen-docs-data.sh`, and
`devtools/gen-lang-data.sh` generate each module's `pages` and
`zh_pages` lists from `docs/stdlib.md` with `docs/stdlib/*.md`,
`docs/guide/*.md`, `docs/intro/*.md`, and `docs/lang/*.md` alongside
their `docs/zh-CN/` mirrors at build time (the dune rules depend on
both trees), so editing a page or a mirror and rebuilding is the whole
update — the route the stdlib sources themselves take (T24.2). `just
man-check` (or `devtools/check-man-data.sh`) compares every English
and `--cn` page the binary serves with its file byte for byte and
checks both listings' names, so a page a generator or the reader has
stopped carrying shows up as a failure rather than as a silently
missing page. Every `run` block of the core structure pages is a
program the tour checker compiles and runs (`just lang-tour`), and the
Chinese mirrors under `docs/zh-CN/lang/` carry the same blocks byte for
byte. An unknown name refuses: `emo man nope` prints ``no manual entry
for `nope` `` on stderr and exits 65, naming the command that lists the
pages.

## References

- [`docs/toolchain-distribution.md`](toolchain-distribution.md) — why
  the distribution has this shape (the design record).
- [`plan/step-24-toolchain.md`](../plan/step-24-toolchain.md) — the
  step that built it (M7 — Toolchain).
- [`plan/step-25-target-independence.md`](../plan/step-25-target-independence.md)
  — the step that freed the targets from the installation shape (M8 —
  Target independence).
- [`devtools/build-release.sh`](../devtools/build-release.sh) — the
  local release pipeline's build leg: all three archives, tested and
  smoke-verified on this machine.
- [`devtools/notarize-release.sh`](../devtools/notarize-release.sh)
  and [`devtools/publish-release.sh`](../devtools/publish-release.sh)
  — the legs that carry a built release through Apple notarization
  and onto the download site.
- [`plan/step-79-repl-linenoise.md`](../plan/step-79-repl-linenoise.md)
  — the step that brought the repl its line editor (M30).
