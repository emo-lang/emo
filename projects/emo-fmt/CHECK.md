# CHECK

Found-but-not-fixed issues live here; each entry states what the
problem is, where it stands, and why it was left. Resolved entries
move to `CHECK.done.md`.

- Number-suffix diagnostics on already-invalid literals: the formatter
  reports `1.0L` as `Int64 literals need no suffix` where the compiler
  refuses it as juxtaposed tokens instead (lex.emo, the number scan's
  suffix check runs for float literals too). The file is refused either
  way, so nothing invalid is ever rewritten; only the message differs
  from the compiler's on that one spelling. Left as is because the
  divergence is message-only and on input no valid program contains.
