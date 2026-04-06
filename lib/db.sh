#!/usr/bin/env bash

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

db_init() {
  sqlite3 -cmd '.timeout 3000' "$DB_FILE" <<'SQL'
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;

CREATE TABLE IF NOT EXISTS shots (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  component TEXT NOT NULL,
  target_id TEXT NOT NULL,
  result TEXT NOT NULL,
  shot_key TEXT UNIQUE
);
SQL
}

insert_shot() {
  local ts="$1" comp="$2" target_id="$3" result="$4" shot_key="$5"
  local esc_ts esc_comp esc_target esc_result
  local try
  esc_ts=$(sql_escape "$ts")
  esc_comp=$(sql_escape "$comp")
  esc_target=$(sql_escape "$target_id")
  esc_result=$(sql_escape "$result")
  for try in 1 2 3; do
    if sqlite3 -cmd '.timeout 3000' "$DB_FILE" <<SQL
INSERT OR IGNORE INTO shots(ts,component,target_id,result,shot_key)
VALUES ('$esc_ts','$esc_comp','$esc_target','$esc_result','$shot_key');
SQL
    then
      return 0
    fi
    sleep 0.1
  done
  return 1
}
