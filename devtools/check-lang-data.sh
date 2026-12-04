#!/bin/sh
# check-lang-data — the pages `emo lang` carries are docs/lang/*.md, byte
# for byte.
#
# The pages ride the binary as generated data (lang_data.ml, built from
# docs/lang by devtools/gen-lang-data.sh). This checker holds that chain
# to its one promise: a page answers to its name and to its file's name,
# and either prints docs/lang/<file>.md unchanged, while the listing
# names exactly the directory's pages. Each page is compared with cmp, so
# drift means the generator, the emo_lang reader, or a stale build has
# fallen out of step with the docs.
#
#   devtools/check-lang-data.sh           # check every page
#   devtools/check-lang-data.sh NAME...   # check only these pages, by either name
#
# Exit codes: 0 every page matches; 1 drift; 64 the binary is missing.

set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
EMO=${EMO:-"$ROOT/_build/default/src/emo_cli/emo.exe"}
DIR="$ROOT/docs/lang"

[ -x "$EMO" ] || {
  echo "check-lang-data: no binary at $EMO — build it first: just build" >&2
  exit 64
}

# -type l: dune's macOS sandbox materializes the source tree as
# symlinks; the generator reads the pages the same way.
files() {
  find "$DIR" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort
}

# A page's name: its first `# ` heading, the generator's rule.
name_of() {
  awk '/^# / { sub(/^# /, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$1"
}

page_names() {
  files | while IFS= read -r f; do name_of "$f"; done | LC_ALL=C sort
}

# The listing's first two lines are the header and a blank; each entry
# after them starts with the page's name.
listing_names() {
  "$EMO" lang | sed -n '3,$p' | awk 'NF { print $1 }' | LC_ALL=C sort
}

# The page a name asks for: by its file's name first, then by its own.
resolve() {
  if [ -f "$DIR/$1.md" ] || [ -L "$DIR/$1.md" ]; then
    printf '%s\n' "$DIR/$1.md"
    return
  fi
  files | while IFS= read -r f; do
    if [ "$(name_of "$f")" = "$1" ]; then
      printf '%s\n' "$f"
      break
    fi
  done
}

pass=0
fail=0

report() {
  printf 'FAIL %s — %s\n' "$1" "$2"
  fail=$((fail + 1))
}

# check_page <file>: once by the page's name, once by its file's name.
check_page() {
  file=$1
  base=$(basename "$file" .md)
  name=$(name_of "$file")
  if "$EMO" lang "$name" 2>/dev/null | cmp -s "$file" -; then
    printf 'ok   %s\n' "$name"
    pass=$((pass + 1))
  else
    report "$name" "the binary's page differs from docs/lang/$base.md"
  fi
  if "$EMO" lang "$base" 2>/dev/null | cmp -s "$file" -; then
    printf 'ok   %s (by its file name)\n' "$name"
    pass=$((pass + 1))
  else
    report "$base" "\`emo lang $base\` does not print docs/lang/$base.md"
  fi
}

if [ $# -gt 0 ]; then
  # A here-document, not a pipe: a piped `while` runs in a subshell, and
  # the counts would be lost with it.
  while IFS= read -r asked; do
    [ -n "$asked" ] || continue
    file=$(resolve "$asked")
    if [ -z "$file" ]; then
      report "$asked" "no docs/lang page answers to it"
      continue
    fi
    check_page "$file"
  done <<EOF
$(printf '%s\n' "$@" | LC_ALL=C sort)
EOF
else
  # Every page is listed, and the listing names every page — the second
  # half catches a page the directory no longer has.
  want=$(page_names)
  got=$(listing_names)
  if [ "$want" != "$got" ]; then
    report listing "the binary lists other pages than docs/lang holds"
    printf '  listing: %s\n' "$(printf '%s' "$got" | tr '\n' ' ')"
    printf '  pages:   %s\n' "$(printf '%s' "$want" | tr '\n' ' ')"
  else
    printf 'ok   listing\n'
    pass=$((pass + 1))
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    check_page "$file"
  done <<EOF
$(files)
EOF
fi

printf '%d checks, %d ok, %d failed\n' "$((pass + fail))" "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
