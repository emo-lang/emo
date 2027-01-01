#!/bin/sh
# Generates the embedded language-page data module from the core
# structure pages: one (name, markdown) pair per page, each
# docs/lang/*.md. A page's name is its first `# ` heading — the
# structure's name, `ArrayBuilder` — and the only name it answers to:
# the file's base name is no second spelling, so `Bytes` stays the
# structure while `bytes` names the package, whatever the file is
# called (`lang/bytes_type.md`). The pages ride the compiler binary the
# way the stdlib sources do (T24.2), so `emo man` answers on an
# installed binary with nothing beside it. Edit the docs, then rebuild.
#
# Usage: gen-lang-data.sh <docs-dir>  (module on stdout)
set -e

root=$1

# OCaml string escaping: backslashes and quotes; newlines stay literal.
escape() {
  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

emit() {
  printf '  ("%s",\n    "' "$1"
  escape <"$2"
  printf '");\n'
}

echo '(* Generated from docs by devtools/gen-lang-data.sh —'
echo '   edit the docs, not this file. *)'
echo 'let pages : (string * string) list = ['

seen=" "
# A here-document, not a pipe: a piped `while` runs in a subshell, and a
# page that cannot be named would end that subshell alone, leaving the
# module well-formed with the page missing.
# -type l: dune's macOS sandbox materializes the source tree as
# symlinks; without it the rule generates an empty list in CI.
while IFS= read -r f; do
  name=$(awk '/^# / { sub(/^# /, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$f")
  if [ -z "$name" ]; then
    echo "gen-lang-data.sh: $f has no \`# \` heading to name it" >&2
    exit 1
  fi
  case "$seen" in
  *" $name "*)
    echo "gen-lang-data.sh: two pages are named $name" >&2
    exit 1
    ;;
  esac
  seen="$seen$name "
  emit "$(printf '%s' "$name" | escape)" "$f"
done <<EOF
$(find "$root/lang" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort)
EOF
echo ']'

# Chinese mirrors keyed by the English page's heading name, so `Bytes`
# resolves to docs/zh-CN/lang/bytes_type.md for `emo man Bytes --cn`.
echo 'let zh_pages : (string * string) list = ['
while IFS= read -r f; do
  name=$(awk '/^# / { sub(/^# /, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$f")
  zh="$root/zh-CN/lang/$(basename "$f")"
  if [ -f "$zh" ] || [ -L "$zh" ]; then
    emit "$(printf '%s' "$name" | escape)" "$zh"
  fi
done <<EOF
$(find "$root/lang" \( -type f -o -type l \) -name '*.md' | LC_ALL=C sort)
EOF
echo ']'
