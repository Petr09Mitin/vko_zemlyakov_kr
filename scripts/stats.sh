#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

require_kp_tools
if [[ ! -f "$DB_FILE" ]]; then
  echo "DB not found: $DB_FILE" >&2
  exit 1
fi

echo "=== Уничтожено целей ==="
sqlite3 -header -column "$DB_FILE" "
SELECT component, COUNT(*) AS destroyed
FROM shots
WHERE result='DESTROYED'
GROUP BY component
ORDER BY destroyed DESC;
"

echo
echo "=== Меткость (%) ==="
sqlite3 -header -column "$DB_FILE" "
WITH agg AS (
  SELECT component,
         SUM(CASE WHEN result='MISS' THEN 1 ELSE 0 END) AS misses,
         SUM(CASE WHEN result='DESTROYED' THEN 1 ELSE 0 END) AS hits
  FROM shots
  GROUP BY component
)
SELECT component,
       (hits + misses) AS shots,
       hits,
       CASE WHEN (hits + misses)=0 THEN 0 ELSE ROUND(100.0*hits/(hits + misses),2) END AS accuracy_percent
FROM agg
ORDER BY accuracy_percent DESC;
"

echo
echo "=== События НСД ==="
echo "НСД хранятся только в логах: $ROOT_DIR/logs/main.log"
