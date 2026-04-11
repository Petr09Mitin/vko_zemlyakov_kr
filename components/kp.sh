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
declare -A last_seen
declare -A health_state
declare -A seen_nonce
declare -A known_component

for c in "${components[@]}"; do
  last_pong[$c]=0
  last_seen[$c]=0
  health_state[$c]="UNKNOWN"
  known_component[$c]=1
done

main_log_file="$ROOT_DIR/logs/main.log"
shot_retry_file="$ROOT_DIR/runtime/state/kp_shots.retry"
shot_worker_pid_file="$ROOT_DIR/runtime/state/kp_shots_worker.pid"

write_main_log() {
  local from="$1" text="$2" target_id="$3" x="$4" y="$5"
  printf '%s %s %s id:%s x:%s y:%s\n' \
    "$(time_now)" "$from" "$text" "${target_id:--}" "${x:--}" "${y:--}" >> "$main_log_file"
  rotate_log_if_needed "$main_log_file"
}

queue_shot_retry() {
  local ts="$1" comp="$2" target_id="$3" result="$4" shot_key="$5"
  printf '%s|%s|%s|%s|%s\n' "$ts" "$comp" "$target_id" "$result" "$shot_key" >> "$shot_retry_file"
  start_shot_retry_worker
}

start_shot_retry_worker() {
  local worker_pid
  if [[ -f "$shot_worker_pid_file" ]]; then
    worker_pid=$(cat "$shot_worker_pid_file" 2>/dev/null || true)
    if pid_alive "$worker_pid"; then
      return 0
    fi
  fi

  (
    local batch ts comp target_id result shot_key
    while true; do
      [[ -s "$shot_retry_file" ]] || break

      batch="${shot_retry_file}.batch.$$"
      if ! mv "$shot_retry_file" "$batch" 2>/dev/null; then
        sleep 0.05
        continue
      fi
      : > "$shot_retry_file"

      while IFS='|' read -r ts comp target_id result shot_key || [[ -n "${shot_key:-}" ]]; do
        [[ -n "${shot_key:-}" ]] || continue
        if ! insert_shot "$ts" "$comp" "$target_id" "$result" "$shot_key"; then
          printf '%s|%s|%s|%s|%s\n' "$ts" "$comp" "$target_id" "$result" "$shot_key" >> "$shot_retry_file"
        fi
      done < "$batch"

      rm -f "$batch"
    done
    rm -f "$shot_worker_pid_file"
  ) &
  echo "$!" > "$shot_worker_pid_file"
}

kp_on_message() {
  local status="$1" from="$2" nonce="$3" mtype="$4" target_id="$5" x="$6" y="$7" text="$8" _file="$9"
  local now_text now_epoch shot_key nonce_key from_known

  now_text="$(time_now)"
  now_epoch="$(epoch_now)"
  from_known=0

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

  if [[ -n "${known_component[$from]:-}" ]]; then
    from_known=1
    last_seen[$from]="$now_epoch"
  fi

  if [[ "$mtype" == "PONG" ]]; then
    if (( from_known == 1 )); then
      last_pong[$from]="$now_epoch"
      if [[ "${health_state[$from]}" != "UP" ]]; then
        health_state[$from]="UP"
        write_main_log "$from" "работоспособность восстановлена" "-" "-" "-"
      fi
    fi
    return
  fi

  if (( from_known == 1 )) && [[ "${health_state[$from]}" != "UP" ]]; then
    health_state[$from]="UP"
    write_main_log "$from" "работоспособность восстановлена" "-" "-" "-"
  fi

  write_main_log "$from" "$text" "$target_id" "$x" "$y"

  if [[ "$mtype" == "MISS" || "$mtype" == "DESTROYED" ]]; then
    shot_key=$(hash256 "${from}|${target_id}|${mtype}|${nonce}")
    queue_shot_retry "$now_text" "$from" "$target_id" "$mtype" "$shot_key"
  fi
}

last_health_check=0
last_nonce_gc=0
NONCE_TTL_SEC=600
HEALTH_TIMEOUT_SEC="${HEALTH_TIMEOUT_SEC:-$(( HEALTH_INTERVAL * 4 ))}"
if (( HEALTH_TIMEOUT_SEC < HEALTH_INTERVAL * 2 )); then
  HEALTH_TIMEOUT_SEC=$(( HEALTH_INTERVAL * 2 ))
fi

log_local "$COMPONENT" "Запущен"
start_shot_retry_worker

while true; do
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
    last="${last_seen[$c]}"
    if (( last == 0 )); then
      continue
    fi
    if (( now_epoch - last > HEALTH_TIMEOUT_SEC )); then
      if [[ "${health_state[$c]}" != "DOWN" ]]; then
        health_state[$c]="DOWN"
        write_main_log "$c" "потеря связи" "-" "-" "-"
      fi
    fi
  done

  sleep "$POLL_INTERVAL"
done
