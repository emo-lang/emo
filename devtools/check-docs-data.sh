#!/bin/sh
# check-docs-data — the pages `emo docs` carries are docs/intro/*.md,
# byte for byte.
#
# The pages ride the binary as generated data (docs_data.ml, built from
# docs/intro by devtools/gen-docs-data.sh). This checker holds that
# chain to the one promise its readers rely on: `emo docs <name>`
# prints docs/intro/<name>.md unchanged, and the listing names exactly
# the directory's files. Each page is compared with cmp, so drift means
# the generator, the emo_docs reader, or a stale build has fallen out
# of step with the docs.
#
#   devtools/check-docs-data.sh           # check every page
#   devtools/check-docs-data.sh NAME...   # check only these pages
#
# Exit codes: 0 every page matches; 1 drift; 64 the binary is missing.

set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
EMO=${EMO:-"$ROOT/_build/default/src/emo_cli/emo.exe"}
DIR="$ROOT/docs/intro"

[ -x "$EMO" ] || {
  echo "check-docs-data: no binary at $EMO — build it first: just build" >&2
  exit 64
}

# -type l: dune's macOS sandbox materializes the source tree as
# symlinks; the generator reads the pages the same way.
files() {
  find "$DIR" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort
}

page_names() {
  files | while IFS= read -r f; do basename "$f" .md; done
}

# The listing's first two lines are the header and a blank; each entry
# after them starts with the page's name.
listing_names() {
  "$EMO" docs | sed -n '3,$p' | awk 'NF { print $1 }' | LC_ALL=C sort
}

pass=0
fail=0

report() {
  printf 'FAIL %s — %s\n' "$1" "$2"
  fail=$((fail + 1))
}

if [ $# -gt 0 ]; then
  # A here-document, not a pipe: a piped `while` runs in a subshell, and
  # the counts would be lost with it.
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    file="$DIR/$name.md"
    if [ ! -f "$file" ] && [ ! -L "$file" ]; then
      report "$name" "no docs/intro/$name.md"
      continue
    fi
    if "$EMO" docs "$name" 2>/dev/null | cmp -s "$file" -; then
      printf 'ok   %s\n' "$name"
      pass=$((pass + 1))
    else
      report "$name" "the binary's page differs from docs/intro/$name.md"
    fi
  done <<EOF
$(printf '%s\n' "$@" | LC_ALL=C sort)
EOF
else
  # Every file is served, and the listing names every file — the
  # second half catches a page the directory no longer has.
  want=$(page_names)
  got=$(listing_names)
  if [ "$want" != "$got" ]; then
    report listing "the binary lists other pages than docs/intro holds"
    printf '  listing: %s\n' "$(printf '%s' "$got" | tr '\n' ' ')"
    printf '  files:   %s\n' "$(printf '%s' "$want" | tr '\n' ' ')"
  else
    printf 'ok   listing\n'
    pass=$((pass + 1))
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    name=$(basename "$file" .md)
    if "$EMO" docs "$name" 2>/dev/null | cmp -s "$file" -; then
      printf 'ok   %s\n' "$name"
      pass=$((pass + 1))
    else
      report "$name" "the binary's page differs from docs/intro/$name.md"
    fi
  done <<EOF
$(files)
EOF
fi

printf '%d checks, %d ok, %d failed\n' "$((pass + fail))" "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
