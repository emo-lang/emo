#!/bin/sh
# check-man-data — the pages `emo man` carries are the files under
# docs/stdlib/, docs/guide/, docs/intro/, and docs/lang/, byte for byte,
# and each `--cn` page matches its docs/zh-CN mirror byte for byte.
#
# The pages ride the binary as generated data (man_data.ml, guide_data.ml,
# docs_data.ml, and lang_data.ml, built by devtools/gen-*-data.sh). This checker holds
# that chain to the one promise its readers rely on: piped, `emo man
# <name>` prints the page's file unchanged, and the listing names exactly
# the pages the directories hold — a structure by its heading's name
# alone, never by its file's. Each page is compared with cmp, so
# drift means a generator, the emo_man reader, or a stale build has
# fallen out of step with the docs.
#
#   devtools/check-man-data.sh           # check every page
#   devtools/check-man-data.sh NAME...   # check only these pages, by name
#
# Exit codes: 0 every page matches; 1 drift; 64 the binary is missing.

set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
EMO=${EMO:-"$ROOT/_build/default/src/emo_cli/emo.exe"}

[ -x "$EMO" ] || {
  echo "check-man-data: no binary at $EMO — build it first: just build" >&2
  exit 64
}

# -type l: dune's macOS sandbox materializes the source tree as
# symlinks; the generators read the pages the same way.
files() {
  find "$1" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort
}

# A structure page's name: its first `# ` heading, the generator's rule.
name_of() {
  awk '/^# / { sub(/^# /, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$1"
}

# Every page as a "file<TAB>name" row, the listing's order: the
# packages with the overview, the guides, the introduction pages, then
# the structures — the pages named by their heading, not by their file.
pages() {
  files "$ROOT/docs/stdlib" | while IFS= read -r f; do
    printf '%s\t%s\n' "$f" "$(basename "$f" .md)"
  done
  printf '%s\tstdlib\n' "$ROOT/docs/stdlib.md"
  files "$ROOT/docs/guide" | while IFS= read -r f; do
    printf '%s\t%s\n' "$f" "$(basename "$f" .md)"
  done
  files "$ROOT/docs/intro" | while IFS= read -r f; do
    printf '%s\t%s\n' "$f" "$(basename "$f" .md)"
  done
  files "$ROOT/docs/lang" | while IFS= read -r f; do
    printf '%s\t%s\n' "$f" "$(name_of "$f")"
  done
}

page_names() {
  pages | cut -f2 | LC_ALL=C sort
}

# The listing's shelves name each page once, at the start of its line —
# the seven-space indent, where no continuation of a wrapped entry
# begins, since those start past the shelf's name column.
listing_names() {
  "$EMO" man "$@" | awk '
    /^(STANDARD LIBRARY|GUIDES|INTRODUCTION|CORE STRUCTURES)$/ { on = 1; next }
    /^$/ { on = 0 }
    on && /^       [^ ]/ { print $1 }
  ' | LC_ALL=C sort
}

pass=0
fail=0

report() {
  printf 'FAIL %s — %s\n' "$1" "$2"
  fail=$((fail + 1))
}

# check_page <file> <name>: the page by its name, against its file.
check_page() {
  file=$1
  name=$2
  if "$EMO" man "$name" </dev/null 2>/dev/null | cmp -s "$file" -; then
    printf 'ok   %s\n' "$name"
    pass=$((pass + 1))
  else
    report "$name" "the binary's page differs from ${file#"$ROOT"/}"
  fi
  rel=${file#"$ROOT"/}
  zh_file="$ROOT/docs/zh-CN/${rel#docs/}"
  if [ -f "$zh_file" ] || [ -L "$zh_file" ]; then
    if "$EMO" man "$name" --cn </dev/null 2>/dev/null | cmp -s "$zh_file" -; then
      printf 'ok   %s --cn\n' "$name"
      pass=$((pass + 1))
    else
      report "$name --cn" "the binary's Chinese page differs from ${zh_file#"$ROOT"/}"
    fi
  fi
}

if [ $# -gt 0 ]; then
  # A here-document, not a pipe: a piped `while` runs in a subshell, and
  # the counts would be lost with it.
  while IFS= read -r asked; do
    [ -n "$asked" ] || continue
    row=$(pages | awk -F'\t' -v n="$asked" '$2 == n { print; exit }')
    if [ -z "$row" ]; then
      report "$asked" "no page under docs/stdlib, docs/guide, docs/intro, or docs/lang has that name"
      continue
    fi
    # A here-document, not a pipe: a piped `read` runs in a subshell,
    # and the name would be lost with it.
    IFS=$(printf '\t') read -r file name <<EOF
$row
EOF
    check_page "$file" "$name"
  done <<EOF
$(printf '%s\n' "$@" | LC_ALL=C sort)
EOF
else
  # Every page is listed, and the listing names every page — the second
  # half catches a page the directories no longer have.
  want=$(page_names)
  got=$(listing_names)
  if [ "$want" != "$got" ]; then
    report listing "the binary lists other pages than the docs hold"
    printf '  listing: %s\n' "$(printf '%s' "$got" | tr '\n' ' ')"
    printf '  pages:   %s\n' "$(printf '%s' "$want" | tr '\n' ' ')"
  else
    printf 'ok   listing\n'
    pass=$((pass + 1))
  fi

  got_cn=$(listing_names --cn)
  if [ "$want" != "$got_cn" ]; then
    report listing-cn "the binary's --cn listing names other pages"
  else
    printf 'ok   listing --cn\n'
    pass=$((pass + 1))
  fi

  while IFS=$(printf '\t') read -r file name; do
    check_page "$file" "$name"
  done <<EOF
$(pages)
EOF

  # A structure is read by its name alone: its file's name serves another
  # page or none, never this file.
  while IFS= read -r f; do
    base=$(basename "$f" .md)
    if "$EMO" man "$base" </dev/null 2>/dev/null | cmp -s "$f" -; then
      report "$base" "serves ${f#"$ROOT"/}, a structure page read by its file's name"
    else
      printf 'ok   %s (not read by its file name)\n' "$(name_of "$f")"
      pass=$((pass + 1))
    fi
  done <<EOF
$(files "$ROOT/docs/lang")
EOF
fi

printf '%d checks, %d ok, %d failed\n' "$((pass + fail))" "$pass" "$fail"
[ "$fail" -eq 0 ] || exit 1
