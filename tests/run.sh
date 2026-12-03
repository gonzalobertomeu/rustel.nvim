#!/usr/bin/env bash
# Runs the end-to-end tests headless, with a clean config and silent audio.
# Requires `nvim` (0.11+) and `rustel` (in PATH or ~/.rustel/bin).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.rustel/bin:$PATH"
command -v rustel >/dev/null || { echo "rustel not found: https://github.com/tzfm/rustel" >&2; exit 1; }
# the javascript tree-sitter parser is optional; add the usual site dir if present
site="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site"
# `timeout` is GNU coreutils; on macOS it may be `gtimeout` or missing
to=()
if command -v timeout >/dev/null; then to=(timeout 180); elif command -v gtimeout >/dev/null; then to=(gtimeout 180); fi
exec ${to[@]+"${to[@]}"} nvim --headless -n -i NONE -u NONE \
  --cmd "set rtp^=$root" --cmd "set rtp+=$site" \
  -c "luafile $root/tests/e2e.lua"
