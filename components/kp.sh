#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=lib/messages.sh
source "$ROOT_DIR/lib/messages.sh"
# shellcheck source=lib/db.sh
source "$ROOT_DIR/lib/db.sh"

load_config
require_supported_env
require_kp_tools
ensure_dirs
ensure_single_instance "KP"
db_init

COMPONENT="KP"
components=("RLS1" "RLS2" "RLS3" "SPRO" "ZRDN1" "ZRDN2" "ZRDN3")

declare -A last_pong
declare -A health_state
declare -A seen_nonce

for c in "${components[@]}"; do
  last_pong[$c]=0
  health_state[$c]="UNKNOWN"
done

main_log_file="$ROOT_DIR/logs/main.log"
shot_retry_file="$ROOT_DIR/runtime/state/kp_shots.retry"

write_main_log() {
  local from="$1" text="$2" target_id="$3" x="$4" y="$5"
  printf '%s %s %s id:%s x:%s y:%s\n' "$(time_now)" "$from" "$text" "${target_id:--}" "${x:--}" "${y:--}" >> "$main_log_file"
  rotate_log_if_needed "$main_log_file"
}

queue_shot_retry() {
  local ts="$1" comp="$2" target_id="$3" result="$4" shot_key="$5"
  printf '%s|%s|%s|%s|%s\n' "$ts" "$comp" "$target_id" "$result" "$shot_key" >> "$shot_retry_file"
}

flush_shot_retry_queue() {
  local tmp ts comp target_id result shot_key
  [[ -s "$shot_retry_file" ]] || return 0

  tmp="${shot_retry_file}.tmp"
  : > "$tmp"

  while IFS='|' read -r ts comp target_id result shot_key || [[ -n "${shot_key:-}" ]]; do
    [[ -n "${shot_key:-}" ]] || continue
    if ! insert_shot "$ts" "$comp" "$target_id" "$result" "$shot_key"; then
      printf '%s|%s|%s|%s|%s\n' "$ts" "$comp" "$target_id" "$result" "$shot_key" >> "$tmp"
    fi
  done < "$shot_retry_file"

  mv "$tmp" "$shot_retry_file"
}

kp_on_message() {
  local status="$1" from="$2" nonce="$3" mtype="$4" target_id="$5" x="$6" y="$7" text="$8" _file="$9"
  local now_text now_epoch shot_key nonce_key

  now_text="$(time_now)"
  now_epoch="$(epoch_now)"

  if [[ "$status" == "BAD_SIG" ]]; then
    log_local "$COMPONENT" "НСД: неверная подпись от ${from} nonce=${nonce}"
    write_main_log "SECURITY" "НСД (подпись) от ${from}" "-" "-" "-"
    return
  fi

  nonce_key="${from}|${nonce}"
  if [[ -n "${seen_nonce[$nonce_key]:-}" ]]; then
    log_local "$COMPONENT" "НСД: повтор nonce=${nonce} от ${from}"
    write_main_log "SECURITY" "НСД (повтор сообщения) от ${from}" "-" "-" "-"
    return
  fi
  seen_nonce[$nonce_key]="$now_epoch"

  if [[ "$mtype" == "PONG" ]]; then
    last_pong[$from]="$now_epoch"
    if [[ "${health_state[$from]}" != "UP" ]]; then
      health_state[$from]="UP"
      write_main_log "$from" "работоспособность восстановлена" "-" "-" "-"
    fi
    return
  fi

  write_main_log "$from" "$text" "$target_id" "$x" "$y"

  # Минимальная нагрузка на SQLite: обычные события храним в файловых логах.

  if [[ "$mtype" == "MISS" || "$mtype" == "DESTROYED" ]]; then
    shot_key=$(hash256 "${from}|${target_id}|${mtype}|${nonce}")
    if ! insert_shot "$now_text" "$from" "$target_id" "$mtype" "$shot_key"; then
      log_local "$COMPONENT" "SQLite busy/fail, queued shot event result:${mtype} id:${target_id} from:${from}"
      queue_shot_retry "$now_text" "$from" "$target_id" "$mtype" "$shot_key"
    fi
  fi
}

last_health_check=0
last_nonce_gc=0
NONCE_TTL_SEC=600

log_local "$COMPONENT" "Запущен"

while true; do
  flush_shot_retry_queue
  consume_messages "$COMPONENT" kp_on_message

  now_epoch="$(epoch_now)"
  if (( now_epoch - last_health_check >= HEALTH_INTERVAL )); then
    for c in "${components[@]}"; do
      send_message "$COMPONENT" "$c" "PING" "-" "0" "0" "ping"
    done
    last_health_check="$now_epoch"
  fi

  if (( now_epoch - last_nonce_gc >= HEALTH_INTERVAL )); then
    for nonce_key in "${!seen_nonce[@]}"; do
      if (( now_epoch - seen_nonce[$nonce_key] > NONCE_TTL_SEC )); then
        unset "seen_nonce[$nonce_key]"
      fi
    done
    last_nonce_gc="$now_epoch"
  fi

  for c in "${components[@]}"; do
    last="${last_pong[$c]}"
    if (( last == 0 )); then
      continue
    fi
    if (( now_epoch - last > HEALTH_INTERVAL * 2 )); then
      if [[ "${health_state[$c]}" != "DOWN" ]]; then
        health_state[$c]="DOWN"
        write_main_log "$c" "потеря связи" "-" "-" "-"
      fi
    fi
  done

  sleep "$POLL_INTERVAL"
done
