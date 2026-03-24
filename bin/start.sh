#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

load_config
require_supported_env
ensure_dirs
"$ROOT_DIR/scripts/init_db.sh" >/dev/null

nohup "$ROOT_DIR/components/kp.sh" >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/rls.sh" RLS1 >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/rls.sh" RLS2 >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/rls.sh" RLS3 >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/spro.sh" >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/zrdn.sh" ZRDN1 >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/zrdn.sh" ZRDN2 >/dev/null 2>&1 &
nohup "$ROOT_DIR/components/zrdn.sh" ZRDN3 >/dev/null 2>&1 &

sleep 1
"$ROOT_DIR/bin/status.sh"
