#!/bin/sh
# Generates the embedded guide data module from the task guides that
# accompany the library's reference pages: `pages` pairs each
# docs/guide/*.md with its base name, and `zh_pages` pairs the same
# names with their docs/zh-CN/guide/*.md mirrors where present. The
# pages ride the compiler binary the way the stdlib sources do (T24.2),
# so `emo man` answers on an installed binary with nothing beside it.
# Edit the docs, then rebuild.
#
# Usage: gen-guide-data.sh <docs-dir>  (module on stdout)
set -e

root=$1

emit() {
  printf '  ("%s",\n    "' "$1"
  # OCaml string escaping: backslashes and quotes; newlines stay literal.
  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' "$2"
  printf '");\n'
}

echo '(* Generated from docs by devtools/gen-guide-data.sh —'
echo '   edit the docs, not this file. *)'
echo 'let pages : (string * string) list = ['
# -type l: dune's macOS sandbox materializes the source tree as
# symlinks; without it the rule generates an empty list in CI.
find "$root/guide" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort |
  while IFS= read -r f; do
    emit "$(basename "$f" .md)" "$f"
  done
echo ']'

echo 'let zh_pages : (string * string) list = ['
find "$root/guide" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort |
  while IFS= read -r f; do
    name=$(basename "$f" .md)
    zh="$root/zh-CN/guide/$name.md"
    if [ -f "$zh" ] || [ -L "$zh" ]; then
      emit "$name" "$zh"
    fi
  done
echo ']'
