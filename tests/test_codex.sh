#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SNIPPET="${ROOT_DIR}/agents/codex/config.snippet.toml"

echo "[1/2] Parse agents/codex/config.snippet.toml as valid TOML"
python3 - "$SNIPPET" <<'PY'
import sys, tomllib

with open(sys.argv[1], "rb") as f:
    raw = f.read()

text = raw.decode("utf-8")
assert "/Users/" not in text and "/home/" not in text, "hardcoded user path found"

data = tomllib.loads(text)
assert list(data.keys()) == ["tui"], f"unexpected top-level keys: {list(data.keys())}"

tui = data["tui"]
assert set(tui.keys()) == {"status_line", "status_line_use_colors"}, f"unexpected [tui] keys: {set(tui.keys())}"

items = tui["status_line"]
assert isinstance(items, list) and len(items) > 0, "status_line must be a non-empty list"
assert all(isinstance(x, str) and x for x in items), "all status_line entries must be non-empty strings"
assert tui["status_line_use_colors"] is True, "status_line_use_colors must be true"

expected = [
    "model-with-reasoning",
    "current-dir",
    "context-remaining",
    "context-window-size",
    "used-tokens",
    "session-id",
]
assert items == expected, f"unexpected items: {items}"
PY

echo "[2/2] Verified [tui].status_line and [tui].status_line_use_colors"
echo "PASS: all codex statusline checks succeeded."
