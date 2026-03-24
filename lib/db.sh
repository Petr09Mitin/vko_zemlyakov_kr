#!/usr/bin/env bash

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

db_exec() {
  local sql="$1"
  sqlite3 "$DB_FILE" "$sql"
}

db_init() {
  sqlite3 "$DB_FILE" <<'SQL'
PRAGMA journal_mode=WAL;

CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  component TEXT NOT NULL,
  event_type TEXT NOT NULL,
  target_id TEXT,
  x INTEGER,
  y INTEGER,
  text TEXT,
  dedup_key TEXT UNIQUE
);

CREATE TABLE IF NOT EXISTS health (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  component TEXT NOT NULL,
  status TEXT NOT NULL,
  dedup_key TEXT UNIQUE
);

CREATE TABLE IF NOT EXISTS shots (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  component TEXT NOT NULL,
  target_id TEXT NOT NULL,
  result TEXT NOT NULL,
  shot_key TEXT UNIQUE
);

CREATE TABLE IF NOT EXISTS processed_messages (
  nonce TEXT PRIMARY KEY,
  sender TEXT NOT NULL,
  ts TEXT NOT NULL
);
SQL
}

insert_event() {
  local ts="$1" comp="$2" etype="$3" target_id="$4" x="$5" y="$6" text="$7"
  local key esc_ts esc_comp esc_etype esc_target esc_text
  key=$(hash256 "${comp}|${etype}|${target_id}|${x}|${y}|${text}")
  esc_ts=$(sql_escape "$ts")
  esc_comp=$(sql_escape "$comp")
  esc_etype=$(sql_escape "$etype")
  esc_target=$(sql_escape "$target_id")
  esc_text=$(sql_escape "$text")
  sqlite3 "$DB_FILE" <<SQL
INSERT OR IGNORE INTO events(ts,component,event_type,target_id,x,y,text,dedup_key)
VALUES ('$esc_ts','$esc_comp','$esc_etype','$esc_target',${x:-NULL},${y:-NULL},'$esc_text','$key');
SQL
}

insert_health() {
  local ts="$1" comp="$2" health_status="$3"
  local key esc_ts esc_comp esc_status
  key=$(hash256 "${comp}|${health_status}|${ts}")
  esc_ts=$(sql_escape "$ts")
  esc_comp=$(sql_escape "$comp")
  esc_status=$(sql_escape "$health_status")
  sqlite3 "$DB_FILE" <<SQL
INSERT OR IGNORE INTO health(ts,component,status,dedup_key)
VALUES ('$esc_ts','$esc_comp','$esc_status','$key');
SQL
}

insert_shot() {
  local ts="$1" comp="$2" target_id="$3" result="$4" shot_key="$5"
  local esc_ts esc_comp esc_target esc_result
  esc_ts=$(sql_escape "$ts")
  esc_comp=$(sql_escape "$comp")
  esc_target=$(sql_escape "$target_id")
  esc_result=$(sql_escape "$result")
  sqlite3 "$DB_FILE" <<SQL
INSERT OR IGNORE INTO shots(ts,component,target_id,result,shot_key)
VALUES ('$esc_ts','$esc_comp','$esc_target','$esc_result','$shot_key');
SQL
}

message_nonce_exists() {
  local nonce="$1"
  local count esc_nonce
  esc_nonce=$(sql_escape "$nonce")
  count=$(sqlite3 "$DB_FILE" "SELECT COUNT(*) FROM processed_messages WHERE nonce='$esc_nonce';")
  [[ "$count" != "0" ]]
}

store_message_nonce() {
  local nonce="$1" sender="$2" ts="$3"
  local esc_nonce esc_sender esc_ts
  esc_nonce=$(sql_escape "$nonce")
  esc_sender=$(sql_escape "$sender")
  esc_ts=$(sql_escape "$ts")
  sqlite3 "$DB_FILE" "INSERT OR IGNORE INTO processed_messages(nonce,sender,ts) VALUES('$esc_nonce','$esc_sender','$esc_ts');"
}
