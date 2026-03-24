#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

ensure_dirs

shopt -s nullglob
for pid_file in "$ROOT_DIR"/runtime/pids/*.pid; do
  [[ -f "$pid_file" ]] || continue
  pid=$(cat "$pid_file" 2>/dev/null || true)
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -f "$pid_file"
done
shopt -u nullglob

echo "Stopped"
