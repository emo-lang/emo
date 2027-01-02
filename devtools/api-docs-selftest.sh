#!/bin/sh
# Self-test for the Web API documentation: compiler extraction, core method
# coverage, generated usage snippets type-checked by emo, and site link integrity.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

PYTHON=${PYTHON:-python3}
if ! "$PYTHON" -c 'import markdown' 2>/dev/null; then
  if command -v uv >/dev/null 2>&1; then
    VENV="$ROOT/_build/docs-test-venv"
    UV_CACHE_DIR="$ROOT/_build/uv-cache" uv venv --no-project --allow-existing --python "$PYTHON" "$VENV"
    UV_CACHE_DIR="$ROOT/_build/uv-cache" uv pip install --python "$VENV/bin/python" markdown
    PYTHON="$VENV/bin/python"
  else
    echo "api-docs-selftest: python-markdown is required (pip install markdown)" >&2
    exit 1
  fi
fi

dune build devtools/api_doc/extract_api.exe src/emo_cli/emo.exe
exec "$PYTHON" "$ROOT/devtools/api_docs_selftest.py"
