#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <KP|RLS1|RLS2|RLS3|SPRO|ZRDN1|ZRDN2|ZRDN3>" >&2
  exit 1
fi

load_config
require_supported_env
ensure_dirs

case "$1" in
  KP) nohup "$ROOT_DIR/components/kp.sh" >/dev/null 2>&1 & ;;
  RLS1|RLS2|RLS3) nohup "$ROOT_DIR/components/rls.sh" "$1" >/dev/null 2>&1 & ;;
  SPRO) nohup "$ROOT_DIR/components/spro.sh" >/dev/null 2>&1 & ;;
  ZRDN1|ZRDN2|ZRDN3) nohup "$ROOT_DIR/components/zrdn.sh" "$1" >/dev/null 2>&1 & ;;
  *) echo "Unknown component: $1" >&2; exit 1 ;;
esac

sleep 1
"$ROOT_DIR/bin/status.sh"
