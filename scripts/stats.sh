#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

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
         SUM(CASE WHEN result='SHOT' THEN 1 ELSE 0 END) AS shots,
         SUM(CASE WHEN result='DESTROYED' THEN 1 ELSE 0 END) AS hits
  FROM shots
  GROUP BY component
)
SELECT component,
       shots,
       hits,
       CASE WHEN shots=0 THEN 0 ELSE ROUND(100.0*hits/shots,2) END AS accuracy_percent
FROM agg
ORDER BY accuracy_percent DESC;
"

echo
echo "=== События НСД ==="
sqlite3 -header -column "$DB_FILE" "
SELECT ts, component, event_type, text
FROM events
WHERE event_type LIKE 'NSD%'
ORDER BY id DESC
LIMIT 20;
"
