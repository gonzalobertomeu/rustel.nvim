#!/usr/bin/env bash
# Runs the end-to-end tests headless, with a clean config and silent audio.
# Requires `nvim` (0.11+) and `rustel` (in PATH or ~/.rustel/bin).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.rustel/bin:$PATH"
command -v rustel >/dev/null || { echo "rustel not found: https://github.com/tzfm/rustel" >&2; exit 1; }
# the javascript tree-sitter parser is optional; add the usual site dir if present
site="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site"
exec timeout 180 nvim --headless -n -i NONE -u NONE \
  --cmd "set rtp^=$root" --cmd "set rtp+=$site" \
  -c "luafile $root/tests/e2e.lua"
