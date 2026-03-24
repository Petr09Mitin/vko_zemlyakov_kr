#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <KP|RLS1|RLS2|RLS3|SPRO|ZRDN1|ZRDN2|ZRDN3>" >&2
  exit 1
fi

component="$1"
pid_file="$ROOT_DIR/runtime/pids/${component}.pid"

if [[ ! -f "$pid_file" ]]; then
  echo "$component is not running"
  exit 0
fi

pid=$(cat "$pid_file" 2>/dev/null || true)
if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
  kill "$pid" 2>/dev/null || true
fi
rm -f "$pid_file"

echo "$component stopped"
