# CHECK.done

Resolved entries, appended as they close.

- The corpus sweep's first run refused every `package.emo`: the sweep
  piped files through standard input, where the module profile always
  applies and a manifest's bare `package {` is a refusal. The harness
  was at fault, not the formatter — standard input is documented as the
  module profile, and `emo-fmt <path>` picks the manifest profile by
  the file's name. Fixed in the harness (path-based invocation);
  nothing changed in the tool.
- `((a, b))`-style paren-wrapping: the E1009 check first fired on
  operator groups (`(((rad << 48) | ((c - x) << 32)))` refused where
  the compiler passes them) and then, after loosening, never fired at
  all (an off-by-one in the wrap condition). Now it mirrors the
  compiler exactly: a `(` wrapping a paren is refused only when the
  inner paren holds no operator at its own depth — a tuple — with
  groups passing through every wrapping level. Fixed in fmt.emo;
  the repo corpus (1000 files) parses and reformats idempotently.
- String chunks corrupted one space per run: the chunk rule in
  need_space returned "space" exactly for the two adjacencies that must
  touch (after an interpolation's `}`), so each formatting pass grew
  string literals by a space. Caught by the corpus sweep's idempotency
  check (130 files) and reproduced minimal (`"a${x}b"` → `"a${x} b"`).
  Fixed in fmt.emo; the sweep went 1000/1000.
