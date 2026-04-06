#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=lib/db.sh
source "$ROOT_DIR/lib/db.sh"

require_kp_tools
ensure_dirs
db_init

echo "DB initialized: $DB_FILE"
